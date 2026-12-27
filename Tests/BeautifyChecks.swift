import Cocoa

/// Backgrounds: wallpapers, the person's own picture, more ratios, saved presets and Auto Balance.
func runBeautifyChecks() throws {
    try runBeautifyModelChecks()
    try runBeautifyRenderChecks()
    try runBeautifyBalanceChecks()
    try runBeautifyEditorChecks()
    try runWindowShadowEditorChecks()
    try runDesktopPictureChecks()
    try runAutoBeautifyChecks()
    runBeautifySettingsChecks()
    try runBeautifyImageFileChecks()
}

/// A `width`×`height` pixel image of `background`, with `content` (pixels, from the top-left) filled dark.
private func marginFixture(width: Int = 800, height: Int = 600, background: NSColor = .white, content: [CGRect]) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(background.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(NSColor(hex: 0x24303A).cgColor)
    for rect in content { context.fill(CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height)) }
    return context.makeImage()!
}

/// Left half `left`, right half `right`.
private func splitImage(width: Int, height: Int, _ left: NSColor, _ right: NSColor) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(left.cgColor); context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    context.setFillColor(right.cgColor); context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
    return context.makeImage()!
}

private func components(_ color: NSColor?) -> (CGFloat, CGFloat, CGFloat) {
    let srgb = color?.usingColorSpace(.sRGB)
    return (srgb?.redComponent ?? -1, srgb?.greenComponent ?? -1, srgb?.blueComponent ?? -1)
}

private func near(_ a: NSColor?, _ b: NSColor, _ tolerance: CGFloat = 0.06) -> Bool {
    let x = components(a), y = components(b)
    return abs(x.0 - y.0) <= tolerance && abs(x.1 - y.1) <= tolerance && abs(x.2 - y.2) <= tolerance
}

private func near(_ a: CGRect?, _ b: CGRect, _ tolerance: CGFloat = 1.5) -> Bool {
    guard let a else { return false }
    return abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance && abs(a.maxX - b.maxX) <= tolerance && abs(a.maxY - b.maxY) <= tolerance
}

