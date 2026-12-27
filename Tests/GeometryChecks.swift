import Cocoa

/// Rotate, flip, Resize…, Image Size, crop shapes and the crop's guides in the editor.
func runGeometryChecks() throws {
    try runGeometryModelChecks()
    try runGeometryEditorChecks()
    try runResizeModelChecks()
    runResizeChoiceChecks()
    try runResizeEditorChecks()
    try runCropGuideChecks()
}

/// 120×80 points at 2×: white, red in the top-left corner (40×20 pixels), blue in the bottom-right one.
private func cornerFixture() -> CGImage {
    let context = CGContext(data: nil, width: 240, height: 160, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 140, width: 40, height: 20))
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); context.fill(CGRect(x: 200, y: 0, width: 40, height: 20))
    return context.makeImage()!
}

private func cornerAnnotations() -> [AnnotationItem] {
    var arrow = AnnotationItem(tool: .arrow, color: .red, size: .medium, startPoint: NSPoint(x: 20, y: 20), endPoint: NSPoint(x: 90, y: 30), arrowStyle: .curved)
    arrow.curve = 0.4
    return [
        AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 10, y: 50), endPoint: NSPoint(x: 40, y: 70)),
        AnnotationItem(tool: .text, color: .red, size: .medium, startPoint: NSPoint(x: 60, y: 10), text: "Upright", textWidth: 50),
        arrow,
        AnnotationItem(tool: .step, color: .red, size: .medium, startPoint: NSPoint(x: 100, y: 60), stepNumber: 1),
        AnnotationItem(tool: .brush, color: .red, size: .medium, points: [NSPoint(x: 5, y: 5), NSPoint(x: 15, y: 25)])
    ]
}

private func turned(_ document: CaptureDocument, _ turns: [ImageTurn]) throws -> CaptureDocument {
    var result = document
    for turn in turns {
        let image = result.basePixels!
        let made = CaptureDocument.turnedPixels(image, turn)!
        result.apply(turn, pixels: made.pixels, png: made.png)
    }
    try result.validate()
    return result
}

private func samePoint(_ a: NSPoint, _ b: NSPoint, _ tolerance: CGFloat = 0.01) -> Bool { abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance }

private func sameGeometry(_ a: [AnnotationItem], _ b: [AnnotationItem]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { x, y in
        x.id == y.id && samePoint(x.startPoint, y.startPoint) && samePoint(x.endPoint, y.endPoint) && x.points.count == y.points.count
            && zip(x.points, y.points).allSatisfy { samePoint($0, $1) } && x.curve == y.curve && x.textWidth == y.textWidth
    }
}

private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (Int, Int, Int) {
    let color = TestRaster(image)!.colorAt(x: x, y: y)!
    return (Int((color.redComponent * 255).rounded()), Int((color.greenComponent * 255).rounded()), Int((color.blueComponent * 255).rounded()))
}

