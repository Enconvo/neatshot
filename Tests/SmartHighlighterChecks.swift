import Cocoa

/// The smart highlighter: snapping a stroke to a line of text, reading the lines, and both canvases.
func runSmartHighlighterChecks() throws {
    runSnapChecks()
    try runHighlightHeightChecks()
    let page = textPage()
    try runReadingChecks(page)
    runStalledReadingChecks(page)
    try runEditorSnapChecks(page)
    try runOverlaySnapChecks(page)
}

/// Three lines of 20-point text at twice the points, and where the words of the first one lie.
private struct TextPage {
    static let size = NSSize(width: 600, height: 300)
    static let font = NSFont.systemFont(ofSize: 20, weight: .medium)
    static let lines = ["Release notes for version 2.4", "Fixed the blurry thumbnails in History", "Pins remember their place on screen"]
    /// The bottom of each line's text, in points from the bottom.
    static let origins: [CGFloat] = [200, 150, 100]
    let image: CGImage
    /// Where a word of the first line starts and ends, measured as drawn.
    func span(of word: String) -> ClosedRange<CGFloat> {
        let line = Self.lines[0] as NSString, range = line.range(of: word)
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font]
        let start = 40 + line.substring(to: range.location).size(withAttributes: attributes).width
        return start...(start + (word as NSString).size(withAttributes: attributes).width)
    }
}

private func textPage() -> TextPage {
    let size = TextPage.size
    let context = CGContext(data: nil, width: Int(size.width) * 2, height: Int(size.height) * 2, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    context.scaleBy(x: 2, y: 2)
    for (line, y) in zip(TextPage.lines, TextPage.origins) {
        (line as NSString).draw(at: NSPoint(x: 40, y: y), withAttributes: [.font: TextPage.font, .foregroundColor: NSColor(white: 0.12, alpha: 1)])
    }
    NSGraphicsContext.restoreGraphicsState()
    return TextPage(image: context.makeImage()!)
}

/// A stroke from `start` to `end` that wavers by a point or two, as a hand draws it.
private func wobbly(from start: NSPoint, to end: NSPoint, steps: Int = 12) -> [NSPoint] {
    (0...steps).map { step in
        let t = CGFloat(step) / CGFloat(steps)
        return NSPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t + (step % 2 == 0 ? 1.5 : -1.5))
    }
}

private func runSnapChecks() {
    // A line 18 points tall with four words, and one above it.
    let words = [CGRect(x: 20, y: 100, width: 50, height: 18), CGRect(x: 76, y: 100, width: 60, height: 18),
                 CGRect(x: 142, y: 100, width: 80, height: 18), CGRect(x: 228, y: 100, width: 52, height: 18)]
    let lines = [SmartHighlighter.Line(rect: CGRect(x: 20, y: 100, width: 260, height: 18), words: words),
                 SmartHighlighter.Line(rect: CGRect(x: 20, y: 130, width: 200, height: 18), words: [CGRect(x: 20, y: 130, width: 200, height: 18)])]
    func stroke(_ points: [NSPoint], size: StrokeSize = .medium) -> AnnotationItem {
        AnnotationItem(tool: .highlighter, color: Theme.annotationYellow, size: size, points: points)
    }
    let across = SmartHighlighter.snapped(stroke(wobbly(from: NSPoint(x: 80, y: 107), to: NSPoint(x: 200, y: 110))), to: lines)
    check(across?.points == [NSPoint(x: 74, y: 109), NSPoint(x: 224, y: 109)] && across?.highlightHeight == 22,
          "a stroke along a line becomes a straight band over the words it covers, as tall as the line")
    let grazing = SmartHighlighter.snapped(stroke(wobbly(from: NSPoint(x: 60, y: 109), to: NSPoint(x: 150, y: 109))), to: lines)
    check(grazing?.points.map(\.x) == [74, 138], "words the stroke covers less than a third of are left out")
    let below = SmartHighlighter.snapped(stroke(wobbly(from: NSPoint(x: 80, y: 97), to: NSPoint(x: 200, y: 97))), to: lines)
    check(below?.points.first?.y == 109, "a stroke a little below the line still snaps to it")
    check(SmartHighlighter.snapped(stroke(wobbly(from: NSPoint(x: 80, y: 123), to: NSPoint(x: 200, y: 123))), to: lines) == nil,
          "a stroke between two lines stays as drawn")
    check(SmartHighlighter.snapped(stroke([NSPoint(x: 80, y: 60), NSPoint(x: 110, y: 120), NSPoint(x: 140, y: 60)]), to: lines) == nil,
          "a scribble across lines stays as drawn")
    check(SmartHighlighter.snapped(stroke(wobbly(from: NSPoint(x: 300, y: 109), to: NSPoint(x: 400, y: 109))), to: lines) == nil,
          "a stroke past the end of the text stays as drawn")
    var snappedOnce = across!
    snappedOnce.points = wobbly(from: NSPoint(x: 80, y: 107), to: NSPoint(x: 200, y: 110))
    check(SmartHighlighter.snapped(snappedOnce, to: lines) == nil && SmartHighlighter.snapped(AnnotationItem(tool: .brush, color: .red, size: .medium,
          points: wobbly(from: NSPoint(x: 80, y: 107), to: NSPoint(x: 200, y: 110))), to: lines) == nil,
          "only a freehand highlighter snaps")
}

