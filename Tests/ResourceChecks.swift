import AVFoundation
import Cocoa

/// What stays behind once a capture, an editor or a tool window closes: objects, resident memory and idle CPU.
func runResourceChecks() throws {
    final class Weak { weak var object: AnyObject?; init(_ object: AnyObject) { self.object = object } }
    func settle(_ seconds: TimeInterval = 0.2) {
        let until = Date(timeIntervalSinceNow: seconds)
        while Date() < until { autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) } }
    }
    func released(_ references: [Weak], within seconds: TimeInterval = 3) -> Bool {
        let until = Date(timeIntervalSinceNow: seconds)
        while references.contains(where: { $0.object != nil }) && Date() < until { settle(0.02) }
        return references.allSatisfy { $0.object == nil }
    }
    func megabytes(_ bytes: Int) -> Double { Double(bytes) / 1_048_576 }
    /// Freed full-screen buffers return to the system lazily: a single reading after several 5K sessions swings by
    /// hundreds of megabytes. The lowest reading over a second is what is actually still held.
    func settledFootprint() -> Int {
        // Core Image's idle working surfaces are purged by the system within about three seconds.
        settle(2)
        var lowest = Int.max
        for _ in 0..<20 { settle(0.05); lowest = min(lowest, resourceFootprint()) }
        return lowest
    }
    func paint(_ window: NSWindow) {
        guard let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        if let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) { content.cacheDisplay(in: content.bounds, to: bitmap) }
    }
    func drag(_ canvas: ScreenshotCanvasView, from: NSPoint, to: NSPoint) {
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, from.x, from.y, window: canvas.window!))
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, to.x, to.y, window: canvas.window!))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, to.x, to.y, window: canvas.window!))
    }
    // A 5K display's capture: 5120 × 2880 pixels behind a 2560 × 1440 point overlay.
    let tile = testImage(width: 1280, height: 720)
    let context = CGContext(data: nil, width: 5120, height: 2880, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for x in stride(from: 0, to: 5120, by: 1280) { for y in stride(from: 0, to: 2880, by: 720) {
        context.draw(tile, in: CGRect(x: x, y: y, width: 1280, height: 720))
    } }
    let desktop = context.makeImage()!, size = NSSize(width: 2560, height: 1440)

    // Blur and mosaic previews: what the shared filter context keeps after the images are gone.
    let filterBaseline = settledFootprint()
    for _ in 0..<3 {
        autoreleasepool {
            let assets = RenderAssets.make(for: desktop, logicalSize: size)
            check(assets.blur != nil && assets.mosaic != nil, "5K blur and mosaic previews render")
        }
    }
    let filterRetained = settledFootprint() - filterBaseline
    print(String(format: "MEMORY: retained after 5K blur + mosaic previews %.1f MB", megabytes(filterRetained)))
    let filterSurfaces = coreImageSurfaces()
    print(String(format: "MEMORY: Core Image surfaces kept after 5K blur + mosaic previews %.1f MB mapped, %.1f MB resident",
                 filterSurfaces.virtual, filterSurfaces.resident))
    check(filterRetained < 150 << 20, "the redaction filters don't keep full-screen intermediates once their images are released")

    // The capture overlay: a full-screen canvas used for a selection, redactions and text, then closed.
    var overlayPaints: [Double] = []
    func overlayCycle() -> Weak {
        autoreleasepool {
            let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(cgImage: desktop, size: size),
                                              screenCGImage: desktop, detectedWindows: [], settings: TestEnv.settings)
            let delegate = CanvasDelegate()
            canvas.delegate = delegate
            let window = NSWindow(contentRect: canvas.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = canvas
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.orderFront(nil)
            drag(canvas, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 2400, y: 1300))
            for (letter, code, y) in [("b", UInt16(11), CGFloat(300)), ("m", UInt16(46), 600), ("r", UInt16(15), 900)] {
                canvas.keyDown(with: keyEvent(letter, code: code, window: window))
                drag(canvas, from: NSPoint(x: 300, y: y), to: NSPoint(x: 1600, y: y + 200))
            }
            let until = Date(timeIntervalSinceNow: 5)
            while !canvas.isRedactionPreviewReadyForDiagnostics && Date() < until { settle(0.01) }
            let paintStart = CFAbsoluteTimeGetCurrent()
            paint(window)
            overlayPaints.append((CFAbsoluteTimeGetCurrent() - paintStart) * 1000)
            let reference = Weak(canvas)
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            return reference
        }
    }
    let first = overlayCycle()
    check(released([first]), "a closed capture overlay releases its canvas with the full-screen image and redaction previews")
    let overlayBaseline = settledFootprint()
    var overlays: [Weak] = []
    for _ in 0..<4 { overlays.append(overlayCycle()) }
    check(released(overlays), "repeated captures release every overlay canvas")
    let overlayGrowth = settledFootprint() - overlayBaseline
    print(String(format: "MEMORY: growth over 4 more 5K overlay sessions %.1f MB", megabytes(overlayGrowth)))
    print(String(format: "TIMING: first 5K overlay paint with ready blur + mosaic, median %.1f ms, max %.1f ms",
                 overlayPaints.sorted()[overlayPaints.count / 2], overlayPaints.max()!))
    // A session's pixels are about 180 MB (capture, blur, mosaic): four kept sessions would be over 700 MB. After long runs,
    // lazily returned buffers alone have read up to 100 MB here.
    check(overlayGrowth < 240 << 20, "repeated 5K captures don't accumulate memory")

    // A spare overlay window, closed when it isn't reused (`ScreenshotCoordinator.spareLifetime`), goes away entirely.
    var panelNumber = 0
    let panelReference: Weak = autoreleasepool {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let panel = OverlayPanel(screen: screen)
        panel.contentView = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: screen.frame.size), screenImage: NSImage(cgImage: desktop, size: size),
                                                 screenCGImage: desktop, detectedWindows: [], settings: TestEnv.settings)
        panel.makeKeyAndOrderFront(nil)
        settle(0.1)
        panelNumber = panel.windowNumber
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
        return Weak(panel)
    }
    let panelGone = released([panelReference])
    settle(0.3)
    let listed = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? [])
        .contains { ($0[kCGWindowNumber as String] as? Int) == panelNumber }
    print("MEMORY: closed spare overlay window released \(panelGone), still in the window list \(listed)")
    check(panelGone && !listed, "a closed spare overlay window is deallocated and leaves the window server")
    // The same through the capture flow: the overlay closes, is kept as the spare, and the spare's lifetime ends. The
    // window is then kept shrunk to one point, without its canvas: its buffers go, and the next overlay on that display
    // grows it back instead of waiting for the window server to make a new one.
    let lifetime = ScreenshotCoordinator.spareLifetime
    ScreenshotCoordinator.spareLifetime = 0.3
    defer { ScreenshotCoordinator.spareLifetime = lifetime }
    var flowNumber = 0
    let flowReference: Weak = autoreleasepool {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let panel = OverlayPanel(screen: screen)
        panel.contentView = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: screen.frame.size), screenImage: NSImage(cgImage: desktop, size: size),
                                                 screenCGImage: desktop, detectedWindows: [], settings: TestEnv.settings)
        panel.makeKeyAndOrderFront(nil)
        settle(0.1)
        flowNumber = panel.windowNumber
        let coordinator = ScreenshotCoordinator.shared, canvas = panel.contentView as! ScreenshotCanvasView
        var outcome: ScreenshotCoordinator.Outcome?
        coordinator.outcomeForTesting = { outcome = $0 }
        coordinator.adoptForTesting(panel, then: nil)
        panel.makeFirstResponder(canvas)
        // A selection, a rectangle and typed text, then Return: the capture finishes as a user's would.
        drag(canvas, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 900, y: 600))
        canvas.toolbar.selectTool(.rectangle)
        drag(canvas, from: NSPoint(x: 200, y: 200), to: NSPoint(x: 400, y: 400))
        canvas.toolbar.selectTool(.text)
        drag(canvas, from: NSPoint(x: 500, y: 300), to: NSPoint(x: 500, y: 300))
        (panel.firstResponder as? NSTextView)?.insertText("Resource check", replacementRange: NSRange(location: NSNotFound, length: 0))
        canvas.toolbar.selectTool(nil)
        canvas.keyDown(with: keyEvent("\r", code: 36, window: panel))
        let until = Date(timeIntervalSinceNow: 5)
        while outcome == nil && Date() < until { settle(0.02) }
        coordinator.outcomeForTesting = nil
        if outcome == nil { coordinator.closeOverlay() }
        print("MEMORY: overlay flow finished with an outcome \(outcome != nil)")
        return Weak(panel)
    }
    let shrinkUntil = Date(timeIntervalSinceNow: 3)
    while ((flowReference.object as? NSWindow)?.frame.width ?? 0) > 1 && Date() < shrinkUntil { settle(0.02) }
    let dormant = flowReference.object as? NSWindow
    print("MEMORY: spare overlay window \(flowNumber) after its lifetime: \(dormant.map { "\($0.frame.size), visible \($0.isVisible)" } ?? "released")")
    check(dormant.map { $0.frame.size == NSSize(width: 1, height: 1) && $0.contentView == nil && !$0.isVisible } ?? true,
          "a spare overlay window whose lifetime ended is emptied and shrunk to one point, so its buffers go")

    // The editor with a 5K capture and redactions, opened and closed a few times.
    let document = try CaptureDocument(image: desktop, logicalSize: size, title: "5K resource fixture")
    func editorCycle() -> [Weak] {
        autoreleasepool {
            let editor = ProjectEditorController(document: document)
            editor.window!.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            editor.window!.orderFront(nil)
            let until = Date(timeIntervalSinceNow: 5)
            while !editor.canvas.isPreviewReadyForDiagnostics && Date() < until { settle(0.01) }
            paint(editor.window!)
            let references = [Weak(editor), Weak(editor.canvas)]
            editor.close()
            return references
        }
    }
    check(released(editorCycle()), "a closed 5K editor is released")
    let editorBaseline = settledFootprint()
    var editors: [Weak] = []
    for _ in 0..<3 { editors += editorCycle() }
    check(released(editors), "repeatedly opened 5K editors are all released")
    let editorGrowth = settledFootprint() - editorBaseline
    print(String(format: "MEMORY: growth over 3 more 5K editor sessions %.1f MB", megabytes(editorGrowth)))
    check(editorGrowth < 120 << 20, "reopening a 5K capture in the editor doesn't accumulate memory")

    // Tool windows: each one closed lets go of its image.
    let image = NSImage(cgImage: desktop, size: size)
    var tools: [Weak] = []
    autoreleasepool {
        let pin = PinManager.shared.pin(image: image, screenRect: NSRect(x: 200, y: 200, width: 640, height: 360), documentID: UUID())
        pin.showToolbarForTesting()
        tools.append(Weak(pin))
        pin.closePin()
    }
    check(released(tools), "a closed pin is released with its image")
    autoreleasepool {
        let inspector = PixelInspectorWindow(image: desktop, title: "Resources", settings: TestEnv.settings, store: TestEnv.store("resource-inspector"))
        inspector.showWindow(nil)
        paint(inspector.window!)
        tools.append(Weak(inspector))
        inspector.close()
    }
    check(released(tools), "a closed pixel inspector is released with its image")
    autoreleasepool {
        let ocr = OCRWindowController(settings: TestEnv.settings)
        ocr.showForTesting(image: image, result: CaptureRecognitionResult(blocks: [], codes: []), title: "Resources")
        paint(ocr.window!)
        tools.append(Weak(ocr))
        ocr.close()
    }
    check(released(tools), "a closed text recognition window is released with its image")
    let stepPNG = pngData(testImage(width: 1920, height: 1080))
    autoreleasepool {
        var guide = TutorialDocument()
        guide.title = "Resource guide"
        guide.steps = (0..<3).map { TutorialStep(sequence: $0, title: "Step \($0)", imagePNG: stepPNG, logicalSize: NSSize(width: 960, height: 540),
                                                 clickPoint: NSPoint(x: 400, y: 300), isRightClick: false) }
        let editor = TutorialEditorWindow(guide: guide)
        editor.saveDirectory = TestEnv.temporary.appendingPathComponent("resource-guides")
        editor.showWindow(nil)
        paint(editor.window!)
        tools.append(Weak(editor))
        editor.close()
    }
    check(released(tools), "a closed guide editor is released with its step images")

    // The same windows opened and closed over and over: nothing is kept per window, not even the window server's window.
    var cycled: [Weak] = [], windowNumbers: [Int] = []
    func toolCycle() {
        autoreleasepool {
            let pin = PinManager.shared.pin(image: image, screenRect: NSRect(x: 200, y: 200, width: 640, height: 360), documentID: UUID())
            pin.showToolbarForTesting()
            let inspector = PixelInspectorWindow(image: desktop, title: "Resources", settings: TestEnv.settings, store: TestEnv.store("resource-inspector"))
            inspector.showWindow(nil)
            paint(inspector.window!)
            let ocr = OCRWindowController(settings: TestEnv.settings)
            ocr.showForTesting(image: image, result: CaptureRecognitionResult(blocks: [], codes: []), title: "Resources")
            paint(ocr.window!)
            cycled += [Weak(pin), Weak(pin.window!), Weak(inspector), Weak(inspector.window!), Weak(ocr), Weak(ocr.window!)]
            windowNumbers += [pin.window!.windowNumber, inspector.window!.windowNumber, ocr.window!.windowNumber]
            pin.closePin()
            inspector.close()
            ocr.close()
        }
    }
    toolCycle()
    _ = released(cycled)
    let toolBaseline = settledFootprint()
    for _ in 0..<5 { toolCycle() }
    let toolsGone = released(cycled)
    let toolGrowth = settledFootprint() - toolBaseline
    let toolsListed = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? [])
        .contains { windowNumbers.contains(($0[kCGWindowNumber as String] as? Int) ?? -1) }
    print(String(format: "MEMORY: growth over 5 more 5K pin, pixel inspector and text window sessions %.1f MB", megabytes(toolGrowth)))
    check(toolsGone && !toolsListed, "pins, pixel inspectors and text windows opened and closed repeatedly are all released with their windows")
    check(toolGrowth < 60 << 20, "reopening the tool windows doesn't accumulate memory")

    // Twenty retina captures pinned at once: what each pin costs, and that it all goes with them.
    var captures: [NSImage] = []
    for index in 0..<20 {
        // Pixels in memory the process owns, as a ScreenCaptureKit capture is, in the display's color space.
        var pixels = Data(count: 2880 * 1800 * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let words = bytes.bindMemory(to: UInt32.self)
            for i in words.indices { words[i] = 0xFF00_0000 | UInt32(truncatingIfNeeded: i &* 2_654_435_761 &+ index) & 0x00FF_FFFF }
        }
        let space = (NSScreen.main ?? NSScreen.screens[0]).colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let image = CGImage(width: 2880, height: 1800, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 2880 * 4, space: space,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                            provider: CGDataProvider(data: pixels as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        captures.append(NSImage(cgImage: image, size: NSSize(width: 1440, height: 900)))
    }
    let pinBaseline = settledFootprint(), windowsBefore = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? [])
        .filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }.count
    var pins: [Weak] = []
    autoreleasepool {
        for (index, capture) in captures.enumerated() {
            let pin = PinManager.shared.pin(image: capture, screenRect: NSRect(x: 40 + index * 24, y: 40 + index * 16, width: 720, height: 450), documentID: UUID())
            pins.append(Weak(pin))
        }
    }
    autoreleasepool { for pin in PinManager.shared.controllers { pin.window.map(paint) } }
    settle(1)
    // The main thread only: pins draw, track and time there. Background work left by earlier suites in a full
    // run (text reading, history scans) is not the pins' and showed up as about 1% of a core.
    let pinCPU = mainThreadCPUTime(), pinWall = CFAbsoluteTimeGetCurrent()
    autoreleasepool { RunLoop.current.run(until: Date(timeIntervalSinceNow: 3)) }
    let pinIdle = (mainThreadCPUTime() - pinCPU) / (CFAbsoluteTimeGetCurrent() - pinWall)
    let pinsHeld = settledFootprint() - pinBaseline
    let windowsPerPin = Double((CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? [])
        .filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }.count - windowsBefore) / 20
    print(String(format: "MEMORY: 20 pinned retina captures hold %.1f MB (%.1f MB a pin, its capture is 19.8 MB), %.1f windows a pin, idle CPU %.2f%%",
                 megabytes(pinsHeld), megabytes(pinsHeld) / 20, windowsPerPin, pinIdle * 100))
    autoreleasepool { for pin in PinManager.shared.controllers { pin.closePin() } }
    check(released(pins), "twenty closed pins are all released")
    check(pinIdle < 0.01, "twenty open pins use no CPU while nothing happens")
    check(windowsPerPin <= 1, "an idle pin is one window: its toolbar and hint panels are made when first shown")
    captures = []

    // Scrolling captures: the full-screen dimming window is closed afterwards, not kept hidden with its backing store.
    let screen = NSScreen.main ?? NSScreen.screens[0]
    let screenBytes = Int(screen.frame.width * screen.backingScaleFactor * screen.frame.height * screen.backingScaleFactor * 4)
    let scrollFrame = testImage(width: 320, height: 500)
    func scrollSession() {
        autoreleasepool {
            let controller = ScrollCaptureController.shared
            controller.start(screen: screen, region: NSRect(x: 120, y: max(40, screen.frame.height - 640), width: 320, height: 500), first: scrollFrame)
            controller.window.map(paint)
            controller.maskForDiagnostics.window?.display()
            settle(0.3)
            if let window = controller.maskWindowForDiagnostics {
                maskWindows.append(Weak(window)); maskNumbers.append(window.windowNumber)
            }
            controller.cancelForDiagnostics()
        }
    }
    var maskWindows: [Weak] = [], maskNumbers: [Int] = []
    // The first session also builds the controller's HUD; later ones must not add a display-sized buffer each.
    scrollSession()
    let scrollBaseline = settledFootprint()
    for _ in 0..<2 { scrollSession() }
    let scrollHeld = settledFootprint() - scrollBaseline
    print(String(format: "MEMORY: growth over 2 more scrolling captures %.1f MB (a display is %.1f MB)", megabytes(scrollHeld), megabytes(screenBytes)))
    check(scrollHeld < screenBytes / 2, "repeated scrolling captures don't accumulate full-screen buffers")
    // Closing alone isn't enough in the app: a closed window that still exists keeps its window and drawable.
    let masksGone = released(maskWindows)
    let windowList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    let masksListed = windowList.contains { maskNumbers.contains(($0[kCGWindowNumber as String] as? Int) ?? -1) }
    check(maskWindows.count == 3 && masksGone && !masksListed, "a finished scrolling capture releases its full-screen mask window")

    // Idle: with every window closed, nothing keeps waking the process.
    settle(0.5)
    let idleStart = resourceCPUTime(), wallStart = CFAbsoluteTimeGetCurrent()
    autoreleasepool { RunLoop.current.run(until: Date(timeIntervalSinceNow: 3)) }
    let idleShare = (resourceCPUTime() - idleStart) / (CFAbsoluteTimeGetCurrent() - wallStart)
    print(String(format: "TIMING: idle CPU after closing captures, editors and tools %.2f%%", idleShare * 100))
    check(idleShare < 0.03, "closed captures, editors and tool windows leave no timers or monitors running")

    // The quick overlay counting down to hide itself.
    let quickStore = TestEnv.store("resource-quick"), quickDocument = try TestEnv.document(title: "Quick resource fixture", annotations: [])
    try quickStore.save(quickDocument)
    let quickSettings = isolatedResourceSettings()
    quickSettings.overlayAutoHide = 60
    let quick = QuickCapturePanel(store: quickStore, settings: quickSettings)
    quick.present(quickDocument, copied: false)
    settle(0.5)
    let quickStart = resourceCPUTime(), quickWall = CFAbsoluteTimeGetCurrent()
    autoreleasepool { RunLoop.current.run(until: Date(timeIntervalSinceNow: 3)) }
    let quickShare = (resourceCPUTime() - quickStart) / (CFAbsoluteTimeGetCurrent() - quickWall)
    print(String(format: "TIMING: CPU while the quick overlay counts down %.2f%%", quickShare * 100))
    check(quickShare < 0.015, "the quick overlay's countdown line is animated without waking the app every frame")
    quick.closeAll()
    quickSettings.overlayAutoHide = 0.6
    quick.present(quickDocument, copied: false)
    settle(0.3)
    let drained = quick.progressDrainScaleForTesting ?? -1
    print(String(format: "TIMING: quick overlay countdown line halfway through shows %.2f of its length", drained))
    check(drained > 0.15 && drained < 0.85, "the quick overlay's countdown line drains in the render server")
    let hideBy = Date(timeIntervalSinceNow: 3)
    while quick.window?.isVisible == true && Date() < hideBy { settle(0.02) }
    check(quick.window?.isVisible != true && quick.itemIDsForTesting.isEmpty, "the quick overlay still hides itself when its countdown ends")
    runStitchingResourceChecks()
    runModelPreparationChecks()
    try runHistoryScaleResourceChecks()
    try runSessionSoakResourceChecks()
    try runWindowLayoutResourceChecks()
    // Last: it needs Vision's accurate text models, the one part that depends on the machine's model assets.
    try runRecognitionResourceChecks()
}


