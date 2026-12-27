import Cocoa

/// The editor's keys after CleanShot's annotate window: ⌘D duplicates the selection, 1 to 7 choose the palette's colors,
/// [ and ] step the size; tooltips name the keys; and each tool keeps the style it was last used with, from one editor
/// to the next.
func runEditorKeyboardChecks() throws {
    try runDuplicateKeyChecks()
    try runStyleKeyChecks()
    try runToolStyleMemoryChecks()
}

/// An editor on `document` off screen, its styles remembered in `settings`.
private func keyboardEditor(_ document: CaptureDocument, settings: AppSettings) -> (ProjectEditorController, ProjectCanvasView, NSWindow) {
    let controller = ProjectEditorController(document: document)
    controller.canvas.settings = settings
    let window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    window.layoutIfNeeded()
    controller.selectInspector(.annotate)
    return (controller, controller.canvas, window)
}

/// Settings of their own, so remembered styles don't reach other checks.
private func freshSettings() -> AppSettings { AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-tools-" + UUID().uuidString)!) }

private func press(_ chars: String, _ code: UInt16, on canvas: ProjectCanvasView, _ window: NSWindow, _ modifiers: NSEvent.ModifierFlags = []) {
    canvas.keyDown(with: keyEvent(chars, code: code, window: window, modifiers: modifiers))
}

private func runDuplicateKeyChecks() throws {
    let box = AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 30, y: 40), endPoint: NSPoint(x: 180, y: 120))
    let corner = AnnotationItem(tool: .ellipse, color: .blue, size: .medium, startPoint: NSPoint(x: 250, y: 5), endPoint: NSPoint(x: 295, y: 40))
    let step = AnnotationItem(tool: .step, color: .red, size: .medium, startPoint: NSPoint(x: 120, y: 160), stepNumber: 3)
    let (controller, canvas, window) = keyboardEditor(try TestEnv.document(title: "Duplicate key", annotations: [box, corner, step]), settings: freshSettings())
    defer { window.orderOut(nil) }
    let menuItem = NSMenuItem(title: L("Duplicate"), action: #selector(ProjectCanvasView.duplicate(_:)), keyEquivalent: "d")
    check(!canvas.validateMenuItem(menuItem), "Duplicate is off with nothing selected")
    press("d", 2, on: canvas, window, .command)
    check(canvas.document.annotations.count == 3, "⌘D with nothing selected adds nothing")

    canvas.select(box.id)
    check(canvas.validateMenuItem(menuItem), "Duplicate is on with an annotation selected")
    press("d", 2, on: canvas, window, .command)
    var items = canvas.document.annotations
    let copy = items.count == 4 ? items[1] : nil
    check(items.count == 4 && items[0].id == box.id && items[0].startPoint == box.startPoint && copy?.id != box.id && copy?.tool == .rectangle
          && copy?.startPoint == NSPoint(x: 46, y: 24) && copy?.endPoint == NSPoint(x: 196, y: 104) && canvas.selectedID == copy?.id,
          "⌘D puts a copy just below and to the right of the selection, above it, and selects the copy (\(copy.map { "\($0.startPoint)" } ?? "none"))")
    check(canvas.undoManager?.undoActionName == L("Duplicate"), "⌘D is one undo step, named Duplicate")
    press("d", 2, on: canvas, window, .command)
    items = canvas.document.annotations
    check(items.count == 5 && items[2].startPoint == NSPoint(x: 62, y: 8), "⌘D again copies the copy, one step further")
    canvas.undo(); canvas.undo()
    check(canvas.document.annotations.map(\.id) == [box.id, corner.id, step.id] && canvas.selectedID == nil, "undo takes the copies away")

    canvas.select(corner.id)
    press("d", 2, on: canvas, window, .command)
    let cornerCopy = canvas.document.annotations.first { $0.id == canvas.selectedID }
    check(cornerCopy?.startPoint == NSPoint(x: 234, y: 21), "a copy that would leave the image goes above and to the left instead")
    canvas.select(step.id)
    let actions = window.contentView!.descendant("editor.duplicate", as: NSButton.self)
    check(actions?.isHidden == false && actions?.toolTip == "⌘D" && actions?.window != nil, "the inspector has Duplicate for the selection, with its key")
    actions?.performClick(nil)
    let stepCopy = canvas.document.annotations.first { $0.id == canvas.selectedID }
    check(stepCopy?.tool == .step && stepCopy?.id != step.id && stepCopy?.stepNumber == 3, "Duplicate copies a counter with its number")
    let footer = window.contentView!.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue }.first { $0.contains("⌘D") }
    check(footer == L("1–7 Color · [ ] Size · ⌘D Duplicate · ⌫ Delete Selection"), "the footer names the new keys")
    /// The selection's buttons each as wide as its title, inside the inspector.
    func buttonsFit(_ window: NSWindow) -> Bool {
        window.layoutIfNeeded()
        guard let row = window.contentView!.descendant("editor.duplicate", as: NSButton.self)?.superview,
              let pane = window.contentView!.descendant("editor.pane.annotate") else { return false }
        let shown = pane.convert(pane.bounds, to: row)
        return row.subviews.count == 3 && row.subviews.allSatisfy { shown.contains($0.frame) && $0.fittingSize.width <= $0.frame.width + 1 }
    }
    check(buttonsFit(window), "Bring to Front, Duplicate and Delete fit the inspector, none cut short")
    try snapshot(controller, name: "editor-duplicate-actions")
    for language in ["ja", "zh-Hans", "zh-Hant"] {
        try withLanguage(language) {
            let (localized, other, otherWindow) = keyboardEditor(try TestEnv.document(title: "Duplicate key " + language), settings: freshSettings())
            defer { otherWindow.orderOut(nil) }
            other.select(other.document.annotations[0].id)
            check(buttonsFit(otherWindow), "the selection's three buttons fit the inspector in \(language)")
            if language == "ja" { try snapshot(localized, name: "editor-duplicate-actions-ja") }
        }
    }
}

