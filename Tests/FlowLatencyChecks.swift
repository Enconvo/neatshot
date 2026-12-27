import Cocoa

/// The screenshot flow as the user perceives it, one step at a time: the overlay showing, the first window
/// highlight, a selection being dragged, the toolbar, Done to the quick overlay, a pin; and Record Screen to
/// recording. Each step is timed with its window drawn; "cold" is the first time in the process.
/// A Retina laptop's screen (1440 × 900 points, 2880 × 1800 pixels) on whatever display the checks run on.
func measureScreenshotFlow(settings: AppSettings, into timings: inout [String: Double]) {
    func wait(_ seconds: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !condition() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001)) }
        return condition()
    }
    func ms(since start: CFAbsoluteTime) -> Double { (CFAbsoluteTimeGetCurrent() - start) * 1000 }
    func draw(_ window: NSWindow) {
        window.displayIfNeeded()
        CATransaction.flush()
    }
    guard let screen = NSScreen.screens.first else { print("NOTE: no screen; flow latency skipped"); return }
    // The launch prewarm needs Screen Recording permission, which checks don't have: its drawing part, as the app does it.
    if !ScreenCaptureManager.shared.hasScreenRecordingPermission {
        var start = CFAbsoluteTimeGetCurrent()
        ScreenshotCoordinator.shared.prewarmBars()
        timings["flow prewarm bars after launch"] = ms(since: start)
        start = CFAbsoluteTimeGetCurrent()
        ScreenshotCoordinator.shared.prewarmSelectionDrawing()
        timings["flow prewarm selection after launch"] = ms(since: start)
        check(!ScreenshotCoordinator.shared.isShowingOverlay && !NSApp.windows.contains { $0.isVisible && $0.frame.minX <= -29000 },
              "the selection prewarm leaves no overlay or offscreen window behind")
        start = CFAbsoluteTimeGetCurrent()
        QuickCapturePanel.shared.prewarm()
        timings["flow prewarm quick panel after launch"] = ms(since: start)
        check(QuickCapturePanel.shared.window?.isVisible == false && QuickCapturePanel.shared.itemIDsForTesting.isEmpty,
              "the quick panel prewarm leaves the panel hidden and empty")
    }
    let size = NSSize(width: 1440, height: 900)
    let desktop = screenLikeImage(width: 2880, height: 1800)
    let target = DetectedWindow(windowID: 4242, ownerName: "Safari", title: "Fixture", frame: NSRect(x: 200, y: 150, width: 1000, height: 640))
    let coordinator = ScreenshotCoordinator.shared
    let store = TestEnv.store("flow-latency")
    defer { coordinator.outcomeForTesting = nil; coordinator.closeOverlay() }

    for pass in ["cold", "warm"] {
        // Overlay: built, put in its window, ordered in and drawn.
        var start = CFAbsoluteTimeGetCurrent()
        let panel = OverlayPanel(screen: screen)
        panel.setFrame(NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), display: false)
        let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(cgImage: desktop, size: size),
                                          screenCGImage: desktop, detectedWindows: [target], mode: .area, settings: settings)
        panel.contentView = canvas
        panel.orderFront(nil)
        canvas.animateChromeIn()
        draw(panel)
        timings["flow \(pass) overlay shown"] = ms(since: start)
        coordinator.adoptForTesting(panel, then: nil)

        // The window under the pointer highlighted.
        start = CFAbsoluteTimeGetCurrent()
        canvas.mouseMoved(with: mouseEvent(.mouseMoved, 600, 450, window: panel))
        draw(panel)
        timings["flow \(pass) first hover highlight"] = ms(since: start)
        check(canvas.hoveredWindowForTesting?.windowID == 4242, "the window under the pointer is highlighted (\(pass))")

        // A selection dragged: each move drawn.
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, 300, 200, window: panel))
        var slowest = 0.0, total = 0.0
        for step in 1...20 {
            start = CFAbsoluteTimeGetCurrent()
            canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, 300 + CGFloat(step) * 40, 200 + CGFloat(step) * 25, window: panel))
            draw(panel)
            let elapsed = ms(since: start)
            slowest = max(slowest, elapsed); total += elapsed
        }
        timings["flow \(pass) selection drag slowest move"] = slowest
        timings["flow \(pass) selection drag mean move"] = total / 20

        // Released: the toolbar shows.
        start = CFAbsoluteTimeGetCurrent()
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, 1100, 700, window: panel))
        draw(panel)
        timings["flow \(pass) toolbar shown"] = ms(since: start)
        check(!canvas.toolbar.isHidden, "the toolbar shows once the selection is made (\(pass))")

        // Done: the overlay goes, the document is made, written to history and shown in the quick overlay.
        var document: CaptureDocument?
        coordinator.outcomeForTesting = { outcome in
            if case .delivered(let made, _, _) = outcome { document = made }
        }
        start = CFAbsoluteTimeGetCurrent()
        canvas.keyDown(with: keyEvent("\r", code: 36, window: panel))
        timings["flow \(pass) Done to overlay gone"] = ms(since: start)
        check(wait { document != nil }, "Done makes the capture's document (\(pass))")
        timings["flow \(pass) Done to document made"] = ms(since: start)
        var delivered = false
        if let document {
            CaptureActions.deliver(document, store: store, settings: settings) { _ in delivered = true }
        }
        check(wait { delivered && CaptureWork.pendingCount == 0 }, "the capture reaches history and the quick overlay (\(pass))")
        if let window = QuickCapturePanel.shared.window { draw(window) }
        timings["flow \(pass) Done to quick panel shown"] = ms(since: start)
        QuickCapturePanel.shared.closeAll()
        coordinator.outcomeForTesting = nil
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }

    // A click in window mode to the window in the quick overlay. ScreenCaptureKit's capture of the window, which checks
    // can't make, is stood in for at once: this is the rest of the way (the installed app's latency run times it all).
    let windowPixels = screenLikeImage(width: 2160, height: 1440)
    coordinator.windowImageForTesting = { _, _ in (windowPixels, 2) }
    for pass in ["cold", "warm"] {
        let panel = OverlayPanel(screen: screen)
        panel.setFrame(NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), display: false)
        let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(cgImage: desktop, size: size),
                                          screenCGImage: desktop, detectedWindows: [target], mode: .window, settings: settings)
        panel.contentView = canvas
        panel.orderFront(nil)
        draw(panel)
        coordinator.adoptForTesting(panel, then: nil)
        canvas.mouseMoved(with: mouseEvent(.mouseMoved, 600, 450, window: panel))
        var document: CaptureDocument?
        coordinator.outcomeForTesting = { outcome in
            if case .delivered(let made, _, _) = outcome { document = made }
        }
        let start = CFAbsoluteTimeGetCurrent()
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, 600, 450, window: panel))
        check(wait { document != nil }, "a click in window mode makes the window's document (\(pass))")
        timings["flow \(pass) window click to document made"] = ms(since: start)
        var delivered = false
        if let document {
            CaptureActions.deliver(document, store: store, settings: settings) { _ in delivered = true }
        }
        check(wait { delivered && CaptureWork.pendingCount == 0 }, "the window reaches history and the quick overlay (\(pass))")
        if let window = QuickCapturePanel.shared.window { draw(window) }
        timings["flow \(pass) window click to quick panel shown"] = ms(since: start)
        QuickCapturePanel.shared.closeAll()
        coordinator.outcomeForTesting = nil
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    coordinator.windowImageForTesting = nil

    // Pin: the selection pinned from the toolbar, drawn in its window.
    do {
        let panel = OverlayPanel(screen: screen)
        panel.setFrame(NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), display: false)
        let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(cgImage: desktop, size: size),
                                          screenCGImage: desktop, detectedWindows: [], mode: .area, settings: settings)
        panel.contentView = canvas
        panel.orderFront(nil)
        coordinator.adoptForTesting(panel, then: nil)
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, 300, 200, window: panel))
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, 1100, 700, window: panel))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, 1100, 700, window: panel))
        var pinned: NSImage?
        coordinator.outcomeForTesting = { outcome in
            if case .pinned(let image, _, _) = outcome { pinned = image }
        }
        let start = CFAbsoluteTimeGetCurrent()
        canvas.toolbarDidClickPin()
        check(wait { pinned != nil }, "Pin renders the selection")
        if let pinned {
            let pin = PinManager.shared.pin(image: pinned, screenRect: NSRect(x: -20000, y: -20000, width: 800, height: 500), documentID: nil)
            if let window = pin.window { draw(window) }
            timings["flow pin shown"] = ms(since: start)
            pin.closePin()
        }
        coordinator.outcomeForTesting = nil
    }

    // Where Done's time goes, for a 1600 × 1000 pixel selection of the same screen.
    guard let selection = desktop.cropping(to: CGRect(x: 600, y: 400, width: 1600, height: 1000)) else { return }
    func part(_ name: String, _ body: () -> Void) {
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<3 { autoreleasepool(invoking: body) }
        timings["flow part " + name] = ms(since: start) / 3
    }
    var png = Data()
    part("PNG encode (NSBitmapImageRep)") { png = (try? CaptureDocument.png(from: selection)) ?? Data() }
    part("PNG encode (ImageIO)") {
        let data = NSMutableData()
        if let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, selection, nil)
            CGImageDestinationFinalize(destination)
        }
    }
    part("PNG decode") {
        if let source = CGImageSourceCreateWithData(png as CFData, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) { _ = image.width }
    }
    part("thumbnail") { _ = CaptureStore.thumbnailPNG(from: selection, maxSide: 480) }
    part("quick preview") { _ = QuickDrag.previewCGImage(from: selection) }
    if let document = try? CaptureDocument(image: selection, logicalSize: NSSize(width: 800, height: 500)) {
        part("history write") { _ = try? store.write(document, rendered: selection, png: png, ticket: store.reserveTicket()) }
        // Rendering right after it was made uses the pixels it was encoded from; a changed or reread document decodes.
        check(document.basePixels === selection, "a capture just made renders from the pixels it was encoded from")
        part("render just made") { _ = try? document.renderedCGImage() }
        var changed = document
        changed.basePNG = pngData(testImage(width: 40, height: 30))
        let reread = try? JSONDecoder().decode(CaptureDocument.self, from: JSONEncoder().encode(document))
        check(changed.basePixels !== selection && changed.basePixels?.width == 40 && reread.map { $0.basePixels !== selection && $0.basePixels?.width == 1600 } == true,
              "a capture whose image changed, or read back, renders from its own PNG")
        if let reread { part("render read back") { _ = try? reread.renderedCGImage() } }
        for _ in 0..<3 { _ = try? CaptureDocument(image: testImage(width: 64, height: 48), logicalSize: NSSize(width: 64, height: 48)) }
        check(EncodedPixels.countForTesting <= 2, "only the last two captures' pixels are kept")
    }
    part("clipboard PNG") { NSPasteboard.general.clearContents(); NSPasteboard.general.setData(png, forType: .png) }
}