private func runHighlightHeightChecks() throws {
    var band = AnnotationItem(tool: .highlighter, color: Theme.annotationBlue, size: .small, points: [NSPoint(x: 40, y: 100), NSPoint(x: 240, y: 100)])
    band.highlightHeight = 40
    let encoder = JSONEncoder()
    let reopened = try JSONDecoder().decode(AnnotationItem.self, from: encoder.encode(band))
    var freehand = band; freehand.highlightHeight = nil
    let plain = String(data: try encoder.encode(freehand), encoding: .utf8) ?? ""
    check(reopened.highlightHeight == 40 && !plain.contains("highlightHeight"), "a band's height is saved, and only a band writes one")
    for bad in ["0", "-3", "1e9"] {
        let json = String(data: try encoder.encode(band), encoding: .utf8)!.replacingOccurrences(of: "\"highlightHeight\":40", with: "\"highlightHeight\":\(bad)")
        check((try? JSONDecoder().decode(AnnotationItem.self, from: Data(json.utf8))) == nil, "a band height of \(bad) is refused")
    }
    check(band.highlighterWidth == 40 && freehand.highlighterWidth == StrokeSize.small.highlighterWidth && band.hitBounds.height >= 40,
          "a band is as tall as its height, a freehand stroke as wide as its size")

    // Drawn: the band's rows, and it ends where its points do.
    let context = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
    var document = try CaptureDocument(image: context.makeImage()!, logicalSize: NSSize(width: 300, height: 200), title: "Band")
    document.annotations = [band]
    let raster = TestRaster(try document.annotatedCGImage())!
    func marked(_ x: Int, _ y: Int) -> Bool { (raster.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 1) < 0.9 }
    // y from the top: the band spans 80…120 from the bottom, 80…120 from the top too.
    check(marked(140, 82) && marked(140, 118) && !marked(140, 77) && !marked(140, 123), "a band is drawn as tall as its height")
    check(marked(42, 100) && !marked(37, 100) && marked(238, 100) && !marked(243, 100), "a band ends at its points, without the round caps")
}

private func runReadingChecks(_ page: TextPage) throws {
    let stroke = CGRect(x: 120, y: 205, width: 140, height: 10)
    let lines = SmartHighlighter.lines(in: page.image, logicalSize: TextPage.size, around: stroke, languages: .fixed(["en-US"]))
    let first = lines.first { $0.rect.minY < 212 && $0.rect.maxY > 212 }
    check(first != nil, "the line under a stroke is read (\(lines.count) lines)")
    guard let first else { return }
    let notes = page.span(of: "notes"), version = page.span(of: "version")
    check(first.words.count >= 4 && first.words.contains { abs($0.minX - notes.lowerBound) < 5 && abs($0.maxX - notes.upperBound) < 5 }
          && first.words.contains { abs($0.minX - version.lowerBound) < 5 && abs($0.maxX - version.upperBound) < 5 },
          "each word's place is read, in the image's points")
    check(first.rect.minY > 196 && first.rect.maxY < 230 && first.rect.height > 12, "a line's box is the height of its text (\(first.rect))")
}

