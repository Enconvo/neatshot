import Cocoa

/// The editor with very large captures: a tall scrolling capture (1600 × 20,000 pixels at 2×) and a 6K screen
/// (6016 × 3384 at 2×). For each: opening, the memory it takes, zooming in to 100 %, out and to Fit, scrolling at
/// 100 %, drawing and moving a box at the bottom, a blur there, Beautify on and off, export, ⌘C, and the memory given
/// back on close. A frame is the change and the repaint it causes on the main thread, as in
/// `runEditorPerformanceChecks`. Timings go to build/tests/editor-large.json and the log's TIMING lines.
func runEditorLargeCaptureChecks() throws {
    try checkMappedPixels()
    // The first editor in a process loads what every editor shares, which isn't what a large capture costs.
    try autoreleasepool {
        let warm = ProjectEditorController(document: try CaptureDocument(image: testImage(width: 400, height: 300), logicalSize: NSSize(width: 200, height: 150)))
        warm.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        warm.window?.orderFront(nil)
        warm.window?.displayIfNeeded()
        warm.window?.close()
    }
    var report: [String: Any] = ["host": ProcessInfo.processInfo.hostName, "backingScale": NSScreen.main?.backingScaleFactor ?? 0]
    report["tall"] = try measureLargeEditor("tall", logicalSize: NSSize(width: 800, height: 10000), kind: .scrolling) {
        tallPage(width: 1600, height: 20000)
    }
    report["6K"] = try measureLargeEditor("6K", logicalSize: NSSize(width: 3008, height: 1692), kind: .fullscreen) {
        desktop(width: 6016, height: 3384)
    }
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        .write(to: TestEnv.output.appendingPathComponent("editor-large.json"), options: .atomic)
}

/// A long web page: every 2,000 pixels a coloured band, a picture and lines of words.
private func tallPage(width: Int, height: Int) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.interpolationQuality = .none
    let photo = testImage(width: 400, height: 200)
    /// `tall` pixels from `top` pixels down.
    func band(_ top: Int, _ tall: Int) -> CGFloat { CGFloat(height - top - tall) }
    var line = 0
    for top in stride(from: 0, to: height, by: 2000) {
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: band(top, 120), width: CGFloat(width), height: 120))
        context.draw(photo, in: CGRect(x: 120, y: band(top + 200, 400), width: 800, height: 400))
        context.setFillColor(CGColor(gray: 0.2, alpha: 1))
        for row in stride(from: top + 680, to: min(height - 40, top + 1960), by: 44) {
            line += 1
            var x = 120
            while x < width - 200 {
                let word = 30 + (x * 7 + line * 13) % 90
                context.fill(CGRect(x: CGFloat(x), y: band(row, 22), width: CGFloat(word), height: 22))
                x += word + 16
            }
        }
    }
    return context.makeImage()!
}