private func runBeautifyModelChecks() throws {
    // New ratios, wider than tall and taller than wide.
    let content = NSSize(width: 200, height: 100)
    for ratio in [BeautifyRatio.classic, .photo, .portrait, .story] {
        let size = BeautifyRenderer.canvasSize(content: content, style: BeautifyStyle(ratio: ratio, padding: 0))
        check(abs(size.width / size.height - ratio.value!) < 0.01 && size.width >= 200 && size.height >= 100,
              "\(ratio.title) backgrounds have that shape and hold the screenshot (\(size.width)×\(size.height))")
    }
    check(BeautifyRenderer.canvasSize(content: content, style: BeautifyStyle(ratio: .story, padding: 0)) == NSSize(width: 200, height: 356),
          "a 9:16 background grows taller around a wide screenshot")
    check(Set(BeautifyRatio.allCases.map(\.title)).count == BeautifyRatio.allCases.count, "every ratio has its own name")

    // Wallpapers keep a color for earlier versions; unknown ones fall back to it.
    let wallpapered = BeautifyStyle(background: "#123456", gradientEnd: "#654321").with(.sunset)
    check(wallpapered.wallpaper == .sunset && wallpapered.gradientEnd == nil && wallpapered.background == BeautifyWallpaper.sunset.fallback
          && wallpapered.isValid, "a wallpaper replaces the colors and keeps one like it")
    let encoded = try JSONEncoder().encode(wallpapered)
    check(try JSONDecoder().decode(BeautifyStyle.self, from: encoded) == wallpapered, "a wallpaper is saved with the project")
    var json = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
    json["wallpaper"] = "neon"
    let future = try JSONDecoder().decode(BeautifyStyle.self, from: JSONSerialization.data(withJSONObject: json))
    check(future.wallpaper == nil && future.background == BeautifyWallpaper.sunset.fallback, "an unknown wallpaper opens as its color")
    let plainKeys = Set((try JSONSerialization.jsonObject(with: JSONEncoder().encode(BeautifyStyle())) as! [String: Any]).keys)
    check(plainKeys.isDisjoint(with: ["wallpaper", "image"]), "a plain background saves no wallpaper or picture")
    check(Set(BeautifyWallpaper.allCases.map(\.title)).count == BeautifyWallpaper.allCases.count
          && BeautifyWallpaper.allCases.allSatisfy { NSColor(hexString: $0.fallback) != nil }, "every wallpaper has a name and a color")

    // The person's picture: made smaller, as JPEG, with its average color.
    let wide = splitImage(width: 4_800, height: 1_200, NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    let prepared = BeautifyStyle.backgroundImage(from: wide)
    let decoded = prepared.flatMap { NSBitmapImageRep(data: $0.data) }
    check(decoded?.pixelsWide == 2_400 && decoded?.pixelsHigh == 600 && (prepared?.data.count ?? .max) < BeautifyStyle.maxImageBytes,
          "a background picture is kept at most 2,400 pixels wide")
    check(near(prepared.flatMap { NSColor(hexString: $0.color) }, NSColor(srgbRed: 0.5, green: 0, blue: 0.5, alpha: 1), 0.08),
          "a background picture's color is its average")
    var pictured = BeautifyStyle()
    pictured.image = prepared?.data
    let reopened = try JSONDecoder().decode(BeautifyStyle.self, from: JSONEncoder().encode(pictured))
    check(pictured.isValid && reopened == pictured,
          "a background picture is saved with the project")
    pictured.image = Data(count: BeautifyStyle.maxImageBytes + 1)
    check(!pictured.isValid, "a picture that's too large isn't a valid background")

    // Saved presets: kept in settings, a few at most, broken ones left out.
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-presets-" + UUID().uuidString)!)
    check(settings.beautifyPresets.isEmpty, "there are no saved presets at first")
    let presets = (0..<20).map { BeautifyPreset(name: "Preset \($0)", style: BeautifyStyle(ratio: .story, padding: CGFloat($0))) }
    settings.beautifyPresets = presets
    check(settings.beautifyPresets == Array(presets.prefix(BeautifyPreset.limit)), "saved presets are kept, \(BeautifyPreset.limit) at most")
    settings.defaults.set(Data(#"[{"name":"Broken","style":{"padding":9999}},{"name":"Good","style":{"ratio":"9:16"}}]"#.utf8), forKey: "ENShot.BeautifyPresets")
    check(settings.beautifyPresets.map(\.name) == ["Good"] && settings.beautifyPresets.first?.style.ratio == .story,
          "saved presets with impossible values are left out")
    settings.defaults.set("garbage", forKey: "ENShot.BeautifyPresets")
    check(settings.beautifyPresets.isEmpty, "unreadable saved presets read as none")
}

/// The default's and the saved presets' background pictures are kept in files beside the settings, not in them.
private func runBeautifyImageFileChecks() throws {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-background-files-" + UUID().uuidString)!)
    // A folder of these settings' own; one left by settings since released is cleared first.
    let files = settings.beautifyImages.directory
    try? FileManager.default.removeItem(at: files)
    defer { try? FileManager.default.removeItem(at: files) }
    func picture(_ white: CGFloat) -> Data { BeautifyStyle.backgroundImage(from: splitImage(width: 400, height: 300, NSColor(white: white, alpha: 1), .white))!.data }
    func pictures() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: files.path)) ?? []) }
    var pictured = BeautifyStyle(ratio: .auto, padding: 40)
    pictured.image = picture(0.2)
    settings.defaultBeautify = pictured
    let stored = settings.defaults.data(forKey: "ENShot.Beautify") ?? Data()
    let name = settings.defaults.string(forKey: "ENShot.BeautifyImageFile") ?? ""
    check(settings.defaultBeautify == pictured && pictures() == [name] && stored.count < 2_000
          && (try? JSONDecoder().decode(BeautifyStyle.self, from: stored))?.image == nil,
          "the default background's picture is kept in a file, not in the settings (\(stored.count) bytes)")

    var other = pictured
    other.image = picture(0.6)
    settings.beautifyPresets = [BeautifyPreset(name: "Same", style: pictured), BeautifyPreset(name: "Other", style: other), BeautifyPreset(name: "Plain", style: BeautifyStyle())]
    let presets = settings.defaults.data(forKey: "ENShot.BeautifyPresets")?.count ?? .max
    check(settings.beautifyPresets.map(\.style) == [pictured, other, BeautifyStyle()] && pictures().count == 2 && presets < 4_000,
          "saved presets keep their pictures in files, one for each picture (\(presets) bytes)")
    settings.beautifyPresets = [BeautifyPreset(name: "Plain", style: BeautifyStyle())]
    check(pictures() == [name], "a picture no preset uses any more is removed, the default's kept")
    settings.defaultBeautify = BeautifyStyle()
    check(pictures().isEmpty && settings.defaults.string(forKey: "ENShot.BeautifyImageFile") == nil, "and so is the default's once it's replaced")

    // Earlier versions kept the picture inside the settings: it's still read, and moves to a file when saved again.
    settings.defaults.set(try JSONEncoder().encode([BeautifyPreset(name: "Earlier", style: pictured)]), forKey: "ENShot.BeautifyPresets")
    check(settings.beautifyPresets.first?.style == pictured, "a preset an earlier version saved with its picture inside keeps it")
    settings.beautifyPresets = settings.beautifyPresets
    check(pictures() == [name] && settings.beautifyPresets.first?.style == pictured, "saving it again moves its picture to a file")
    // A file that's gone, or a name that isn't one of these files, leaves the color kept beside the picture.
    let missing = String(repeating: "0", count: 64) + ".jpg"
    settings.defaults.set(Data(##"[{"name":"Gone","style":{"background":"#336699"},"imageFile":"\##(missing)"}]"##.utf8), forKey: "ENShot.BeautifyPresets")
    check(settings.beautifyPresets.first.map { $0.style.image == nil && $0.style.background == "#336699" } == true, "a preset whose picture is gone keeps its color")
    settings.defaults.set("../\(name)", forKey: "ENShot.BeautifyImageFile")
    check(settings.defaultBeautify.image == nil, "only a picture file's own name is read")
}

/// Settings' Default style lists the saved presets after the built-in ones, and a default saved in the editor as Custom.
private func runBeautifySettingsChecks() {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-default-style-" + UUID().uuidString)!)
    let launch = BeautifyStyle(ratio: .story, padding: 30).with(.lagoon)
    settings.beautifyPresets = [BeautifyPreset(name: "Launch", style: launch), BeautifyPreset(name: BeautifyStyle.presets[0].name, style: BeautifyStyle(ratio: .auto, padding: 10))]
    let hotKeys = HotKeyManager(settings: settings)
    defer { hotKeys.unregisterAll() }
    func popup() -> NSPopUpButton? {
        let window = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: TestEnv.store("default-style"))
        window.select(.annotation)
        return window.window?.contentView?.descendant("settings.beautifyPreset", as: NSPopUpButton.self)
    }
    let menu = popup()
    check(menu?.itemTitles == BeautifyStyle.presets.map(\.name) + ["Launch"] && menu?.indexOfSelectedItem == 0,
          "Default style offers the saved presets after the built-in ones, one per name")
    menu?.selectItem(withTitle: "Launch")
    if let menu { menu.sendAction(menu.action, to: menu.target) }
    check(settings.defaultBeautify == launch, "choosing a saved preset makes it the default style")
    settings.defaultBeautify = BeautifyStyle(ratio: .auto, padding: 22)
    let custom = popup()
    check(custom?.titleOfSelectedItem == L("Custom") && custom?.numberOfItems == BeautifyStyle.presets.count + 2,
          "a default saved in the editor shows as Custom")
}