private func runGeometryModelChecks() throws {
    var document = try CaptureDocument(image: cornerFixture(), logicalSize: NSSize(width: 120, height: 80), annotations: cornerAnnotations(), title: "Turns")
    document.crop = CGRect(x: 5, y: 5, width: 60, height: 40)
    let original = TestRaster(document.baseCGImage!)!

    // A right turn: the size swaps, the top-left corner goes to the top right, everything placed moves with it.
    let right = try turned(document, [.right])
    let rightPixels = right.baseCGImage!
    check(right.logicalSize == NSSize(width: 80, height: 120) && rightPixels.width == 160 && rightPixels.height == 240,
          "turning right swaps the image's width and height")
    check(pixel(rightPixels, 159, 0) == (255, 0, 0) && pixel(rightPixels, 0, 239) == (0, 0, 255) && pixel(rightPixels, 0, 0) == (255, 255, 255),
          "turning right moves the top-left corner to the top right, pixel for pixel")
    check(right.annotations[0].boundingRect == NSRect(x: 50, y: 80, width: 20, height: 30), "a rectangle turns with the image")
    let box = NSRect(origin: document.annotations[1].startPoint, size: document.annotations[1].textSize)
    let turnedBox = NSRect(origin: right.annotations[1].startPoint, size: right.annotations[1].textSize)
    check(samePoint(NSPoint(x: turnedBox.midX, y: turnedBox.midY), ImageTurn.right.map(NSPoint(x: box.midX, y: box.midY), in: document.logicalSize))
          && turnedBox.size == box.size && right.annotations[1].textWidth == 50, "text stays upright, centered where it was")
    check(right.annotations[2].curve == 0.4 && samePoint(right.annotations[2].endPoint, NSPoint(x: 30, y: 30)), "an arrow turns and keeps its bend")
    check(samePoint(right.annotations[3].startPoint, NSPoint(x: 60, y: 20)) && samePoint(right.annotations[4].points[1], NSPoint(x: 25, y: 105)),
          "steps and strokes turn with the image")
    check(right.crop == CGRect(x: 5, y: 55, width: 40, height: 60), "the crop turns with the image")
    let rendered = try right.renderedCGImage()
    check(rendered.width == 80 && rendered.height == 120, "a turned capture exports its turned crop at 2×")

    // A mirror image bends arrows the other way; flipping twice gives it all back.
    let flipped = try turned(document, [.horizontal])
    check(flipped.logicalSize == document.logicalSize && pixel(flipped.baseCGImage!, 239, 0) == (255, 0, 0) && flipped.annotations[2].curve == -0.4
          && flipped.crop == CGRect(x: 55, y: 5, width: 60, height: 40), "flipping mirrors the pixels, the crop and the arrows' bends")
    let upside = try turned(document, [.vertical])
    check(pixel(upside.baseCGImage!, 0, 159) == (255, 0, 0) && upside.annotations[0].boundingRect == NSRect(x: 10, y: 10, width: 30, height: 20),
          "flipping vertically mirrors top and bottom")

    // Lossless: four turns, a turn back or two flips give the same pixels and places.
    for (name, turns) in [("four right turns", [ImageTurn.right, .right, .right, .right]), ("a left and a right turn", [.left, .right]),
                          ("two horizontal flips", [.horizontal, .horizontal]), ("two vertical flips", [.vertical, .vertical])] {
        let back = try turned(document, turns)
        let raster = TestRaster(back.baseCGImage!)!
        let samePixels = (0..<160).allSatisfy { y in stride(from: 0, to: 240, by: 3).allSatisfy { raster.colorAt(x: $0, y: y) == original.colorAt(x: $0, y: y) } }
        check(back.logicalSize == document.logicalSize && samePixels && sameGeometry(back.annotations, document.annotations) && back.crop == document.crop,
              "\(name) give back the same capture")
    }

    // Image Size: the export's pixels, after the background; saved with the project.
    var resized = document
    resized.crop = nil
    resized.outputScale = 0.5
    check(resized.exportPixelSize == NSSize(width: 120, height: 80) && resized.exportLogicalSize == NSSize(width: 120, height: 80),
          "Image Size halves the export's pixels, not its points")
    let small = try resized.renderedCGImage()
    check(small.width == 120 && small.height == 80, "the export is resized to the chosen size")
    resized.beautify = BeautifyStyle(ratio: .square, padding: 20, cornerRadius: 0, shadow: 0)
    let squared = try resized.renderedCGImage()
    check(squared.width == Int(resized.exportPixelSize.width) && squared.width == squared.height && squared.width == 160,
          "Image Size applies to the background too")
    let encoded = try JSONEncoder().encode(resized)
    let reopened = try JSONDecoder().decode(CaptureDocument.self, from: encoded)
    check(reopened.outputScale == 0.5, "Image Size is saved with the project")
    let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(document)) as! [String: Any]
    check(plain["outputScale"] == nil, "a capture at its own size saves no Image Size")
    for bad in [0.0, 3, -1] {
        var json = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        json["outputScale"] = bad
        let opened = try? JSONDecoder().decode(CaptureDocument.self, from: JSONSerialization.data(withJSONObject: json))
        check((try? opened?.validate()) == nil, "a project with an Image Size of \(bad) isn't opened")
    }
}

