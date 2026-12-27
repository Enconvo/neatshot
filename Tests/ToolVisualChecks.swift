import Cocoa
import PDFKit

/// Visual acceptance snapshots of the capture and editing tools, named "it2-tool-…" (overlay, editor) and
/// "it3-tool-…" (quick overlay, pin, inspector, recorder, guides), in dark and light, and in Japanese and
/// Traditional Chinese where the text is dense. Each one is compared with the mockups.
func runToolVisualChecks() throws {
    runTestRenderingChecks()
    try runOverlayVisualChecks()
    try runQuickOverlayVisualChecks()
    try runEditorVisualChecks()
    try runPinVisualChecks()
    try runInspectorVisualChecks()
    try runRecorderVisualChecks()
    try runTutorialVisualChecks()
    try runComponentAndHandoffChecks()
}

private let appearances: [(suffix: String, name: NSAppearance.Name)] = [("dark", .darkAqua), ("light", .aqua)]

/// Prints what a snapshot shows wrong without stopping the run, so every snapshot is still written.
private func note(_ condition: Bool, _ message: String) {
    if !condition { print("NOTE: \(message)") }
}

private func isolatedSettings(_ name: String) -> AppSettings {
    AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-visual-\(name)-" + UUID().uuidString)!)
}

/// Writes one part of a view, e.g. the toolbar of a full-screen overlay.
private func snapshotRegion(_ view: NSView, rect: NSRect, name: String) throws {
    try autoreleasepool {
        let area = rect.integral.intersection(view.bounds)
        let rendered = renderedTestBitmap(of: view, rect: area)
        check(rendered != nil, "\(name): snapshot region contains rendered pixels")
        let bitmap = rendered!
        try bitmap.representation(using: .png, properties: [:])!.write(to: TestEnv.output.appendingPathComponent(name + ".png"))
    }
}

/// Reproduces AppKit's empty offscreen display cache while keeping a real, populated backing layer tree.
private final class EmptyDisplayCacheFixture: CardView {
    override func cacheDisplay(in rect: NSRect, to bitmapImageRep: NSBitmapImageRep) {}
}

private func runTestRenderingChecks() {
    let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 220, height: 120), styleMask: [], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let root = EmptyDisplayCacheFixture(fill: Theme.palette[0].color, border: nil, radius: 0)
    window.contentView = root
    let inset = CardView(fill: Theme.palette[2].color, border: nil, radius: 0)
    root.addSubview(inset)
    NSLayoutConstraint.activate([inset.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
                                 inset.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
                                 inset.widthAnchor.constraint(equalToConstant: 20), inset.heightAnchor.constraint(equalToConstant: 20)])
    let label = makeLabel("Layer text", size: 20, color: .white)
    root.addSubview(label)
    label.frame = NSRect(x: 50, y: 50, width: 160, height: 30)
    let symbol = NSImageView(image: NSImage.symbol("star.fill", size: 16)!)
    symbol.contentTintColor = .white
    root.addSubview(symbol)
    symbol.frame = NSRect(x: 70, y: 20, width: 20, height: 20)
    window.orderFront(nil)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    guard let bitmap = renderedTestBitmap(of: root), let image = bitmap.cgImage, let raster = TestRaster(image) else {
        check(false, "the rendering harness recovers a real layer tree from an empty offscreen cache")
        return
    }
    let sx = CGFloat(raster.width) / root.bounds.width, sy = CGFloat(raster.height) / root.bounds.height
    let background = raster.colorAt(x: Int(sx * 5), y: Int(sy * 5))!
    let content = raster.colorAt(x: Int(sx * 30), y: Int(sy * (root.bounds.height - 30)))!
    func close(_ actual: NSColor, to expected: NSColor) -> Bool {
        let target = expected.usingColorSpace(.sRGB)!
        return abs(actual.redComponent - target.redComponent) < 0.02 && abs(actual.greenComponent - target.greenComponent) < 0.02
            && abs(actual.blueComponent - target.blueComponent) < 0.02 && actual.alphaComponent > 0.99
    }
    check(close(background, to: Theme.palette[0].color) && close(content, to: Theme.palette[2].color),
          "the recovered layer snapshot contains the actual sRGB background and child surface")
    let tinted = raster.colorAt(x: Int(sx * 80), y: Int(sy * (root.bounds.height - 30)))!
    check(close(tinted, to: .white), "the recovered layer snapshot preserves a template image's actual tint")
    check(share(of: .white, in: root) > 0.005, "the recovered layer snapshot includes rendered child text")
    window.close()
}

/// Every text field inside `view` shows its whole text on one line or wraps without being cut.
private func clippedLabels(in view: NSView) -> [String] {
    view.layoutSubtreeIfNeeded()
    return view.allSubviews.compactMap { $0 as? NSTextField }.filter { field in
        guard !field.isHiddenOrHasHiddenAncestor, !field.isEditable, !field.stringValue.isEmpty, field.bounds.width > 0,
              field.cell?.wraps != true, field.maximumNumberOfLines <= 1 else { return false }
        // The cell's size includes its text padding: a label is cut as soon as that exceeds its bounds.
        let needed = field.cell?.cellSize.width ?? ceil(field.attributedStringValue.size().width)
        return needed > field.bounds.width + 0.5
    }.map(\.stringValue)
}

/// The buttons inside `view` whose title doesn't fit.
private func clippedButtons(in view: NSView) -> [String] {
    view.allSubviews.compactMap { $0 as? NSButton }.filter { button in
        guard !button.isHiddenOrHasHiddenAncestor, !button.title.isEmpty, button.bounds.width > 0 else { return false }
        return button.fittingSize.width > button.bounds.width + 1
    }.map(\.title)
}

/// The share of `view`'s pixels within a small distance of `color`.
private func share(of color: NSColor, in view: NSView) -> CGFloat {
    guard let bitmap = renderedTestBitmap(of: view), let image = bitmap.cgImage, let raster = TestRaster(image),
          let target = color.usingColorSpace(.sRGB) else { return 0 }
    var matches = 0
    for x in 0..<raster.width {
        for y in 0..<raster.height {
            guard let pixel = raster.colorAt(x: x, y: y), pixel.alphaComponent > 0 else { continue }
            if abs(pixel.redComponent - target.redComponent) < 0.12 && abs(pixel.greenComponent - target.greenComponent) < 0.12
                && abs(pixel.blueComponent - target.blueComponent) < 0.12 { matches += 1 }
        }
    }
    return CGFloat(matches) / CGFloat(max(1, raster.width * raster.height))
}

// MARK: - Fixtures