/// A Vision that stalls (`VisionGuard`): the stroke stays as drawn after the timeout, and later strokes don't wait.
private func runStalledReadingChecks(_ page: TextPage) {
    let stuck = DispatchSemaphore(value: 0)
    VisionGuard.resetForTesting()
    VisionGuard.timeoutForTesting = 0.5
    VisionGuard.performerForTesting = { _, _ in stuck.wait() }
    defer {
        stuck.signal()
        VisionGuard.performerForTesting = nil; VisionGuard.timeoutForTesting = nil; VisionGuard.resetForTesting()
    }
    let stroke = AnnotationItem(tool: .highlighter, color: .yellow, size: .medium, startPoint: NSPoint(x: 120, y: 210),
                                endPoint: NSPoint(x: 260, y: 210), points: wobbly(from: NSPoint(x: 120, y: 210), to: NSPoint(x: 260, y: 210)))
    func snapTime() -> (done: Bool, snapped: AnnotationItem?, seconds: TimeInterval) {
        let started = Date()
        var done = false, snapped: AnnotationItem?
        SmartHighlighter.snap(stroke, in: page.image, logicalSize: TextPage.size) { done = true; snapped = $0 }
        while !done, Date().timeIntervalSince(started) < 10 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return (done, snapped, Date().timeIntervalSince(started))
    }
    let first = snapTime()
    check(first.done && first.snapped == nil && first.seconds < 3 && VisionGuard.hasStalled,
          "a reading that stalls leaves the stroke as drawn after the timeout (\(String(format: "%.2f", first.seconds)) s)")
    let next = snapTime()
    check(next.done && next.snapped == nil && next.seconds < 0.3, "after a stall, a new stroke doesn't wait for Vision")
}

/// The editor snaps a new stroke once the text under it is read; undo and redo take the band with the stroke.
private func runEditorSnapChecks(_ page: TextPage) throws {
    let document = try CaptureDocument(image: page.image, logicalSize: TextPage.size, title: "Smart highlighter")
    let controller = ProjectEditorController(document: document)
    let canvas = controller.canvas, window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    window.layoutIfNeeded()
    controller.selectInspector(.annotate)
    func draw(_ points: [NSPoint], releasing modifiers: NSEvent.ModifierFlags = []) {
        for (index, point) in points.enumerated() {
            let local = canvas.convert(point, to: nil)
            let event = mouseEvent(index == 0 ? .leftMouseDown : .leftMouseDragged, local.x, local.y, window: window)
            if index == 0 { canvas.mouseDown(with: event) } else { canvas.mouseDragged(with: event) }
        }
        let last = canvas.convert(points.last!, to: nil)
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, last.x, last.y, window: window, modifiers: modifiers))
    }
    func settle() {
        let deadline = Date(timeIntervalSinceNow: 15)
        while canvas.snappingCount > 0 && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    }
    AppSettings.shared.highlighterSnapsToText = true
    canvas.snapsHighlighterToText = true
    canvas.tool = .highlighter
    let checkbox = window.contentView!.descendant("editor.style.snapToText", as: NSButton.self)
    check(checkbox?.isHidden == false && checkbox?.state == .on, "the highlighter's inspector offers snapping to text, on")
    draw(wobbly(from: NSPoint(x: 120, y: 209), to: NSPoint(x: 260, y: 212)))
    check(canvas.document.annotations.last?.points.count ?? 0 > 2, "the stroke shows as drawn while its text is read")
    settle()
    let notes = page.span(of: "notes"), version = page.span(of: "version")
    let band = canvas.document.annotations.last
    check(band?.highlightHeight != nil && band?.points.count == 2, "the editor snaps a highlighter stroke to the line under it")
    if let band, let height = band.highlightHeight {
        check(abs(band.points[0].x - notes.lowerBound) < 8 && abs(band.points[1].x - version.upperBound) < 8 && (16...36).contains(height)
              && (204...220).contains(band.points[0].y),
              "the band covers the words the stroke crossed, from \"notes\" to \"version\" (\(band.points), \(height))")
    }
    canvas.undo()
    check(canvas.document.annotations.isEmpty, "undo removes the stroke and its band at once")
    canvas.redo()
    check(canvas.document.annotations.last?.highlightHeight != nil, "redo brings the band back")
    canvas.tool = nil
    canvas.select(canvas.document.annotations.last?.id)
    let other: StrokeSize = canvas.document.annotations.last?.size == .large ? .small : .large
    canvas.changeStyle(size: other)
    check(canvas.document.annotations.last?.highlightHeight == nil && canvas.document.annotations.last?.size == other,
          "choosing a size gives a band the size's width again")

    canvas.tool = .highlighter
    checkbox?.performClick(nil)
    check(!canvas.snapsHighlighterToText && AppSettings.shared.highlighterSnapsToText == false, "the checkbox turns snapping off")
    draw(wobbly(from: NSPoint(x: 60, y: 160), to: NSPoint(x: 220, y: 162)))
    settle()
    check(canvas.document.annotations.last?.highlightHeight == nil && canvas.document.annotations.last?.points.count ?? 0 > 2,
          "with snapping off, a stroke stays as drawn")
    checkbox?.performClick(nil)
    check(AppSettings.shared.highlighterSnapsToText, "the checkbox turns snapping back on")
    let hint = window.contentView!.descendant("editor.hint", as: NSTextField.self)
    check(hint?.stringValue == L("Drag along a line of text to mark it · Hold ⌘ to draw freely"), "the hint says ⌘ draws freely")
    draw(wobbly(from: NSPoint(x: 120, y: 209), to: NSPoint(x: 260, y: 212)), releasing: .command)
    check(canvas.snappingCount == 0, "⌘ held at release reads no text")
    settle()
    check(canvas.document.annotations.last?.highlightHeight == nil && canvas.document.annotations.last?.points.count ?? 0 > 2,
          "a stroke released with ⌘ held stays as drawn, over text, with snapping on")
    window.orderOut(nil)
}