private func runGeometryEditorChecks() throws {
    let document = try CaptureDocument(image: cornerFixture(), logicalSize: NSSize(width: 120, height: 80), annotations: cornerAnnotations(), title: "Turns")
    let controller = ProjectEditorController(document: document)
    let canvas = controller.canvas
    let window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    controller.selectInspector(.annotate)
    window.layoutIfNeeded()
    let content = window.contentView!

    // ⌘R and ⌘L turn the image, each one undo step.
    canvas.keyDown(with: keyEvent("r", code: 15, window: window, modifiers: .command))
    check(canvas.document.logicalSize == NSSize(width: 80, height: 120) && canvas.frame.size == NSSize(width: 80, height: 120)
          && canvas.document.annotations[0].boundingRect == NSRect(x: 50, y: 80, width: 20, height: 30), "⌘R turns the image right in the editor")
    check(canvas.undoManager?.undoActionName == ImageTurn.right.title, "the turn is named for Undo")
    canvas.undo()
    check(canvas.document.logicalSize == document.logicalSize && canvas.document.basePNG == document.basePNG && canvas.frame.size == document.logicalSize
          && sameGeometry(canvas.document.annotations, document.annotations), "undo turns the image back")
    canvas.redo()
    check(canvas.document.logicalSize == NSSize(width: 80, height: 120), "redo turns it again")
    canvas.keyDown(with: keyEvent("l", code: 37, window: window, modifiers: .command))
    check(canvas.document.logicalSize == document.logicalSize && sameGeometry(canvas.document.annotations, document.annotations),
          "⌘L turns it back left")
    let raster = TestRaster(try canvas.document.renderedCGImage())!
    check(raster.width == 240 && raster.colorAt(x: 120, y: 80) != nil, "the editor exports the image after turning")

    // Crop mode shows the crop's shape, the turns and the size, named for VoiceOver.
    canvas.isCropping = true
    window.layoutIfNeeded()
    let ratio = content.descendant("editor.crop.ratio", as: NSPopUpButton.self)!
    check(!ratio.isHiddenOrHasHiddenAncestor && ratio.numberOfItems == CropRatio.allCases.count && ratio.accessibilityLabel() == L("Aspect Ratio"),
          "crop mode offers aspect ratios")
    let flip = content.descendant("editor.crop.flipHorizontal", as: NSButton.self)!
    check(flip.accessibilityLabel() == L("Flip Horizontal") && content.descendant("editor.crop.rotateRight", as: NSButton.self)?.accessibilityLabel() == L("Rotate Right %@", "⌘R"),
          "the turn buttons are named for VoiceOver")
    flip.performClick(nil)
    check(pixel(canvas.document.baseCGImage!, 239, 0) == (255, 0, 0) && canvas.document.annotations[2].curve == -0.4, "Flip Horizontal mirrors the image")
    canvas.undo()
    check(canvas.document.basePNG == document.basePNG, "a flip is undone")

    // A square crop: the largest centered square, kept while a corner is dragged.
    ratio.selectItem(at: CropRatio.allCases.firstIndex(of: .square)!)
    ratio.sendAction(ratio.action, to: ratio.target)
    check(canvas.cropRatio == .square && canvas.document.crop == CGRect(x: 20, y: 0, width: 80, height: 80), "choosing 1:1 crops to a centered square")
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
        let local = canvas.convert(NSPoint(x: x, y: y), to: nil)
        let event = mouseEvent(type, local.x, local.y, window: window)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }
    mouse(.leftMouseDown, 100, 80); mouse(.leftMouseDragged, 90, 60); mouse(.leftMouseUp, 90, 60)
    let square = canvas.document.crop
    check(square.map { abs($0.width - $0.height) <= 1 && abs($0.minX - 20) < 1 && abs($0.minY) < 1 && $0.width < 80 } == true,
          "dragging a corner keeps the crop square (\(square.map { "\($0)" } ?? "none"))")
    mouse(.leftMouseDown, 5, 75); mouse(.leftMouseDragged, 60, 60); mouse(.leftMouseDragged, 110, 70); mouse(.leftMouseUp, 110, 70)
    let drawn = canvas.document.crop
    check(drawn.map { abs($0.width - $0.height) <= 1 && $0.minX >= 0 && $0.maxX <= 120 && $0.minY >= 0 && $0.maxY <= 80 } == true,
          "a new crop is drawn square, inside the image (\(drawn.map { "\($0)" } ?? "none"))")
    canvas.setCropRatio(.wide)
    check(canvas.document.crop.map { abs($0.width / $0.height - 16.0 / 9.0) < 0.05 } == true, "a 16:9 crop fits inside the current crop")
    canvas.setCropRatio(.free)
    canvas.setCrop(nil)

    // Image Size from its menu, with the size it gives.
    let sizes = content.descendant("editor.crop.size", as: NSPopUpButton.self)!
    let half = sizes.itemArray.firstIndex { $0.title == "50%" }!
    sizes.selectItem(at: half)
    sizes.sendAction(sizes.action, to: sizes.target)
    check(canvas.document.outputScale == 0.5 && canvas.document.exportPixelSize == NSSize(width: 120, height: 80)
          && content.descendant("editor.crop.sizeValue", as: NSTextField.self)?.stringValue == Format.pixels(NSSize(width: 120, height: 80)) + " px",
          "choosing 50% halves the export and shows its size")
    check(sizes.accessibilityLabel() == L("Image Size") && sizes.itemArray.last?.title == L("Custom Width…"), "the size menu offers a width of one's own")
    try snapshot(controller, name: "editor-crop-tools")
    canvas.undo()
    check(canvas.document.outputScale == nil, "Image Size is undone")
    canvas.isCropping = false
    window.layoutIfNeeded()
    check(content.descendant("editor.crop.ratio", as: NSPopUpButton.self)?.isHiddenOrHasHiddenAncestor == true, "the crop tools hide with crop mode")
    window.close()
}