/// Reading the text of many captures in the background, as after launch.
/// Counts `layout()` calls on every view (each override that calls super), to see what one window resize costs.
private enum LayoutCounter {
    static var count = 0
    /// When set, the classes laid out (with their identifiers) are collected too.
    static var names: [String]?
    /// When set, every view laid out is remembered; then `names` only collects views laid out before, so a view
    /// that a collection or table view only added while drawing (laid out for the first time) isn't a second pass.
    static var seen: Set<ObjectIdentifier>?
    static var collectsSeenOnly = false
    static let installed: Void = {
        guard let original = class_getInstanceMethod(NSView.self, #selector(NSView.layout)),
              let counting = class_getInstanceMethod(NSView.self, #selector(NSView.enshotCountedLayout)) else { return }
        method_exchangeImplementations(original, counting)
    }()
}

extension NSView {
    @objc fileprivate func enshotCountedLayout() {
        LayoutCounter.count += 1
        if !LayoutCounter.collectsSeenOnly || LayoutCounter.seen?.contains(ObjectIdentifier(self)) == true {
            LayoutCounter.names?.append(String(describing: type(of: self)) + (identifier.map { "#" + $0.rawValue } ?? ""))
        }
        if !LayoutCounter.collectsSeenOnly { LayoutCounter.seen?.insert(ObjectIdentifier(self)) }
        enshotCountedLayout()
    }
}

/// The main window and Settings: what a live resize costs per step (and that layout settles instead of looping),
/// and that opening every page again and again doesn't accumulate.
private func runWindowLayoutResourceChecks() throws {
    _ = LayoutCounter.installed
    func settle(_ seconds: TimeInterval) {
        let until = Date(timeIntervalSinceNow: seconds)
        while Date() < until { autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) } }
    }
    func paint(_ window: NSWindow) {
        guard let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        if let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) { content.cacheDisplay(in: content.bounds, to: bitmap) }
    }
    /// 40 steps out to 1500×960 and back, as a live resize delivers them: layout passes and time per step.
    func resize(_ window: NSWindow, from start: NSSize, name: String) -> (maxLayouts: Int, medianMS: Double, settles: Bool) {
        var layouts: [Int] = [], times: [Double] = [], paints: [Double] = [], settles = true, systemAgain = 0, afterDrawing = 0
        let end = NSSize(width: 1500, height: 960)
        for step in 0...40 {
            let t = Double(step <= 20 ? step : 40 - step) / 20
            let size = NSSize(width: (start.width + (end.width - start.width) * t).rounded(), height: (start.height + (end.height - start.height) * t).rounded())
            autoreleasepool {
                LayoutCounter.count = 0
                LayoutCounter.seen = []
                let began = CFAbsoluteTimeGetCurrent()
                window.setContentSize(size)
                window.contentView!.layoutSubtreeIfNeeded()
                let laidOut = CFAbsoluteTimeGetCurrent()
                times.append((laidOut - began) * 1000)
                layouts.append(LayoutCounter.count)
                paint(window)
                paints.append((CFAbsoluteTimeGetCurrent() - laidOut) * 1000)
                // Drawing the new size lets the grid and list fill rows that came into view, configuring reused cells
                // that were laid out a moment ago for another capture: they lay out once more. After that, at the
                // same size, a loop still finds layout pending; a settled window has nothing left to do.
                LayoutCounter.count = 0
                window.contentView!.layoutSubtreeIfNeeded()
                afterDrawing = max(afterDrawing, LayoutCounter.count)
                paint(window)
                LayoutCounter.count = 0
                LayoutCounter.names = []
                LayoutCounter.collectsSeenOnly = true
                window.contentView!.layoutSubtreeIfNeeded()
                LayoutCounter.collectsSeenOnly = false
                LayoutCounter.seen = nil
                // On macOS 27 AppKit's own control hosts (_NSCoreHostingView around switches, pop-ups, segmented
                // controls, fields) lay themselves out on every pass, one view each. NeatShot's views must not.
                let again = LayoutCounter.names!.filter { !$0.hasPrefix("_NS") }
                systemAgain = max(systemAgain, LayoutCounter.names!.count - again.count)
                if !again.isEmpty && settles {
                    print("LAYOUT: \(name) laid out again: \(Dictionary(grouping: again, by: { $0 }).mapValues(\.count).sorted { $0.value > $1.value }.prefix(12))")
                }
                LayoutCounter.names = nil
                settles = settles && again.isEmpty
            }
        }
        let sorted = times.sorted(), painted = paints.sorted()
        print(String(format: "TIMING: live resize %@: %d views laid out at most per step, layout median %.1f ms, max %.1f ms; offscreen paint median %.1f ms; %d views laid out after drawing; %d system control hosts lay out again%@",
                     name, layouts.max()!, sorted[sorted.count / 2], sorted.last!, painted[painted.count / 2], afterDrawing, systemAgain, settles ? "" : ", layout doesn't settle"))
        return (layouts.max()!, sorted[sorted.count / 2], settles)
    }
    let store = TestEnv.store("resource-window-layout"), settings = isolatedResourceSettings(), hotKeys = HotKeyManager(settings: settings)
    for number in 0..<40 { try store.save(try TestEnv.document(title: "Layout \(number)")) }
    var released: [Weak] = []
    final class Weak { weak var object: AnyObject?; init(_ object: AnyObject) { self.object = object } }
    var results: [(String, Int, Double, Bool)] = []
    let start = NSSize(width: 900, height: 600)
    // Warm creation: what opening the main window and Settings costs once the process has drawn windows before.
    for _ in 0..<2 {
        autoreleasepool {
            let began = CFAbsoluteTimeGetCurrent()
            let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys,
                                            tutorialsDirectory: TestEnv.temporary.appendingPathComponent("resource-layout-guides"))
            let window = main.window!
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000)); window.orderFront(nil)
            paint(window)
            let mainMS = (CFAbsoluteTimeGetCurrent() - began) * 1000
            let settingsBegan = CFAbsoluteTimeGetCurrent()
            let preferences = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
            preferences.window!.setFrameOrigin(NSPoint(x: -20000, y: -20000)); preferences.window!.orderFront(nil)
            paint(preferences.window!)
            print(String(format: "TIMING: main window opened and painted (warm process) %.1f ms, Settings %.1f ms", mainMS, (CFAbsoluteTimeGetCurrent() - settingsBegan) * 1000))
            window.orderOut(nil); window.close(); preferences.window!.orderOut(nil); preferences.window!.close()
        }
    }
    autoreleasepool {
        let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys,
                                        tutorialsDirectory: TestEnv.temporary.appendingPathComponent("resource-layout-guides"))
        let window = main.window!
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000)); window.orderFront(nil)
        waitForHistory(main.index)
        for page in MainPage.allCases {
            main.select(page); window.setContentSize(start); paint(window)
            let result = resize(window, from: start, name: page.identifier)
            results.append((page.identifier, result.maxLayouts, result.medianMS, result.settles))
        }
        main.select(.library); main.library.setViewMode(.list); paint(window)
        let list = resize(window, from: start, name: "history list")
        results.append(("history list", list.maxLayouts, list.medianMS, list.settles))

        // Every page opened 20 times: live malloc must not grow per visit.
        for page in MainPage.allCases { main.select(page); paint(window) }
        settle(1)
        let before = mallocInUse()
        for _ in 0..<20 { for page in MainPage.allCases { autoreleasepool { main.select(page); paint(window) } } }
        settle(1)
        let growth = mallocInUse() - before
        print(String(format: "MEMORY: every main window page opened 20 more times: live malloc %+.1f MB", Double(growth) / 1_048_576))
        check(growth < 4 << 20, "opening every main window page 20 times doesn't accumulate memory")
        released += [Weak(main), Weak(window)]
        window.orderOut(nil)
        window.close()
    }
    autoreleasepool {
        let preferences = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
        let window = preferences.window!
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000)); window.orderFront(nil)
        for section in SettingsSection.allCases {
            preferences.select(section); paint(window)
            let size = window.contentView!.frame.size
            let result = resize(window, from: size, name: "settings " + section.title)
            results.append(("settings " + section.title, result.maxLayouts, result.medianMS, result.settles))
        }
        settle(0.5)
        let before = mallocInUse()
        for _ in 0..<20 { for section in SettingsSection.allCases { autoreleasepool { preferences.select(section); paint(window) } } }
        settle(1)
        let growth = mallocInUse() - before
        print(String(format: "MEMORY: every Settings section opened 20 more times: live malloc %+.1f MB", Double(growth) / 1_048_576))
        check(growth < 4 << 20, "opening every Settings section 20 times doesn't accumulate memory")
        released += [Weak(preferences)]
        window.orderOut(nil)
        window.close()
    }
    check(results.allSatisfy { $0.3 }, "a window resize lays out once and settles, without layout loops (\(results.filter { !$0.3 }.map(\.0)))")
    // A live resize step's layout must leave most of a 60 Hz frame for drawing and the window server.
    check(results.allSatisfy { $0.2 < 8 }, "each live-resize step of the main window and Settings lays out within 8 ms (\(results.map { "\($0.0) \(String(format: "%.1f", $0.2))" }))")
    let until = Date(timeIntervalSinceNow: 3)
    while released.contains(where: { $0.object != nil }) && Date() < until { settle(0.05) }
    check(released.allSatisfy { $0.object == nil }, "closed main and Settings windows are released")
}