/// A desktop like the mockups: a browser with a release-notes page, and a notes window to the right.
private func visualDesktop(_ size: NSSize, scale: CGFloat, browser: NSRect, notes: NSRect) -> CGImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    Theme.desktop.setFill(); NSRect(origin: .zero, size: size).fill()
    NSColor(hex: 0xF6F7F6, alpha: 0.86).setFill(); NSRect(x: 0, y: size.height - 28, width: size.width, height: 28).fill()
    func text(_ string: String, _ point: NSPoint, _ size: CGFloat, _ weight: NSFont.Weight = .regular, _ color: UInt32 = 0x171A19) {
        (string as NSString).draw(at: point, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor(hex: color)])
    }
    text("Browser", NSPoint(x: 18, y: size.height - 21), 13, .bold)
    text("File    Edit    View    History    Window    Help", NSPoint(x: 92, y: size.height - 21), 13)

    for (frame, title) in [(notes, "Notes"), (browser, "Release notes · Team Wiki")] {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow(); shadow.shadowColor = NSColor(white: 0, alpha: 0.22); shadow.shadowBlurRadius = 30; shadow.shadowOffset = NSSize(width: 0, height: -14)
        shadow.set()
        NSColor.white.setFill(); NSBezierPath(roundedRect: frame, xRadius: 12, yRadius: 12).fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: frame, xRadius: 12, yRadius: 12).addClip()
        NSColor(hex: 0xECEEED).setFill(); NSRect(x: frame.minX, y: frame.maxY - 40, width: frame.width, height: 40).fill()
        NSGraphicsContext.restoreGraphicsState()
        for (index, color) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
            NSColor(hex: UInt32(color)).setFill()
            NSBezierPath(ovalIn: NSRect(x: frame.minX + 14 + CGFloat(index) * 20, y: frame.maxY - 26, width: 12, height: 12)).fill()
        }
        text(title, NSPoint(x: frame.minX + 90, y: frame.maxY - 27), 12, .semibold)
    }
    // Notes
    text("Thursday review", NSPoint(x: notes.minX + 18, y: notes.maxY - 80), 15, .bold)
    for (index, line) in ["· Overlay: confirm auto-hide delay", "· Scrolling: low-overlap hint", "· Guides: PDF page numbers"].enumerated() {
        text(line, NSPoint(x: notes.minX + 18, y: notes.maxY - 116 - CGFloat(index) * 32), 13, .regular, 0x2B302E)
    }
    // Page
    let left = browser.minX + 44, top = browser.maxY - 40
    text("Product / Release notes", NSPoint(x: left, y: top - 46), 12, .regular, 0x646A67)
    text("2.4 Release Notes", NSPoint(x: left, y: top - 92), 26, .bold)
    text("Updated Oct 20 · Product team", NSPoint(x: left, y: top - 120), 12, .regular, 0x646A67)
    text("This release focuses on delivery: stacked overlays, searchable text and steadier scrolling captures.", NSPoint(x: left, y: top - 152), 14, .regular, 0x2B302E)
    let chart = NSRect(x: left, y: top - 410, width: (browser.width - 104) * 0.56, height: 240)
    let list = NSRect(x: chart.maxX + 16, y: chart.minY, width: browser.width - 88 - chart.width - 16, height: 240)
    for card in [chart, list] {
        NSColor(hex: 0xE2E5E3).setStroke()
        let path = NSBezierPath(roundedRect: card, xRadius: 10, yRadius: 10); path.lineWidth = 1; path.stroke()
    }
    text("Weekly active users", NSPoint(x: chart.minX + 16, y: chart.maxY - 30), 13, .semibold)
    let bars: [CGFloat] = [62, 84, 78, 110, 138, 96, 70]
    let barWidth = (chart.width - 32) / 7
    for (index, height) in bars.enumerated() {
        NSColor(hex: index == 4 ? 0x07C160 : 0x9FDDBB).setFill()
        NSRect(x: chart.minX + 16 + CGFloat(index) * barWidth + 4, y: chart.minY + 40, width: barWidth - 12, height: height).fill()
    }
    text("Feedback", NSPoint(x: list.minX + 16, y: list.maxY - 30), 13, .semibold)
    for (index, (item, state)) in [("Overlay covers input", "Fixed"), ("Blurry thumbnails", "Fixed"), ("Duplicate header", "In progress"),
                                   ("Guide PDF pages", "In progress")].enumerated() {
        let y = list.maxY - 64 - CGFloat(index) * 30
        text(item, NSPoint(x: list.minX + 16, y: y), 13)
        text(state, NSPoint(x: list.maxX - 90, y: y), 13, .semibold, index < 2 ? 0x04773B : 0x8A4300)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage!
}

/// A login screen like the pixel inspector mockup, `width` × `height` pixels.
private func loginDesign(width: Int = 420, height: Int = 320) -> CGImage {
    let size = NSSize(width: width, height: height)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
    ("Welcome back" as NSString).draw(at: NSPoint(x: 80, y: size.height - 120),
                                      withAttributes: [.font: NSFont.systemFont(ofSize: 34, weight: .bold), .foregroundColor: NSColor(hex: 0x171A19)])
    NSColor(hex: 0xF1F3F2).setFill(); NSBezierPath(roundedRect: NSRect(x: 80, y: size.height - 230, width: 320, height: 88), xRadius: 10, yRadius: 10).fill()
    ("Code" as NSString).draw(at: NSPoint(x: 108, y: size.height - 200), withAttributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor(hex: 0x646A67)])
    NSColor(hex: 0x07C160).setFill(); NSBezierPath(roundedRect: NSRect(x: 80, y: size.height - 336 + 46, width: 320, height: 46), xRadius: 10, yRadius: 10).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage!
}

/// The editor's showcase capture, with a text annotation selected when the editor opens.
private func editorDocument(kind: CaptureKind = .window) throws -> CaptureDocument {
    let size = NSSize(width: 760, height: 420)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1520, pixelsHigh: 840, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
    for rect in [NSRect(x: 12, y: 150, width: 400, height: 258), NSRect(x: 424, y: 150, width: 324, height: 258), NSRect(x: 12, y: 12, width: 736, height: 126)] {
        NSColor(hex: 0xE2E5E3).setStroke()
        let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9); path.lineWidth = 1; path.stroke()
    }
    for (index, height) in ([64, 80, 74, 100, 124, 90, 66] as [CGFloat]).enumerated() {
        NSColor(hex: index == 4 ? 0x07C160 : 0x9FDDBB).setFill()
        NSRect(x: 34 + CGFloat(index) * 52, y: 176, width: 40, height: height * 1.3).fill()
    }
    let bold: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor(hex: 0x171A19)]
    let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(hex: 0x171A19)]
    ("Weekly active users" as NSString).draw(at: NSPoint(x: 28, y: 380), withAttributes: bold)
    ("Feedback" as NSString).draw(at: NSPoint(x: 440, y: 380), withAttributes: bold)
    for (index, line) in ["Overlay covers input · Fixed", "Blurry thumbnails · Fixed", "Duplicate header · In progress", "Guide PDF pages · In progress"].enumerated() {
        (line as NSString).draw(at: NSPoint(x: 440, y: 346 - CGFloat(index) * 26), withAttributes: body)
    }
    for (index, line) in ["Change            Status        Owner", "Stacked overlays   Released     design-team@example.com",
                          "Text search        Released     search-team@example.com"].enumerated() {
        (line as NSString).draw(at: NSPoint(x: 28, y: 108 - CGFloat(index) * 32), withAttributes: index == 0 ? bold : body)
    }
    NSGraphicsContext.restoreGraphicsState()
    let red = Theme.palette[0].color
    let annotations = [
        AnnotationItem(tool: .mosaic, color: .gray, size: .large, points: [NSPoint(x: 300, y: 76), NSPoint(x: 520, y: 76)]),
        AnnotationItem(tool: .rectangle, color: red, size: .medium, startPoint: NSPoint(x: 236, y: 170), endPoint: NSPoint(x: 290, y: 346)),
        AnnotationItem(tool: .step, color: red, size: .medium, startPoint: NSPoint(x: 236, y: 352), stepNumber: 1),
        AnnotationItem(tool: .highlighter, color: Theme.palette[1].color, size: .medium, points: [NSPoint(x: 436, y: 300), NSPoint(x: 590, y: 300)]),
        AnnotationItem(tool: .step, color: red, size: .medium, startPoint: NSPoint(x: 420, y: 300), stepNumber: 2),
        AnnotationItem(tool: .arrow, color: red, size: .medium, startPoint: NSPoint(x: 680, y: 220), endPoint: NSPoint(x: 600, y: 290)),
        AnnotationItem(tool: .text, color: red, size: .medium, startPoint: NSPoint(x: 296, y: 320), text: "Friday peak"),
        AnnotationItem(tool: .text, color: red, size: .medium, startPoint: NSPoint(x: 640, y: 196), text: "Fix next week")
    ]
    var document = try CaptureDocument(image: rep.cgImage!, logicalSize: size, annotations: annotations, title: "Release notes · Browser",
                                       kind: kind, sourceApp: "Safari")
    document.title = "Release notes · Browser"
    return document
}