private func runBeautifyRenderChecks() throws {
    let content = splitImage(width: 200, height: 100, .white, .white)
    let size = NSSize(width: 100, height: 50)
    // Each wallpaper is a gradient with glows, and they all differ.
    var corners: [[(CGFloat, CGFloat, CGFloat)]] = []
    for wallpaper in BeautifyWallpaper.allCases {
        let style = BeautifyStyle(ratio: .auto, padding: 40, cornerRadius: 0, shadow: 0).with(wallpaper)
        let raster = TestRaster(try BeautifyRenderer.render(content, logicalSize: size, style: style))!
        let points = [(4, 4), (raster.width - 5, 4), (4, raster.height - 5), (raster.width - 5, raster.height - 5)].map { components(raster.colorAt(x: $0.0, y: $0.1)) }
        let spread = points.map { abs($0.0 - points[0].0) + abs($0.1 - points[0].1) + abs($0.2 - points[0].2) }.max() ?? 0
        check(raster.width == 360 && spread > 0.12 && near(raster.colorAt(x: 180, y: 130), .white, 0.02),
              "the \(wallpaper.rawValue) wallpaper shades across the background around the screenshot")
        corners.append(points)
    }
    let distinct = corners.indices.allSatisfy { a in corners.indices.allSatisfy { b in
        a == b || zip(corners[a], corners[b]).contains { abs($0.0 - $1.0) + abs($0.1 - $1.1) + abs($0.2 - $1.2) > 0.1 }
    } }
    check(distinct, "every wallpaper looks different")
    // Exports at 1× and 2× draw the same wallpaper.
    let lagoon = BeautifyStyle(ratio: .auto, padding: 40, cornerRadius: 0, shadow: 0).with(.lagoon)
    let one = TestRaster(try BeautifyRenderer.render(splitImage(width: 100, height: 50, .white, .white), logicalSize: size, style: lagoon))!
    let two = TestRaster(try BeautifyRenderer.render(content, logicalSize: size, style: lagoon))!
    check(two.width == one.width * 2 && [(10, 10), (160, 20), (30, 100)].allSatisfy { near(one.colorAt(x: $0.0, y: $0.1), two.colorAt(x: $0.0 * 2 + 1, y: $0.1 * 2 + 1)!, 0.03) },
          "a Retina export draws the wallpaper at the same places")

    // A picture fills the background, cropped evenly: red on the left, blue on the right.
    var pictured = BeautifyStyle(ratio: .wide, padding: 40, cornerRadius: 0, shadow: 0)
    let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    pictured.image = BeautifyStyle.backgroundImage(from: splitImage(width: 400, height: 400, red, blue))?.data
    let picture = TestRaster(try BeautifyRenderer.render(content, logicalSize: size, style: pictured))!
    check(near(picture.colorAt(x: 6, y: picture.height / 2), red, 0.08) && near(picture.colorAt(x: picture.width - 7, y: picture.height / 2), blue, 0.08)
          && near(picture.colorAt(x: picture.width / 2, y: picture.height / 2), .white, 0.02),
          "a picture background fills the canvas behind the screenshot")
    // Over a wallpaper too: the picture is what shows.
    var both = pictured.with(.graphite)
    both.image = pictured.image
    let over = TestRaster(try BeautifyRenderer.render(content, logicalSize: size, style: both))!
    check(near(over.colorAt(x: 6, y: over.height / 2), red, 0.08), "a picture is drawn over a wallpaper")
}

