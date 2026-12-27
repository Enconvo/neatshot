import Cocoa

/// Drag beside Copy in the editor: the finished image as a file another app takes.
func runEditorDragChecks() throws {
    try runDragFileChecks()
    try runDragHandleChecks()
}

/// A solid red box over the middle of the fixture, so a dragged image shows whether it has the annotations.
private func redBox() -> AnnotationItem {
    AnnotationItem(tool: .rectangle, color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), size: .medium,
                   startPoint: NSPoint(x: 120, y: 70), endPoint: NSPoint(x: 180, y: 130), fill: .solid)
}

private func isRed(_ color: NSColor?) -> Bool {
    guard let color = color?.usingColorSpace(.sRGB) else { return false }
    return color.redComponent > 0.85 && color.greenComponent < 0.15 && color.blueComponent < 0.15
}

private func runDragFileChecks() throws {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-editor-drag-" + UUID().uuidString)!)
    settings.filenameTemplate = "{title} {size} {counter}"
    settings.compressesImages = false
    var document = try TestEnv.document(title: "Dragged", annotations: [redBox()])
    document.sourceApp = "Fixture"

    let file = EditorDragFile { CaptureActions.dragFileJob(document, settings: settings) }
    let url = file.url()
    let expected = FileNaming.name(template: settings.filenameTemplate, date: document.createdAt, app: "Fixture", title: "Dragged",
                                   size: document.exportPixelSize)
    check(url?.lastPathComponent == expected + ".png" && !expected.contains("{counter}") && expected.hasPrefix("Dragged 600x400"),
          "a dragged file is named with the file-name template, without {counter} (\(url?.lastPathComponent ?? "none"))")
    check(url.map { $0.path.hasPrefix(QuickDrag.folder.path + "/" + document.id.uuidString + "/") } == true,
          "it's written where the quick overlay's drags are, so it expires with them")
    let image = url.flatMap { NSBitmapImageRep(data: (try? Data(contentsOf: $0)) ?? Data()) }?.cgImage
    let raster = image.flatMap(TestRaster.init)
    check(raster?.width == 600 && raster?.height == 400 && isRed(raster?.colorAt(x: 300, y: 200)) && !isRed(raster?.colorAt(x: 40, y: 40)),
          "the file is the rendered image, with the annotations, at full size")

    // Another format in Settings › Saving: the drag follows it, as Export Image does.
    settings.imageFormat = .jpeg
    let jpeg = EditorDragFile { CaptureActions.dragFileJob(document, settings: settings) }.url()
    check(jpeg?.pathExtension == "jpg" && jpeg.flatMap { NSBitmapImageRep(data: (try? Data(contentsOf: $0)) ?? Data()) }?.pixelsWide == 600,
          "with JPEG chosen, the dragged file is a JPEG")

    // The receiving app asks for the URL at the drop; it gets it once the file is written. A file not started yet
    // (labels still landing) starts then.
    let job = CaptureActions.dragFileJob(document, settings: settings)
    let slow = EditorDragFile { { Thread.sleep(forTimeInterval: 0.3); return try job() } }
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("ENShotTests-drag-" + UUID().uuidString))
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.writeObjects([slow.pasteboardItem])
    let started = Date()
    let read = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    check(read?.count == 1 && read?.first == slow.url() && read.map { FileManager.default.fileExists(atPath: $0[0].path) } == true
          && Date().timeIntervalSince(started) >= 0.25, "the drop gets the file's URL once it's written, not before")

    let failing = EditorDragFile { { throw CaptureError.imageUnavailable } }
    let empty = NSPasteboard(name: NSPasteboard.Name("ENShotTests-drag-" + UUID().uuidString))
    defer { empty.releaseGlobally() }
    empty.clearContents()
    empty.writeObjects([failing.pasteboardItem])
    let nothing = empty.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]
    check(failing.url() == nil && (nothing ?? []).isEmpty, "a file that couldn't be made gives the drop nothing")
}

