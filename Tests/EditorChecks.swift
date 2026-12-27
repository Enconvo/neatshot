import Cocoa

/// Project editor: selection, moving, styling, undo and the editor window.
func runEditorChecks() throws {
    let rectangle = AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 30, y: 40), endPoint: NSPoint(x: 180, y: 120))
    let reopened = try TestEnv.document(title: "Editor", annotations: [rectangle])
    let editor = ProjectCanvasView(document: reopened)
    let window = NSWindow(contentRect: editor.bounds, styleMask: [], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = editor
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
        let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        if type == .leftMouseDown { editor.mouseDown(with: event) }
        else if type == .leftMouseDragged { editor.mouseDragged(with: event) } else { editor.mouseUp(with: event) }
    }
    mouse(.leftMouseDown, 60, 60); mouse(.leftMouseDragged, 80, 90); mouse(.leftMouseUp, 80, 90)
    check(editor.document.annotations[0].startPoint == NSPoint(x: 50, y: 70), "reopened project annotations can be moved")
    editor.undoManager?.undo()
    check(editor.document.annotations[0].startPoint == rectangle.startPoint, "moving an annotation can be undone")
    editor.undoManager?.redo()
    check(editor.document.annotations[0].startPoint == NSPoint(x: 50, y: 70), "moving an annotation can be redone")
    mouse(.leftMouseDown, 80, 90); mouse(.leftMouseUp, 80, 90)
    editor.changeStyle(color: .blue)
    check(editor.document.annotations[0].color == .blue, "selected annotations can be recolored")
    editor.deleteSelection()
    check(editor.document.annotations.isEmpty, "selected annotations can be deleted")
    editor.undoManager?.undo()
    check(editor.document.annotations.count == 1, "deleting an annotation can be undone")
    mouse(.leftMouseDown, 80, 90); mouse(.leftMouseUp, 80, 90)
    let previousColor = editor.document.annotations[0].color
    editor.tool = .arrow
    editor.changeStyle(color: .green)
    check(editor.selectedID == nil && editor.document.annotations[0].color == previousColor, "choosing a drawing tool protects the previous annotation from style changes")

    // Corner handles resize the selected shape; the opposite corner stays put.
    editor.tool = nil
    mouse(.leftMouseDown, 100, 100); mouse(.leftMouseUp, 100, 100)
    let selectedRect = editor.document.annotations[0].boundingRect
    mouse(.leftMouseDown, selectedRect.maxX, selectedRect.minY)
    mouse(.leftMouseDragged, selectedRect.maxX + 20, selectedRect.minY - 10)
    mouse(.leftMouseUp, selectedRect.maxX + 20, selectedRect.minY - 10)
    check(editor.document.annotations[0].boundingRect == NSRect(x: selectedRect.minX, y: selectedRect.minY - 10, width: selectedRect.width + 20, height: selectedRect.height + 10),
          "dragging a corner handle resizes the selected shape")
    editor.undoManager?.undo()
    check(editor.document.annotations[0].boundingRect == selectedRect, "resizing can be undone")
    window.close()

    try runEditorCropAndBeautifyChecks()
    try runEditorTextChecks()
    try runEditorLayerChecks()
    try runEditorInteractionChecks()
    try runEditorDocumentChecks()
    try runEditorWindowChecks()
    try runEditorPendingSaveChecks()
    try runEditorMotionChecks()
}