/// A screen: a wallpaper gradient, two windows of text and a photo.
private func desktop(width: Int, height: Int) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let gradient = CGGradient(colorsSpace: space, colors: [CGColor(red: 0.15, green: 0.2, blue: 0.45, alpha: 1),
                                                           CGColor(red: 0.75, green: 0.45, blue: 0.5, alpha: 1)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
    let windows = [CGRect(x: 400, y: 600, width: 2800, height: 2200), CGRect(x: 3400, y: 300, width: 2200, height: 2600)]
    for (index, frame) in windows.enumerated() {
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(frame)
        context.setFillColor(CGColor(gray: 0.9, alpha: 1)); context.fill(CGRect(x: frame.minX, y: frame.maxY - 100, width: frame.width, height: 100))
        context.setFillColor(CGColor(gray: 0.25, alpha: 1))
        var row = 0
        for y in stride(from: frame.maxY - 200, to: frame.minY + 60, by: -44) {
            row += 1
            var x = frame.minX + 80
            while x < frame.maxX - 200 {
                let word = CGFloat(30 + (Int(x) * 7 + row * 13 + index * 5) % 90)
                context.fill(CGRect(x: x, y: y, width: word, height: 22))
                x += word + 16
            }
        }
    }
    context.interpolationQuality = .none
    context.draw(testImage(width: 600, height: 400), in: CGRect(x: 3600, y: 500, width: 1200, height: 800))
    return context.makeImage()!
}

/// One capture through the editor. Returns its timings (milliseconds) and memory (MiB more than before it opened).
private func measureLargeEditor(_ name: String, logicalSize: NSSize, kind: CaptureKind, image make: () -> CGImage) throws -> [String: Any] {
    let document = try autoreleasepool { try CaptureDocument(image: make(), logicalSize: logicalSize, title: "\(name) capture", kind: kind) }
    let pixelSize = document.basePixelSize
    var samples: [String: [Double]] = [:], areas: [String: CGFloat] = [:], memory: [String: Double] = [:]
    func elapsed(since start: CFAbsoluteTime) -> Double { (CFAbsoluteTimeGetCurrent() - start) * 1000 }
    func pump(_ seconds: TimeInterval) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }
    @discardableResult func wait(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !done() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002)) }
        return done()
    }
    /// The longest the main thread went without turning its run loop, while `body` runs and until `done`.
    func longestStall(_ body: () -> Void, until done: () -> Bool) -> Double {
        var longest = 0.0, beat = CFAbsoluteTimeGetCurrent()
        let timer = Timer(timeInterval: 0.002, repeats: true) { _ in
            let now = CFAbsoluteTimeGetCurrent()
            longest = max(longest, (now - beat) * 1000)
            beat = now
        }
        RunLoop.current.add(timer, forMode: .common)
        body()
        wait(60, until: done)
        timer.invalidate()
        return max(longest, elapsed(since: beat))
    }
    /// Measured before any budget: a miss is noted, not failed.
    func expect(_ ok: Bool, _ message: String) { print("NOTE: \(ok ? "ok" : "MISS"): \(message)") }
    pump(0.5)
    let baseline = resourceFootprint()
    func note(_ key: String) { memory[key] = Double(resourceFootprint() - baseline) / 1_048_576 }

    weak var closedEditor: ProjectEditorController?
    weak var closedCanvas: ProjectCanvasView?
    try autoreleasepool {
        var started = CFAbsoluteTimeGetCurrent()
        let editor = ProjectEditorController(document: document)
        samples["open: editor made"] = [elapsed(since: started)]
        print("NOTE: \(name) open parts: " + ProjectEditorController.openPartsForTesting.map { String(format: "%@ %.1f ms", $0.part, $0.ms) }.joined(separator: ", "))
        let canvas = editor.canvas, window = editor.window!, scroll = canvas.enclosingScrollView!
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))

        /// `action`, then the repaint it causes: the canvas's own drawing, timed inside `draw(_:)`.
        func frame(_ label: String, _ action: () -> Void) {
            autoreleasepool {
                canvas.drawnAreaForTesting = 0
                let start = CFAbsoluteTimeGetCurrent()
                action()
                let acted = elapsed(since: start), laidOut = CFAbsoluteTimeGetCurrent()
                window.displayIfNeeded()
                canvas.displayIfNeeded()
                let displayed = elapsed(since: laidOut), drawnInDisplay = canvas.drawSecondsForTesting
                CATransaction.flush()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.004))
                samples[label, default: []].append(acted + displayed + (canvas.drawSecondsForTesting - drawnInDisplay) * 1000)
                areas[label, default: 0] += canvas.drawnAreaForTesting
            }
        }
        func send(_ type: NSEvent.EventType, _ point: NSPoint) {
            let local = canvas.convert(canvas.viewRect(forDocument: NSRect(origin: point, size: .zero)).origin, to: nil)
            let event = mouseEvent(type, local.x, local.y, window: window)
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
        func scrollBy(_ dx: CGFloat, _ dy: CGFloat) {
            let clip = scroll.contentView
            let moved = clip.bounds.offsetBy(dx: dx, dy: dy)
            clip.scroll(to: clip.constrainBoundsRect(moved).origin)
            scroll.reflectScrolledClipView(clip)
        }
        /// Sharp at this zoom: the native detail for the window's part, unless the whole picture is kept at full size.
        var isSharp: Bool {
            if canvas.displayPixelSizeForDiagnostics.width >= pixelSize.width { return true }
            guard let detail = canvas.detailPreviewForDiagnostics else { return false }
            return detail.frame.insetBy(dx: -0.5, dy: -0.5).contains(canvas.visibleRect.intersection(canvas.bounds))
        }

        frame("open: first paint") {
            window.makeKeyAndOrderFront(nil)
            window.layoutIfNeeded()
            editor.zoomToFit()
        }
        samples["open: shown"] = [elapsed(since: started)]
        check(wait(30) { canvas.isPreviewReadyForDiagnostics }, "the \(name) editor prepares its picture")
        samples["open: picture ready"] = [elapsed(since: started)]
        print("NOTE: \(name) pixels decoded into a mapped file: \(canvas.nativeIsMappedForDiagnostics)")
        frame("open: ready paint") {}
        note("open")

        // Zoom in to 100 %, a step at a time, then the native detail for what's shown.
        for _ in 0..<20 where scroll.magnification < 0.999 { frame("zoom: in") { _ = editor.perform(Selector(("zoomIn"))) } }
        check(abs(scroll.magnification - 1) < 0.001, "the \(name) editor zooms in to 100 % (\(scroll.magnification))")
        started = CFAbsoluteTimeGetCurrent()
        expect(wait(30) { isSharp }, "at 100 % the \(name) editor shows native pixels")
        samples["zoom: sharp at 100%"] = [elapsed(since: started)]
        frame("zoom: sharp paint") {}
        note("100%")

        // Scrolling at 100 %, from the top: down the tall capture, down and right across the screen.
        canvas.scrollToVisible(NSRect(x: 0, y: canvas.bounds.maxY - 1, width: 1, height: 1))
        frame("scroll: to top") {}
        let step: (dx: CGFloat, dy: CGFloat) = kind == .scrolling ? (0, -25) : (20, -12)
        var soft = 0
        for index in 0..<120 {
            frame("scroll: 100%") { scrollBy(step.dx, step.dy) }
            if !isSharp { soft += 1 }
            if index % 30 == 29 { note("scrolled \(index + 1)") }
        }
        samples["scroll: soft frames 100%"] = [Double(soft)]
        started = CFAbsoluteTimeGetCurrent()
        expect(wait(30) { isSharp }, "after scrolling, the \(name) editor shows native pixels again")
        samples["scroll: sharp after"] = [elapsed(since: started)]
        note("scrolled")
        pump(2)
        note("scrolled, 2 s later")
        // 200 % here draws what 100 % draws on a Retina screen: the capture's own pixels, the window's size.
        for _ in 0..<6 where scroll.magnification * window.backingScaleFactor < 1.999 { frame("zoom: in") { _ = editor.perform(Selector(("zoomIn"))) } }
        expect(abs(scroll.magnification * window.backingScaleFactor - 2) < 0.001, "the \(name) editor at 200 % (\(scroll.magnification))")
        wait(30) { isSharp }
        canvas.scrollToVisible(NSRect(x: 0, y: canvas.bounds.maxY - 1, width: 1, height: 1))
        frame("scroll: to top") {}
        soft = 0
        for index in 0..<120 {
            frame("scroll: 200%") { scrollBy(step.dx / 2, step.dy / 2) }
            if !isSharp { soft += 1 }
            if index % 30 == 29 { note("scrolled 200% \(index + 1)") }
        }
        samples["scroll: soft frames 200%"] = [Double(soft)]
        expect(wait(30) { isSharp }, "after scrolling at 200 %, the \(name) editor shows native pixels again")
        for _ in 0..<6 where scroll.magnification > 1.001 { frame("zoom: out") { _ = editor.perform(Selector(("zoomOut"))) } }
        pump(2)
        note("scrolled 200%, 2 s later")

        // A box drawn at the bottom, then moved.
        canvas.scrollToVisible(NSRect(x: 0, y: 0, width: 1, height: 1))
        frame("scroll: to bottom") {}
        wait(30) { isSharp }
        canvas.tool = .rectangle
        let shown = canvas.visibleRect
        let from = NSPoint(x: shown.minX + 120, y: shown.minY + 120)
        send(.leftMouseDown, from)
        for step in 1...20 { frame("annotate: draw box") { send(.leftMouseDragged, NSPoint(x: from.x + CGFloat(step) * 15, y: from.y + CGFloat(step) * 10)) } }
        frame("annotate: release") { send(.leftMouseUp, NSPoint(x: from.x + 300, y: from.y + 200)) }
        check(canvas.document.annotations.count == 1 && canvas.document.annotations[0].hitBounds.minY < 400,
              "a box is drawn at the bottom of the \(name) capture (\(canvas.document.annotations.map(\.hitBounds)))")
        canvas.tool = nil
        let edge = NSPoint(x: from.x + 150, y: from.y)
        send(.leftMouseDown, edge)
        for step in 1...30 { frame("annotate: move box") { send(.leftMouseDragged, NSPoint(x: edge.x + CGFloat(step) * 6, y: edge.y + CGFloat(step) * 3)) } }
        frame("annotate: release") { send(.leftMouseUp, NSPoint(x: edge.x + 180, y: edge.y + 90)) }
        check(canvas.document.annotations.first.map { abs($0.boundingRect.minX - from.x - 180) < 1 } == true,
              "the box moves with the drag (\(canvas.document.annotations.map(\.boundingRect)))")

        // A blur beside it: drawn, then its picture made.
        canvas.tool = .blur
        let blurFrom = NSPoint(x: from.x + 330, y: from.y + 320)
        send(.leftMouseDown, blurFrom)
        for step in 1...20 { frame("annotate: draw blur") { send(.leftMouseDragged, NSPoint(x: blurFrom.x + CGFloat(step) * 10, y: blurFrom.y + CGFloat(step) * 6)) } }
        started = CFAbsoluteTimeGetCurrent()
        frame("annotate: release") { send(.leftMouseUp, NSPoint(x: blurFrom.x + 200, y: blurFrom.y + 120)) }
        canvas.tool = nil
        check(wait(60) { canvas.isPreviewReadyForDiagnostics }, "the \(name) editor makes the blur's picture")
        samples["annotate: blur ready"] = [elapsed(since: started)]
        frame("annotate: blur paint") {}
        note("blur")

        // Out, a step at a time, then Fit.
        for _ in 0..<3 { frame("zoom: out") { _ = editor.perform(Selector(("zoomOut"))) } }
        frame("zoom: fit") { _ = editor.perform(Selector(("zoomFit"))) }

        // Beautify on and off, at Fit.
        let style = BeautifyStyle.presets[0].style
        for _ in 0..<3 {
            frame("beautify: on") { canvas.setBeautify(style) }
            frame("beautify: off") { canvas.setBeautify(nil) }
        }
        check(canvas.document.beautify == nil, "Beautify is off again")

        // Export Image's work (render and encode), then ⌘C, until the clipboard has the PNG.
        started = CFAbsoluteTimeGetCurrent()
        let exported = try autoreleasepool { try ImageEncoder.data(from: ImageEncoder.exportImage(canvas.document, fullResolution: true), format: .png) }
        samples["export: render and encode PNG"] = [elapsed(since: started)]
        check(exported.count > 10_000, "the \(name) capture exports")
        note("exported")
        let pasteboard = NSPasteboard.general, count = pasteboard.changeCount
        started = CFAbsoluteTimeGetCurrent()
        let stall = longestStall({ _ = editor.perform(Selector(("copyImage"))) }) { pasteboard.changeCount != count && pasteboard.data(forType: .png) != nil }
        samples["copy: until on the clipboard"] = [elapsed(since: started)]
        samples["copy: longest main-thread stall"] = [stall]
        check(pasteboard.data(forType: .png) != nil, "⌘C puts the \(name) capture on the clipboard")
        note("copied")
        pasteboard.clearContents()

        closedEditor = editor
        closedCanvas = canvas
        window.close()
    }
    pump(1)
    expect(closedEditor == nil && closedCanvas == nil, "closing the \(name) editor lets it go")
    note("closed")

    for label in samples.keys.sorted() {
        let values = samples[label]!.sorted()
        let p95 = values[min(values.count - 1, Int(Double(values.count) * 0.95))]
        print(String(format: "TIMING: %@ %@ median %.1f ms, p95 %.1f ms, max %.1f ms, %d samples, repainted %.0f pt²", name, label,
                     values[values.count / 2], p95, values.last!, values.count, areas[label] ?? 0))
    }
    print("MEMORY: \(name) " + memory.sorted { $0.key < $1.key }.map { String(format: "%@ %+.0f MiB", $0.key, $0.value) }.joined(separator: ", "))
    let timings = samples.mapValues { values -> [String: Double] in
        let sorted = values.sorted()
        return ["medianMS": sorted[sorted.count / 2], "p95MS": sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))], "maxMS": sorted.last!]
    }
    return ["pixels": [pixelSize.width, pixelSize.height], "timings": timings, "memoryMiB": memory, "repaintedPoints": areas]
}

/// `MappedPixels` decodes exactly, in a file that leaves nothing behind, and in memory when there's no file.
private func checkMappedPixels() throws {
    let source = testImage(width: 301, height: 203)
    func files() -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []).filter { $0.hasSuffix(".pixels") }.count
    }
    let before = files()
    let expected = TestRaster(source)!
    func same(_ image: CGImage) -> Bool {
        guard image.width == source.width, image.height == source.height, let actual = TestRaster(image) else { return false }
        return [(0, 0), (150, 101), (300, 202), (37, 180)].allSatisfy { x, y in
            let a = actual.colorAt(x: x, y: y)!, b = expected.colorAt(x: x, y: y)!
            return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) < 0.01
        }
    }
    autoreleasepool {
        let mapped = MappedPixels.decode(source)
        check(mapped?.mapped == true && mapped.map { same($0.image) } == true, "a capture's pixels decode into a mapped file, exactly")
        check(files() == before, "the mapped file has no name, so nothing is left in the temporary folder")
    }
    MappedPixels.failsForTesting = true
    defer { MappedPixels.failsForTesting = false }
    let kept = MappedPixels.decode(source)
    check(kept?.mapped == false && kept.map { same($0.image) } == true, "without a file, the pixels decode into memory, exactly")
}
