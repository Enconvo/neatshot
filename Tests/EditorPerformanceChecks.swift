import Cocoa

/// The screenshot editor with a 5K capture: opening it, moving and resizing an annotation (with and without a
/// background), Beautify's background, padding and ratio, and undo. A sample is the change and the repaint it causes
/// (the window's own display, so only what changed is drawn), on the main thread. Timings go to
/// build/tests/editor-performance.json and the log's TIMING lines.
func runEditorPerformanceChecks() throws {
    let width = 5120, height = 2880
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .none
    context.draw(testImage(width: 1280, height: 720), in: CGRect(x: 0, y: 0, width: width, height: height))
    let document = try CaptureDocument(image: context.makeImage()!, logicalSize: NSSize(width: 2560, height: 1440), title: "5K capture")

    var samples: [String: [Double]] = [:], repaints: [String: [Double]] = [:], draws: [String: Int] = [:]
    func elapsed(since start: CFAbsoluteTime) -> Double { (CFAbsoluteTimeGetCurrent() - start) * 1000 }
    // The parts of opening: the canvas alone, then a whole editor, twice (the first in a process loads what every
    // editor shares).
    var started = CFAbsoluteTimeGetCurrent()
    _ = ProjectCanvasView(document: document)
    samples["open: canvas made"] = [elapsed(since: started)]
    for pass in ["open: editor made (first)", "open: editor made"] {
        let other = try CaptureDocument(image: context.makeImage()!, logicalSize: NSSize(width: 2560, height: 1440), title: "5K capture")
        started = CFAbsoluteTimeGetCurrent()
        let made = ProjectEditorController(document: other)
        samples[pass] = [elapsed(since: started)]
        print("NOTE: \(pass): " + ProjectEditorController.openPartsForTesting.map { String(format: "%@ %.1f ms", $0.part, $0.ms) }.joined(separator: ", "))
        made.window?.orderOut(nil)
    }
    let opened = CFAbsoluteTimeGetCurrent()
    let editor = ProjectEditorController(document: document)
    let canvas = editor.canvas, window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    defer { window.orderOut(nil) }
    /// Lets Core Animation ask for what's waiting to be drawn.
    func settle() {
        window.displayIfNeeded()
        CATransaction.flush()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.004))
    }
    /// `action`, then the repaint it causes: the canvas's own drawing, timed inside `draw(_:)` (the run loop turn that
    /// lets Core Animation ask for it isn't counted).
    func measure(_ name: String, _ action: () -> Void) {
        autoreleasepool {
            let drawn = canvas.drawsForTesting
            let start = CFAbsoluteTimeGetCurrent()
            action()
            let acted = elapsed(since: start)
            let laidOut = CFAbsoluteTimeGetCurrent()
            window.displayIfNeeded()
            canvas.displayIfNeeded()
            let displayed = elapsed(since: laidOut), drawnInDisplay = canvas.drawSecondsForTesting
            settle()
            let painted = displayed + (canvas.drawSecondsForTesting - drawnInDisplay) * 1000
            samples[name, default: []].append(acted + painted)
            repaints[name, default: []].append(painted)
            draws[name, default: 0] += canvas.drawsForTesting - drawn
        }
    }
    measure("open: first paint") {
        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()
        editor.zoomToFit()
    }
    let deadline = Date(timeIntervalSinceNow: 10)
    while !canvas.isPreviewReadyForDiagnostics && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002)) }
    samples["open: picture ready"] = [elapsed(since: opened)]
    measure("open: ready paint") {}
    check(canvas.isPreviewReadyForDiagnostics, "the 5K editor prepares its picture")

    func windowPoint(_ point: NSPoint) -> NSPoint { canvas.convert(canvas.viewRect(forDocument: NSRect(origin: point, size: .zero)).origin, to: nil) }
    func send(_ type: NSEvent.EventType, _ point: NSPoint) {
        let local = windowPoint(point)
        let event = mouseEvent(type, local.x, local.y, window: window)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }
    let box = AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 1000, y: 600), endPoint: NSPoint(x: 1400, y: 900))
    let arrow = AnnotationItem(tool: .arrow, color: .blue, size: .medium, startPoint: NSPoint(x: 300, y: 300), endPoint: NSPoint(x: 700, y: 500))
    canvas.addAnnotation(arrow, actionName: L("Arrow"))
    canvas.addAnnotation(box, actionName: L("Rectangle"))
    settle()

    /// A move of the box by 30 drag steps, its release, and undo; then a resize by its bottom-right handle.
    func dragAndResize(_ label: String) {
        send(.leftMouseDown, NSPoint(x: 1200, y: 750))
        for step in 1...30 { measure("drag: move" + label) { send(.leftMouseDragged, NSPoint(x: 1200 + CGFloat(step) * 8, y: 750 + CGFloat(step) * 3)) } }
        measure("drag: release" + label) { send(.leftMouseUp, NSPoint(x: 1440, y: 840)) }
        measure("undo: move" + label) { canvas.undo() }
        canvas.select(box.id)
        settle()
        send(.leftMouseDown, NSPoint(x: 1400, y: 600))
        for step in 1...30 { measure("drag: resize" + label) { send(.leftMouseDragged, NSPoint(x: 1400 + CGFloat(step) * 6, y: 600 - CGFloat(step) * 4)) } }
        measure("drag: release" + label) { send(.leftMouseUp, NSPoint(x: 1580, y: 480)) }
        measure("undo: resize" + label) { canvas.undo() }
        canvas.select(nil)
        settle()
    }
    dragAndResize("")

    editor.selectInspector(.beautify)
    settle()
    var style = BeautifyStyle.presets[0].style
    var backgrounds: [BeautifyStyle] = []
    for change in 0..<6 {
        var next = style
        switch change {
        case 0: next.background = "#1F2120"
        case 1: next.background = "#FDE2C8"; next.gradientEnd = "#F7B4C6"
        case 2: next.wallpaper = .aurora
        case 3: next.wallpaper = .lagoon
        case 4: next.wallpaper = nil; next.gradientEnd = nil; next.background = "#FFFFFF"
        default: next.background = "#D7EBDF"
        }
        backgrounds.append(next)
    }
    for next in backgrounds { measure("beautify: background") { canvas.setBeautify(next) } }
    style = backgrounds.last!
    for step in 1...12 {
        style.padding = CGFloat(40 + step * 6)
        let next = style
        measure("beautify: padding slider") { canvas.setBeautify(next, continuous: true) }
    }
    canvas.endContinuousChange()
    for ratio in BeautifyRatio.allCases + [.auto] {
        style.ratio = ratio
        let next = style
        measure("beautify: ratio") { canvas.setBeautify(next) }
    }
    measure("undo: beautify") { canvas.undo() }
    measure("undo: beautify") { canvas.undo() }
    canvas.redo(); canvas.redo()
    style.wallpaper = .aurora
    let wallpaper = style
    canvas.setBeautify(wallpaper)
    editor.selectInspector(.annotate)
    // The background makes the canvas larger: fit it again, so the box is in view and its drags repaint.
    editor.zoomToFit()
    settle()
    dragAndResize(" (background on)")

    let results = samples.mapValues { values -> [String: Any] in
        let sorted = values.sorted()
        return ["medianMS": sorted[sorted.count / 2], "maxMS": sorted.last!, "samplesMS": values]
    }
    try JSONSerialization.data(withJSONObject: ["host": ProcessInfo.processInfo.hostName, "timings": results, "repaintsMS": repaints,
                                                "draws": draws], options: [.prettyPrinted, .sortedKeys])
        .write(to: TestEnv.output.appendingPathComponent("editor-performance.json"), options: .atomic)
    for name in samples.keys.sorted() {
        let values = samples[name]!.sorted(), painted = (repaints[name] ?? [0]).sorted()
        print(String(format: "TIMING: %@ median %.1f ms, max %.1f ms (repaint median %.1f ms, %d draws)", name, values[values.count / 2],
                     values.last!, painted[painted.count / 2], draws[name] ?? 0))
    }
    for (name, values) in samples where draws[name] == 0 && name.hasPrefix("drag") {
        check(false, "\(name) repaints the canvas (\(values.count) samples)")
    }
    try runInspectorPartChecks()
}