/// Motion and repaint cost in the editor: selecting and switching tools repaint none of the image, a drag repaints
/// around the annotation, zooming repaints once, and the first frame of a large capture already shows it.
private func runEditorMotionChecks() throws {
    defer { RecordingMotion.reduceMotionForTesting = nil }
    func settle(_ view: NSView) {
        view.displayIfNeeded()
        CATransaction.flush()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        view.displayIfNeeded()
    }

    // Selection handles are an overlay; dragging repaints only around the annotation.
    do {
        let canvas = ProjectCanvasView(document: try TestEnv.document(title: "Motion"))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: canvas.bounds.width, height: canvas.bounds.height),
                              styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = canvas
        window.orderFront(nil)
        defer { window.close() }
        settle(canvas)
        let item = canvas.document.annotations[0]
        let draws = canvas.drawsForTesting
        canvas.select(item.id)
        settle(canvas)
        let overlay = canvas.selectionOverlayForTesting
        check(canvas.drawsForTesting == draws && !overlay.isHidden && overlay.frame.contains(item.boundingRect.insetBy(dx: -2, dy: -2)),
              "selecting an annotation shows its handles without repainting the image (\(draws) → \(canvas.drawsForTesting))")
        check(overlay.layer != nil, "the selection handles are drawn in a layer of their own")

        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
            let event = mouseEvent(type, x, y, window: window)
            if type == .leftMouseDown { canvas.mouseDown(with: event) }
            else if type == .leftMouseDragged { canvas.mouseDragged(with: event) } else { canvas.mouseUp(with: event) }
        }
        let start = overlay.frame.origin
        let area = canvas.bounds.width * canvas.bounds.height
        mouse(.leftMouseDown, 100, 80)
        var steps: [(draws: Int, area: CGFloat)] = []
        for step in 1...4 {
            let before = canvas.drawsForTesting
            canvas.drawnAreaForTesting = 0
            mouse(.leftMouseDragged, 100 + CGFloat(step) * 6, 80)
            settle(canvas)
            steps.append((canvas.drawsForTesting - before, canvas.drawnAreaForTesting))
        }
        mouse(.leftMouseUp, 124, 80)
        check(steps.allSatisfy { $0.draws <= 1 && $0.area < area * 0.8 }, "each annotation drag step repaints once, around the annotation (\(steps), view \(area))")
        check(abs(overlay.frame.minX - start.x - 24) < 0.5 && abs(overlay.frame.minY - start.y) < 0.5, "the handles move with the dragged annotation")

        settle(canvas)
        let toolDraws = canvas.drawsForTesting
        canvas.tool = .arrow
        settle(canvas)
        check(canvas.drawsForTesting == toolDraws && overlay.isHidden,
              "choosing a tool repaints none of the image and hides the handles (\(toolDraws) → \(canvas.drawsForTesting), hidden \(overlay.isHidden))")
        canvas.tool = nil
    }

    // In the window: zoom repaints once, tabs and tools cross-fade, and toolbar buttons have the bars' motion.
    do {
        let controller = ProjectEditorController(document: try showcaseDocument())
        let window = controller.window!
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFront(nil)
        defer { window.close() }
        let content = window.contentView!
        content.layoutSubtreeIfNeeded()
        settle(content)
        let canvas = controller.canvas
        let draws = canvas.drawsForTesting
        content.descendant("editor.zoom.in", as: NSButton.self)?.performClick(nil)
        settle(content)
        check(canvas.drawsForTesting - draws <= 2, "zooming in repaints the canvas once (\(canvas.drawsForTesting - draws))")

        // The keys zoom as the buttons do, as in Preview and the pins.
        let zoomLevel = content.descendant("editor.zoom.reset", as: NSButton.self)
        func press(_ chars: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = .command) -> String? {
            let handled = window.performKeyEquivalent(with: keyEvent(chars, code: code, window: window, modifiers: modifiers))
            settle(content)
            return handled ? zoomLevel?.title : "not handled"
        }
        let actual = press("0", 29), larger = press("=", 24), plus = press("+", 24, [.command, .shift])
        let smaller = press("-", 27), fitted = press("9", 25)
        let fitLevel = zoomLevel?.title
        content.descendant("editor.zoom.fit", as: NSButton.self)?.performClick(nil)
        settle(content)
        check(actual == "100%" && larger == "125%" && plus == "150%" && smaller == "125%" && fitted == zoomLevel?.title && fitLevel == zoomLevel?.title,
              "⌘0 shows actual size, ⌘= and ⌘+ zoom in, ⌘− zooms out and ⌘9 fits, as Fit does (\([actual, larger, plus, smaller, fitted].map { $0 ?? "nil" }))")
        check(content.descendant("editor.zoom.in", as: NSButton.self)?.toolTip == L("Zoom In (⌘+)")
              && zoomLevel?.toolTip == L("Actual Size (⌘0)"), "the zoom buttons' tips say their keys")

        let arrow = content.descendant("editor.tool.arrow", as: SymbolButton.self)!
        check(arrow.animatesStates && arrow.layer != nil, "editor tool buttons have the recording bar's motion")
        arrow.performClick(nil)
        check(arrow.isSelectedState && arrow.layer?.animation(forKey: "transition") != nil, "choosing a tool cross-fades its button")
        arrow.setHoveringForTesting(true)
        check(arrow.isHoveringForTesting && arrow.layer?.animation(forKey: "transition") != nil, "hovering a tool button cross-fades it")
        arrow.setHoveringForTesting(false)
        RecordingMotion.reduceMotionForTesting = false
        animatePressScale(arrow, pressed: true)
        check(!CATransform3DIsIdentity(arrow.layer?.transform ?? CATransform3DIdentity), "a pressed tool button scales down")
        animatePressScale(arrow, pressed: false)
        RecordingMotion.reduceMotionForTesting = true
        animatePressScale(arrow, pressed: true)
        check(CATransform3DIsIdentity(arrow.layer?.transform ?? CATransform3DIdentity), "with Reduce Motion a pressed tool button doesn't scale")
        animatePressScale(arrow, pressed: false)
        RecordingMotion.reduceMotionForTesting = nil

        let inspector = content.descendant("editor.pane.annotate")!.superview!
        inspector.layer?.removeAllAnimations()
        controller.selectInspector(.info)
        check(inspector.layer?.animation(forKey: "transition") != nil, "switching inspector tabs cross-fades the panes")
        let tab = content.descendant("editor.tab.info", as: EditorTabButton.self)
        check(tab?.isChosen == true && tab?.layer?.animation(forKey: "transition") != nil, "the chosen tab's underline cross-fades")
        inspector.layer?.removeAllAnimations()
        controller.selectInspector(.info)
        check(inspector.layer?.animation(forKey: "transition") == nil, "choosing the tab already shown doesn't fade")
        controller.selectInspector(.annotate)
    }

    // A large capture shows its already decoded pixels in the first frame, before its display image is ready.
    do {
        let width = 2_400, height = 1_400
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor(hex: 0x2F6FDB).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = context.makeImage()!
        let document = try CaptureDocument(image: image, logicalSize: NSSize(width: width / 2, height: height / 2), annotations: [], title: "Large")
        EncodedPixels.keep(image, encodedAs: document.basePNG, for: document.id)
        let canvas = ProjectCanvasView(document: document)
        check(canvas.hasPlaceholderForTesting, "a large capture has a first-frame image while its display image is prepared")
        let first = viewImage(canvas)
        check(close(components(first, x: first.width / 2, y: first.height / 2), 0x2F6FDB, tolerance: 8 / 255),
              "the editor's first frame of a large capture shows the image, not an empty canvas")
        check(waitFor(10) { canvas.isPreviewReadyForDiagnostics } && !canvas.hasPlaceholderForTesting,
              "the first-frame image is released once the display image is ready")
    }
}