private func near(_ a: (Int, Int, Int), _ b: (Int, Int, Int), _ tolerance: Int = 12) -> Bool {
    abs(a.0 - b.0) <= tolerance && abs(a.1 - b.1) <= tolerance && abs(a.2 - b.2) <= tolerance
}

private func buttons(in view: NSView) -> [NSButton] { view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? buttons(in: $0) } }

private func resized(_ document: CaptureDocument, to size: CGSize) throws -> CaptureDocument {
    var result = document
    let image = result.basePixels!
    let made = CaptureDocument.resizedPixels(image, to: size)!
    result.resize(from: CGSize(width: image.width, height: image.height), to: made.pixels, png: made.png)
    try result.validate()
    return result
}

/// Resize…: the pixels resampled, the points they cover scaled with them, so a capture keeps its pixels per point.
private func runResizeModelChecks() throws {
    var document = try CaptureDocument(image: cornerFixture(), logicalSize: NSSize(width: 120, height: 80), annotations: cornerAnnotations(), title: "Resize")
    document.crop = CGRect(x: 5, y: 5, width: 60, height: 40)

    let half = try resized(document, to: CGSize(width: 120, height: 80))
    let pixels = half.baseCGImage!
    check(half.logicalSize == NSSize(width: 60, height: 40) && pixels.width == 120 && pixels.height == 80 && half.scale == 2,
          "resizing to 50% halves the pixels and the points, keeping 2 pixels a point")
    check(near(pixel(pixels, 5, 5), (255, 0, 0)) && near(pixel(pixels, 114, 74), (0, 0, 255)) && near(pixel(pixels, 60, 40), (255, 255, 255)),
          "the resampled image keeps its corners where they were")
    check(half.annotations[0].boundingRect == NSRect(x: 5, y: 25, width: 15, height: 10), "a rectangle shrinks with the image")
    check(samePoint(half.annotations[2].endPoint, NSPoint(x: 45, y: 15)) && half.annotations[2].curve == 0.4
          && samePoint(half.annotations[3].startPoint, NSPoint(x: 50, y: 30)) && samePoint(half.annotations[4].points[1], NSPoint(x: 7.5, y: 12.5)),
          "arrows, steps and strokes move with the image, an arrow keeping its bend")
    let text = document.annotations[1], small = half.annotations[1]
    check(small.textWidth == AnnotationItem.minimumTextWidth && samePoint(NSPoint(x: small.startPoint.x, y: small.startPoint.y + small.textSize.height),
                                                                         NSPoint(x: 30, y: (text.startPoint.y + text.textSize.height) / 2)),
          "text keeps its top-left corner's place and wraps no narrower than text can")
    check(half.crop == CGRect(x: 2.5, y: 2.5, width: 30, height: 20), "the crop shrinks with the image")
    let rendered = try half.renderedCGImage()
    check(rendered.width == 60 && rendered.height == 40, "a resized capture exports its crop at the new size")

    // Proportions not kept: each axis scales on its own.
    let wide = try resized(document, to: CGSize(width: 480, height: 160))
    check(wide.logicalSize == NSSize(width: 240, height: 80) && wide.annotations[0].boundingRect == NSRect(x: 20, y: 50, width: 60, height: 20)
          && wide.crop == CGRect(x: 10, y: 5, width: 120, height: 40), "a wider image stretches the annotations and the crop sideways only")

    let image = document.basePixels!
    for (name, size) in [("wider than 60000 pixels", CGSize(width: 70_000, height: 10)), ("a pixel wide", CGSize(width: 1, height: 100)),
                         ("more pixels than a capture may have", CGSize(width: 20_000, height: 20_000))] {
        check(CaptureDocument.resizedPixels(image, to: size) == nil, "an image isn't resized to one \(name)")
    }
}