/// Frames for a recording without ScreenCaptureKit, delivered when asked.
private final class SoakCaptureSource: RecordingCaptureSource {
    private var queue: DispatchQueue?, output: ((RecordingSample) -> Void)?
    func display(_ id: CGDirectDisplayID) -> (frame: CGRect, scale: CGFloat)? { (CGRect(x: 0, y: 0, width: 1440, height: 900), 2) }
    func microphoneAvailable(_ options: RecordingOptions) -> Bool { false }
    func start(_ request: RecordingCaptureRequest, queue: DispatchQueue, output: @escaping (RecordingSample) -> Void,
               failure: @escaping (Error) -> Void, completion: @escaping (Error?) -> Void) {
        self.queue = queue; self.output = output
        completion(nil)
    }
    func stop() { output = nil }
    func emit(_ sample: RecordingSample) { queue?.sync { output?(sample) } }
}

/// User and system CPU seconds of the calling thread (the main thread, from the checks).
private func mainThreadCPUTime() -> Double {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
    let thread = mach_thread_self()
    defer { mach_port_deallocate(mach_task_self_, thread) }
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
    }
    guard result == KERN_SUCCESS else { return 0 }
    return Double(info.user_time.seconds + info.system_time.seconds) + Double(info.user_time.microseconds + info.system_time.microseconds) / 1_000_000
}