private func runOverlaySnapChecks(_ page: TextPage) throws {
    let size = TextPage.size
    let panel = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-smart-highlighter-" + UUID().uuidString)!)
    let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(cgImage: page.image, size: size),
                                      screenCGImage: page.image, detectedWindows: [], settings: settings)
    panel.contentView = canvas
    panel.makeFirstResponder(canvas)
    func draw(_ points: [NSPoint]) {
        for (index, point) in points.enumerated() {
            let event = mouseEvent(index == 0 ? .leftMouseDown : .leftMouseDragged, point.x, point.y, window: panel)
            if index == 0 { canvas.mouseDown(with: event) } else { canvas.mouseDragged(with: event) }
        }
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, points.last!.x, points.last!.y, window: panel))
    }
    draw([NSPoint(x: 10, y: 290), NSPoint(x: 300, y: 150), NSPoint(x: 590, y: 10)])
    canvas.keyDown(with: keyEvent("h", code: 4, window: panel))
    let toggle = canvas.descendant("overlay.style.snapToText", as: OverlayHUDButton.self)
    check(canvas.toolbar.selectedTool == .highlighter && toggle?.isOn == true && toggle?.accessibilityLabel() == L("Snap to text lines"),
          "the overlay's highlighter offers snapping to text, on at first")
    draw(wobbly(from: NSPoint(x: 120, y: 209), to: NSPoint(x: 260, y: 212)))
    let deadline = Date(timeIntervalSinceNow: 15)
    while canvas.snappingCount > 0 && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    check(canvas.annotations.last?.highlightHeight != nil && canvas.annotations.last?.points.count == 2, "the overlay snaps a highlighter stroke to its line")
    canvas.keyDown(with: keyEvent("z", code: 6, window: panel, modifiers: .command))
    check(canvas.annotations.isEmpty, "Command-Z removes the stroke and its band at once")
    toggle?.performClick(nil)
    check(toggle?.isOn == false && !settings.highlighterSnapsToText, "the overlay's switch turns snapping off and remembers it")
    draw(wobbly(from: NSPoint(x: 120, y: 209), to: NSPoint(x: 260, y: 212)))
    check(canvas.snappingCount == 0 && canvas.annotations.last?.highlightHeight == nil, "with snapping off, the overlay leaves the stroke as drawn")
    panel.orderOut(nil)
}
