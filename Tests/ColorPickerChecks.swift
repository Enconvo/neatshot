import Cocoa

/// The eyedropper and favorite colors, in the editor and the overlay's style bar.
func runColorPickerChecks() throws {
    runFavoriteColorSettingsChecks()
    let previous = ScreenColorSampler.show
    defer { ScreenColorSampler.show = previous }
    try runEditorColorPickerChecks()
    try runOverlayColorPickerChecks()
}

/// Answers the next eyedropper with `color` (nil: Esc), as a click on the screen would.
private func sampling(_ color: NSColor?) {
    ScreenColorSampler.show = { done in done(color) }
}

private func runFavoriteColorSettingsChecks() {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-favorites-" + UUID().uuidString)!)
    check(settings.favoriteColors.isEmpty, "no colors are pinned at first")
    settings.toggleFavoriteColor("#336699")
    settings.toggleFavoriteColor("#00AA55")
    check(settings.favoriteColors == ["#336699", "#00AA55"], "pinned colors keep the order they were pinned in")
    settings.toggleFavoriteColor("#336699")
    check(settings.favoriteColors == ["#00AA55"], "pinning a pinned color unpins it")
    settings.favoriteColors = (1...8).map { String(format: "#0000%02X", $0) }
    settings.toggleFavoriteColor("#FFFFF0")
    check(settings.favoriteColors.count == AppSettings.maxFavoriteColors && !settings.favoriteColors.contains("#FFFFF0"), "a ninth color isn't pinned")
    settings.defaults.set(["#123456", "not a color", "#ABCDEF"] + (1...9).map { String(format: "#1000%02X", $0) }, forKey: "ENShot.FavoriteColors")
    check(settings.favoriteColors.first == "#123456" && settings.favoriteColors[1] == "#ABCDEF" && settings.favoriteColors.count == 8,
          "saved favorites keep only colors, eight at most")
}

private func runEditorColorPickerChecks() throws {
    let settings = AppSettings.shared
    let savedRecents = settings.recentColors, savedFavorites = settings.favoriteColors
    defer { settings.recentColors = savedRecents; settings.favoriteColors = savedFavorites }
    settings.recentColors = []
    settings.favoriteColors = []

    let rectangle = AnnotationItem(tool: .rectangle, color: Theme.palette[0].color, size: .medium, startPoint: NSPoint(x: 30, y: 40), endPoint: NSPoint(x: 180, y: 120))
    let controller = ProjectEditorController(document: try TestEnv.document(title: "Colors", annotations: [rectangle]))
    let canvas = controller.canvas
    let window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    controller.selectInspector(.annotate)
    canvas.select(rectangle.id)
    window.layoutIfNeeded()
    let content = window.contentView!
    let sample = content.descendant("editor.style.color.sample", as: SymbolButton.self)!
    let star = content.descendant("editor.style.color.favorite", as: SymbolButton.self)!
    check(!sample.isHiddenOrHasHiddenAncestor && sample.accessibilityLabel() == L("Pick a Color from the Screen") && sample.toolTip == sample.accessibilityLabel(),
          "the color block offers the eyedropper, named for VoiceOver")
    check(!star.isEnabled && star.toolTip == L("Palette colors are always here. Pin a color of your own."), "a palette color can't be pinned")

    // Esc leaves everything as it was; a picked color recolors the selection and becomes a recent one.
    sampling(nil)
    sample.performClick(nil)
    check(canvas.document.annotations[0].color.hexString == Theme.palette[0].color.hexString && settings.recentColors.isEmpty, "a dismissed eyedropper changes nothing")
    let picked = NSColor(hex: 0x336699)
    sampling(picked)
    sample.performClick(nil)
    check(canvas.document.annotations[0].color.hexString == "#336699" && canvas.undoManager?.canUndo == true, "the eyedropper's color recolors the selection")
    check(settings.recentColors.first == "#336699" && content.descendant("editor.style.recent.0", as: SwatchButton.self)?.isChosen == true,
          "and shows among the recent colors")

    // The star pins it beside the recents.
    check(star.isEnabled && star.accessibilityLabel() == L("Add to Favorites") && star.symbolName == "star", "a color of one's own can be pinned")
    star.performClick(nil)
    let favorite = content.descendant("editor.style.favorite.0", as: SwatchButton.self)
    check(settings.favoriteColors == ["#336699"] && favorite?.isChosen == true && favorite?.isHiddenOrHasHiddenAncestor == false
          && content.descendant("editor.style.recent.0") == nil, "the star pins the color: it moves from the recents to the favorites")
    check(star.symbolName == "star.fill" && star.accessibilityLabel() == L("Remove from Favorites"), "the star shows that the color is pinned")
    try snapshot(controller, name: "editor-favorite-colors")

    // A favorite is chosen with a click and unpinned from its menu.
    content.descendant("editor.style.color.0", as: SwatchButton.self)?.performClick(nil)
    check(canvas.document.annotations[0].color.hexString == Theme.palette[0].color.hexString, "a palette color is chosen")
    content.descendant("editor.style.favorite.0", as: SwatchButton.self)?.performClick(nil)
    check(canvas.document.annotations[0].color.hexString == "#336699", "a click on a favorite chooses it")
    let menu = content.descendant("editor.style.favorite.0", as: SwatchButton.self)?.menu
    check(menu?.items.first?.title == L("Remove from Favorites") && menu?.items.first?.isEnabled == true, "a favorite's menu unpins it")
    menu?.performActionForItem(at: 0)
    check(settings.favoriteColors.isEmpty && content.descendant("editor.style.favorite.0") == nil
          && content.descendant("editor.style.recent.0", as: SwatchButton.self)?.menu?.items.first?.title == L("Add to Favorites"),
          "unpinned, the color is a recent one again, which its menu can pin")

    // Eight are as many as are pinned.
    settings.favoriteColors = (1...8).map { String(format: "#2000%02X", $0) }
    sampling(NSColor(hex: 0x00AA55))
    sample.performClick(nil)
    check(!star.isEnabled && star.toolTip == L("Up to %d favorite colors. Remove one to add another.", AppSettings.maxFavoriteColors)
          && content.descendant("editor.style.favorite.7") != nil && content.descendant("editor.style.recent.0", as: SwatchButton.self)?.menu?.items.first?.isEnabled == false,
          "with eight favorites the star and the recents' menus pin no more")
    window.close()
}