/// A tall page stitched from many viewports, like a scrolling capture.
private func scrollingDocument() throws -> CaptureDocument {
    let size = NSSize(width: 600, height: 6000)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 12000, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
    NSColor(hex: 0x2F6FDB).setFill(); NSRect(x: 0, y: size.height - 56, width: size.width, height: 56).fill()
    for row in 0..<190 {
        let y = size.height - 90 - CGFloat(row) * 31
        NSColor(hex: row % 6 == 0 ? 0x171A19 : 0xCDD2CF).setFill()
        NSRect(x: 40, y: y, width: row % 6 == 0 ? 220 : 480 - CGFloat(row % 4) * 60, height: row % 6 == 0 ? 12 : 7).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    var document = try CaptureDocument(image: rep.cgImage!, logicalSize: size, title: "Members · Admin console", kind: .scrolling, sourceApp: "Safari")
    document.frameCount = 14
    return document
}

// MARK: - Capture overlay

private func runOverlayVisualChecks() throws {
    let size = NSSize(width: 1440, height: 900)
    let browser = NSRect(x: 120, y: 164, width: 900, height: 640)
    let notes = NSRect(x: 1060, y: 210, width: 330, height: 520)
    let desktop = visualDesktop(size, scale: 2, browser: browser, notes: notes)
    let windows = [DetectedWindow(windowID: 4242, ownerName: "Safari", title: "Release notes · Team Wiki", frame: browser),
                   DetectedWindow(windowID: 4343, ownerName: "Notes", title: "Thursday review", frame: notes),
                   DetectedWindow(windowID: 0, ownerName: "Screen", title: L("Full Screen"), frame: NSRect(origin: .zero, size: size))]
    let settings = isolatedSettings("overlay")
    settings.annotationColorIndex = 0
    settings.colorFormat = 0

    func makeCanvas(_ mode: CaptureMode, canvasSize: NSSize = size) -> (ScreenshotCanvasView, NSWindow) {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: canvasSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let image = canvasSize == size ? desktop : desktop.cropping(to: CGRect(x: 0, y: 0, width: canvasSize.width * 2, height: canvasSize.height * 2))!
        let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: canvasSize), screenImage: NSImage(cgImage: image, size: canvasSize),
                                          screenCGImage: image, detectedWindows: canvasSize == size ? windows : [], mode: mode, settings: settings)
        let delegate = CanvasDelegate()
        canvas.delegate = delegate
        objc_setAssociatedObject(canvas, "delegate", delegate, .OBJC_ASSOCIATION_RETAIN)
        window.contentView = canvas
        window.makeFirstResponder(canvas)
        return (canvas, window)
    }
    func send(_ type: NSEvent.EventType, _ point: NSPoint, to canvas: ScreenshotCanvasView) {
        let event = mouseEvent(type, point.x, point.y, window: canvas.window!)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        case .leftMouseUp: canvas.mouseUp(with: event)
        default: canvas.mouseMoved(with: event)
        }
    }
    func select(_ rect: NSRect, on canvas: ScreenshotCanvasView) {
        send(.mouseMoved, NSPoint(x: rect.minX, y: rect.maxY), to: canvas)
        send(.leftMouseDown, NSPoint(x: rect.minX, y: rect.maxY), to: canvas)
        send(.leftMouseDragged, NSPoint(x: rect.midX, y: rect.midY), to: canvas)
        send(.leftMouseDragged, NSPoint(x: rect.maxX, y: rect.minY), to: canvas)
        send(.leftMouseUp, NSPoint(x: rect.maxX, y: rect.minY), to: canvas)
    }
    func draw(_ tool: AnnotationTool, _ from: NSPoint, _ to: NSPoint, on canvas: ScreenshotCanvasView) {
        canvas.toolbar.selectTool(tool)
        send(.leftMouseDown, from, to: canvas)
        send(.leftMouseDragged, NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), to: canvas)
        send(.leftMouseDragged, to, to: canvas)
        send(.leftMouseUp, to, to: canvas)
    }
    func hover(_ identifier: String, on canvas: ScreenshotCanvasView) {
        guard let button = canvas.toolbar.descendant(identifier, as: OverlayHUDButton.self) else { check(false, "\(identifier) exists"); return }
        button.onHover?(button, true)
    }
    func tooltip(of canvas: ScreenshotCanvasView) -> NSView? { canvas.subviews.first { $0 is OverlayTooltipView && !$0.isHidden } }
    func checkLoupeClear(_ canvas: ScreenshotCanvasView, _ context: String) {
        let loupe = canvas.loupeRectForTesting
        check(canvas.bounds.contains(loupe), "the loupe stays on the screen \(context)")
        for bar in [canvas.hintBar, canvas.modeBar] as [NSView] where !bar.isHidden {
            check(!bar.frame.intersects(loupe), "the loupe isn't covered by the hint or mode bar \(context)")
        }
    }
    /// The selection like the annotate mockup: the page body under the title.
    let selection = NSRect(x: 150, y: 186, width: 838, height: 386)
    func annotate(_ canvas: ScreenshotCanvasView) {
        select(selection, on: canvas)
        draw(.rectangle, NSPoint(x: 420, y: 400), NSPoint(x: 480, y: 552), on: canvas)
        draw(.arrow, NSPoint(x: 884, y: 340), NSPoint(x: 760, y: 430), on: canvas)
        canvas.toolbar.selectTool(.step)
        send(.leftMouseDown, NSPoint(x: 416, y: 516), to: canvas); send(.leftMouseUp, NSPoint(x: 416, y: 516), to: canvas)
        draw(.highlighter, NSPoint(x: 648, y: 444), NSPoint(x: 742, y: 444), on: canvas)
    }

    // Selecting: the window under the pointer is highlighted with its chip, the loupe follows the pointer.
    for (suffix, name) in appearances {
        let (canvas, window) = makeCanvas(.area)
        window.appearance = NSAppearance(named: name)
        send(.mouseMoved, NSPoint(x: 426, y: 450), to: canvas)
        try snapshot(window: window, name: "it2-tool-overlay-select-\(suffix)", maxHeight: 1000)
        window.close()
    }
    do {
        // Dragging a region shows its size and the loupe.
        let (canvas, window) = makeCanvas(.area)
        send(.leftMouseDown, NSPoint(x: 150, y: 572), to: canvas)
        send(.leftMouseDragged, NSPoint(x: 700, y: 300), to: canvas)
        checkLoupeClear(canvas, "while dragging")
        try snapshot(window: window, name: "it2-tool-overlay-dragging", maxHeight: 1000)
        window.close()
    }

    // Annotating, with the tooltip of the hovered tool and the hint bar.
    for (suffix, name) in appearances {
        let (canvas, window) = makeCanvas(.area)
        window.appearance = NSAppearance(named: name)
        annotate(canvas)
        canvas.toolbar.selectTool(.rectangle)
        hover("overlay.tool.highlighter", on: canvas)
        let tip = tooltip(of: canvas)?.frame ?? .zero
        check(tip.width > 0 && !tip.intersects(canvas.toolbar.mainBar.frame.offsetBy(dx: canvas.toolbar.frame.minX, dy: canvas.toolbar.frame.minY)),
              "the tooltip shows beside the toolbar, not on it")
        check(!canvas.hintBar.isHidden, "the hint bar shows under a selection with room below")
        try snapshot(window: window, name: "it2-tool-overlay-annotate-\(suffix)", maxHeight: 1000)
        window.close()
    }

    // The style bar of every tool.
    do {
        let (canvas, window) = makeCanvas(.area)
        annotate(canvas)
        for tool in AnnotationTool.toolbarOrder {
            canvas.toolbar.selectTool(tool)
            canvas.layoutSubtreeIfNeeded()
            let frame = canvas.toolbar.frame
            check(frame.minX >= 0 && frame.maxX <= canvas.bounds.width, "the \(tool) toolbar fits on the screen")
            try snapshotRegion(canvas, rect: frame.insetBy(dx: -16, dy: -16), name: "it2-tool-overlay-style-\(tool)")
        }
        canvas.toolbar.selectTool(.text)
        canvas.layoutSubtreeIfNeeded()
        // The text background options preview the result: white keeps the text color, color block fills with it.
        if let white = canvas.toolbar.descendant("overlay.style.textStyle.1", as: OverlayHUDButton.self),
           let block = canvas.toolbar.descendant("overlay.style.textStyle.2", as: OverlayHUDButton.self) {
            let color = canvas.toolbar.selectedColor
            let blockColor = share(of: color, in: block), whiteColor = share(of: color, in: white), whiteFill = share(of: .white, in: white)
            check(blockColor > 0.1 && whiteFill > 0.1 && whiteColor < blockColor / 2,
                  "the White and Color Block text backgrounds look different (block color \(blockColor), white fill \(whiteFill), white text \(whiteColor))")
        } else {
            check(false, "the overlay text style bar has its text background options")
        }
        // Inline text editing: two committed texts and one being typed, one per text background.
        for background in TextBackground.allCases {
            canvas.toolbar.select(.text(TextStyle(background)))
            let point = NSPoint(x: 540 + CGFloat(background.rawValue) * 150, y: 330 - CGFloat(background.rawValue) * 50)
            send(.leftMouseDown, point, to: canvas)
            send(.leftMouseUp, point, to: canvas)
            canvas.textEditor?.insertText("Peak on Friday", replacementRange: NSRange(location: NSNotFound, length: 0))
            if background != TextBackground.allCases.last { canvas.commitTextEditor() }
        }
        check(canvas.textEditor != nil, "a click with the text tool starts inline text editing")
        try snapshot(window: window, name: "it2-tool-overlay-text", maxHeight: 1000)
        canvas.commitTextEditor()
        window.close()
    }

    // Toolbar placement at screen edges and for tiny selections.
    do {
        let (canvas, window) = makeCanvas(.area)
        select(NSRect(x: 1380, y: 30, width: 40, height: 30), on: canvas)
        canvas.toolbar.selectTool(.rectangle)
        let frame = canvas.toolbar.frame
        check(frame.minX >= 8 - 0.5 && frame.maxX <= size.width - 8 + 0.5 && frame.minY >= 8 - 0.5 && frame.maxY <= size.height - 8 + 0.5,
              "the toolbar of a tiny selection in the bottom-right corner stays on the screen")
        hover("overlay.done", on: canvas)
        if let tip = tooltip(of: canvas) { check(canvas.bounds.contains(tip.frame), "the tooltip of the last button stays on the screen") }
        try snapshotRegion(canvas, rect: NSRect(x: size.width - 760, y: 0, width: 760, height: 220), name: "it2-tool-overlay-edge-bottom-right")
        window.close()
    }
    do {
        let (canvas, window) = makeCanvas(.area)
        select(NSRect(x: 10, y: 20, width: 1420, height: 870), on: canvas)
        canvas.toolbar.selectTool(.text)
        let frame = canvas.toolbar.frame
        check(canvas.bounds.contains(frame), "a full-screen selection keeps its toolbar on the screen")
        try snapshot(window: window, name: "it2-tool-overlay-edge-fullscreen", maxHeight: 1000)
        window.close()
    }
    do {
        let (canvas, window) = makeCanvas(.area)
        select(NSRect(x: 40, y: 836, width: 24, height: 20), on: canvas)
        canvas.toolbar.selectTool(.arrow)
        check(canvas.bounds.contains(canvas.toolbar.frame), "a tiny selection at the top-left corner keeps its toolbar on the screen")
        try snapshotRegion(canvas, rect: NSRect(x: 0, y: size.height - 220, width: 760, height: 220), name: "it2-tool-overlay-edge-top-left")
        window.close()
    }

    // Color picker loupe.
    for (suffix, name) in appearances {
        let (canvas, window) = makeCanvas(.colorPicker)
        window.appearance = NSAppearance(named: name)
        send(.mouseMoved, NSPoint(x: 560, y: 300), to: canvas)
        checkLoupeClear(canvas, "in the color picker")
        try snapshot(window: window, name: "it2-tool-overlay-color-\(suffix)", maxHeight: 1000)
        window.close()
    }
    do {
        // Near the right and bottom edges the loupe flips to stay visible.
        let (canvas, window) = makeCanvas(.colorPicker)
        send(.mouseMoved, NSPoint(x: 1430, y: 20), to: canvas)
        checkLoupeClear(canvas, "in the bottom-right corner")
        try snapshotRegion(canvas, rect: NSRect(x: size.width - 300, y: 0, width: 300, height: 340), name: "it2-tool-overlay-color-corner")
        window.close()
    }

    // Languages: mode bar, hint bar, tooltips and the window chip.
    for code in ["ja", "zh-Hant"] {
        try withLanguage(code) {
            let (picking, pickingWindow) = makeCanvas(.area)
            send(.mouseMoved, NSPoint(x: 426, y: 450), to: picking)
            check(picking.modeBar.frame.width <= size.width - 32, "the \(code) mode bar fits on the screen")
            try snapshot(window: pickingWindow, name: "it2-tool-overlay-select-\(code)", maxHeight: 1000)
            pickingWindow.close()

            let (canvas, window) = makeCanvas(.area)
            annotate(canvas)
            canvas.toolbar.selectTool(.text)
            hover("overlay.ocr", on: canvas)
            try snapshot(window: window, name: "it2-tool-overlay-annotate-\(code)", maxHeight: 1000)
            send(.leftMouseDown, NSPoint(x: 600, y: 330), to: canvas)
            send(.leftMouseUp, NSPoint(x: 600, y: 330), to: canvas)
            try snapshotRegion(canvas, rect: NSRect(x: 0, y: 0, width: size.width, height: 400), name: "it2-tool-overlay-text-\(code)")
            canvas.commitTextEditor()
            window.close()

            let (picker, pickerWindow) = makeCanvas(.colorPicker)
            send(.mouseMoved, NSPoint(x: 560, y: 300), to: picker)
            try snapshotRegion(picker, rect: NSRect(x: 360, y: 0, width: 1080, height: 620), name: "it2-tool-overlay-color-\(code)")
            pickerWindow.close()
        }
    }
}