private func runStyleKeyChecks() throws {
    let box = AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 30, y: 40), endPoint: NSPoint(x: 180, y: 120))
    var label = AnnotationItem(tool: .text, color: .red, size: .medium, startPoint: NSPoint(x: 40, y: 170), text: "Label")
    label.textStyle = .plain
    let blur = AnnotationItem(tool: .blur, color: .red, size: .medium, startPoint: NSPoint(x: 200, y: 20), endPoint: NSPoint(x: 280, y: 80))
    let (_, canvas, window) = keyboardEditor(try TestEnv.document(title: "Style keys", annotations: [box, label, blur]), settings: freshSettings())
    defer { window.orderOut(nil) }
    func item(_ id: UUID) -> AnnotationItem? { canvas.document.annotations.first { $0.id == id } }

    canvas.select(box.id)
    press("4", 21, on: canvas, window)
    check(item(box.id)?.color.hexString == Theme.palette[3].color.hexString && canvas.undoManager?.undoActionName == L("Change Style"),
          "4 makes the selection the palette's fourth color, \(Theme.palette[3].name), as one undo step")
    let swatch = window.contentView!.descendant("editor.style.color.3", as: SwatchButton.self)
    check(swatch?.isChosen == true, "the inspector follows a color chosen by key")
    press("7", 26, on: canvas, window)
    check(item(box.id)?.color.hexString == Theme.palette[6].color.hexString, "7 is the palette's last color")
    press("8", 28, on: canvas, window)
    check(item(box.id)?.color.hexString == Theme.palette[6].color.hexString, "8 is no color: the palette has seven")
    press("]", 30, on: canvas, window)
    check(item(box.id)?.size == .large, "] makes the selection a size larger")
    press("]", 30, on: canvas, window)
    check(item(box.id)?.size == .large, "] at the largest size leaves it")
    press("[", 33, on: canvas, window); press("[", 33, on: canvas, window)
    check(item(box.id)?.size == .small, "[ steps the size down")
    let size = window.contentView!.descendant("editor.style.size", as: NSSegmentedControl.self)
    check(size?.selectedSegment == StrokeSize.small.rawValue, "the inspector's size follows the keys")

    canvas.select(label.id)
    press("]", 30, on: canvas, window)
    check(item(label.id)?.textFontSize == 24, "] makes text the next font size up, 20 to 24 pt (\(item(label.id)?.textFontSize ?? 0))")
    press("[", 33, on: canvas, window); press("[", 33, on: canvas, window)
    check(item(label.id)?.textFontSize == 18, "[ steps text down through the font sizes, 24 to 20 to 18 pt")

    canvas.select(blur.id)
    let blurBefore = item(blur.id)
    press("2", 19, on: canvas, window)
    press("]", 30, on: canvas, window)
    check(item(blur.id)?.color == blurBefore?.color && item(blur.id)?.size == blurBefore?.size, "a blur takes neither a color nor a size from the keys")

    canvas.choose(.arrow)
    press("2", 19, on: canvas, window)
    press("]", 30, on: canvas, window)
    check(canvas.color.hexString == Theme.palette[1].color.hexString && canvas.strokeSize == .large && canvas.selectedID == nil,
          "with a tool and nothing selected, the keys set what's drawn next")
    let ids = canvas.document.annotations.map(\.id)
    press("d", 2, on: canvas, window, .command)
    check(canvas.document.annotations.map(\.id) == ids, "the keys change no annotation that isn't selected")

    let tool = window.contentView!.descendant("editor.tool.rectangle", as: SymbolButton.self)
    check(tool?.toolTip == L("Rectangle") + " R", "a tool's tooltip names its key in capitals, as Select and Crop do (\(tool?.toolTip ?? "none"))")
    check(swatch?.toolTip == Theme.palette[3].name + " 4" && swatch?.accessibilityLabel() == Theme.palette[3].name,
          "a palette swatch's tooltip names its key; VoiceOver reads the color's name")
    check(size?.toolTip == L("[ and ] change the size"), "the size control's tooltip names its keys")
}