private func runBeautifyBalanceChecks() throws {
    // 400×300 points at 2×: content at x 40–200 and 30–130 from the top, so margins of 40, 200, 30 and 170.
    let image = marginFixture(content: [CGRect(x: 80, y: 60, width: 320, height: 200)])
    let logical = NSSize(width: 400, height: 300)
    let balanced = BeautifyRenderer.balancedCrop(of: image, logicalSize: logical, within: nil, keeping: [])
    check(near(balanced, CGRect(x: 10, y: 140, width: 220, height: 160)), "Auto Balance crops to the content with its smallest margin all round (\(balanced.map { "\($0)" } ?? "none"))")
    // Annotations outside the content stay in.
    let note = NSRect(x: 300, y: 20, width: 40, height: 40)
    let kept = BeautifyRenderer.balancedCrop(of: image, logicalSize: logical, within: nil, keeping: [note])
    check(kept.map { $0.contains(note) && $0.contains(CGRect(x: 40, y: 170, width: 160, height: 100)) } == true, "Auto Balance keeps annotations in the crop")
    // Within a crop: margins are measured inside it.
    let within = CGRect(x: 0, y: 100, width: 300, height: 200)
    let inside = BeautifyRenderer.balancedCrop(of: image, logicalSize: logical, within: within, keeping: [])
    check(near(inside, CGRect(x: 10, y: 140, width: 220, height: 160)) && inside.map { within.contains($0) } == true,
          "Auto Balance measures margins inside the current crop")
    // Any background color, around content in two places: x 50–100 and 250–280, 50–100 and 200–230 from the top.
    let yellow = marginFixture(background: NSColor(hex: 0xF4D35E), content: [CGRect(x: 100, y: 100, width: 100, height: 100), CGRect(x: 500, y: 400, width: 60, height: 60)])
    let colored = BeautifyRenderer.balancedCrop(of: yellow, logicalSize: logical, within: nil, keeping: [])
    check(near(colored, CGRect(x: 0, y: 20, width: 330, height: 280)), "Auto Balance measures any background color (\(colored.map { "\($0)" } ?? "none"))")
    // Nothing to measure: noise, or one color all over.
    check(BeautifyRenderer.balancedCrop(of: testImage(), logicalSize: NSSize(width: 300, height: 200), within: nil, keeping: []) == nil,
          "a screenshot without a one-color edge isn't cropped")
    check(BeautifyRenderer.balancedCrop(of: marginFixture(content: []), logicalSize: logical, within: nil, keeping: []) == nil,
          "an empty screenshot isn't cropped")
}