/// Resize…'s fields: a percentage, or a width and a height that keep the proportions unless told not to.
private func runResizeChoiceChecks() {
    var choice = ResizeChoice(original: CGSize(width: 240, height: 160), pixelsPerPoint: 2)
    check(choice.size == CGSize(width: 240, height: 160) && choice.percent == 100 && !choice.isValid,
          "Resize… starts at the image's own size, which isn't a change")
    choice.setPercent(50)
    check(choice.size == CGSize(width: 120, height: 80) && choice.percent == 50 && choice.isValid, "50% halves both sides")
    choice.setWidth(60)
    check(choice.size == CGSize(width: 60, height: 40) && choice.percent == 25, "a width keeps the proportions")
    choice.setHeight(80)
    check(choice.size == CGSize(width: 120, height: 80), "so does a height")
    choice.keepsProportions = false
    choice.setWidth(300)
    check(choice.size == CGSize(width: 300, height: 80) && choice.percent == nil && choice.isValid, "without Keep Proportions a width changes only the width")
    choice.keepsProportions = true
    check(choice.size == CGSize(width: 300, height: 200) && choice.percent == 125, "turning Keep Proportions back on fits the height to the width")
    choice.setWidth(3)
    check(choice.size == CGSize(width: 3, height: 2) && !choice.isValid, "a side shorter than two points isn't taken")
    choice.setPercent(5000)
    check(choice.size == CGSize(width: 12_000, height: 8_000) && choice.isValid, "a large size within the limit is taken")
    choice.setPercent(5200)
    check(!choice.isValid, "a size of more pixels than a capture may have isn't taken")

    let fields = ResizeFields(original: CGSize(width: 240, height: 160), pixelsPerPoint: 2)
    var changes = 0
    fields.onChange = { changes += 1 }
    func type(_ text: String, in field: NSTextField) {
        field.stringValue = text
        fields.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    }
    func shown() -> String { [fields.percentField, fields.widthField, fields.heightField].map(\.stringValue).joined(separator: " ") }
    check(shown() == "100 240 160" && fields.keepBox.state == .on && fields.percentField.accessibilityLabel() == L("Percentage")
          && fields.widthField.accessibilityLabel() == L("Width") && fields.heightField.accessibilityLabel() == L("Height"),
          "the fields start at the image's size, named for VoiceOver (\(shown()))")
    type("50", in: fields.percentField)
    check(shown() == "50 120 80" && changes == 1, "a percentage fills in the width and the height (\(shown()))")
    type("80", in: fields.widthField)
    check(shown() == "33.3 80 53" && changes == 2, "a width fills in the height and the percentage (\(shown()))")
    fields.keepBox.state = .off
    fields.keepBox.sendAction(fields.keepBox.action, to: fields.keepBox.target)
    type("100", in: fields.heightField)
    check(shown() == " 80 100" && fields.choice.isValid, "without Keep Proportions a height is only a height, and there is no one percentage (\(shown()))")
    type("abc", in: fields.widthField)
    check(fields.choice.size == CGSize(width: 80, height: 100) && fields.heightField.stringValue == "100", "what isn't a number changes nothing")
    fields.keepBox.state = .on
    fields.keepBox.sendAction(fields.keepBox.action, to: fields.keepBox.target)
    check(shown() == "33.3 80 53", "Keep Proportions fits the height to the width again (\(shown()))")
}