private func runToolStyleMemoryChecks() throws {
    let settings = freshSettings()
    let ellipse = AnnotationItem(tool: .ellipse, color: .red, size: .medium, startPoint: NSPoint(x: 200, y: 20), endPoint: NSPoint(x: 280, y: 80))
    var (_, canvas, window) = keyboardEditor(try TestEnv.document(title: "Tool styles", annotations: [ellipse]), settings: settings)
    let red = settings.annotationColor.hexString
    press("r", 15, on: canvas, window)
    check(canvas.tool == .rectangle && canvas.color.hexString == red && canvas.strokeSize == settings.annotationSize,
          "a tool used for the first time starts with the color and size from Settings")
    press("4", 21, on: canvas, window)
    canvas.changeStyle(fill: .translucent)
    press("a", 0, on: canvas, window)
    check(canvas.color.hexString == red && canvas.arrowStyle == .tapered, "another tool keeps its own color: the rectangle's blue isn't the arrow's")
    canvas.changeStyle(arrowStyle: .curved)
    press("2", 19, on: canvas, window)
    press("r", 15, on: canvas, window)
    check(canvas.color.hexString == Theme.palette[3].color.hexString && canvas.fill == .translucent,
          "back to the rectangle: its blue and its translucent fill")
    press("a", 0, on: canvas, window)
    check(canvas.color.hexString == Theme.palette[1].color.hexString && canvas.arrowStyle == .curved, "and the arrow's yellow and curve")

    // Selected: the change is the selection's tool's.
    canvas.select(ellipse.id)
    press("3", 20, on: canvas, window)
    check(settings.annotationToolStyles[AnnotationTool.ellipse.rawValue]?.color == Theme.palette[2].color.hexString,
          "a color given to a selected ellipse is the ellipse tool's next color")
    canvas.choose(.text)
    canvas.changeFontSize(36)
    canvas.changeStyle(textStyle: .outline)
    window.orderOut(nil)

    // The next editor starts with them; choosing a tool in its toolbar.
    (_, canvas, window) = keyboardEditor(try TestEnv.document(title: "Tool styles again"), settings: settings)
    defer { window.orderOut(nil) }
    window.contentView!.descendant("editor.tool.arrow", as: SymbolButton.self)?.performClick(nil)
    check(canvas.tool == .arrow && canvas.color.hexString == Theme.palette[1].color.hexString && canvas.arrowStyle == .curved,
          "in the next editor, the arrow tool starts yellow and curved")
    let arrowColor = window.contentView!.descendant("editor.style.color.1", as: SwatchButton.self)
    check(arrowColor?.isChosen == true, "and the inspector shows its color")
    press("e", 14, on: canvas, window)
    check(canvas.color.hexString == Theme.palette[2].color.hexString, "the ellipse starts green")
    press("t", 17, on: canvas, window)
    check(canvas.fontSize == 36 && canvas.textStyle == .outline, "text starts at 36 pt, outlined")

    // Changed with no tool and nothing selected: every tool's.
    canvas.tool = nil
    canvas.changeStyle(size: .large)
    check(AnnotationTool.toolbarOrder.allSatisfy { settings.annotationToolStyles[$0.rawValue]?.size == .large }
          && settings.annotationToolStyles[AnnotationTool.text.rawValue]?.fontSize == nil,
          "a size chosen with no tool is every tool's, and text's own point size gives way to it")

    // Settings' color and size are every tool's again; the options stay.
    settings.annotationColorIndex = 4
    check(settings.annotationToolStyles.values.allSatisfy { $0.color == nil }, "choosing a color in Settings clears the tools' own colors")
    press("r", 15, on: canvas, window)
    check(canvas.color.hexString == Theme.palette[4].color.hexString && canvas.fill == .translucent && canvas.strokeSize == .large,
          "the rectangle then starts with Settings' color, keeping its fill")
    settings.annotationSize = .small
    check(settings.annotationToolStyles.values.allSatisfy { $0.size == nil && $0.fontSize == nil }, "and choosing a size there clears theirs")

    // Programmatic tool changes keep the canvas's style, as before.
    canvas.color = .orange
    canvas.tool = .arrow
    check(canvas.color == .orange, "setting the tool from code leaves the color alone")

    // What doesn't read is left out.
    settings.defaults.set(Data("not json".utf8), forKey: "ENShot.AnnotationToolStyles")
    check(settings.annotationToolStyles.isEmpty, "unreadable remembered styles read as none")
    let odd = [AnnotationTool.text.rawValue: AnnotationToolStyle(color: "#XYZ", size: .large, fontSize: 999), 99: AnnotationToolStyle(color: "#FF0000")]
    settings.defaults.set(try JSONEncoder().encode(odd), forKey: "ENShot.AnnotationToolStyles")
    let read = settings.annotationToolStyles
    check(read.count == 1 && read[AnnotationTool.text.rawValue] == AnnotationToolStyle(size: .large),
          "a color that isn't one, a font size out of range and an unknown tool are left out (\(read))")
    settings.annotationToolStyles = [:]
    check(settings.defaults.object(forKey: "ENShot.AnnotationToolStyles") == nil, "no remembered styles leave nothing stored")
}