/// Beautify applied to every new capture, but for one delivered without it (⇧ held at the overlay's Done).
private func runAutoBeautifyChecks() throws {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-auto-beautify-" + UUID().uuidString)!)
    settings.autoApplyBeautify = true
    settings.showQuickOverlay = false; settings.copyAfterCapture = false; settings.saveAfterCapture = false; settings.openEditorAfterCapture = false
    let store = TestEnv.store("auto-beautify")
    let framed = CaptureActions.deliver(try TestEnv.document(title: "Framed"), store: store, settings: settings)
    let plain = CaptureActions.deliver(try TestEnv.document(title: "Plain"), store: store, settings: settings, autoBeautify: false)
    check(framed?.beautify != nil && framed?.beautify == settings.defaultBeautify, "with Apply to every new capture on, a capture gets the default Beautify")
    check(plain != nil && plain?.beautify == nil && (try? store.load(plain!.id))?.beautify == nil, "one delivered without it is saved plain")

    // Only window captures: the others stay plain.
    func delivered(_ kind: CaptureKind?) throws -> CaptureDocument? {
        var document = try TestEnv.document(title: "Kind")
        document.kind = kind
        return CaptureActions.deliver(document, store: store, settings: settings)
    }
    settings.autoBeautifiesWindowsOnly = true
    let window = try delivered(.window)
    let others = try [CaptureKind.area, .fullscreen, .scrolling].map(delivered)
    check(window?.beautify == settings.defaultBeautify && others.allSatisfy { $0 != nil && $0?.beautify == nil },
          "with Only window captures on, a window capture gets the default Beautify and area, full-screen and scrolling captures don't")
    settings.autoApplyBeautify = false
    let off = try delivered(.window)
    check(off != nil && off?.beautify == nil && !settings.autoBeautifies(.window), "Only window captures does nothing while Apply is off")

    // Settings › Annotation: the switch under Apply to every new capture, usable only while that is on.
    let hotKeys = HotKeyManager(settings: settings)
    defer { hotKeys.unregisterAll() }
    let preferences = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: TestEnv.store("auto-beautify-settings"))
    preferences.select(.annotation)
    let page = preferences.window?.contentView
    let apply = page?.descendant("settings.autoBeautify", as: NSSwitch.self)
    let onlyWindows = page?.descendant("settings.autoBeautifyWindowsOnly", as: NSSwitch.self)
    check(apply?.state == .off && onlyWindows?.state == .on && onlyWindows?.isEnabled == false
          && onlyWindows?.accessibilityLabel() == L("Only window captures"), "Settings shows Only window captures, dimmed while Apply is off")
    apply?.performClick(nil)
    check(settings.autoApplyBeautify && onlyWindows?.isEnabled == true, "turning Apply on makes it usable")
    onlyWindows?.performClick(nil)
    check(!settings.autoBeautifiesWindowsOnly && settings.autoBeautifies(.area), "and turning it off beautifies every capture again")
    preferences.window?.close()

    // The editor's Beautify pane, which works on the app's own settings.
    let shared = AppSettings.shared.defaults
    let keys = ["AutoApplyBeautify", "AutoApplyBeautifyWindowsOnly", "Beautify", "BeautifyImageFile"].map { "ENShot." + $0 }
    let saved = keys.map { shared.object(forKey: $0) }
    defer { for (key, value) in zip(keys, saved) { shared.set(value, forKey: key) } }
    AppSettings.shared.autoApplyBeautify = false; AppSettings.shared.autoBeautifiesWindowsOnly = false
    let controller = ProjectEditorController(document: try TestEnv.document(title: "Auto Beautify", annotations: []))
    let editor = controller.window!
    editor.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    editor.makeKeyAndOrderFront(nil)
    defer { editor.orderOut(nil) }
    controller.selectInspector(.beautify)
    editor.layoutIfNeeded()
    let automatic = editor.contentView?.descendant("editor.beautify.autoApply", as: NSButton.self)
    let windowsOnly = editor.contentView?.descendant("editor.beautify.autoWindowsOnly", as: NSButton.self)
    check(windowsOnly?.title == L("Only window captures") && windowsOnly?.isEnabled == false && windowsOnly?.isHiddenOrHasHiddenAncestor == false,
          "the editor's Beautify pane has Only window captures under Apply automatically, unusable while that is off")
    automatic?.performClick(nil)
    windowsOnly?.performClick(nil)
    check(AppSettings.shared.autoApplyBeautify && windowsOnly?.isEnabled == true && AppSettings.shared.autoBeautifiesWindowsOnly,
          "with Apply on, it narrows Apply to window captures")
    windowsOnly?.scrollToVisible(windowsOnly?.bounds ?? .zero)
    try snapshot(controller, name: "editor-beautify-auto-windows-only")
}