/// Bytes in live malloc blocks across every zone: unlike the footprint, not moved by freed pages the system takes back lazily.
func mallocInUse() -> Int {
    var stats = malloc_statistics_t()
    malloc_zone_statistics(nil, &stats)
    return stats.size_in_use
}

/// Open file descriptors of this process.
private func openFileCount() -> Int { openFiles().count }

/// Each open descriptor with the path it refers to ("" for pipes, sockets and the like).
private func openFiles() -> [Int32: String] {
    var files: [Int32: String] = [:]
    for descriptor in 0..<Int32(getdtablesize()) where fcntl(descriptor, F_GETFD) != -1 {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        files[descriptor] = fcntl(descriptor, F_GETPATH, &path) != -1 ? String(cString: path) : ""
    }
    return files
}

/// IOSurfaces mapped in this process, from vmmap: how many and their resident megabytes.
private func ioSurfaces() -> (count: Int, resident: Double) {
    let task = Process(), pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/vmmap")
    task.arguments = ["-interleaved", "\(ProcessInfo.processInfo.processIdentifier)"]
    task.standardOutput = pipe; task.standardError = FileHandle.nullDevice
    guard (try? task.run()) != nil else { return (-1, -1) }
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    // Otherwise both ends of the pipe stay open in this process: one descriptor leaked per call.
    try? pipe.fileHandleForReading.close()
    try? pipe.fileHandleForWriting.close()
    var count = 0, resident = 0.0
    for line in String(decoding: output, as: UTF8.self).split(separator: "\n") where line.hasPrefix("IOSurface") {
        count += 1
        guard let open = line.firstIndex(of: "["), let close = line.firstIndex(of: "]") else { continue }
        let columns = line[line.index(after: open)..<close].split(separator: " ")
        guard columns.count >= 2, let value = Double(columns[1].dropLast()) else { continue }
        switch columns[1].last { case "G": resident += value * 1024; case "M": resident += value; case "K": resident += value / 1024; default: break }
    }
    return (count, resident)
}