private func runResizeEditorChecks() throws {
    let document = try CaptureDocument(image: cornerFixture(), logicalSize: NSSize(width: 120, height: 80), annotations: cornerAnnotations(), title: "Resize")
    let controller = ProjectEditorController(document: document)
    let canvas = controller.canvas
    let window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    canvas.isCropping = true
    window.layoutIfNeeded()
    let content = window.contentView!

    // Resize… in crop mode asks for the size in a sheet.
    let button = content.descendant("editor.crop.resize", as: NSButton.self)!
    check(!button.isHiddenOrHasHiddenAncestor && button.accessibilityLabel() == L("Resize…") && canvas.pixelSize == CGSize(width: 240, height: 160),
          "crop mode offers Resize…, named for VoiceOver")
    button.performClick(nil)
    let sheet = window.attachedSheet
    let percent = sheet?.contentView?.descendant("editor.resize.percent", as: NSTextField.self)
    let take = sheet.flatMap { buttons(in: $0.contentView!).first { $0.title == L("Resize") } }
    check(percent?.stringValue == "100" && take?.isEnabled == false, "Resize… asks for a size, starting at the image's own, which it can't take")
    if let sheet, let percent {
        percent.stringValue = "50"
        percent.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: percent))
        check(sheet.contentView?.descendant("editor.resize.width", as: NSTextField.self)?.stringValue == "120" && take?.isEnabled == true,
              "typing 50% gives half the width, which can be taken")
        // Light, so its labels show on the snapshot's clear background.
        sheet.appearance = NSAppearance(named: .aqua)
        let rendered = renderedTestBitmap(of: sheet.contentView!)
        check(rendered != nil, "editor-resize-sheet: snapshot contains rendered pixels")
        try rendered?.representation(using: .png, properties: [:])?.write(to: TestEnv.output.appendingPathComponent("editor-resize-sheet.png"))
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
    }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    check(window.attachedSheet == nil && canvas.document.logicalSize == NSSize(width: 60, height: 40) && canvas.pixelSize == CGSize(width: 120, height: 80)
          && canvas.frame.size == NSSize(width: 60, height: 40) && canvas.document.annotations[0].boundingRect == NSRect(x: 5, y: 25, width: 15, height: 10),
          "Resize… resamples the image and its annotations in the editor")
    check(canvas.undoManager?.undoActionName == L("Resize"), "the resize is named for Undo")
    canvas.undo()
    check(canvas.document.basePNG == document.basePNG && canvas.document.logicalSize == document.logicalSize && canvas.pixelSize == CGSize(width: 240, height: 160)
          && sameGeometry(canvas.document.annotations, document.annotations), "undo gives back the image at its own size")
    canvas.redo()
    check(canvas.document.logicalSize == NSSize(width: 60, height: 40), "redo resizes it again")
    canvas.undo()

    // A large image is resampled in the background; it lands as one undo step all the same.
    let threshold = CaptureWork.backgroundPixelThreshold
    CaptureWork.backgroundPixelThreshold = 0
    defer { CaptureWork.backgroundPixelThreshold = threshold }
    canvas.resize(to: CGSize(width: 480, height: 160))
    let waited = canvas.document.logicalSize == document.logicalSize
    let deadline = Date(timeIntervalSinceNow: 5)
    while CaptureWork.pendingCount > 0 && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    check(waited && canvas.document.logicalSize == NSSize(width: 240, height: 80)
          && canvas.document.annotations[0].boundingRect == NSRect(x: 20, y: 50, width: 60, height: 20),
          "a resize in the background lands when it's done")
    canvas.undo()
    check(canvas.document.basePNG == document.basePNG, "the background resize is undone in one step")
    canvas.isCropping = false
    window.close()
}