// MARK: - Quick overlay

private func runQuickOverlayVisualChecks() throws {
    let store = TestEnv.store("visual-quick")
    let settings = isolatedSettings("quick")
    settings.overlayAutoHide = 6
    var documents: [CaptureDocument] = []
    for (index, title) in ["Long capture · Admin console", "Settings page", "Release notes · Browser"].enumerated() {
        var document = index == 0 ? try scrollingDocument() : try editorDocument()
        document.title = title
        try store.save(document)
        documents.append(document)
    }
    for (suffix, name) in appearances {
        let panel = QuickCapturePanel(store: store, settings: settings)
        panel.now = { 1_000 }
        panel.window?.appearance = NSAppearance(named: name)
        panel.present(documents[2], copied: true)
        try snapshot(panel, name: "it3-tool-quick-one-\(suffix)")
        for document in documents { panel.present(document, copied: document.id == documents[2].id) }
        try snapshot(panel, name: "it3-tool-quick-stack-\(suffix)")
        panel.setHoveredForTesting(true)
        try snapshot(panel, name: "it3-tool-quick-hover-\(suffix)")
        if let content = panel.window?.contentView {
            let clipped = clippedLabels(in: content)
            note(clipped.isEmpty, "quick overlay labels fit (\(suffix)) \(clipped)")
        }
        // The long capture on top: the whole page as a column, with its badge and frame count.
        panel.setHoveredForTesting(false)
        panel.present(documents[0], copied: false)
        try snapshot(panel, name: "it3-tool-quick-long-\(suffix)")
        panel.closeAll()
        let single = QuickCapturePanel(store: store, settings: settings)
        single.now = { 1_000 }
        single.window?.appearance = NSAppearance(named: name)
        single.present(documents[0], copied: false)
        try snapshot(single, name: "it3-tool-quick-long-one-\(suffix)")
        single.closeAll()
    }
    for code in ["ja", "zh-Hant"] {
        try withLanguage(code) {
            let panel = QuickCapturePanel(store: store, settings: settings)
            panel.now = { 1_000 }
            for document in documents { panel.present(document, copied: document.id == documents[2].id) }
            panel.setHoveredForTesting(true)
            try snapshot(panel, name: "it3-tool-quick-hover-\(code)")
            panel.closeAll()
        }
    }
}