/// The inspector's rows for other tools, a selection and crop mode are made the first time they're shown (made and laid
/// out hidden, they were most of an editor's opening), each in its place whatever the order.
private func runInspectorPartChecks() throws {
    let box = AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 30, y: 40), endPoint: NSPoint(x: 180, y: 120))
    let editor = ProjectEditorController(document: try TestEnv.document(title: "Inspector parts", annotations: [box]))
    let canvas = editor.canvas, window = editor.window!
    defer { window.orderOut(nil) }
    let content = window.contentView!
    check(content.descendant("editor.style.size") != nil
          && ["editor.style.fill", "editor.style.arrow", "editor.style.textStyle", "editor.duplicate", "editor.crop.ratio"].allSatisfy { content.descendant($0) == nil },
          "a new editor makes only the inspector rows it shows")
    // From the last to the first.
    canvas.isCropping = true
    canvas.isCropping = false
    canvas.select(box.id)
    for tool in [AnnotationTool.highlighter, .spotlight, .mosaic, .step, .text, .arrow, .rectangle] { canvas.tool = tool }
    window.layoutIfNeeded()
    guard let pane = content.descendant("editor.pane.annotate"), let section = pane.subviews.first as? NSStackView else {
        check(false, "the annotate pane starts with its style rows")
        return
    }
    /// Where the row holding `id` is in the style's stack.
    func place(_ id: String) -> Int? {
        var view = content.descendant(id)
        while let current = view, current.superview !== section { view = current.superview }
        return view.flatMap { section.arrangedSubviews.firstIndex(of: $0) }
    }
    let places = ["editor.style.size", "editor.style.fontSize", "editor.style.fill", "editor.style.arrow", "editor.style.textStyle", "editor.style.step",
                  "editor.style.mosaic", "editor.style.spotlight", "editor.style.snapToText", "editor.duplicate", "editor.crop.ratio"].map(place)
    check(places.allSatisfy { $0 != nil } && zip(places, places.dropFirst()).allSatisfy { $0! < $1! },
          "rows made out of order take their places below the size (\(places.map { $0.map(String.init) ?? "none" }.joined(separator: " ")))")
    let fill = content.descendant("editor.style.fill", as: NSSegmentedControl.self)
    check(fill?.isHiddenOrHasHiddenAncestor == false && content.descendant("editor.style.arrow")?.isHiddenOrHasHiddenAncestor == true
          && content.descendant("editor.crop.ratio")?.isHiddenOrHasHiddenAncestor == true,
          "only the rectangle's rows show once it's chosen again")
    if let fill, let row = place("editor.style.fill").map({ section.arrangedSubviews[$0] }) {
        let frame = row.convert(row.bounds, to: section)
        check(abs(frame.width - (section.bounds.width - 32)) < 0.5 && fill.frame.width >= frame.width - 0.5,
              "a row made later is as wide as the others (\(Int(frame.width)) of \(Int(section.bounds.width)))")
    }
    canvas.isCropping = true
    window.layoutIfNeeded()
    let ratio = content.descendant("editor.crop.ratio", as: NSPopUpButton.self)
    check(ratio?.isHiddenOrHasHiddenAncestor == false && ratio?.numberOfItems == CropRatio.allCases.count
          && content.descendant("editor.crop.sizeValue", as: NSTextField.self)?.stringValue.hasSuffix(" px") == true,
          "crop mode's rows, made earlier, are filled in when shown again")
}