/// Runs the main run loop until `condition` holds or `timeout` passes; background saves report on the main queue.
private func waitFor(_ timeout: TimeInterval = 30, _ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() {
        if Date() > deadline { return false }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    return true
}

/// it4: the editor while a large capture's save is written, and ⌘S, ⌘W and the close question meanwhile.
private func runEditorPendingSaveChecks() throws {
    let previousThreshold = CaptureWork.backgroundPixelThreshold
    CaptureWork.backgroundPixelThreshold = 0
    defer { CaptureWork.backgroundPixelThreshold = previousThreshold }
    let store = TestEnv.store("editor-pending-save")
    let document = try TestEnv.document(title: "Pending")
    try store.save(document)

    let editor = ProjectEditorController(document: document)
    let window = editor.window!, content = window.contentView!
    let status = content.descendant("editor.status", as: NSStackView.self)!.arrangedSubviews.compactMap { $0 as? NSTextField }.first!
    let saveButton = content.descendant("editor.save", as: NSButton.self)!
    var saves = 0
    editor.onSaved = { _ in saves += 1 }
    editor.canvas.updateTitle("Pending edit")
    var finished: Bool?
    editor.save(to: store) { finished = $0 }
    check(finished == nil && editor.isDirty && window.isDocumentEdited && status.stringValue == L("Saving…") && !saveButton.isEnabled,
          "while a large capture's changes are written, the editor says Saving… and they still count as unsaved")
    let queued = CaptureWork.pendingCount
    check(window.performKeyEquivalent(with: keyEvent("s", code: 1, window: window, modifiers: .command)) && CaptureWork.pendingCount == queued,
          "⌘S while those changes are written doesn't render and write them again")
    check(waitFor { finished != nil } && finished == true && !editor.isDirty && !window.isDocumentEdited && status.stringValue == L("Saved")
          && saveButton.isEnabled && saves == 1, "once they are written the editor says Saved, and onSaved is called once")

    // "Save" in the close question while an older save is still written: it closes once the newer one is.
    editor.showWindow(nil)
    editor.canvas.updateTitle("First")
    editor.save(to: store)
    editor.canvas.updateTitle("Second")
    check(status.stringValue == L("Unsaved changes") && saveButton.isEnabled, "changes made while a save is written show as unsaved")
    editor.saveAndClose(to: store)
    check(waitFor { window.isVisible == false } && !editor.isDirty && store.entry(document.id)?.title == "Second" && saves == 3,
          "Save in the close question closes the editor once its changes are written, also while an older save was being written")

    // A name still being typed when the window closes is asked about, not dropped.
    CaptureWork.backgroundPixelThreshold = previousThreshold
    let renaming = ProjectEditorController(document: try store.load(document.id))
    renaming.showWindow(nil)
    let renameWindow = renaming.window!
    let title = renameWindow.contentView!.descendant("editor.title", as: NSTextField.self)!
    renameWindow.makeFirstResponder(title)
    if let field = title.currentEditor() as? NSTextView {
        field.selectAll(nil)
        field.insertText("Typed name", replacementRange: NSRange(location: NSNotFound, length: 0))
        check(!renaming.windowShouldClose(renameWindow) && renaming.isDirty && renaming.canvas.document.title == "Typed name"
              && renameWindow.attachedSheet != nil, "closing while a new name is typed asks to save it instead of dropping it")
        if let sheet = renameWindow.attachedSheet { renameWindow.endSheet(sheet, returnCode: .cancel) }
    }
    renaming.close()

    // Deleted from history while open: an editor with nothing unsaved closes; unsaved changes stay, and Save puts them back.
    let clean = ProjectEditorController(document: try store.load(document.id))
    clean.showWindow(nil)
    clean.save(to: store)
    let otherID = try TestEnv.document(title: "Other").id
    NotificationCenter.default.post(name: .captureStoreChanged, object: store, userInfo: ["changedIDs": [otherID]])
    check(clean.window?.isVisible == true, "another capture deleted from history leaves the editor open")
    try store.delete(document.id)
    check(clean.window?.isVisible == false, "an editor whose capture is deleted from history closes")
    try store.save(document)
    let edited = ProjectEditorController(document: try store.load(document.id))
    edited.showWindow(nil)
    edited.save(to: store)
    edited.canvas.updateTitle("Edited before the delete")
    try store.delete(document.id)
    check(edited.window?.isVisible == true && edited.isDirty, "an editor with unsaved changes stays open when its capture is deleted")
    edited.save(to: store)
    check(waitFor { !edited.isDirty } && store.entry(document.id)?.title == "Edited before the delete",
          "saving it puts the capture back in history")
    edited.close()
}

/// A solid-colored capture, so preview and export pixels can be compared exactly.
private func solidDocument(_ hex: UInt32, width: Int = 600, height: Int = 400) throws -> CaptureDocument {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(NSColor(hex: hex).cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try CaptureDocument(image: context.makeImage()!, logicalSize: NSSize(width: width / 2, height: height / 2), annotations: [], title: "Solid")
}

/// sRGB components of a view pixel, `point` in view coordinates (bottom-left origin).
private func viewPixel(_ view: NSView, at point: NSPoint) -> (CGFloat, CGFloat, CGFloat) {
    let width = Int(view.bounds.width), height = Int(view.bounds.height)
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    view.displayIgnoringOpacity(view.bounds, in: NSGraphicsContext(cgContext: context, flipped: false))
    let color = NSColor(hexString: PixelSampler.hex(context.makeImage()!, x: Int(point.x), y: height - 1 - Int(point.y)) ?? "") ?? .black
    return (color.redComponent, color.greenComponent, color.blueComponent)
}

private func close(_ a: (CGFloat, CGFloat, CGFloat), _ hex: UInt32, tolerance: CGFloat = 4 / 255) -> Bool {
    let b = NSColor(hex: hex)
    return abs(a.0 - b.redComponent) <= tolerance && abs(a.1 - b.greenComponent) <= tolerance && abs(a.2 - b.blueComponent) <= tolerance
}

/// The view drawn into a 1x bitmap, optionally only `rect` (as a partial repaint would).
private func viewImage(_ view: NSView, rect: NSRect? = nil) -> CGImage {
    let context = CGContext(data: nil, width: Int(view.bounds.width), height: Int(view.bounds.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    view.displayIgnoringOpacity(rect ?? view.bounds, in: NSGraphicsContext(cgContext: context, flipped: false))
    return context.makeImage()!
}

/// sRGB components of an image pixel counted from the top-left.
private func components(_ image: CGImage, x: Int, y: Int) -> (CGFloat, CGFloat, CGFloat) {
    let color = NSColor(hexString: PixelSampler.hex(image, x: x, y: y) ?? "") ?? .black
    return (color.redComponent, color.greenComponent, color.blueComponent)
}

private func runEditorCropAndBeautifyChecks() throws {
    let canvas = ProjectCanvasView(document: try solidDocument(0x3366CC))
    let window = NSWindow(contentRect: canvas.bounds, styleMask: [], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
        let event = mouseEvent(type, x, y, window: window)
        if type == .leftMouseDown { canvas.mouseDown(with: event) }
        else if type == .leftMouseDragged { canvas.mouseDragged(with: event) } else { canvas.mouseUp(with: event) }
    }

    canvas.isCropping = true
    mouse(.leftMouseDown, 50, 40); mouse(.leftMouseDragged, 150, 90); mouse(.leftMouseDragged, 250, 140); mouse(.leftMouseUp, 250, 140)
    check(canvas.document.crop == CGRect(x: 50, y: 40, width: 200, height: 100), "dragging in crop mode sets the crop rectangle")
    mouse(.leftMouseDown, 150, 90); mouse(.leftMouseDragged, 160, 100); mouse(.leftMouseUp, 160, 100)
    check(canvas.document.crop == CGRect(x: 60, y: 50, width: 200, height: 100), "dragging inside the crop moves it")
    canvas.undoManager?.undo()
    check(canvas.document.crop == CGRect(x: 50, y: 40, width: 200, height: 100), "moving the crop can be undone")
    canvas.undoManager?.undo()
    check(canvas.document.crop == nil, "cropping can be undone back to the full image")
    canvas.undoManager?.redo()
    check(canvas.document.crop == CGRect(x: 50, y: 40, width: 200, height: 100), "cropping can be redone")
    canvas.isCropping = false
    check(canvas.bounds.size == NSSize(width: 200, height: 100), "leaving crop mode shows only the cropped area")
    check(try canvas.document.renderedCGImage().width == 400, "the export uses the edited crop")
    check(canvas.document.baseCGImage!.width == 600, "cropping in the editor keeps the original pixels")

    let style = BeautifyStyle(background: "#D7EBDF", ratio: .square, padding: 20, cornerRadius: 8, shadow: 0.3)
    canvas.setBeautify(style)
    let expected = BeautifyRenderer.canvasSize(content: NSSize(width: 200, height: 100), style: style)
    check(canvas.bounds.size == expected && expected.width == expected.height, "turning on a background grows the canvas to the beautified size")
    let rendered = try canvas.document.renderedCGImage()
    check(rendered.width == rendered.height && NSSize(width: rendered.width, height: rendered.height) == canvas.document.exportPixelSize,
          "beautify changes the rendered size to the chosen ratio")
    let frame = canvas.contentFrameInView
    check(close(viewPixel(canvas, at: NSPoint(x: 3, y: 3)), 0xD7EBDF) && close(viewPixel(canvas, at: NSPoint(x: frame.midX, y: frame.midY)), 0x3366CC),
          "the beautify preview shows the export's background and content")
    let scale = CGFloat(rendered.width) / expected.width
    check(PixelSampler.hex(rendered, x: Int(frame.midX * scale), y: Int((expected.height - frame.midY) * scale)) == "#3366CC",
          "the preview places the content where the export does")
    // NSShadow ignores the CTM: the 2x export used to get half the preview's shadow.
    let below = NSPoint(x: frame.midX, y: frame.minY - 8)
    let exported = components(rendered, x: Int(below.x * scale), y: Int((expected.height - below.y) * scale))
    let previewed = viewPixel(canvas, at: below)
    check(abs(exported.0 - previewed.0) <= 5 / 255 && abs(exported.2 - previewed.2) <= 5 / 255 && previewed.0 < 0.8,
          "the beautify preview's shadow matches the Retina export")
    let odd = BeautifyStyle(ratio: .wide, padding: 31, alignment: 4)
    let oddFrame = BeautifyRenderer.contentFrame(content: NSSize(width: 201, height: 101), canvas: BeautifyRenderer.canvasSize(content: NSSize(width: 201, height: 101), style: odd), style: odd)
    check(oddFrame.minX == oddFrame.minX.rounded() && oddFrame.minY == oddFrame.minY.rounded(), "beautified content sits on whole points, so it isn't resampled")
    canvas.previewsBeautify = false
    check(canvas.bounds.size == NSSize(width: 200, height: 100), "the Original preview hides the background without removing it")
    canvas.previewsBeautify = true
    var wider = style; wider.padding = 60
    canvas.setBeautify(wider, continuous: true)
    wider.padding = 80
    canvas.setBeautify(wider, continuous: true)
    canvas.undoManager?.undo()
    check(canvas.document.beautify == style, "a slider drag is undone in one step")
    canvas.undoManager?.undo()
    check(canvas.document.beautify == nil && canvas.bounds.size == NSSize(width: 200, height: 100), "adding a background can be undone")
    window.close()
}

private func runEditorTextChecks() throws {
    let canvas = ProjectCanvasView(document: try TestEnv.document(title: "Text", annotations: []))
    let window = NSWindow(contentRect: canvas.bounds, styleMask: [], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    func click(_ x: CGFloat, _ y: CGFloat) {
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, x, y, window: window))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, x, y, window: window))
    }
    canvas.tool = .text
    canvas.changeStyle(textStyle: .white)
    click(40, 120)
    check(canvas.isEditingText && canvas.textEditor?.superview === canvas, "the text tool edits inline on the canvas")
    let field = canvas.textEditor!
    field.insertText("Line one", replacementRange: NSRange(location: NSNotFound, length: 0))
    field.insertNewline(nil)
    field.insertText("Line two", replacementRange: NSRange(location: NSNotFound, length: 0))
    check(canvas.isEditingText, "Enter adds a line instead of finishing the text")
    field.cancelOperation(nil)
    let text = canvas.document.annotations.first
    check(!canvas.isEditingText && text?.text == "Line one\nLine two" && text?.textBackground == .white, "Esc commits multi-line text with its background")
    check(canvas.document.annotations.count == 1 && (text?.hitBounds.contains(NSPoint(x: 45, y: 120)) ?? false), "new text starts where it was clicked")
    canvas.undoManager?.undo()
    check(canvas.document.annotations.isEmpty, "adding text is one undo step")
    canvas.undoManager?.redo()
    click(200, 60)
    canvas.textEditor?.insertText("Second", replacementRange: NSRange(location: NSNotFound, length: 0))
    click(220, 160)
    check(!canvas.isEditingText && canvas.document.annotations.map(\.text) == ["Line one\nLine two", "Second"], "clicking elsewhere finishes editing")
    click(250, 30)
    canvas.textEditor?.cancelOperation(nil)
    check(canvas.document.annotations.count == 2, "empty text is discarded")
    let first = canvas.document.annotations[0].id
    canvas.tool = nil
    canvas.editText(first)
    canvas.textEditor?.selectAll(nil)
    canvas.textEditor?.insertText("Edited", replacementRange: NSRange(location: NSNotFound, length: 0))
    canvas.changeStyle(color: Theme.palette[3].color)
    canvas.textEditor?.cancelOperation(nil)
    check(canvas.document.annotations[0].text == "Edited" && canvas.document.annotations[0].color.hexString == Theme.palette[3].color.hexString,
          "existing text can be re-edited and recolored while editing")
    canvas.undoManager?.undo()
    check(canvas.document.annotations[0].text == "Line one\nLine two", "re-editing text can be undone")

    // The text tool edits existing text instead of stacking a new label.
    let existing = canvas.document.annotations[0]
    let count = canvas.document.annotations.count
    canvas.tool = .text
    click(existing.hitBounds.midX, existing.hitBounds.midY)
    check(canvas.isEditingText && canvas.textEditor?.string == existing.text && canvas.document.annotations.count == count,
          "clicking existing text with the text tool edits it")
    canvas.textEditor?.cancelOperation(nil)

    // ⌘Z (the Edit menu's undo: reaches the canvas) undoes typing, not the whole label or earlier steps.
    click(150, 175)
    canvas.textEditor?.insertText("Hello", replacementRange: NSRange(location: NSNotFound, length: 0))
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    canvas.undo(nil)
    check(canvas.isEditingText && canvas.textEditor?.string == "" && canvas.document.annotations.count == count + 1,
          "undo while typing undoes the typing only")
    canvas.textEditor?.cancelOperation(nil)
    check(!canvas.isEditingText && canvas.document.annotations.count == count, "finishing empty text after undo leaves no label")
    window.close()
}

private func runEditorInteractionChecks() throws {
    let canvas = ProjectCanvasView(document: try TestEnv.document(title: "Interaction"))
    let window = NSWindow(contentRect: canvas.bounds, styleMask: [], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = canvas
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
        let event = mouseEvent(type, x, y, window: window)
        if type == .leftMouseDown { canvas.mouseDown(with: event) }
        else if type == .leftMouseDragged { canvas.mouseDragged(with: event) } else { canvas.mouseUp(with: event) }
    }
    canvas.select(canvas.document.annotations[0].id)
    let corner = canvas.document.annotations[0].boundingRect
    mouse(.leftMouseDown, corner.maxX, corner.minY); mouse(.leftMouseUp, corner.maxX, corner.minY)
    check(!canvas.canUndo && canvas.document.annotations[0].boundingRect == corner, "clicking a resize handle without dragging adds no undo step")

    canvas.tool = .brush
    mouse(.leftMouseDown, 20, 20); mouse(.leftMouseDragged, 40, 30); mouse(.leftMouseDragged, 60, 50); mouse(.leftMouseDragged, 80, 40); mouse(.leftMouseUp, 80, 40)
    check(canvas.document.annotations.last?.tool == .brush && canvas.document.annotations.last?.points.count == 4, "pen strokes keep every dragged point")
    canvas.undo()
    check(canvas.document.annotations.count == 1, "a pen stroke is one undo step")

    // Partial repaints (drags on long captures) must draw exactly what a full redraw does.
    var document = try TestEnv.document(title: "Partial", annotations: [])
    document.crop = CGRect(x: 30, y: 20, width: 201, height: 151)
    document.beautify = BeautifyStyle(background: "#FFFFFF", ratio: .square, padding: 24, cornerRadius: 0, shadow: 0)
    let partial = ProjectCanvasView(document: document)
    let partialWindow = NSWindow(contentRect: partial.bounds, styleMask: [], backing: .buffered, defer: false)
    partialWindow.isReleasedWhenClosed = false; partialWindow.contentView = partial
    defer { partialWindow.close() }
    let full = viewImage(partial)
    let content = partial.contentFrameInView
    let probe = NSRect(x: content.midX.rounded() - 6, y: content.midY.rounded() - 6, width: 12, height: 12)
    let piece = viewImage(partial, rect: probe)
    let height = Int(partial.bounds.height)
    let matches = [(1, 1), (6, 6), (10, 3)].allSatisfy { dx, dy in
        let x = Int(probe.minX) + dx, y = height - 1 - (Int(probe.minY) + dy)
        return PixelSampler.hex(full, x: x, y: y) == PixelSampler.hex(piece, x: x, y: y)
    }
    check(matches, "repainting part of the canvas draws the same pixels as a full redraw")
    window.close()
}

/// Projects from other versions and crafted files: open with defaults or fail cleanly.
private func runEditorDocumentChecks() throws {
    let folder = TestEnv.temporary.appendingPathComponent("editor-documents", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func roundTrip(_ name: String, _ edit: (inout [String: Any]) -> Void) -> CaptureDocument? {
        let source = try! TestEnv.document(title: name, annotations: [
            AnnotationItem(tool: .step, color: .red, size: .medium, startPoint: NSPoint(x: 40, y: 40), stepNumber: 1)])
        var json = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as! [String: Any]
        edit(&json)
        let url = folder.appendingPathComponent(name + ".enshot")
        try! JSONSerialization.data(withJSONObject: json).write(to: url)
        return try? CaptureDocument.read(from: url)
    }
    func editAnnotation(_ json: inout [String: Any], _ key: String, _ value: Any) {
        var annotation = (json["annotations"] as! [[String: Any]])[0]
        annotation[key] = value
        json["annotations"] = [annotation]
    }
    check(roundTrip("huge-step") { editAnnotation(&$0, "stepNumber", Int.max) } == nil, "projects with an overflowing step number are rejected")
    let tinted = roundTrip("color-overshoot") { editAnnotation(&$0, "color", [1.0000004, -0.0000002, 0, 1]) }
    check(tinted?.annotations.first.map { abs($0.color.redComponent - 1) < 0.001 } == true, "colors a hair outside 0…1 are clamped instead of refusing the project")
    let partialStyle = roundTrip("partial-beautify") { $0["beautify"] = ["background": "#FFFFFF", "ratio": "panorama"] }
    check(partialStyle?.beautify?.padding == 64 && partialStyle?.beautify?.alignment == 4 && partialStyle?.beautify?.ratio == .auto
          && partialStyle?.beautify?.background == "#FFFFFF", "backgrounds with missing or unknown fields open with defaults")

    var jpeg = try TestEnv.document(title: "JPEG")
    jpeg.basePNG = try ImageEncoder.data(from: testImage(), format: .jpeg)
    do { try jpeg.validate(); check(false, "non-PNG base image rejected") } catch { check(true, "projects whose base image isn't PNG are rejected") }
    var scribble = try TestEnv.document(title: "Scribble", annotations: [])
    let stroke = AnnotationItem(tool: .brush, color: .red, size: .small, points: Array(repeating: NSPoint(x: 10, y: 10), count: 100_000))
    scribble.annotations = Array(repeating: stroke, count: 21)
    do { try scribble.validate(); check(false, "oversized strokes rejected") } catch { check(true, "projects with millions of stroke points are rejected") }

    let directory = folder.appendingPathComponent("folder.enshot", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    check((try? CaptureDocument.read(from: directory)) == nil, "a folder named like a project is rejected, not read")
    let valid = folder.appendingPathComponent("valid.enshot")
    try TestEnv.document(title: "Linked").write(to: valid)
    let link = folder.appendingPathComponent("link.enshot")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: valid)
    check((try? CaptureDocument.read(from: link))?.title == "Linked", "a symlinked project opens")
}

private func runEditorLayerChecks() throws {
    let items = (0..<3).map { index in
        AnnotationItem(tool: .rectangle, color: .red, size: .small, startPoint: NSPoint(x: 20 + index * 40, y: 20), endPoint: NSPoint(x: 60 + index * 40, y: 60))
    }
    let canvas = ProjectCanvasView(document: try TestEnv.document(title: "Layers", annotations: items))
    canvas.moveAnnotation(items[2].id, to: 0)
    check(canvas.document.annotations.map(\.id) == [items[2].id, items[0].id, items[1].id], "layers can be reordered")
    canvas.undoManager?.undo()
    check(canvas.document.annotations.map(\.id) == items.map(\.id), "reordering layers can be undone")
    canvas.select(items[0].id)
    canvas.bringToFront()
    check(canvas.document.annotations.last?.id == items[0].id, "Bring to Front moves the selection to the top layer")
    canvas.sendToBack()
    check(canvas.document.annotations.first?.id == items[0].id, "Send to Back moves the selection to the bottom layer")
}

/// A small UI-like capture for snapshots.
private func showcaseDocument() throws -> CaptureDocument {
    let size = NSSize(width: 640, height: 360)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: 720, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
    NSColor(hex: 0xE2E5E3).setStroke()
    for rect in [NSRect(x: 12, y: 120, width: 340, height: 228), NSRect(x: 364, y: 120, width: 264, height: 228), NSRect(x: 12, y: 12, width: 616, height: 96)] {
        let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9); path.lineWidth = 1; path.stroke()
    }
    let bars: [CGFloat] = [64, 80, 74, 100, 124, 90, 66]
    for (index, height) in bars.enumerated() {
        (index == 4 ? NSColor(hex: 0x14A57A) : NSColor(hex: 0xA9DCCB)).setFill()
        NSRect(x: 34 + CGFloat(index) * 44, y: 144, width: 32, height: height).fill()
    }
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor(hex: 0x171A19)]
    ("Weekly active users" as NSString).draw(at: NSPoint(x: 28, y: 320), withAttributes: attributes)
    ("Feedback" as NSString).draw(at: NSPoint(x: 380, y: 320), withAttributes: attributes)
    for (index, line) in ["Overlay covers input · Fixed", "Blurry thumbnails · Fixed", "Duplicate header · In progress"].enumerated() {
        (line as NSString).draw(at: NSPoint(x: 380, y: 286 - CGFloat(index) * 26), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(hex: 0x171A19)])
    }
    NSGraphicsContext.restoreGraphicsState()
    let annotations = [
        AnnotationItem(tool: .rectangle, color: Theme.palette[0].color, size: .medium, startPoint: NSPoint(x: 206, y: 140), endPoint: NSPoint(x: 248, y: 276)),
        AnnotationItem(tool: .highlighter, color: Theme.palette[1].color, size: .medium, points: [NSPoint(x: 378, y: 266), NSPoint(x: 520, y: 266)]),
        AnnotationItem(tool: .step, color: Theme.palette[0].color, size: .medium, startPoint: NSPoint(x: 206, y: 282), stepNumber: 1),
        AnnotationItem(tool: .arrow, color: Theme.palette[0].color, size: .medium, startPoint: NSPoint(x: 540, y: 200), endPoint: NSPoint(x: 470, y: 250)),
        AnnotationItem(tool: .text, color: Theme.palette[0].color, size: .medium, startPoint: NSPoint(x: 500, y: 170), text: "Fix next week"),
        AnnotationItem(tool: .mosaic, color: .gray, size: .large, points: [NSPoint(x: 380, y: 50), NSPoint(x: 600, y: 50)])
    ]
    return try CaptureDocument(image: bitmap.cgImage!, logicalSize: size, annotations: annotations, title: "Release notes · Browser")
}

