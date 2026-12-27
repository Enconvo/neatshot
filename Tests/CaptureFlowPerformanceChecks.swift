import Cocoa

/// Full-resolution input, first-use redaction tools, a long screenshot and a large searchable history.
func runCaptureFlowPerformanceChecks() throws {
    var timings: [String: Double] = [:]
    var readiness: [String: Double] = [:]
    func awaitPreview(_ name: String, _ ready: () -> Bool) {
        let start = CFAbsoluteTimeGetCurrent(), deadline = Date(timeIntervalSinceNow: 5)
        while !ready() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
        readiness[name] = (CFAbsoluteTimeGetCurrent() - start) * 1000
        check(ready(), "\(name) finishes preparing actual image pixels")
    }
    func paint(_ window: NSWindow) {
        guard let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        if let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) { content.cacheDisplay(in: content.bounds, to: bitmap) }
    }
    func measure(_ name: String, _ window: NSWindow, _ action: () -> Void) {
        let start = CFAbsoluteTimeGetCurrent()
        action(); paint(window)
        timings[name] = (CFAbsoluteTimeGetCurrent() - start) * 1000
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
    }
    func show(_ window: NSWindow) {
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
    }
    func mouse(_ view: NSView, _ type: NSEvent.EventType, _ point: NSPoint) {
        let p = view.convert(point, to: nil)
        let event = mouseEvent(type, p.x, p.y, window: view.window!)
        if let canvas = view as? ScreenshotCanvasView {
            if type == .leftMouseDown { canvas.mouseDown(with: event) }
            else if type == .leftMouseDragged { canvas.mouseDragged(with: event) }
            else { canvas.mouseUp(with: event) }
        } else if let canvas = view as? ProjectCanvasView {
            if type == .leftMouseDown { canvas.mouseDown(with: event) }
            else if type == .leftMouseDragged { canvas.mouseDragged(with: event) }
            else { canvas.mouseUp(with: event) }
        }
    }
    func stroke(_ view: NSView, _ y: CGFloat) {
        mouse(view, .leftMouseDown, NSPoint(x: 250, y: y))
        mouse(view, .leftMouseDragged, NSPoint(x: 900, y: y + 150))
        mouse(view, .leftMouseUp, NSPoint(x: 900, y: y + 150))
    }
    let texture = testImage(width: 3840, height: 2160), size = NSSize(width: 1920, height: 1080)
    let original = try CaptureDocument(image: texture, logicalSize: size, title: "4K flow fixture")
    let background = NSImage(cgImage: texture, size: size)
    let capture = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: background,
                                       screenCGImage: texture, detectedWindows: [], settings: TestEnv.settings)
    let captureWindow = NSWindow(contentRect: capture.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
    captureWindow.isReleasedWhenClosed = false
    captureWindow.contentView = capture
    let delegate = CanvasDelegate()
    capture.delegate = delegate
    show(captureWindow)
    mouse(capture, .leftMouseDown, NSPoint(x: 100, y: 100))
    mouse(capture, .leftMouseDragged, NSPoint(x: 1800, y: 1000))
    mouse(capture, .leftMouseUp, NSPoint(x: 1800, y: 1000))
    paint(captureWindow)
    for (tool, letter, code) in [(AnnotationTool.blur, "b", UInt16(11)), (.mosaic, "m", UInt16(46))] {
        measure("capture first \(tool)", captureWindow) {
            capture.keyDown(with: keyEvent(letter, code: code, window: captureWindow))
            stroke(capture, tool == .blur ? 300 : 550)
        }
    }
    check(capture.annotations.map(\.tool) == [.blur, .mosaic], "4K screenshot redaction tools retain their annotations")
    awaitPreview("capture redactions") { capture.isRedactionPreviewReadyForDiagnostics }
    measure("capture ready paint", captureWindow) {}
    captureWindow.close()

    let editor = ProjectEditorController(document: original), editorWindow = editor.window!
    show(editorWindow)
    let deadline = Date(timeIntervalSinceNow: 3)
    while !editor.canvas.isPreviewReadyForDiagnostics && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
    paint(editorWindow)
    for tool in [AnnotationTool.blur, .mosaic] {
        measure("editor first \(tool)", editorWindow) {
            editor.canvas.tool = tool
            stroke(editor.canvas, tool == .blur ? 300 : 550)
        }
    }
    check(editor.canvas.document.annotations.map(\.tool) == [.blur, .mosaic], "4K editor redaction tools retain their annotations")
    var annotated = original
    annotated.annotations = editor.canvas.document.annotations
    var reopened: ProjectEditorController?
    let reopenStart = CFAbsoluteTimeGetCurrent()
    reopened = ProjectEditorController(document: annotated)
    show(reopened!.window!)
    paint(reopened!.window!)
    timings["editor reopen redacted 4K"] = (CFAbsoluteTimeGetCurrent() - reopenStart) * 1000
    awaitPreview("reopened redactions") { reopened!.canvas.isPreviewReadyForDiagnostics }
    measure("editor ready redacted paint", reopened!.window!) {}
    check(reopened!.canvas.displayPixelSizeForDiagnostics == NSSize(width: 3840, height: 2160), "4K editor retains native preview resolution")
    try snapshot(reopened!, name: "capture-flow-redacted-editor")
    editorWindow.orderOut(nil); reopened!.window!.orderOut(nil)

    let tallContext = CGContext(data: nil, width: 2400, height: 12800, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for y in stride(from: 0, to: 12800, by: 1350) { tallContext.draw(texture, in: CGRect(x: 0, y: y, width: 2400, height: 1350)) }
    let tallImage = tallContext.makeImage()!
    let tall = try CaptureDocument(image: tallImage, logicalSize: NSSize(width: 1200, height: 6400), title: "Long flow fixture", kind: .scrolling)
    let longEditor = ProjectEditorController(document: tall), longWindow = longEditor.window!
    show(longWindow)
    measure("long screenshot first paint", longWindow) { longEditor.zoomToFit() }
    measure("long screenshot info", longWindow) { longEditor.selectInspector(.info) }
    awaitPreview("long screenshot overview") { longEditor.canvas.isPreviewReadyForDiagnostics }
    measure("long screenshot ready paint", longWindow) {}
    let overviewSize = longEditor.canvas.displayPixelSizeForDiagnostics
    check(overviewSize.width * overviewSize.height <= 8_000_000 && overviewSize.height > 0, "long screenshot uses a bounded overview")
    let scroll = longEditor.canvas.enclosingScrollView!
    scroll.magnification = 2 / longWindow.backingScaleFactor
    // Queue several viewport requests before allowing completions: only the last one may be installed.
    for y: CGFloat in [100, 5400, 2800] {
        longEditor.canvas.scrollToVisible(NSRect(x: 300, y: y, width: 400, height: 300))
        paint(longWindow)
    }
    awaitPreview("long screenshot native detail") { longEditor.canvas.isDetailReadyForDiagnostics }
    measure("long screenshot detail paint", longWindow) {}
    let detail = longEditor.canvas.detailPreviewForDiagnostics!
    check(detail.frame.contains(longEditor.canvas.visibleRect.intersection(longEditor.canvas.bounds)), "rapid panning installs detail for the final viewport")
    check(abs(CGFloat(detail.image.width) / detail.frame.width - 2) < 0.001 && detail.image.width * detail.image.height <= 8_100_000,
          "zoomed long screenshot resolves native pixels within a bounded viewport")
    let pixelRect = CGRect(x: detail.frame.minX * 2, y: (6400 - detail.frame.maxY) * 2, width: detail.frame.width * 2, height: detail.frame.height * 2)
    let expectedDetail = TestRaster(tallImage.cropping(to: pixelRect)!)!, actualDetail = TestRaster(detail.image)!
    let samples = [(70, 90), (detail.image.width / 2, detail.image.height / 2), (detail.image.width - 80, detail.image.height - 100)]
    check(samples.allSatisfy { x, y in
        let a = actualDetail.colorAt(x: x, y: y)!, b = expectedDetail.colorAt(x: x, y: y)!
        return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) < 0.03
    }, "long screenshot detail preserves source orientation and exact native pixels")
    try snapshot(longEditor, name: "capture-flow-long-detail")
    longWindow.orderOut(nil)

    let reopenStore = TestEnv.store("capture-flow-reopen")
    try reopenStore.save(tall)
    var openMaxGap = 0.0, openPreviousBeat = CFAbsoluteTimeGetCurrent()
    let openTimer = Timer.scheduledTimer(withTimeInterval: 0.002, repeats: true) { _ in
        let now = CFAbsoluteTimeGetCurrent()
        openMaxGap = max(openMaxGap, (now - openPreviousBeat) * 1000)
        openPreviousBeat = now
    }
    let historyOpenStart = CFAbsoluteTimeGetCurrent()
    CaptureActions.open(tall.id, store: reopenStore)
    timings["history reopen long screenshot"] = (CFAbsoluteTimeGetCurrent() - historyOpenStart) * 1000
    let reads = CaptureWork.pendingCount
    CaptureActions.open(tall.id, store: reopenStore)
    check(reads == 1 && CaptureWork.pendingCount == reads, "repeated history opens share one background project read")
    awaitPreview("history project read") { CaptureWork.pendingCount == 0 }
    openMaxGap = max(openMaxGap, (CFAbsoluteTimeGetCurrent() - openPreviousBeat) * 1000)
    openTimer.invalidate()
    timings["history project open main-thread gap"] = openMaxGap
    let historyEditor = ProjectEditorController.showOpenEditor(tall.id)
    check(historyEditor?.canvas.document.id == tall.id, "history opens the complete long screenshot project")
    CaptureActions.open(tall.id, store: reopenStore)
    check(CaptureWork.pendingCount == 0, "an existing history editor is shown without rereading its project")
    show(historyEditor!.window!)
    awaitPreview("history long screenshot preview") { historyEditor!.canvas.isPreviewReadyForDiagnostics }
    historyEditor!.window!.close()

    // Pending effects must obscure the source until their background filters finish.
    for tool in [AnnotationTool.blur, .mosaic] {
        var item = AnnotationItem(tool: tool, color: .red, size: .large, startPoint: NSPoint(x: 20, y: 40), endPoint: NSPoint(x: 180, y: 160))
        item.points = [NSPoint(x: 20, y: 100), NSPoint(x: 180, y: 100)]
        for color in [NSColor.red, .blue] {
            let context = CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            color.setFill(); NSRect(x: 0, y: 0, width: 200, height: 200).fill()
            AnnotationRenderer.draw(item, in: NSRect(x: 0, y: 0, width: 200, height: 200), assets: RenderAssets())
            NSGraphicsContext.restoreGraphicsState()
            let pixel = TestRaster(context.makeImage()!)!.colorAt(x: 100, y: 100)!
            check(pixel.alphaComponent == 1 && abs(pixel.redComponent - pixel.blueComponent) < 0.01 && abs(pixel.redComponent - pixel.greenComponent) < 0.01,
                  "pending \(tool) fully masks \(color == .red ? "red" : "blue") source pixels")
        }
    }
    let replacement = PreviewRenderAssets()
    replacement.reset(image: texture, logicalSize: size)
    _ = replacement.prepare(needsMosaic: true, needsBlur: true)
    let blueContext = CGContext(data: nil, width: 3840, height: 2160, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    blueContext.setFillColor(NSColor.blue.cgColor); blueContext.fill(CGRect(x: 0, y: 0, width: 3840, height: 2160))
    replacement.reset(image: blueContext.makeImage()!, logicalSize: size)
    _ = replacement.prepare(needsMosaic: true, needsBlur: true)
    awaitPreview("replaced screenshot redactions") { replacement.isReady(needsMosaic: true, needsBlur: true) }
    let replaced = replacement.prepare(needsMosaic: true, needsBlur: true)
    for image in [replaced.blur!, replaced.mosaic!] {
        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let pixel = TestRaster(cg)!.colorAt(x: 1000, y: 1000)!
        check(pixel.blueComponent > 0.98 && pixel.redComponent < 0.02 && cg.width == 3840 && cg.height == 2160,
              "screenshot replacement rejects stale redactions and preserves native filter resolution")
    }

    let store = TestEnv.store("capture-flow-history")
    try store.save(original)
    let encoder = JSONEncoder(), now = Date()
    let text = String(repeating: "invoice total due description product quantity amount ", count: 24)
    for index in 0..<4999 {
        let entry = CaptureEntry(id: UUID(), title: "Capture \(index)", createdAt: now.addingTimeInterval(-Double(index + 1) * 3600),
                                 updatedAt: now, pixelWidth: 3840, pixelHeight: 2160, recognizedText: text + " \(index)")
        try FileManager.default.createDirectory(at: store.folder(entry.id), withIntermediateDirectories: true)
        try encoder.encode(entry).write(to: store.folder(entry.id).appendingPathComponent("metadata.json"))
        try FileManager.default.linkItem(at: store.thumbnailURL(original.id), to: store.thumbnailURL(entry.id))
    }
    let settings = TestEnv.settings, hotKeys = HotKeyManager(settings: TestEnv.settings)
    let historyStart = CFAbsoluteTimeGetCurrent()
    let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys,
        tutorialsDirectory: TestEnv.temporary.appendingPathComponent("capture-flow-guides"))
    let mainWindow = main.window!
    show(mainWindow); main.select(.library); paint(mainWindow)
    timings["history cold open 5000"] = (CFAbsoluteTimeGetCurrent() - historyStart) * 1000
    awaitPreview("5000 history metadata") { main.index.hasLoaded }
    for query in ["invoice", "invoice total", "invoice 317", ""] {
        measure("history search \(query)", mainWindow) { main.library.setQuery(query) }
    }
    var maxGap = 0.0, previousBeat = CFAbsoluteTimeGetCurrent(), saved = false
    let timer = Timer.scheduledTimer(withTimeInterval: 0.002, repeats: true) { _ in
        let now = CFAbsoluteTimeGetCurrent()
        maxGap = max(maxGap, (now - previousBeat) * 1000)
        previousBeat = now
    }
    var revised = original
    revised.title = "Saved while history is open"
    store.save(revised) { error in saved = error == nil }
    let saveDeadline = Date(timeIntervalSinceNow: 15)
    while !saved && Date() < saveDeadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
    maxGap = max(maxGap, (CFAbsoluteTimeGetCurrent() - previousBeat) * 1000)
    timer.invalidate()
    timings["history save main-thread gap"] = maxGap
    check(saved && main.library.visibleEntries.contains { $0.title == revised.title }, "saving a 4K capture updates the large visible history")
    mainWindow.orderOut(nil)
    try JSONSerialization.data(withJSONObject: ["host": ProcessInfo.processInfo.hostName, "timingsMS": timings, "readinessMS": readiness], options: [.prettyPrinted, .sortedKeys])
        .write(to: TestEnv.output.appendingPathComponent("capture-flow-performance.json"), options: .atomic)
    for name in timings.keys.sorted() { print(String(format: "TIMING: %@ %.1f ms", name, timings[name]!)) }
    check(timings["capture first blur"]! < 120 && timings["editor reopen redacted 4K"]! < 200 && timings["long screenshot first paint"]! < 100,
          "first redaction and large image openings stay below the reproduced stall thresholds")
    check(timings.allSatisfy { name, value in value < (name.contains("cold open") ? 1000 : name.contains("project open main-thread gap") ? 250 : name.contains("history") ? 100 : 250) },
          "capture, editor and history avoid long foreground stalls with large real input")
}