// MARK: - Editor

private func runEditorVisualChecks() throws {
    func openEditor(_ document: CaptureDocument) -> ProjectEditorController {
        let controller = ProjectEditorController(document: document)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        controller.zoomToFit()
        return controller
    }
    func checkFits(_ controller: ProjectEditorController, _ name: String) {
        guard let content = controller.window?.contentView else { return }
        let labels = clippedLabels(in: content), buttons = clippedButtons(in: content)
        note(labels.isEmpty && buttons.isEmpty, "\(name): editor text fits \(labels) \(buttons)")
        if let hint = content.descendant("editor.hint", as: NSTextField.self), !hint.stringValue.isEmpty {
            check(clippedLabels(in: hint.superview!).contains(hint.stringValue) == false, "\(name): the canvas hint isn't cut")
        }
        // The Stroke / Font Size segments were held at 156 pt and ran past the inspector's edge in English.
        if let pane = content.descendant("editor.pane.annotate", as: NSView.self), !pane.isHiddenOrHasHiddenAncestor {
            for id in ["editor.style.size", "editor.style.fill"] {
                guard let control = pane.descendant(id, as: NSSegmentedControl.self), !control.isHiddenOrHasHiddenAncestor else { continue }
                let frame = control.convert(control.bounds, to: pane)
                check(frame.maxX <= pane.bounds.maxX - 8 && frame.width + 0.5 >= control.intrinsicContentSize.width,
                      "\(name): \(id) fits inside the inspector")
            }
        }
    }
    let document = try editorDocument()
    for (suffix, name) in appearances {
        let controller = openEditor(document)
        controller.window?.appearance = NSAppearance(named: name)
        controller.canvas.select(document.annotations[6].id)
        controller.selectInspector(.annotate)
        try snapshot(controller, name: "it2-tool-editor-annotate-\(suffix)")
        checkFits(controller, "annotate \(suffix)")
        controller.canvas.select(nil)
        controller.canvas.tool = .rectangle
        try snapshot(controller, name: "it2-tool-editor-tool-\(suffix)")
        controller.canvas.tool = nil
        controller.canvas.isCropping = true
        controller.canvas.setCrop(CGRect(x: 120, y: 60, width: 520, height: 320))
        try snapshot(controller, name: "it2-tool-editor-crop-\(suffix)")
        controller.canvas.isCropping = false
        controller.canvas.undoManager?.undo()
        controller.selectInspector(.beautify)
        controller.window?.contentView?.descendant("editor.beautify.preset.0", as: NSButton.self)?.performClick(nil)
        try snapshot(controller, name: "it2-tool-editor-beautify-\(suffix)")
        checkFits(controller, "beautify \(suffix)")
        controller.selectInspector(.info)
        try snapshot(controller, name: "it2-tool-editor-info-\(suffix)")
        checkFits(controller, "info \(suffix)")
        controller.window?.orderOut(nil)
        controller.window?.close()
    }

    // The smallest window: every inspector pane keeps its controls reachable.
    do {
        let controller = openEditor(document)
        controller.window?.setContentSize(controller.window!.minSize)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        controller.canvas.select(document.annotations[6].id)
        for tab in EditorInspectorTab.allCases {
            controller.selectInspector(tab)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            try snapshot(controller, name: "it2-tool-editor-min-\(["annotate", "beautify", "info"][tab.rawValue])")
            checkFits(controller, "min \(tab)")
            if tab == .info, let content = controller.window?.contentView, let pane = content.descendant("editor.pane.info", as: NSView.self) {
                // With recognized text the pane is taller than the smallest window.
                let reveal = pane.descendant("editor.info.reveal", as: NSButton.self)
                check(reveal?.enclosingScrollView.map { $0.isDescendant(of: pane) } == true, "the Info tab scrolls at the minimum window size")
            }
        }
        controller.window?.close()
    }

    // A long scrolling capture fits the window and stays readable at its default zoom.
    do {
        let controller = openEditor(try scrollingDocument())
        try snapshot(controller, name: "it2-tool-editor-scrolling")
        controller.selectInspector(.info)
        try snapshot(controller, name: "it2-tool-editor-scrolling-info")
        controller.window?.close()
    }

    for code in ["ja", "zh-Hant"] {
        try withLanguage(code) {
            let controller = openEditor(try editorDocument())
            controller.canvas.select(controller.canvas.document.annotations[6].id)
            controller.selectInspector(.annotate)
            try snapshot(controller, name: "it2-tool-editor-annotate-\(code)")
            checkFits(controller, "annotate \(code)")
            controller.canvas.select(controller.canvas.document.annotations[1].id)
            try snapshot(controller, name: "it2-tool-editor-shape-\(code)")
            controller.selectInspector(.beautify)
            controller.window?.contentView?.descendant("editor.beautify.preset.0", as: NSButton.self)?.performClick(nil)
            try snapshot(controller, name: "it2-tool-editor-beautify-\(code)")
            checkFits(controller, "beautify \(code)")
            controller.selectInspector(.info)
            try snapshot(controller, name: "it2-tool-editor-info-\(code)")
            checkFits(controller, "info \(code)")
            controller.window?.setContentSize(controller.window!.minSize)
            controller.selectInspector(.annotate)
            controller.canvas.select(controller.canvas.document.annotations[6].id)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            try snapshot(controller, name: "it2-tool-editor-min-\(code)")
            checkFits(controller, "min annotate \(code)")
            controller.window?.close()
        }
    }
}