/// A long session: many retina captures saved to history with their text read, pinned, read in the text window,
/// and short recordings in between. Memory, open files and IOSurfaces must level off rather than grow per capture.
private func runSessionSoakResourceChecks() throws {
    final class Weak { weak var object: AnyObject?; init(_ object: AnyObject) { self.object = object } }
    func settle(_ seconds: TimeInterval) {
        let until = Date(timeIntervalSinceNow: seconds)
        while Date() < until { autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) } }
    }
    func settled() -> Int {
        // The last captures' rendering, thumbnails and copies finish and free their buffers (100 MB and more) in the background.
        settle(4)
        // Freed malloc memory goes back to the system lazily, by tens of MB at a time; return it now.
        malloc_zone_pressure_relief(nil, 0)
        var lowest = Int.max
        for _ in 0..<20 { settle(0.05); lowest = min(lowest, resourceFootprint()) }
        return lowest
    }
    let store = TestEnv.store("resource-session", indexesText: true)
    // 180 retina captures are about 6 GB on disk; don't keep them for the rest of the run.
    defer { try? FileManager.default.removeItem(at: TestEnv.temporary.appendingPathComponent("resource-session", isDirectory: true)) }
    let settings = isolatedResourceSettings()
    settings.copyAfterCapture = true
    settings.saveAfterCapture = false
    settings.showQuickOverlay = true
    let page = NSImage(cgImage: testImage(width: 1440, height: 900), size: NSSize(width: 1440, height: 900))
    var tracked: [Weak] = []
    func capture(_ number: Int) throws {
        try autoreleasepool {
            let context = CGContext(data: nil, width: 2880, height: 1800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            page.draw(in: NSRect(x: 0, y: 0, width: 2880, height: 1800))
            ("Session capture \(number): invoice total \(number * 7)" as NSString).draw(at: NSPoint(x: 200, y: 1500),
                withAttributes: [.font: NSFont.systemFont(ofSize: 64, weight: .semibold), .foregroundColor: NSColor.black])
            NSGraphicsContext.restoreGraphicsState()
            let document = try CaptureDocument(image: context.makeImage()!, logicalSize: NSSize(width: 1440, height: 900), title: "Session \(number)")
            var done = false
            CaptureActions.deliver(document, store: store, settings: settings) { _ in done = true }
            let until = Date(timeIntervalSinceNow: 10)
            while !done && Date() < until { settle(0.01) }
            if number % 5 == 0 {
                let pin = PinManager.shared.pin(image: NSImage(cgImage: context.makeImage()!, size: NSSize(width: 1440, height: 900)),
                                                screenRect: NSRect(x: 100, y: 100, width: 720, height: 450), documentID: document.id)
                pin.showToolbarForTesting()
                tracked.append(Weak(pin))
                pin.closePin()
            }
            if number % 10 == 0 {
                let ocr = OCRWindowController(settings: settings)
                ocr.showForTesting(image: page, result: CaptureRecognitionResult(blocks: [], codes: []), title: "Session")
                tracked.append(Weak(ocr))
                ocr.close()
            }
        }
    }
    func record() {
        autoreleasepool {
            let source = SoakCaptureSource()
            var now = 1000.0
            let recorder = ScreenRecorder(source: source, clock: { CMTime(seconds: now, preferredTimescale: 90_000) },
                                          directory: TestEnv.temporary.appendingPathComponent("resource-session-recordings"), waitsForEncoder: true)
            recorder.freeSpace = { _ in 50_000_000_000 }
            var started = false
            recorder.start(target: RecordingTarget(displayID: 1, rect: CGRect(x: 0, y: 0, width: 1440, height: 900), windowID: nil, title: "Soak", sourceApp: "Tests"),
                           options: RecordingOptions(), excludedWindows: []) { _ in started = true }
            let until = Date(timeIntervalSinceNow: 5)
            while !started && Date() < until { settle(0.01) }
            var pixels: CVPixelBuffer?
            CVPixelBufferCreate(nil, 2880, 1800, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels)
            for _ in 0..<90 { source.emit(.video(pixels!, CMTime(seconds: now, preferredTimescale: 90_000))); now += 1.0 / 30 }
            var finished: Result<RecordingResult, Error>?
            recorder.onFinish = { finished = $0 }
            recorder.stop()
            let end = Date(timeIntervalSinceNow: 20)
            while finished == nil && Date() < end { settle(0.01) }
            if case .success(let result)? = finished { try? FileManager.default.removeItem(at: result.fileURL) }
            tracked.append(Weak(recorder))
        }
    }
    let rounds = 6, perRound = 30
    var openedFirst: [Int32: String] = [:]
    var footprints: [Int] = [], live: [Int] = [], files: [Int] = [], surfaces: [(count: Int, resident: Double)] = []
    let started = CFAbsoluteTimeGetCurrent()
    for round in 0..<rounds {
        for index in 0..<perRound { try capture(round * perRound + index) }
        record()
        // Text is read in the background, one capture after another; the round ends when it has caught up.
        let until = Date(timeIntervalSinceNow: 120)
        // Its own pool: reading every metadata file autoreleases about 1 KB each, which an outer pool kept for the whole
        // suite (20,843 blocks, the soak's whole steady growth). The app's run loop drains them after each event.
        while autoreleasepool(invoking: { (try? store.entries())?.contains(where: { $0.qrCount == nil }) != false }) && Date() < until { settle(0.2) }
        QuickCapturePanel.shared.hide()
        footprints.append(settled()); live.append(mallocInUse()); files.append(openFileCount()); surfaces.append(ioSurfaces())
        if round == 1 { openedFirst = openFiles() }
        print(String(format: "MEMORY: session after %d captures and %d recordings: %.1f MB, live malloc %.1f MB, %d open files, %d IOSurfaces (%.1f MB resident)",
                     (round + 1) * perRound, round + 1, Double(footprints.last!) / 1_048_576, Double(live.last!) / 1_048_576,
                     files.last!, surfaces.last!.count, surfaces.last!.resident))
        fflush(stdout)
    }
    // Live malloc blocks, not the footprint: in a full run the settled footprint swings by 300 MB between rounds
    // (1032, 1376, 1104, 1090, 1280, 1235 MB) while live malloc stays at 645–655 MB. Images and buffers outside malloc
    // are the IOSurface check below.
    let growth = live.suffix(2).min()! - live[1...2].min()!
    print(String(format: "TIMING: session of %d captures took %.0f s; live malloc from round 2 to %d grew %.1f MB (footprint %.1f MB)",
                 rounds * perRound, CFAbsoluteTimeGetCurrent() - started, rounds, Double(growth) / 1_048_576,
                 Double(footprints.last! - footprints[1]) / 1_048_576))
    check(tracked.allSatisfy { $0.object == nil }, "every pin, text window and recorder of a long session is released")
    check(autoreleasepool { (try? store.entries())?.count } == rounds * perRound, "every capture of the session is in history")
    // After the first rounds (Vision's models, the quick overlay, caches) nothing more should accumulate per capture.
    check(growth < 40 << 20, "memory levels off over a long session of captures, pins, text reading and recordings")
    let newFiles = openFiles().filter { openedFirst[$0.key] != $0.value }.map { "\($0.key): \($0.value)" }.sorted()
    print("MEMORY: files opened since round 2 and still open: \(newFiles)")
    check(files.last! - files[1] <= 2, "a long session doesn't leak open files (\(files))")
    check(surfaces.last!.count - surfaces[1].count <= 4 && surfaces.last!.resident - surfaces[1].resident < 40,
          "a long session doesn't accumulate IOSurfaces")
}