/// A crop's corners, sides and moves catch on the image's edges and center lines when they come within a few points.
private func runCropGuideChecks() throws {
    let document = try CaptureDocument(image: testImage(width: 600, height: 400), logicalSize: NSSize(width: 600, height: 400), title: "Guides")
    let controller = ProjectEditorController(document: document)
    let canvas = controller.canvas
    let window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    canvas.isCropping = true
    window.layoutIfNeeded()
    let magnification = canvas.enclosingScrollView?.magnification ?? 1
    // Two screen points from a guide catch, twenty don't.
    let close = 2 / magnification, far = 20 / magnification
    func drag(_ points: [NSPoint]) {
        for (index, point) in points.enumerated() {
            let local = canvas.convert(point, to: nil)
            let type: NSEvent.EventType = index == 0 ? .leftMouseDown : index == points.count - 1 ? .leftMouseUp : .leftMouseDragged
            let event = mouseEvent(type, local.x, local.y, window: window)
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
    }
    let ending = NSPoint(x: 300 + close, y: 400 - close)
    drag([NSPoint(x: 100, y: 100), NSPoint(x: 200, y: 300), ending, ending])
    check(canvas.document.crop == CGRect(x: 100, y: 100, width: 200, height: 300),
          "a new crop's corner catches on the center line and the top edge (\(canvas.document.crop.map { "\($0)" } ?? "none"), ×\(magnification))")
    canvas.setCrop(nil)
    let loose = NSPoint(x: 300 + far, y: 400 - far)
    drag([NSPoint(x: 100, y: 100), NSPoint(x: 200, y: 300), loose, loose])
    check(canvas.document.crop == CGRect(x: 100, y: 100, width: 200 + far, height: 300 - far).integral, "a corner further off stays where it's dropped")
    canvas.setCrop(nil)
    let third = NSPoint(x: 400 - close, y: 400 - close)
    drag([NSPoint(x: 50, y: 50), NSPoint(x: 300, y: 300), third, third])
    check(canvas.document.crop == CGRect(x: 50, y: 50, width: 350, height: 350),
          "a corner catches on the image's thirds too (\(canvas.document.crop.map { "\($0)" } ?? "none"))")

    // Moving the crop: its middle catches on the image's center.
    canvas.setCrop(CGRect(x: 100, y: 100, width: 100, height: 100))
    let start = NSPoint(x: 150, y: 150)
    let moved = NSPoint(x: 150 + 150 - close, y: 150 + 50 + close)
    drag([start, NSPoint(x: 200, y: 180), moved, moved])
    check(canvas.document.crop == CGRect(x: 250, y: 150, width: 100, height: 100),
          "a moved crop centers on the image when it comes close (\(canvas.document.crop.map { "\($0)" } ?? "none"))")
    check(canvas.undoManager?.undoActionName == L("Crop"), "a caught crop is still one undo step")

    // An annotation's edges are guides too; the guide caught is drawn across the image; ⌘ skips the guides.
    canvas.isCropping = false
    canvas.addAnnotation(AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 440, y: 60),
                                        endPoint: NSPoint(x: 520, y: 140)), actionName: L("Rectangle"))
    let shape = canvas.document.annotations.last!.hitBounds
    canvas.isCropping = true
    canvas.setCrop(nil)
    func press(_ points: [NSPoint], _ modifiers: NSEvent.ModifierFlags) {
        for (index, point) in points.enumerated() {
            let local = canvas.convert(point, to: nil)
            let event = mouseEvent(index == 0 ? .leftMouseDown : .leftMouseDragged, local.x, local.y, window: window, modifiers: modifiers)
            if index == 0 { canvas.mouseDown(with: event) } else { canvas.mouseDragged(with: event) }
        }
    }
    func release(_ point: NSPoint, _ modifiers: NSEvent.ModifierFlags) {
        let local = canvas.convert(point, to: nil)
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, local.x, local.y, window: window, modifiers: modifiers))
    }
    let nearShape = NSPoint(x: shape.minX + close, y: 330)
    press([NSPoint(x: 560, y: 20), NSPoint(x: 500, y: 200), nearShape], [])
    let caught = canvas.caughtGuidesForTesting
    // Above the crop, on the dimmed image: a dashed yellow line at the edge, gone once the mouse is up.
    let shownCaught = renderedTestBitmap(of: canvas)
    release(nearShape, [])
    let shownAfter = renderedTestBitmap(of: canvas)
    var guideColor = false
    if let shownCaught, let shownAfter, shownCaught.pixelsWide == shownAfter.pixelsWide {
        let sx = CGFloat(shownCaught.pixelsWide) / canvas.bounds.width, sy = CGFloat(shownCaught.pixelsHigh) / canvas.bounds.height
        guideColor = (0..<30).contains { step in
            (-1...1).contains { dx in
                let x = Int((shape.minX * sx).rounded()) + dx, y = Int(((canvas.bounds.height - 355 - CGFloat(step)) * sy).rounded())
                guard let caught = shownCaught.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      let after = shownAfter.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return caught.redComponent - after.redComponent > 0.12 && caught.redComponent > caught.blueComponent + 0.2
            }
        }
    }
    check(canvas.document.crop.map { abs($0.minX - shape.minX) < 0.01 && $0.maxX == 560 } == true,
          "a crop's side catches on an annotation's edge, so the crop ends just outside it (\(canvas.document.crop.map { "\($0)" } ?? "none"), edge \(shape.minX))")
    check(caught.x == shape.minX && caught.y == nil, "the caught guide is the annotation's edge, across only the axis it catches (\(caught))")
    check(guideColor, "the guide is drawn across the image while the crop is caught on it")
    check(canvas.caughtGuidesForTesting.x == nil && canvas.caughtGuidesForTesting.y == nil, "the guide goes when the mouse is released")
    canvas.setCrop(nil)
    press([NSPoint(x: 560, y: 20), NSPoint(x: 500, y: 200), nearShape], .command)
    check(canvas.caughtGuidesForTesting.x == nil, "with ⌘ held, nothing is caught")
    release(nearShape, .command)
    check(canvas.document.crop.map { abs($0.minX - (shape.minX + close)) < 0.51 } == true,
          "with ⌘ held, the crop's side stays where the pointer is (\(canvas.document.crop.map { "\($0)" } ?? "none"))")
    canvas.setCrop(nil)
    canvas.isCropping = false
    window.close()
}