// MARK: - Pins

private func runPinVisualChecks() throws {
    let manager = PinManager.shared
    let image = NSImage(cgImage: loginDesign(width: 480, height: 640), size: NSSize(width: 240, height: 320))
    for (suffix, name) in appearances {
        let pin = manager.pin(image: image, screenRect: NSRect(x: 400, y: 300, width: 240, height: 320))
        pin.window?.appearance = NSAppearance(named: name)
        try snapshot(window: pin.window!, name: "it3-tool-pin-\(suffix)")
        pin.window?.orderFront(nil)
        pin.setHoveredForTesting(true)
        pin.showToolbarForTesting()
        try snapshot(window: pin.window!, name: "it3-tool-pin-hover-\(suffix)")
        if let toolbar = pin.toolbarWindowForTesting { try snapshot(window: toolbar, name: "it3-tool-pin-toolbar-\(suffix)") }
        pin.setHoveredForTesting(false)
        pin.isLocked = true
        if let hint = pin.lockHintWindowForTesting {
            let clipped = clippedLabels(in: hint.contentView!)
            note(clipped.isEmpty, "the lock hint text fits \(clipped)")
            try snapshot(window: hint, name: "it3-tool-pin-locked-\(suffix)")
        }
        manager.closeAll()
    }
    for code in ["ja", "zh-Hant"] {
        try withLanguage(code) {
            let pin = manager.pin(image: image, screenRect: NSRect(x: 400, y: 300, width: 240, height: 320))
            pin.showToolbarForTesting()
            if let toolbar = pin.toolbarWindowForTesting { try snapshot(window: toolbar, name: "it3-tool-pin-toolbar-\(code)") }
            pin.isLocked = true
            if let hint = pin.lockHintWindowForTesting { try snapshot(window: hint, name: "it3-tool-pin-locked-\(code)") }
            manager.closeAll()
        }
    }
}

// MARK: - Pixel inspector

private func runInspectorVisualChecks() throws {
    let settings = isolatedSettings("inspector")
    settings.colorFormat = 0
    for hex in ["#FFC300", "#10AEFF", "#FA5151", "#191919", "#646A67", "#F1F3F2", "#052E18", "#07C160"] { settings.rememberColor(hex) }
    func open(_ title: String) -> PixelInspectorWindow {
        let inspector = PixelInspectorWindow(image: loginDesign(), title: title, settings: settings, store: TestEnv.store("visual-inspector"))
        let canvas = inspector.canvas
        canvas.addGuide(InspectorGuide(axis: .vertical, position: 80))
        canvas.addGuide(InspectorGuide(axis: .horizontal, position: 92))
        canvas.addMeasurement(PixelMeasurement(start: NSPoint(x: 80, y: 20), end: NSPoint(x: 400, y: 20), scale: 1), name: "Button width")
        canvas.addMeasurement(PixelMeasurement(start: NSPoint(x: 410, y: 46), end: NSPoint(x: 410, y: 92), scale: 1), name: "Button height")
        canvas.addMeasurement(PixelMeasurement(start: NSPoint(x: 300, y: 92), end: NSPoint(x: 300, y: 108), scale: 1), name: "Field to button")
        inspector.showWindow(nil)
        inspector.setMagnificationForTesting(2)
        inspector.window?.contentView?.layoutSubtreeIfNeeded()
        let hover = canvas.convert(NSPoint(x: 124.5, y: 60.5), to: nil)
        canvas.mouseMoved(with: mouseEvent(.mouseMoved, hover.x, hover.y, window: inspector.window!))
        return inspector
    }
    for (suffix, name) in appearances {
        let inspector = open("Login design")
        inspector.window?.appearance = NSAppearance(named: name)
        try snapshot(inspector, name: "it3-tool-inspector-guides-\(suffix)")
        inspector.setOverlay(loginDesign(width: 420, height: 320).cropping(to: CGRect(x: 0, y: 6, width: 420, height: 314)))
        try snapshot(inspector, name: "it3-tool-inspector-compare-\(suffix)")
        if let content = inspector.window?.contentView {
            let clipped = clippedLabels(in: content)
            note(clipped.isEmpty, "inspector labels fit (\(suffix)) \(clipped)")
        }
        inspector.close()
    }
    for code in ["ja", "zh-Hant"] {
        try withLanguage(code) {
            let inspector = open("Login design")
            try snapshot(inspector, name: "it3-tool-inspector-guides-\(code)")
            // The long Japanese hint truncated the color readout of the status bar to "#07C1…".
            if let content = inspector.window?.contentView {
                let clipped = clippedLabels(in: content)
                check(!clipped.contains { $0.hasPrefix("#") || $0.hasPrefix("X ") }, "the \(code) status bar readouts aren't cut \(clipped)")
            }
            inspector.setOverlay(loginDesign())
            try snapshot(inspector, name: "it3-tool-inspector-compare-\(code)")
            inspector.close()
        }
    }
}