private func runDragHandleChecks() throws {
    let controller = ProjectEditorController(document: try TestEnv.document(title: "Drag handle", annotations: [redBox()]))
    let canvas = controller.canvas, window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    window.layoutIfNeeded()
    defer { window.orderOut(nil) }
    let handle = controller.dragHandle
    let button = window.contentView?.descendant("editor.drag", as: ENButton.self)
    let copy = window.contentView?.descendant("editor.copy")
    let row = handle.superview as? NSStackView
    let place = row?.arrangedSubviews.firstIndex(of: handle)
    check(button === handle.button && place != nil && row?.arrangedSubviews.firstIndex { $0 === copy } == place.map { $0 + 1 }
          && button?.isHiddenOrHasHiddenAncestor == false, "Drag sits just before Copy in the title bar")
    check(button?.accessibilityLabel() == L("Drag") && button?.accessibilityHelp() == L("Drag the image into another app")
          && button?.toolTip == L("Drag the image into another app"), "Drag is named and explained for VoiceOver, with a tooltip")
    if let parent = handle.superview, let outer = parent.superview {
        let middle = outer.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), from: handle)
        check(parent.hitTest(middle) === handle && !handle.mouseDownCanMoveWindow,
              "the handle takes the mouse, not the button inside it, and dragging it doesn't move the window")
    }

    // A press finishes the text being typed, and starts the file; a click without a drag says what Drag is for.
    canvas.beginText(in: NSRect(x: 20, y: 150, width: 120, height: 30))
    (window.firstResponder as? NSTextView)?.insertText("Typed", replacementRange: NSRange(location: NSNotFound, length: 0))
    let local = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
    Toast.lastMessageForTesting = nil
    handle.mouseDown(with: mouseEvent(.leftMouseDown, local.x, local.y, window: window))
    check(!canvas.isEditingText && canvas.document.annotations.contains { $0.text == "Typed" } && handle.file != nil,
          "pressing Drag finishes the typing and starts writing the file")
    handle.mouseUp(with: mouseEvent(.leftMouseUp, local.x, local.y, window: window))
    check(Toast.lastMessageForTesting == L("Drag the image into another app"), "a click without a drag says what Drag is for")
    let raster = handle.file?.url().flatMap { NSBitmapImageRep(data: (try? Data(contentsOf: $0)) ?? Data()) }?.cgImage.flatMap(TestRaster.init)
    check(isRed(raster?.colorAt(x: 300, y: 200)), "the file has the annotations")

    // A spoken label still being transcribed: the file waits for it, as Copy does.
    var landed: (() -> Void)?
    handle.waitForLabels = { go in landed = go; return true }
    handle.mouseDown(with: mouseEvent(.leftMouseDown, local.x, local.y, window: window))
    handle.mouseUp(with: mouseEvent(.leftMouseUp, local.x, local.y, window: window))
    let label = AnnotationItem(tool: .rectangle, color: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), size: .medium,
                               startPoint: NSPoint(x: 20, y: 20), endPoint: NSPoint(x: 60, y: 60), fill: .solid)
    canvas.addAnnotation(label, actionName: L("Text"))
    landed?()
    let waited = handle.file?.url().flatMap { NSBitmapImageRep(data: (try? Data(contentsOf: $0)) ?? Data()) }?.cgImage.flatMap(TestRaster.init)
    let blue = waited?.colorAt(x: 80, y: 400 - 80)?.usingColorSpace(.sRGB)
    check(landed != nil && blue.map { $0.blueComponent > 0.85 && $0.redComponent < 0.15 } == true,
          "while a label is being transcribed, the dragged file waits for it and has it")
    handle.waitForLabels = nil

    // The image under the pointer: what the canvas shows, small, without the selection.
    canvas.select(canvas.document.annotations.first?.id)
    let preview = canvas.exportPreview()
    let pixels = preview?.representations.first.map { max($0.pixelsWide, $0.pixelsHigh) } ?? 0
    check(preview != nil && pixels > 0 && pixels <= 880 && canvas.selectionOverlayForTesting.isHidden == false,
          "the drag shows a small picture of the image, and the selection stays shown on the canvas (\(pixels) px)")
    let sharesDocument: Bool = { if case .document = controller.shareItem { return true }; return false }()
    check(sharesDocument, "Share sends the document as it is when its capture isn't saved in history")
    // Saved and unchanged, it sends the capture in history (here a store of its own), whose live link is copied again;
    // after an edit, the document as it is.
    let history = TestEnv.store("editor-share-item")
    var savedHere = false
    controller.save(to: history) { savedHere = $0 }
    let deadline = Date(timeIntervalSinceNow: 10)
    while !savedHere && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    let sharesCapture: Bool = { if case .capture(let id) = controller.shareItem { return id == canvas.document.id }; return false }()
    check(savedHere && sharesCapture, "saved and unchanged, Share sends the capture in history, so a live link is copied again")
    canvas.addAnnotation(AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 10, y: 10), endPoint: NSPoint(x: 40, y: 40)),
                         actionName: L("Rectangle"))
    let sharesEdit: Bool = { if case .document = controller.shareItem { return true }; return false }()
    check(sharesEdit, "after an edit, Share sends the document as it is")
    try snapshot(controller, name: "editor-drag-handle")
}