/// Text models are prepared in the background once per version, only when history reads text, and the version
/// is remembered only after they are ready.
private func runModelPreparationChecks() {
    let suite = "ENShotModelPreparation.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    var prewarms = 0
    var finish: (() -> Void)?
    let fake: (@escaping () -> Void) -> Void = { done in prewarms += 1; finish = done }
    func run(_ seconds: TimeInterval) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }
    check(!CaptureRecognition.prepareModelsForNewVersion(indexing: false, version: "1.1.0", defaults: defaults, after: 0, prewarm: fake),
          "text models aren't prepared at launch when history doesn't read text")
    check(CaptureRecognition.prepareModelsForNewVersion(indexing: true, version: "1.1.0", defaults: defaults, after: 0, prewarm: fake),
          "the first launch of a new version prepares the text models")
    run(0.05)
    check(prewarms == 1 && defaults.string(forKey: CaptureRecognition.preparedVersionKey) == nil,
          "the version isn't remembered while the models are still being prepared (a quit then retries)")
    check(CaptureRecognition.prepareModelsForNewVersion(indexing: true, version: "1.1.0", defaults: defaults, after: 0, prewarm: fake),
          "a launch after an unfinished preparation tries again")
    run(0.05)
    finish?()
    check(defaults.string(forKey: CaptureRecognition.preparedVersionKey) == "1.1.0", "the version is remembered once the models are ready")
    check(!CaptureRecognition.prepareModelsForNewVersion(indexing: true, version: "1.1.0", defaults: defaults, after: 0, prewarm: fake),
          "later launches of the same version don't prepare the models again")
    check(CaptureRecognition.prepareModelsForNewVersion(indexing: true, version: "1.2.0", defaults: defaults, after: 0, prewarm: fake),
          "an update prepares them once more")
    run(0.05)
    defaults.removePersistentDomain(forName: suite)
}