// MARK: - Step recorder HUD

private func runRecorderVisualChecks() throws {
    let guide = tutorialFixtureGuide()
    for code in ["en", "ja", "zh-Hant"] {
        try withLanguage(code) {
            let hud = StepRecorderHUD()
            hud.update(elapsed: 42, steps: 5, paused: false, saving: 0)
            try snapshot(window: hud.capsule, name: "it3-tool-recorder-recording-\(code)")
            hud.update(elapsed: 3, steps: 1, paused: false, saving: 0)
            try snapshot(window: hud.capsule, name: "it3-tool-recorder-one-\(code)")
            hud.update(elapsed: 118, steps: 37, paused: true, saving: 0)
            try snapshot(window: hud.capsule, name: "it3-tool-recorder-paused-\(code)")
            hud.update(elapsed: 1_260, steps: StepRecorder.maxSteps, paused: true, saving: 0, full: true)
            try snapshot(window: hud.capsule, name: "it3-tool-recorder-full-\(code)")
            hud.update(elapsed: 120, steps: 37, paused: false, saving: 3, finishing: true)
            try snapshot(window: hud.capsule, name: "it3-tool-recorder-saving-\(code)")
            hud.showStep(number: 5, title: guide.steps[4].title, source: "Safari", thumbnail: try guide.steps[4].render(number: 5))
            try snapshot(window: hud.card, name: "it3-tool-recorder-step-\(code)")
            let clipped = clippedLabels(in: hud.card.contentView!) + clippedLabels(in: hud.capsule.contentView!)
            note(clipped.isEmpty, "recorder HUD text fits in \(code) \(clipped)")
            hud.showHint(appending: false)
            try snapshot(window: hud.card, name: "it3-tool-recorder-hint-\(code)")
            hud.hide()
        }
    }
    // The HUD is dark on a light desktop too.
    let hud = StepRecorderHUD()
    hud.capsule.appearance = NSAppearance(named: .aqua)
    hud.card.appearance = NSAppearance(named: .aqua)
    hud.update(elapsed: 42, steps: 5, paused: false, saving: 0)
    try snapshot(window: hud.capsule, name: "it3-tool-recorder-recording-light")
    hud.showStep(number: 5, title: guide.steps[4].title, source: "Safari", thumbnail: try guide.steps[4].render(number: 5))
    try snapshot(window: hud.card, name: "it3-tool-recorder-step-light")
    hud.hide()
    // The click ripple with the step's number, and dashed for a right click. Its layers are rendered
    // directly: a view snapshot leaves out layers added by hand.
    for (suffix, right) in [("click", false), ("right-click", true)] {
        let ripple = ClickRipple.makeWindow(at: NSPoint(x: 400, y: 400), color: guide.markerNSColor, number: 5, rightClick: right, animated: false)
        if let layer = ripple.contentView?.layer {
            try renderLayer(layer, background: NSColor(hex: 0xF3F4F3), name: "it3-tool-recorder-ripple-\(suffix)")
        }
        ripple.close()
    }
}

/// Writes a layer tree at 2× over `background`, for views drawn by layers rather than `draw(_:)`.
private func renderLayer(_ layer: CALayer, background: NSColor, name: String) throws {
    let scale: CGFloat = 2
    let size = layer.bounds.size
    guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    context.setFillColor(background.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
    context.scaleBy(x: scale, y: scale)
    layer.render(in: context)
    guard let image = context.makeImage() else { return }
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: TestEnv.output.appendingPathComponent(name + ".png"))
}

// MARK: - Tutorial editor

private func runTutorialVisualChecks() throws {
    func exportSnapshot(_ guide: TutorialDocument, name: String, appearance: NSAppearance.Name?) throws {
        let export = TutorialExportViewController(guide: guide)
        let backing = TutorialPaneView(fill: Theme.card)
        backing.addSubview(export.view)
        export.view.translatesAutoresizingMaskIntoConstraints = false
        export.view.pinEdges(to: backing)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance.map { NSAppearance(named: $0)! }
        window.contentView = backing
        window.setContentSize(backing.fittingSize)
        try snapshot(window: window, name: name)
        let clipped = clippedLabels(in: backing) + clippedButtons(in: backing)
        note(clipped.isEmpty, "\(name): export text fits \(clipped)")
        window.close()
    }
    func open(_ guide: TutorialDocument) -> TutorialEditorWindow {
        let editor = TutorialEditorWindow(guide: guide)
        editor.saveDirectory = TestEnv.temporary.appendingPathComponent("visual-guides", isDirectory: true)
        editor.window?.setContentSize(NSSize(width: 1120, height: 720))
        return editor
    }
    func checkFits(_ editor: TutorialEditorWindow, _ name: String) {
        guard let content = editor.window?.contentView else { return }
        let labels = clippedLabels(in: content), buttons = clippedButtons(in: content)
        note(labels.isEmpty && buttons.isEmpty, "\(name): tutorial editor text fits \(labels) \(buttons)")
        // The step position was squeezed to nothing between Previous and Next at the minimum width in Japanese.
        let position = content.allSubviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.hasSuffix(" / 7") }
        check(position != nil && !labels.contains(position!.stringValue), "\(name): the step position is shown whole")
    }
    var empty = TutorialDocument()
    empty.title = "New guide"
    for (suffix, name) in appearances {
        let editor = open(tutorialFixtureGuide())
        editor.window?.appearance = NSAppearance(named: name)
        editor.select(4)
        try snapshot(editor, name: "it3-tool-tutorial-steps-\(suffix)")
        checkFits(editor, "steps \(suffix)")
        editor.window?.close()
        // A ⌘-click step and a right-click step, as recorded.
        var clicks = tutorialFixtureGuide()
        clicks.steps[1].modifiers = "⌘"; clicks.steps[1].title = "⌘-click “Members”"
        clicks.steps[2].isRightClick = true; clicks.steps[2].title = "Right-click the row in Safari"
        let modified = open(clicks)
        modified.window?.appearance = NSAppearance(named: name)
        modified.select(1)
        try snapshot(modified, name: "it3-tool-tutorial-modifier-\(suffix)")
        modified.select(2)
        try snapshot(modified, name: "it3-tool-tutorial-right-click-\(suffix)")
        modified.window?.close()
        let blank = open(empty)
        blank.window?.appearance = NSAppearance(named: name)
        try snapshot(blank, name: "it3-tool-tutorial-empty-\(suffix)")
        blank.window?.close()
        try exportSnapshot(tutorialFixtureGuide(), name: "it3-tool-tutorial-export-\(suffix)", appearance: name)
    }
    // The export output: the first PDF page, one step per page and two per page, in English and Japanese.
    func pdfSnapshot(_ guide: TutorialDocument, options: TutorialExportOptions, name: String) throws {
        let url = TestEnv.temporary.appendingPathComponent(name + ".pdf")
        try guide.exportPDF(to: url, options: options)
        guard let page = PDFDocument(url: url)?.page(at: 0) else { check(false, "\(name): the PDF has a first page"); return }
        let bounds = page.bounds(for: .mediaBox)
        let image = page.thumbnail(of: NSSize(width: bounds.width * 1.5, height: bounds.height * 1.5), for: .mediaBox)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        try NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])!.write(to: TestEnv.output.appendingPathComponent(name + ".png"))
    }
    var pdfOptions = TutorialExportOptions()
    pdfOptions.footer = true
    var pdfGuide = tutorialFixtureGuide()
    pdfGuide.steps = Array(pdfGuide.steps[3...])
    try pdfSnapshot(pdfGuide, options: pdfOptions, name: "it3-tool-tutorial-pdf-page")
    pdfOptions.onePerPage = false
    try pdfSnapshot(pdfGuide, options: pdfOptions, name: "it3-tool-tutorial-pdf-two-up")
    try withLanguage("ja") {
        var options = TutorialExportOptions()
        options.footer = true
        var guide = tutorialFixtureGuide()
        guide.title = "新しいメンバーのアカウントを設定する"
        guide.steps = Array(guide.steps[4...])
        guide.steps[0].title = "「新規アカウント」をクリック"
        guide.steps[0].note = "メンバー一覧の右上にある「新規アカウント」をクリックしてフォームを開きます。"
        try pdfSnapshot(guide, options: options, name: "it3-tool-tutorial-pdf-page-ja")
    }
    for code in ["ja", "zh-Hant"] {
        try withLanguage(code) {
            let editor = open(tutorialFixtureGuide())
            editor.select(4)
            try snapshot(editor, name: "it3-tool-tutorial-steps-\(code)")
            checkFits(editor, "steps \(code)")
            editor.window?.setContentSize(editor.window!.minSize)
            editor.window?.contentView?.layoutSubtreeIfNeeded()
            try snapshot(editor, name: "it3-tool-tutorial-min-\(code)")
            checkFits(editor, "min \(code)")
            editor.window?.close()
            let blank = open(empty)
            try snapshot(blank, name: "it3-tool-tutorial-empty-\(code)")
            blank.window?.close()
            try exportSnapshot(tutorialFixtureGuide(), name: "it3-tool-tutorial-export-\(code)", appearance: nil)
        }
    }
}