private func runEditorWindowChecks() throws {
    let document = try showcaseDocument()
    let controller = ProjectEditorController(document: document)
    let content = controller.window!.contentView!
    func pane(_ name: String) -> NSView { content.descendant("editor.pane." + name)! }
    // Beautify and Info are built when first shown.
    check(controller.inspectorTab == .annotate && !pane("annotate").isHidden && content.descendant("editor.pane.beautify")?.isHidden != false,
          "the editor opens on the Annotate inspector")
    content.descendant("editor.tab.beautify", as: NSButton.self)!.performClick(nil)
    check(controller.inspectorTab == .beautify && !pane("beautify").isHidden && pane("annotate").isHidden
          && content.descendant("editor.pane.info")?.isHidden != false,
          "clicking an inspector tab shows its pane")
    controller.selectInspector(.info)
    check(controller.inspectorTab == .info && !pane("info").isHidden, "the inspector tab can be selected programmatically")
    check(content.descendant("editor.info.title", as: NSTextField.self)?.stringValue == document.title, "the Info tab shows the project title")
    controller.selectInspector(.annotate)

    check(AnnotationTool.toolbarOrder.allSatisfy { content.descendant("editor.tool." + String(describing: $0), as: SymbolButton.self) != nil },
          "the toolbar offers every annotation tool")
    // Header controls sit under the transparent title bar; clicks must reach them, not the title bar.
    let frameView = content.superview!
    let reachable = ["editor.title", "editor.tool.arrow", "editor.save", "editor.undo"].allSatisfy { name in
        let control = content.descendant(name)!
        let center = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
        let hit = frameView.hitTest(frameView.convert(center, from: nil))
        return hit === control || hit?.isDescendant(of: control) == true
    }
    check(reachable, "header controls under the title bar receive clicks")
    content.descendant("editor.tool.arrow", as: SymbolButton.self)!.performClick(nil)
    check(controller.canvas.tool == .arrow && content.descendant("editor.tool.arrow", as: SymbolButton.self)!.isSelectedState, "toolbar buttons choose tools")
    content.descendant("editor.tool.crop", as: SymbolButton.self)!.performClick(nil)
    check(controller.canvas.isCropping && controller.canvas.tool == nil, "the crop button enters crop mode")
    content.descendant("editor.tool.select", as: SymbolButton.self)!.performClick(nil)
    check(!controller.canvas.isCropping, "the select button leaves crop mode")

    controller.canvas.select(document.annotations[4].id)
    check(!controller.isDirty, "a freshly opened project has no unsaved changes")
    content.descendant("editor.style.color.3", as: SwatchButton.self)!.performClick(nil)
    check(controller.canvas.document.annotations[4].color.hexString == Theme.palette[3].color.hexString && controller.isDirty,
          "inspector swatches recolor the selection and mark the project unsaved")
    let layers = content.descendant("editor.layers", as: NSTableView.self)!
    check(layers.numberOfRows == document.annotations.count && layers.selectedRow == document.annotations.count - 1 - 4,
          "the layer list shows every annotation, top layer first, with the selection highlighted")
    controller.canvas.undoManager?.undo()
    try snapshot(controller, name: "project-editor")

    let store = TestEnv.store("editor")
    check(try controller.save(to: store) && !controller.isDirty && store.load(document.id).annotations.count == document.annotations.count,
          "saving writes the project to history and clears the unsaved state")

    controller.selectInspector(.beautify)
    content.descendant("editor.beautify.preset.0", as: NSButton.self)!.performClick(nil)
    let preset = BeautifyStyle.presets[0].style
    check(controller.canvas.document.beautify == preset && controller.isDirty, "choosing a preset applies its background")
    content.descendant("editor.beautify.background.4", as: SwatchButton.self)!.performClick(nil)
    check(controller.canvas.document.beautify?.background == BeautifyStyle.backgrounds[4].hex, "background swatches change the background color")
    content.descendant("editor.beautify.align.0", as: NSButton.self)!.performClick(nil)
    check(controller.canvas.document.beautify?.alignment == 0, "the alignment grid positions the screenshot")
    controller.canvas.undoManager?.undo(); controller.canvas.undoManager?.undo()
    try snapshot(controller, name: "project-editor-beautify")
    let backgroundSwitch = content.descendant("editor.beautify.enabled", as: NSSwitch.self)!
    backgroundSwitch.state = .off
    backgroundSwitch.sendAction(backgroundSwitch.action, to: backgroundSwitch.target)
    check(try controller.canvas.document.beautify?.enabled == false && controller.canvas.document.renderedCGImage().width == 1280,
          "switching the background off exports the plain screenshot")
    controller.window?.orderOut(nil)

    // Closing an editor releases it with its decoded image, even after edits, undo and text editing.
    weak var closedEditor: ProjectEditorController?
    weak var closedCanvas: ProjectCanvasView?
    autoreleasepool {
        let editor = ProjectEditorController(document: document)
        closedEditor = editor; closedCanvas = editor.canvas
        editor.canvas.select(document.annotations[0].id)
        editor.canvas.changeStyle(color: .blue)
        editor.canvas.editText(document.annotations[4].id)
        editor.canvas.finishTextEditing()
        editor.close()
    }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    check(closedEditor == nil && closedCanvas == nil, "closing an editor window releases the editor and its image")

    // An editor that hands its image back (a tutorial step's screenshot) instead of saving to history.
    weak var closedStepEditor: ProjectEditorController?
    var handedBack: Data?
    autoreleasepool {
        let editor = ProjectEditorController(document: document, saveTitle: "Save to Guide") { _, png in handedBack = png }
        closedStepEditor = editor
        editor.canvas.select(document.annotations[0].id)
        editor.canvas.changeStyle(color: .blue)
        editor.save()
        editor.close()
    }
    check(waitFor(5) { handedBack != nil && closedStepEditor == nil }, "an editor that hands its image back is released when closed")
}