/// The desktop picture as a background, from its swatch beside the wallpapers.
private func runDesktopPictureChecks() throws {
    let previous = DesktopPicture.url
    defer { DesktopPicture.url = previous }
    let file = TestEnv.temporary.appendingPathComponent("desktop-\(UUID().uuidString).png")
    let teal = NSColor(srgbRed: 0.1, green: 0.6, blue: 0.6, alpha: 1), pink = NSColor(srgbRed: 0.9, green: 0.3, blue: 0.5, alpha: 1)
    try pngData(splitImage(width: 600, height: 400, teal, pink)).write(to: file)
    check(DesktopPicture.pixelCount(at: file) == 240_000 && DesktopPicture.image(at: file, side: 96).map { $0.width == 96 && $0.height == 64 } == true,
          "a desktop picture's size is read from its header, and its preview made small")
    DesktopPicture.url = { _ in file }

    let controller = ProjectEditorController(document: try TestEnv.document(title: "Desktop", annotations: []))
    let canvas = controller.canvas
    let window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    controller.selectInspector(.beautify)
    window.layoutIfNeeded()
    let content = window.contentView!
    let desktop = content.descendant("editor.beautify.desktop", as: EditorBackgroundSwatch.self)!
    let picture = content.descendant("editor.beautify.image", as: EditorBackgroundSwatch.self)!
    let deadline = Date(timeIntervalSinceNow: 3)
    while desktop.painter == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    check(desktop.accessibilityLabel() == L("Desktop Picture") && !desktop.isHiddenOrHasHiddenAncestor && desktop.painter != nil && desktop.symbol == nil,
          "beside the wallpapers, a swatch previews the desktop picture, named for VoiceOver")

    desktop.performClick(nil)
    check(canvas.document.beautify?.enabled == true && canvas.document.beautify?.image != nil && canvas.document.beautify?.wallpaper == nil,
          "a click makes the desktop picture the background")
    check(desktop.accessibilityValue() as? String == L("Selected") && picture.accessibilityValue() == nil && picture.symbol == "photo",
          "it shows chosen as the desktop picture, not as a picture of one's own")
    let rendered = TestRaster(try canvas.document.renderedCGImage())!
    check(near(rendered.colorAt(x: 3, y: rendered.height / 2), teal, 0.12) && near(rendered.colorAt(x: rendered.width - 4, y: rendered.height / 2), pink, 0.12),
          "the export shows the desktop picture behind the screenshot")
    try snapshot(controller, name: "beautify-desktop-picture")
    canvas.undo()
    check(canvas.document.beautify?.image == nil && desktop.accessibilityValue() == nil, "the desktop picture is undone")

    // A desktop showing no one picture (a folder of them, say) changes nothing.
    DesktopPicture.url = { _ in TestEnv.temporary }
    desktop.performClick(nil)
    DesktopPicture.url = { _ in nil }
    desktop.performClick(nil)
    check(canvas.document.beautify?.image == nil, "without a desktop picture to read, the background stays")
    window.close()
}

/// G30: a window capture's shadow, turned off and on in the Beautify tab. Off, the canvas shows the window alone with its
/// corners clear, as it's exported; a background frames the window alone too.
private func runWindowShadowEditorChecks() throws {
    let plain = ProjectEditorController(document: try TestEnv.document(title: "Area", annotations: []))
    plain.selectInspector(.beautify)
    plain.window!.layoutIfNeeded()
    check(plain.window!.contentView!.descendant("editor.beautify.windowShadow")?.isHiddenOrHasHiddenAncestor != false,
          "a capture that isn't a window's has no Window Shadow")
    plain.window!.orderOut(nil)

    // A 300 × 200 capture: a window at (40, 30), 220 × 140 with 12 pt corners, in its shadow.
    var document = try TestEnv.document(title: "Window", annotations: [])
    let frame = CGRect(x: 40, y: 30, width: 220, height: 140)
    document.windowShadow = WindowShadow(window: frame, radius: 12)
    let editor = ProjectEditorController(document: document)
    let canvas = editor.canvas, window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }
    editor.selectInspector(.beautify)
    window.layoutIfNeeded()
    let content = window.contentView!
    let toggle = content.descendant("editor.beautify.windowShadow", as: NSSwitch.self)
    var note: NSView? { content.descendant("editor.beautify.windowShadowNote") }
    check(toggle.map { !$0.isHiddenOrHasHiddenAncestor && $0.state == .on && $0.isEnabled && $0.accessibilityLabel() == L("Window Shadow") } == true
          && note?.isHiddenOrHasHiddenAncestor == true,
          "a window capture's Beautify tab has Window Shadow, on, named for VoiceOver")
    check(canvas.frame.size == NSSize(width: 300, height: 200), "with its shadow the canvas shows the whole capture")
    toggle?.state = .off
    if let toggle { _ = toggle.sendAction(toggle.action, to: toggle.target) }
    window.layoutIfNeeded()
    check(canvas.document.windowShadow?.shown == false && canvas.undoManager?.undoActionName == L("Window Shadow") && canvas.frame.size == frame.size,
          "turning it off shows the window alone, in one undo step (\(canvas.frame.size))")
    // The editor's own drop shadow under the canvas follows the window's corners: none of it shows past them.
    let corner = CGPoint(x: 1, y: 1)
    check(canvas.shadowPathForTesting.map { !$0.contains(corner) && $0.contains(CGPoint(x: 110, y: 70)) } == true,
          "the canvas's drop shadow has the window's rounded corners")
    if let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) {
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        if let shown = rep.cgImage.flatMap(TestRaster.init) {
            let w = shown.width, h = shown.height
            let corners = [(1, 1), (w - 2, 1), (1, h - 2), (w - 2, h - 2)].map { shown.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? 1 }
            check(corners.allSatisfy { $0 < 0.1 } && (shown.colorAt(x: w / 2, y: h / 2)?.alphaComponent ?? 0) > 0.9,
                  "the canvas clears the window's rounded corners, as the export does (\(corners.map { String(format: "%.2f", $0) }))")
        } else {
            check(false, "the canvas draws the window alone")
        }
    }
    canvas.undo()
    check(canvas.document.windowShadow?.shown == true && canvas.frame.size == NSSize(width: 300, height: 200), "undo puts the shadow back")
    // Rotate Right turns the window with the image, and undo turns it back.
    canvas.turn(.right)
    check(canvas.document.windowShadow?.window.size == NSSize(width: 140, height: 220), "the window turns with the image")
    canvas.undo()
    check(canvas.document.windowShadow?.window == frame, "undoing the turn puts the window back where it was")

    // A background frames the window alone: the switch gives way to Beautify's Shadow.
    var style = BeautifyStyle.presets[0].style
    style.enabled = true
    canvas.setBeautify(style)
    window.layoutIfNeeded()
    check(toggle?.isEnabled == false && toggle?.state == .off && note?.isHiddenOrHasHiddenAncestor == false,
          "with a background, Window Shadow is off and says the background frames the window")
    check(canvas.contentFrameInView.size == frame.size, "the background frames the window, not its shadow")
    canvas.undo()
    toggle?.state = .off
    if let toggle { _ = toggle.sendAction(toggle.action, to: toggle.target) }
    try snapshot(editor, name: "editor-window-shadow")
}