/// A history of 20,000 captures, each with a page of recognized text: loading it and what it then holds.
private func runHistoryScaleResourceChecks() throws {
    let store = TestEnv.store("resource-history-scale"), encoder = JSONEncoder(), now = Date()
    let page = (0..<14).map { "Line \($0) of recognized text on a typical screen, with words like invoice, settings and dashboard." }.joined(separator: "\n")
    let count = 20_000
    for number in 0..<count {
        let entry = CaptureEntry(id: UUID(), title: "Capture \(number)", createdAt: now.addingTimeInterval(-Double(number) * 60), updatedAt: now,
            pixelWidth: 2880, pixelHeight: 1800, recognizedText: "\(number) " + page, sourceApp: "Safari", qrCount: 0)
        try FileManager.default.createDirectory(at: store.folder(entry.id), withIntermediateDirectories: true)
        try encoder.encode(entry).write(to: store.folder(entry.id).appendingPathComponent("metadata.json"))
    }
    // Text that isn't ASCII is matched without a kept copy; these must still be found exactly as before.
    let international = [("发票 总额 ¥1280", "微信"), ("請求書の合計金額", "メール"), ("Café MÜLLER Straße", "Safari")]
    for (number, (text, app)) in international.enumerated() {
        let entry = CaptureEntry(id: UUID(), title: "International \(number)", createdAt: now.addingTimeInterval(Double(number)), updatedAt: now,
            pixelWidth: 2880, pixelHeight: 1800, recognizedText: text, sourceApp: app, qrCount: 0)
        try FileManager.default.createDirectory(at: store.folder(entry.id), withIntermediateDirectories: true)
        try encoder.encode(entry).write(to: store.folder(entry.id).appendingPathComponent("metadata.json"))
    }
    func settle(_ seconds: TimeInterval) {
        let until = Date(timeIntervalSinceNow: seconds)
        while Date() < until { autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) } }
    }
    var loaded: [CaptureEntry]?, found: [CaptureEntry]?
    var seconds = 0.0, searchSeconds = 0.0, withIndex = 0, internationalFound = true
    let deadline = Date(timeIntervalSinceNow: 60)
    autoreleasepool {
        let index = CaptureIndex(store: store)
        let started = CFAbsoluteTimeGetCurrent()
        index.load { loaded = try? $0.get() }
        while loaded == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
        seconds = CFAbsoluteTimeGetCurrent() - started
        let searchStart = CFAbsoluteTimeGetCurrent()
        index.search("dashboard 19999") { found = $0 }
        while found == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
        searchSeconds = CFAbsoluteTimeGetCurrent() - searchStart
        withIndex = mallocInUse()
        for query in ["发票", "总额 微信", "請求書", "合計 メール", "müller", "café straße", "international MÜLLER", "Cafe"] {
            var results: [CaptureEntry]?
            index.search(query) { results = $0 }
            while results == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
            // CaptureStore's own search reads every file again: the rule the index must match.
            let expected = autoreleasepool { Set(((try? store.entries(matching: query)) ?? []).map(\.id)) }
            internationalFound = internationalFound && Set((results ?? []).map(\.id)) == expected && (query == "Cafe" ? expected.isEmpty : expected.count == 1)
        }
    }
    let loadedCount = loaded?.count, foundCount = found?.count
    loaded = nil; found = nil
    // What the index holds is what letting it go returns, in live malloc blocks: earlier suites' memory, freed
    // lazily in a full run, moves even a settled footprint by 100 MB either way.
    settle(1)
    let held = withIndex - mallocInUse()
    print(String(format: "TIMING: history of %d captures loads in %.2f s and holds %.1f MB (%.1f KB a capture); a full-text search takes %.0f ms",
                 count, seconds, Double(held) / 1_048_576, Double(held) / 1024 / Double(count), searchSeconds * 1000))
    check(loadedCount == count + international.count, "a 20,000-capture history loads completely")
    check(internationalFound, "Chinese, Japanese and accented text is found by history search exactly as the store's own search finds it")
    check(foundCount == 1, "a search finds the one capture among 20,000")
    // Measured on the mini: 1.1 s, 73 MB (3.7 KB a capture, its text kept for searching), 92 ms.
    check(seconds < 4 && held < 150 << 20, "a 20,000-capture history loads in seconds and holds a few KB a capture")
    check(searchSeconds < 0.5, "searching 20,000 captures' text answers within half a second")
}