/// A screen of app windows: flat fills, panels and lines of text, which PNG compresses as it does real screenshots.
func screenLikeImage(width: Int, height: Int) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let gradient = NSGradient(starting: NSColor(hex: 0x3B4A8F), ending: NSColor(hex: 0x8A5BB0))!
    gradient.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 60)
    let windows = [NSRect(x: 240, y: 200, width: 1700, height: 1300), NSRect(x: 1700, y: 500, width: 1000, height: 900)]
    for (index, frame) in windows.enumerated() {
        NSColor(white: index == 0 ? 0.98 : 0.94, alpha: 1).setFill()
        NSBezierPath(roundedRect: frame, xRadius: 20, yRadius: 20).fill()
        NSColor(white: 0.9, alpha: 1).setFill()
        NSRect(x: frame.minX, y: frame.maxY - 90, width: frame.width, height: 70).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor(white: 0.15, alpha: 1)]
        var y = frame.maxY - 160
        var line = 0
        while y > frame.minY + 40 {
            ("Quarterly review \(line): usage grew steadily after the September release, feedback grouped by status." as NSString)
                .draw(at: NSPoint(x: frame.minX + 40, y: y), withAttributes: attributes)
            y -= 44; line += 1
        }
        NSColor(hex: 0x1F5BFF).setFill()
        NSBezierPath(roundedRect: NSRect(x: frame.maxX - 260, y: frame.maxY - 76, width: 200, height: 44), xRadius: 10, yRadius: 10).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()!
}