// MARK: - Shared components and background hand-offs

/// Spins the main run loop, which delivers background results, until `condition` holds.
@discardableResult
private func waitFor(timeout: TimeInterval = 30, _ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() {
        if Date() > deadline { return false }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    return true
}

/// The color of `view` at `point` (in its coordinates), converted from the cache's actual profile to sRGB.
private func pixel(of view: NSView, at point: NSPoint) -> NSColor? {
    guard let bitmap = renderedTestBitmap(of: view), let image = bitmap.cgImage, let raster = TestRaster(image) else { return nil }
    let scale = CGFloat(raster.width) / max(view.bounds.width, 1)
    let y = view.isFlipped ? point.y : view.bounds.height - point.y
    return raster.colorAt(x: Int(point.x * scale), y: min(raster.height - 1, Int(y * scale)))
}

private func contrastWithWhite(_ color: NSColor) -> CGFloat {
    func linear(_ c: CGFloat) -> CGFloat { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    let luminance = 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
    return 1.05 / (luminance + 0.05)
}

private func runComponentAndHandoffChecks() throws {
    check(Format.bytes(0).contains("0") && !Format.bytes(0).localizedCaseInsensitiveContains("zero"), "an empty history reads 0 bytes, not Zero KB")

    // The danger border shows on a white card, the info blue keeps white text readable, and a button lines up
    // with a label in a first-baseline row.
    for (suffix, name) in appearances {
        let label = makeLabel("Recent Captures", size: 13, weight: .semibold)
        let danger = ENButton("Close", style: .danger, size: .small)
        let info = ENButton("Open in Browser", style: .info, size: .small, symbol: "safari")
        let row = NSStackView.horizontal([label, Spacer(), danger, info], spacing: 8, alignment: .firstBaseline)
        let backing = CardView(fill: Theme.card, border: nil, radius: 0)
        backing.addSubview(row)
        row.pinEdges(to: backing, insets: NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 50), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: name)
        window.contentView = backing
        backing.layoutSubtreeIfNeeded()
        try snapshot(window: window, name: "it2-tool-buttons-\(suffix)")
        check(abs(label.frame.midY - danger.frame.midY) <= 2, "a button lines up with its label in a first-baseline row (\(suffix))")
        if let fill = pixel(of: info, at: NSPoint(x: 4, y: info.bounds.midY)) {
            check(contrastWithWhite(fill) >= 4.5, "white text on the info button has enough contrast (\(suffix)): \(fill)")
        } else {
            check(false, "the info button draws")
        }
        if suffix == "light" {
            let edge = (0..<3).compactMap { pixel(of: danger, at: NSPoint(x: CGFloat($0) * 0.5, y: danger.bounds.midY))?.perceivedBrightness }.min() ?? 1
            check(edge < 0.85, "the danger button's border shows on a white card: \(edge)")
        }
        window.close()
    }

    // A large history capture first shows its small thumbnail in the quick overlay; the sharp preview is decoded
    // in the background. Copy reads the history PNG, in the background for a large capture, and confirms as before.
    let store = TestEnv.store("visual-handoff")
    let document = try editorDocument()
    try store.save(document)
    let threshold = CaptureWork.backgroundPixelThreshold
    CaptureWork.backgroundPixelThreshold = 100_000
    defer { CaptureWork.backgroundPixelThreshold = threshold }
    let panel = QuickCapturePanel(store: store, settings: isolatedSettings("handoff"))
    panel.present(document, copied: false)
    let placeholder = panel.previewSizesForTesting.first ?? .zero
    check(placeholder.width > 0 && max(placeholder.width, placeholder.height) <= 480, "a large capture's quick preview starts from its history thumbnail")
    check(waitFor { (panel.previewSizesForTesting.first?.width ?? 0) > 480 }, "the sharp quick preview arrives from the background")
    NSPasteboard.general.clearContents()
    Toast.lastMessageForTesting = nil
    panel.setHoveredForTesting(true)
    panel.window?.contentView?.descendant("quick.copy", as: NSButton.self)?.performClick(nil)
    check(waitFor { Toast.lastMessageForTesting == L("Copied") }, "Copy in the quick overlay confirms once the image is on the clipboard")
    check(NSPasteboard.general.data(forType: .png) == (try? Data(contentsOf: store.imageURL(document.id))), "Copy in the quick overlay copies the history PNG")
    panel.closeAll()
    check(waitFor { CaptureWork.pendingCount == 0 }, "no capture work is left after the quick overlay checks")
    NoticeCenter.shared.dismissAll()
    Toast.hide()
}