private func runRecognitionResourceChecks() throws {
    func settle(_ seconds: TimeInterval) {
        let until = Date(timeIntervalSinceNow: seconds)
        while Date() < until { autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) } }
    }
    func settledFootprint() -> Int {
        settle(2)
        var lowest = Int.max
        for _ in 0..<20 { settle(0.05); lowest = min(lowest, resourceFootprint()) }
        return lowest
    }
    func megabytes(_ bytes: Int) -> Double { Double(bytes) / 1_048_576 }
    // Retina screenshots of a text-heavy page: 2880 × 1800 pixels, 40 lines each.
    func page(_ number: Int) -> CGImage {
        let context = CGContext(data: nil, width: 2880, height: 1800, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: 2, y: 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 1440, height: 900).fill()
        for line in 0..<40 {
            ("Invoice \(number)-\(line): quantity \(line * 7) amount due \(number * 13 + line) description of the product line" as NSString)
                .draw(at: NSPoint(x: 40, y: 870 - CGFloat(line) * 21), withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }
    let directory = TestEnv.temporary.appendingPathComponent("resource-recognition", isDirectory: true)
    let quiet = CaptureStore(directory: directory, indexesText: false), indexing = CaptureStore(directory: directory, indexesText: true)
    var saved = 0
    let baseline = settledFootprint()
    var heldAfterFirst = 0
    // A few captures first: Vision loads its text models once; the rest must not add to what stays.
    for batch in [4, 12] {
        for _ in 0..<batch {
            try autoreleasepool {
                try quiet.save(try CaptureDocument(image: page(saved), logicalSize: NSSize(width: 1440, height: 900), annotations: [], title: "Page \(saved)"))
            }
            saved += 1
        }
        let before = settledFootprint()
        var finished = false, peak = 0
        let start = CFAbsoluteTimeGetCurrent()
        CaptureRecognition.resumePendingIndexing(store: indexing, pause: 0) { finished = true }
        let deadline = Date(timeIntervalSinceNow: 240)
        while !finished && Date() < deadline { settle(0.1); peak = max(peak, resourceFootprint() - before) }
        let seconds = CFAbsoluteTimeGetCurrent() - start
        check(finished && indexing.unrecognizedIDs().isEmpty, "background reading finishes every capture's text (finished \(finished) after \(Int(CFAbsoluteTimeGetCurrent() - start)) s, \(indexing.unrecognizedIDs().count) unread)")
        let held = settledFootprint() - baseline
        print(String(format: "MEMORY: reading \(batch) more retina captures' text: %.1f s, peak +%.1f MB over the start, held since the first batch began +%.1f MB",
                     seconds, megabytes(peak), megabytes(held)))
        if batch == 4 { heldAfterFirst = held } else {
            // Before each capture had its own autorelease pool: peak +68 MB, held +67 MB, 26.6 s for these 12 on the mini.
            check(held - heldAfterFirst < 40 << 20, "reading the text of many captures doesn't keep memory per capture")
        }
    }
}

func resourceFootprint() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
}

/// User and system CPU seconds used by this process so far.
func resourceCPUTime() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
}

/// A long scrolling capture: 44 viewports of a 2400 px wide region, each matched and stitched in turn.
private func runStitchingResourceChecks() {
    let width = 2400, frameHeight = 1350, step = 900, frames = 44
    let tile = testImage(width: 600, height: 400)
    let total = frameHeight + step * (frames - 1)
    let page = CGContext(data: nil, width: width, height: total, bitsPerComponent: 8, bytesPerRow: 0,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Varying rows so every shift is unambiguous.
    for y in stride(from: 0, to: total, by: 400) { for x in stride(from: 0, to: width, by: 600) {
        page.saveGState(); page.translateBy(x: CGFloat(x), y: CGFloat(y))
        page.draw(tile, in: CGRect(x: (y / 400) % 7 * 13, y: 0, width: 600, height: 400)); page.restoreGState()
        page.setFillColor(CGColor(red: CGFloat(y % 997) / 997, green: 0.3, blue: 0.6, alpha: 1)); page.fill(CGRect(x: x + 20, y: y + 20, width: 40, height: 360))
    } }
    let pageImage = page.makeImage()!
    func frame(_ n: Int) -> CGImage { pageImage.cropping(to: CGRect(x: 0, y: n * step, width: width, height: frameHeight))! }
    let stitcher = ScrollStitcher(first: frame(0))
    var appendTimes: [Double] = [], thumbTimes: [Double] = []
    for n in 1..<frames {
        autoreleasepool {
            var start = CFAbsoluteTimeGetCurrent()
            _ = try? stitcher.append(frame(n))
            appendTimes.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            start = CFAbsoluteTimeGetCurrent()
            _ = ScrollStitchWorker.downscale(stitcher.image, width: 192)
            thumbTimes.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        }
    }
    func report(_ name: String, _ times: [Double]) {
        print(String(format: "TIMING: scrolling capture %@ first %.0f ms, median %.0f ms, last %.0f ms, total %.0f ms", name, times[0],
                     times.sorted()[times.count / 2], times.last!, times.reduce(0, +)))
    }
    report("frame match + stitch", appendTimes); report("preview downscale", thumbTimes)
    let exact = [100, total / 2, total - 200].allSatisfy { y in
        let rect = CGRect(x: 0, y: y, width: width, height: 64)
        guard let actual = stitcher.image.cropping(to: rect).flatMap(TestRaster.init), let expected = pageImage.cropping(to: rect).flatMap(TestRaster.init)
        else { return false }
        return [(30, 10), (width / 2, 32), (width - 50, 60)].allSatisfy { x, y in actual.colorAt(x: x, y: y) == expected.colorAt(x: x, y: y) }
    }
    check(stitcher.frameCount == frames && stitcher.image.height == total && exact, "44 scrolling viewports stitch into the exact page")
    // Before the matcher used plain pointers, a debug build took about 600 ms a frame on the mini.
    check(appendTimes.sorted()[appendTimes.count / 2] < 250, "matching a scrolling capture frame stays well under a quarter second")
}

private func isolatedResourceSettings() -> AppSettings {
    let suite = "ENShotResourceChecks.\(UUID().uuidString)"
    return AppSettings(defaults: UserDefaults(suiteName: suite)!)
}


/// The IOSurfaces Core Image keeps mapped in this process (its intermediates), from vmmap: virtual and resident megabytes.
private func coreImageSurfaces() -> (virtual: Double, resident: Double) {
    let task = Process(), pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/vmmap")
    task.arguments = ["-interleaved", "\(ProcessInfo.processInfo.processIdentifier)"]
    task.standardOutput = pipe; task.standardError = FileHandle.nullDevice
    guard (try? task.run()) != nil else { return (-1, -1) }
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    // Otherwise both ends of the pipe stay open in this process: one descriptor leaked per call.
    try? pipe.fileHandleForReading.close()
    try? pipe.fileHandleForWriting.close()
    func megabytes(_ text: Substring) -> Double {
        let value = Double(text.dropLast()) ?? 0
        switch text.last { case "G": return value * 1024; case "M": return value; case "K": return value / 1024; default: return 0 }
    }
    var virtual = 0.0, resident = 0.0
    for line in String(decoding: output, as: UTF8.self).split(separator: "\n") where line.hasPrefix("IOSurface") && line.contains("'CoreImage'") {
        // "[ 112.5M  0K  0K  0K]": virtual, resident, swapped/compressed, dirty.
        guard let open = line.firstIndex(of: "["), let close = line.firstIndex(of: "]") else { continue }
        let columns = line[line.index(after: open)..<close].split(separator: " ")
        guard columns.count >= 2 else { continue }
        virtual += megabytes(columns[0]); resident += megabytes(columns[1])
    }
    return (virtual, resident)
}