private func runOverlayColorPickerChecks() throws {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-overlay-favorites-" + UUID().uuidString)!)
    settings.favoriteColors = ["#336699", Theme.palette[0].color.hexString]
    let size = NSSize(width: 900, height: 600)
    let panel = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    let desktop = testImage(width: 1800, height: 1200)
    let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(cgImage: desktop, size: size),
                                      screenCGImage: desktop, detectedWindows: [], settings: settings)
    let delegate = CanvasDelegate()
    canvas.delegate = delegate
    panel.contentView = canvas
    panel.makeFirstResponder(canvas)
    let toolbar = canvas.toolbar
    func mouse(_ type: NSEvent.EventType, _ point: NSPoint) {
        let event = mouseEvent(type, point.x, point.y, window: panel)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }
    func drag(_ from: NSPoint, _ to: NSPoint) {
        mouse(.leftMouseDown, from)
        mouse(.leftMouseDragged, NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2))
        mouse(.leftMouseDragged, to)
        mouse(.leftMouseUp, to)
    }
    drag(NSPoint(x: 100, y: 550), NSPoint(x: 820, y: 60))
    toolbar.selectTool(.arrow)

    let favorite = canvas.descendant("overlay.style.favorite.0", as: OverlayHUDButton.self)
    let sample = canvas.descendant("overlay.style.color.sample", as: OverlayHUDButton.self)
    check(favorite?.swatchColor.hexString == "#336699" && favorite?.accessibilityLabel() == "#336699" && canvas.descendant("overlay.style.favorite.1") == nil,
          "the style bar offers the colors pinned in the editor, not the palette's own again")
    check(sample?.accessibilityLabel() == L("Pick a Color from the Screen") && sample?.isHiddenOrHasHiddenAncestor == false, "and the eyedropper")
    favorite?.performClick(nil)
    check(favorite?.isOn == true && OverlayToolbarView.same(toolbar.selectedColor, NSColor(hex: 0x336699)), "a click on a favorite chooses it")
    drag(NSPoint(x: 200, y: 400), NSPoint(x: 400, y: 300))
    check(canvas.annotations.last?.tool == .arrow && canvas.annotations.last?.color.hexString == "#336699", "an arrow is drawn in the favorite color")
    try snapshot(window: panel, name: "overlay-favorite-colors")

    sampling(NSColor(hex: 0x00AA55))
    sample?.performClick(nil)
    check(OverlayToolbarView.same(toolbar.selectedColor, NSColor(hex: 0x00AA55)) && favorite?.isOn == false && settings.recentColors.first == "#00AA55",
          "the eyedropper's color is chosen and remembered")
    drag(NSPoint(x: 200, y: 200), NSPoint(x: 400, y: 150))
    check(canvas.annotations.count == 2 && canvas.annotations.last?.color.hexString == "#00AA55", "the next arrow is drawn in it")
    panel.close()
}
