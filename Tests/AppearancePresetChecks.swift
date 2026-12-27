import Cocoa

func runAppearancePresetChecks() throws {
    let domain = "ENShotTests-presets-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)!
    let settings = AppSettings(defaults: defaults)
    defer {
        defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: settings.beautifyImages.directory)
    }
    var style = BeautifyStyle()
    style.image = BeautifyStyle.backgroundImage(from: testImage(width: 60, height: 40))!.data
    style.ratio = .square
    let file = TestEnv.temporary.appendingPathComponent("team.neatshotpreset")
    let preset = AppearancePreset(name: "Team Style", screenshot: style)
    try preset.data().write(to: file)
    let read = try AppearancePreset.read(file)
    check(read.name == preset.name && read.screenshot == style, "a screenshot preset file keeps its background image and all appearance settings")
    try read.install(in: settings)
    let duplicate = try read.install(in: settings)
    check(settings.beautifyPresets.map(\.name) == ["Team Style", "Team Style (2)"] && duplicate.name == "Team Style (2)",
          "importing a preset twice keeps both styles without replacing the first")
    check(settings.beautifyPresets[0].style.image == style.image, "imported image assets survive settings persistence")
    let look = VideoLook(background: "midnight", aspect: .vertical, padding: 0.05, framing: .followPointer)
    let video = AppearancePreset(name: "Demo", video: look)
    let decoded = try JSONDecoder().decode(AppearancePreset.self, from: video.data())
    try decoded.install(in: settings)
    check(settings.videoLookPresets == [VideoLookPreset(name: "Demo", look: look)], "a portable video preset keeps its framing and named look")
    try VideoLookPreset.save(name: "Demo", look: VideoLook(), in: settings)
    check(settings.videoLookPresets.count == 1 && settings.videoLookPresets[0].look == VideoLook(),
          "explicitly saving a video preset with the same name updates that preset")
    func rejects(_ value: AppearancePreset) -> Bool { do { _ = try value.data(); return false } catch { return true } }
    var future = preset; future.version = 2
    check(rejects(future) && rejects(AppearancePreset(name: "  ", screenshot: style)), "unknown versions and blank preset names are rejected")
    check(rejects(AppearancePreset(name: "Mixed", screenshot: style, video: look)) && rejects(AppearancePreset(name: "Empty")),
          "a preset must contain exactly one screenshot or video style")
    var invalid = style; invalid.image = Data("not an image".utf8)
    check(rejects(AppearancePreset(name: "Broken image", screenshot: invalid)), "a preset cannot install an unreadable background asset")
    invalid = style; invalid.padding = 1000
    check(rejects(AppearancePreset(name: "Bad padding", screenshot: invalid)), "out-of-range screenshot styles are rejected before installation")
    settings.videoLookPresets = (0..<BeautifyPreset.limit).map { VideoLookPreset(name: "Look \($0)", look: look) }
    do { try video.install(in: settings); check(false, "a full preset library refuses the import") }
    catch { check(settings.videoLookPresets.count == BeautifyPreset.limit, "a full preset library refuses the import without losing a saved look") }
    let folder = TestEnv.temporary.appendingPathComponent("not-a-preset.neatshotpreset", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    do { _ = try AppearancePreset.read(folder); check(false, "a folder is not a preset") }
    catch { check(true, "a preset input must be a regular file") }

    let originalBundle = L10n.bundle
    defer { L10n.bundle = originalBundle }
    for (code, _) in L10n.supported {
        L10n.bundle = Bundle(url: TestEnv.projectDirectory.appendingPathComponent("Resources/Localization/\(code).lproj"))!
        let editor = ProjectEditorController(document: try TestEnv.document(title: "Preset layout", annotations: []))
        let window = editor.window!
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000)); window.orderFrontRegardless()
        editor.selectInspector(.beautify); window.layoutIfNeeded()
        let pane = window.contentView!.descendant("editor.pane.beautify")!
        for id in ["editor.beautify.importPreset", "editor.beautify.exportPreset"] {
            let button = window.contentView!.descendant(id, as: NSButton.self)!
            let rect = button.convert(button.bounds, to: pane)
            check(rect.minX >= 0 && rect.maxX <= pane.bounds.width + 1 && button.frame.width + 1 >= button.intrinsicContentSize.width,
                  "\(code): \(id) fits the inspector with its complete translated title (\(rect), \(button.intrinsicContentSize.width) pt)")
        }
        window.close()
    }
}