private func runBeautifyEditorChecks() throws {
    let key = "ENShot.BeautifyPresets"
    let savedPresets = AppSettings.shared.defaults.object(forKey: key)
    defer { AppSettings.shared.defaults.set(savedPresets, forKey: key) }
    AppSettings.shared.defaults.removeObject(forKey: key)

    let image = marginFixture(content: [CGRect(x: 80, y: 60, width: 320, height: 200)])
    let document = try CaptureDocument(image: image, logicalSize: NSSize(width: 400, height: 300), title: "Balance")
    let controller = ProjectEditorController(document: document)
    let canvas = controller.canvas
    let window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    controller.selectInspector(.beautify)
    window.layoutIfNeeded()
    let content = window.contentView!

    // Auto Balance: a crop with even margins and a centered background, undone in one step.
    check(canvas.document.beautify == nil && canvas.document.crop == nil, "the fixture starts without a background or crop")
    content.descendant("editor.beautify.balance", as: NSButton.self)!.performClick(nil)
    check(near(canvas.document.crop, CGRect(x: 10, y: 140, width: 220, height: 160)) && canvas.document.beautify?.enabled == true
          && canvas.document.beautify?.alignment == 4, "Auto Balance crops evenly and centers the screenshot on a background")
    let balancedSize = try canvas.document.renderedCGImage()
    let expected = BeautifyRenderer.canvasSize(content: canvas.document.crop!.size, style: canvas.document.beautify!)
    check(balancedSize.width == Int(expected.width * 2), "the export is the balanced crop on its background")
    canvas.undo()
    check(canvas.document.crop == nil && canvas.document.beautify == nil, "Auto Balance is undone in one step")

    // Wallpapers and pictures.
    let wallpaper = content.descendant("editor.beautify.wallpaper.2", as: EditorBackgroundSwatch.self)!
    check(wallpaper.accessibilityLabel() == BeautifyWallpaper.allCases[2].title, "wallpapers are named for VoiceOver")
    wallpaper.performClick(nil)
    check(canvas.document.beautify?.wallpaper == BeautifyWallpaper.allCases[2] && wallpaper.accessibilityValue() as? String == L("Selected"),
          "choosing a wallpaper sets the background and shows it chosen")
    try snapshot(controller, name: "beautify-wallpaper-editor")
    content.descendant("editor.beautify.background.3", as: SwatchButton.self)!.performClick(nil)
    check(canvas.document.beautify?.wallpaper == nil && canvas.document.beautify?.background == "#FFFFFF" && wallpaper.accessibilityValue() == nil,
          "a color swatch replaces the wallpaper")
    canvas.undo()
    check(canvas.document.beautify?.wallpaper == BeautifyWallpaper.allCases[2], "the swatch is undone back to the wallpaper")
    let pane = content.descendant("editor.pane.beautify", as: EditorBeautifyPane.self)!
    let picture = content.descendant("editor.beautify.image", as: EditorBackgroundSwatch.self)!
    check(picture.accessibilityLabel() == L("Choose Image…"), "the picture button is named for VoiceOver")
    check(pane.applyBackgroundImage(splitImage(width: 300, height: 200, .systemOrange, .systemPurple)) && canvas.document.beautify?.image != nil
          && picture.accessibilityValue() as? String == L("Selected") && wallpaper.accessibilityValue() == nil,
          "a chosen picture becomes the background")
    let rendered = TestRaster(try canvas.document.renderedCGImage())!
    check(!near(rendered.colorAt(x: 4, y: rendered.height / 2), rendered.colorAt(x: rendered.width - 5, y: rendered.height / 2)!, 0.1),
          "the export shows the picture behind the screenshot")
    canvas.undo()
    check(canvas.document.beautify?.image == nil, "choosing a picture is undone")

    // Ratios from the menu.
    let ratios = content.descendant("editor.beautify.ratio", as: NSPopUpButton.self)!
    check(ratios.numberOfItems == BeautifyRatio.allCases.count && ratios.accessibilityLabel() == L("Aspect Ratio"), "the ratio menu lists every ratio")
    ratios.selectItem(at: BeautifyRatio.allCases.firstIndex(of: .story)!)
    ratios.sendAction(ratios.action, to: ratios.target)
    let story = try canvas.document.renderedCGImage()
    check(canvas.document.beautify?.ratio == .story && abs(CGFloat(story.width) / CGFloat(story.height) - 9.0 / 16.0) < 0.01,
          "choosing 9:16 exports a tall image")

    // Saved presets: named pills that apply the style, kept for every capture.
    pane.savePreset(named: "  Launch story  ")
    let saved = content.descendant("editor.beautify.saved.0", as: NSButton.self)
    check(AppSettings.shared.beautifyPresets.map(\.name) == ["Launch story"] && saved?.title == "Launch story", "a saved preset gets a pill")
    content.descendant("editor.beautify.preset.1", as: NSButton.self)!.performClick(nil)
    check(canvas.document.beautify?.ratio == .auto, "a built-in preset changes the ratio")
    saved?.performClick(nil)
    check(canvas.document.beautify?.ratio == .story && canvas.document.beautify?.wallpaper == BeautifyWallpaper.allCases[2],
          "a saved preset brings its whole style back")
    pane.savePreset(named: "Launch story")
    check(AppSettings.shared.beautifyPresets.count == 1, "saving under the same name replaces the preset")
    pane.savePreset(named: "   ")
    check(AppSettings.shared.beautifyPresets.count == 1, "a preset needs a name")
    check(saved?.menu?.items.contains { $0.title == L("Export Preset…") } == true, "a saved preset's menu also exports its portable style")
    let delete = saved?.menu?.items.first { $0.title == L("Delete Preset") }
    check(delete?.title == L("Delete Preset"), "a saved preset's menu deletes it")
    if let delete, let action = delete.action { NSApp.sendAction(action, to: delete.target, from: delete) }
    check(AppSettings.shared.beautifyPresets.isEmpty && content.descendant("editor.beautify.saved.0") == nil, "deleting a preset removes its pill")

    // Legacy scroll bar (17 pt, as on a Mac with a mouse): both 6-column swatch grids must fit inside the clip view.
    window.contentView?.layoutSubtreeIfNeeded()
    let beautifyScroll = pane.allSubviews.compactMap { $0 as? NSScrollView }.first
    let swatchGrids = pane.allSubviews.compactMap { $0 as? NSGridView }.filter { $0.numberOfColumns == 6 }
    if let beautifyScroll, swatchGrids.count == 2 {
        let previousStyle = beautifyScroll.scrollerStyle
        let previousAutohides = beautifyScroll.autohidesScrollers
        beautifyScroll.scrollerStyle = .legacy
        beautifyScroll.autohidesScrollers = false
        beautifyScroll.tile()
        window.contentView?.layoutSubtreeIfNeeded()
        let clipWidth = beautifyScroll.contentView.bounds.width
        let documentWidth = beautifyScroll.documentView?.frame.width ?? .infinity
        let fits = swatchGrids.allSatisfy { grid in
            let frame = grid.convert(grid.bounds, to: beautifyScroll.contentView)
            return frame.maxX <= clipWidth - 15 && grid.fittingSize.width <= clipWidth - 32
        }
        check(clipWidth < beautifyScroll.bounds.width && documentWidth <= clipWidth + 0.5 && fits,
              "with a legacy scroll bar, editor.pane.beautify's swatch grids fit inside the clip view (grids \(swatchGrids.map { Int($0.fittingSize.width) }), doc \(Int(documentWidth)) pt, clip \(Int(clipWidth)) pt)")
        beautifyScroll.scrollerStyle = previousStyle
        beautifyScroll.autohidesScrollers = previousAutohides
        beautifyScroll.tile()
        window.contentView?.layoutSubtreeIfNeeded()
    } else {
        check(false, "editor.pane.beautify has a vertical scroll view and two 6-column swatch grids")
    }

    controller.selectInspector(.annotate)
    window.close()
}
