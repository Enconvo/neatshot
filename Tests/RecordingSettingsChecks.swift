import Cocoa

/// Checks for recording settings, permissions and the Home card.
func runRecordingSettingsChecks() throws {
    let suite = "ENShotTests-recording-settings-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    let hotKeys = HotKeyManager(settings: settings)
    let store = TestEnv.store("recording-settings")
    let previousDevices = RecordingDevices.overrideForTesting
    RecordingDevices.overrideForTesting = (
        microphones: [.init(id: "mic-built-in", name: "MacBook Pro Microphone"), .init(id: "mic-usb", name: "USB Audio CODEC"),
                      .init(id: "mic-usb-2", name: "USB Audio CODEC")],
        cameras: [.init(id: "cam-facetime", name: "FaceTime HD Camera"), .init(id: "cam-iphone", name: "iPhone Camera")])
    defer { RecordingDevices.overrideForTesting = previousDevices }
    let previousPrompts = Permissions.promptsDisabledForTesting
    Permissions.promptsDisabledForTesting = true
    defer { Permissions.promptsDisabledForTesting = previousPrompts }

    try runRecordingSettingsModelChecks(settings: settings)
    runRecordingPermissionChecks()
    try runRecordingSettingsPageChecks(settings: settings, hotKeys: hotKeys, store: store)
    runRecordingHDRRowChecks(settings: settings, hotKeys: hotKeys, store: store)
    try runRecordingHomeCardChecks(settings: settings, hotKeys: hotKeys, store: store)
    try runRecordingPackagingChecks()
}

// MARK: - Settings model

private func runRecordingSettingsModelChecks(settings: AppSettings) throws {
    check(settings.recordingShowsQuickOverlay && settings.recordingSavesToFolder && !settings.recordingCopiesToClipboard && !settings.recordingOpensEditor,
          "after a recording: quick overlay and saving are on, copying and the editor off, as in the design")
    settings.recordingCopiesToClipboard = true
    settings.recordingSavesToFolder = false
    check(settings.recordingCopiesToClipboard && !settings.recordingSavesToFolder, "after-recording choices are kept")
    settings.recordingCopiesToClipboard = false
    settings.recordingSavesToFolder = true

    check(settings.recordingFilenameTemplate == FileNaming.defaultRecordingTemplate
          && FileNaming.defaultRecordingTemplate.contains("{date}") && FileNaming.defaultRecordingTemplate.contains("{time}"),
          "recordings have their own file name template with the date and time")
    settings.recordingFilenameTemplate = "Clip {date}"
    check(settings.recordingFilenameTemplate == "Clip {date}" && settings.filenameTemplate == FileNaming.defaultTemplate,
          "the recording file name doesn't change the screenshot file name")
    settings.recordingFilenameTemplate = ""
    check(settings.recordingFilenameTemplate == FileNaming.defaultRecordingTemplate, "an empty recording file name goes back to the default")
    settings.defaults.set(42, forKey: "ENShot.RecordingFilenameTemplate")
    check(settings.recordingFilenameTemplate == FileNaming.defaultRecordingTemplate, "a recording file name of the wrong type reads as the default")
    settings.defaults.removeObject(forKey: "ENShot.RecordingFilenameTemplate")

    // Device menus: "none" first, a missing device stays chosen, same-named devices stay apart.
    let devices = RecordingDevices.microphones()
    let menu = RecordingDevices.menu(devices, first: "None", selectedID: nil)
    check(menu.titles.count == 4 && menu.ids[0] == nil && menu.selected == 0 && Set(menu.titles).count == menu.titles.count,
          "the microphone menu starts with no microphone and gives same-named devices different titles (\(menu.titles))")
    let chosen = RecordingDevices.menu(devices, first: "None", selectedID: "mic-usb-2")
    check(chosen.selected == 3 && chosen.ids[chosen.selected] == "mic-usb-2", "the stored microphone is chosen in the menu")
    let missing = RecordingDevices.menu(devices, first: "None", selectedID: "unplugged")
    check(missing.titles.count == 5 && missing.ids[missing.selected] == "unplugged" && missing.titles.last == L("Unavailable device"),
          "a microphone that isn't connected stays chosen as unavailable instead of silently changing")
}

// MARK: - Permissions

private func runRecordingPermissionChecks() {
    for permission in Permission.allCases {
        check(!Permissions.name(permission).isEmpty, "permission \(permission) has a name")
        check(Permissions.settingsURL(permission)?.scheme == "x-apple.systempreferences", "permission \(permission) opens System Settings")
        _ = Permissions.isGranted(permission)
        _ = Permissions.canAsk(permission)
    }
    let anchors = [Permission.microphone: "Privacy_Microphone", .camera: "Privacy_Camera", .inputMonitoring: "Privacy_ListenEvent"]
    for (permission, anchor) in anchors {
        check(Permissions.settingsURL(permission)?.absoluteString.hasSuffix("?" + anchor) == true, "\(permission) opens its own privacy page")
    }
    // The answer of a prompt-free request comes back on the main thread, at once.
    var answered: Bool?
    Permissions.requestAccess(.screenRecording) { answered = $0 }
    check(answered != nil, "a permission without a separate prompt answers at once")

    var recordedWithout = 0
    let notice = Permissions.mediaAccessNotice(.microphone) { recordedWithout += 1 }
    check(notice.style == .permission && notice.title == L("Microphone access needed") && notice.actions.count == 2
          && notice.actions.contains { $0.isPrimary && $0.title == L("Open System Settings") },
          "the microphone notice offers recording without it and opening System Settings")
    notice.actions.first { !$0.isPrimary }?.handler()
    check(recordedWithout == 1, "Record Without Microphone continues the recording")
    let cameraNotice = Permissions.mediaAccessNotice(.camera) {}
    check(cameraNotice.title == L("Camera access needed") && cameraNotice.key != notice.key, "the camera has its own notice")
}

// MARK: - Settings › Recording

/// "Record in HDR" is there only on a Mac with an HDR display, and only once the editor handles HDR recordings.
private func runRecordingHDRRowChecks(settings: AppSettings, hotKeys: HotKeyManager, store: CaptureStore) {
    let available = RecordingOptions.hdrAvailable, offered = RecordingOptions.offersHDR
    defer { RecordingOptions.hdrAvailable = available; RecordingOptions.offersHDR = offered }
    func shows(available: Bool, offered: Bool) -> Bool {
        RecordingOptions.hdrAvailable = { available }
        RecordingOptions.offersHDR = offered
        let controller = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
        defer { controller.window?.close() }
        controller.select(.recording)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        return controller.window?.contentView?.descendant("settings.recording.hdr", as: NSControl.self) != nil
    }
    check(!shows(available: true, offered: false), "Record in HDR stays hidden until the editor handles HDR recordings")
    check(shows(available: true, offered: true) && !shows(available: false, offered: true),
          "once it does, Record in HDR is offered on a Mac with an HDR display only")
}

private func runRecordingSettingsPageChecks(settings: AppSettings, hotKeys: HotKeyManager, store: CaptureStore) throws {
    let controller = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
    let window = controller.window!
    controller.select(.recording)
    let root = window.contentView!
    root.layoutSubtreeIfNeeded()
    check(SettingsSection.allCases.firstIndex(of: .recording) == SettingsSection.allCases.firstIndex(of: .capture)! + 1,
          "Recording follows Capture in the sidebar, as in the design")
    check(root.descendant("settings.shortcut.recordScreen", as: ShortcutRecorderButton.self) != nil, "the Recording page changes the Record Screen shortcut")

    func click(_ identifier: String) {
        guard let control = root.descendant(identifier, as: NSControl.self) else { check(false, "\(identifier) exists"); return }
        control.sendAction(control.action, to: control.target)
    }
    func segment(_ identifier: String, _ index: Int) {
        root.descendant(identifier, as: NSSegmentedControl.self)?.selectedSegment = index
        click(identifier)
    }
    func popup(_ identifier: String, _ index: Int) {
        root.descendant(identifier, as: NSPopUpButton.self)?.selectItem(at: index)
        click(identifier)
    }
    segment("settings.recording.format", 1)
    segment("settings.recording.fps", 1)
    segment("settings.recording.quality", 0)
    segment("settings.recording.codec", 1)
    popup("settings.recording.countdown", 0)
    segment("settings.recording.cameraShape", 1)
    segment("settings.recording.cameraSize", 2)
    segment("settings.recording.keystrokeScope", 1)
    var options = settings.recordingOptions
    check(options.format == .gif && options.framesPerSecond == 60 && options.quality == .high && options.codec == .hevc && options.countdown == 0
          && options.cameraShape == .roundedRect && options.cameraSize == .large && options.keystrokeScope == .all,
          "every Recording choice is saved into the recording options, without undoing the others")
    let example = root.descendant("settings.recording.filename.example", as: NSTextField.self)
    check(example?.stringValue.hasSuffix(".gif") == true, "the file name example follows the GIF format (\(example?.stringValue ?? "-"))")

    for identifier in ["settings.recording.systemAudio", "settings.recording.separateTracks", "settings.recording.cursor", "settings.recording.clicks"] {
        guard let toggle = root.descendant(identifier, as: NSSwitch.self) else { check(false, "\(identifier) exists"); continue }
        toggle.state = .off
        click(identifier)
    }
    options = settings.recordingOptions
    check(!options.recordsSystemAudio && !options.separateAudioTracks && !options.showsCursor && !options.showsClicks, "the switches turn recording options off")
    if let drawn = root.descendant("settings.recording.pointerInPicture", as: NSSwitch.self) {
        check(drawn.state == .off && !options.pointerInPicture, "the pointer is recorded beside the video unless asked otherwise")
        drawn.state = .on
        click("settings.recording.pointerInPicture")
        check(settings.recordingOptions.pointerInPicture, "the pointer can be drawn into the recording file")
    } else { check(false, "Settings offers drawing the pointer into the recording file") }
    if let red = root.descendant("settings.recording.clickColor.1", as: SwatchButton.self) {
        red.performClick(nil)
        check(settings.recordingOptions.clickColor == Theme.annotationRed.hexString && red.isChosen
              && root.descendant("settings.recording.clickColor.0", as: SwatchButton.self)?.isChosen == false, "a click ring color can be picked")
    } else { check(false, "the click ring colors are shown") }

    popup("settings.recording.microphone", 2)
    check(settings.recordingOptions.microphoneID == "mic-usb", "the microphone menu stores the device's ID")
    popup("settings.recording.microphone", 0)
    check(settings.recordingOptions.microphoneID == nil, "Don't record the microphone stores no device")
    popup("settings.recording.camera", 2)
    check(settings.recordingOptions.cameraID == "cam-iphone", "the camera menu stores the device's ID")

    for (identifier, read) in [("settings.afterRecording.copy", { settings.recordingCopiesToClipboard }), ("settings.afterRecording.edit", { settings.recordingOpensEditor })] {
        guard let box = root.descendant(identifier, as: NSSwitch.self) else { check(false, "\(identifier) exists"); continue }
        box.performClick(nil)
        check(read(), "\(identifier) turns on")
    }

    if let field = root.descendant("settings.recording.filename", as: NSTextField.self) {
        field.stringValue = "Demo {app}"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        check(settings.recordingFilenameTemplate == "Demo {app}" && settings.filenameTemplate == FileNaming.defaultTemplate,
              "typing a recording file name saves it, and only it")
        check(root.descendant("settings.recording.filename.example", as: NSTextField.self)?.stringValue.contains("Demo") == true,
              "the example follows the typed file name")
        settings.recordingFilenameTemplate = ""
    } else { check(false, "the recording file name field exists") }

    // Every control on the page is reachable with Tab.
    var chain: [String] = []
    var next = window.initialFirstResponder
    var seen: [NSView] = []
    while let view = next, !seen.contains(where: { $0 === view }), seen.count < 300 {
        seen.append(view)
        chain.append(view.identifier?.rawValue ?? "")
        next = view.nextKeyView
    }
    check(["settings.shortcut.recordScreen", "settings.recording.format", "settings.recording.microphone", "settings.recording.filename",
           "settings.recording.camera"].allSatisfy(chain.contains), "Tab reaches the Recording controls (\(chain.filter { $0.hasPrefix("settings.recording") }.count))")

    // Permissions page lists the recording switches.
    controller.select(.permissions)
    for name in ["microphone", "camera", "input"] {
        check(window.contentView?.descendant("settings.permission." + name) != nil
              && window.contentView?.descendant("settings.permission." + name + ".status") != nil, "Permissions shows the \(name) switch")
    }
    check(window.contentView?.descendant("settings.permission.screen") != nil && window.contentView?.descendant("settings.permission.events") != nil,
          "the screen and event switches keep their identifiers")

    // Snapshots, in the design's options.
    settings.recordingOptions = {
        var options = RecordingOptions()
        options.microphoneID = "mic-built-in"
        options.cameraID = "cam-facetime"
        return options
    }()
    let narrow = NSSize(width: 860, height: 640), wide = NSSize(width: 1280, height: 900)
    for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
        window.appearance = NSAppearance(named: appearance)
        controller.select(.recording)
        try shoot(window, "rec-settings-recording-wide-\(look)", size: wide)
        let grid = window.contentView?.allSubviews.first { $0 is SettingsGrid } as? SettingsGrid
        check(grid?.columns.count == 2, "Recording settings sit in two columns in a wide window (\(look))")
        try shoot(window, "rec-settings-recording-narrow-\(look)", size: narrow)
        check(grid?.columns.count == 1, "Recording settings sit in one column in a narrow window (\(look))")
        controller.select(.permissions)
        try shoot(window, "rec-settings-permissions-\(look)", size: wide)
    }
    for code in ["zh-Hans", "ja"] {
        try withLanguage(code) {
            let localized = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
            localized.window!.appearance = NSAppearance(named: .darkAqua)
            localized.select(.recording)
            try shoot(localized.window!, "rec-settings-recording-\(code)-wide-dark", size: wide)
            try shoot(localized.window!, "rec-settings-recording-\(code)-narrow-dark", size: narrow)
            localized.window!.orderOut(nil)
        }
    }
    window.orderOut(nil)
    settings.recordingOptions = RecordingOptions()
}

// MARK: - Home

private func runRecordingHomeCardChecks(settings: AppSettings, hotKeys: HotKeyManager, store: CaptureStore) throws {
    let guides = TestEnv.temporary.appendingPathComponent("recording-settings-guides", isDirectory: true)
    let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
    waitForHistory(main.index)
    main.select(.home)
    let root = main.window!.contentView!
    root.layoutSubtreeIfNeeded()
    guard let card = root.descendant("home.action.recordScreen", as: HomeRecordingCard.self) else {
        check(false, "Home shows the screen recording card")
        return
    }
    let previous = HomeViewController.startRecording
    defer { HomeViewController.startRecording = previous }
    var asked: [RecordingFormat] = []
    HomeViewController.startRecording = { asked.append($0) }
    card.videoButton.performClick(nil)
    card.gifButton.performClick(nil)
    check(asked == [.video, .gif], "Record Video and Record GIF on Home start the matching recording")
    let shortcut = hotKeys.shortcut(for: .recordScreen)?.displayString
    check(shortcut == nil || card.allSubviews.contains { ($0 as? KeyCapView)?.text == shortcut }, "the Home card shows the Record Screen shortcut")
    check(card.frame.height >= card.gridHeight(forWidth: card.frame.width) - 1, "the Home card is tall enough for its buttons")
    for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
        main.window!.appearance = NSAppearance(named: appearance)
        try shoot(main.window!, "rec-settings-home-\(look)", size: NSSize(width: 1180, height: 820))
    }
    try withLanguage("ja") {
        let localized = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
        waitForHistory(localized.index)
        localized.select(.home)
        localized.window!.appearance = NSAppearance(named: .darkAqua)
        try shoot(localized.window!, "rec-settings-home-ja-dark", size: NSSize(width: 960, height: 760))
        localized.window!.orderOut(nil)
    }
    main.window!.orderOut(nil)
}

// MARK: - Packaging

private func runRecordingPackagingChecks() throws {
    let plistURL = TestEnv.projectDirectory.appendingPathComponent("Resources/Info.plist")
    let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: plistURL), format: nil) as? [String: Any] ?? [:]
    for key in ["NSMicrophoneUsageDescription", "NSCameraUsageDescription", "NSScreenCaptureUsageDescription"] {
        check((plist[key] as? String)?.isEmpty == false, "Info.plist explains \(key)")
    }
    let build = (try? String(contentsOf: TestEnv.projectDirectory.appendingPathComponent("scripts/build-release.sh"), encoding: .utf8)) ?? ""
    check(["AVFoundation", "AVKit", "CoreMedia"].allSatisfy { build.contains("-framework " + $0) }, "the release build links the recording frameworks")
}

// MARK: - Helpers

/// Snapshots the window as build/tests/<name>.png and checks that no text is cut off.
private func shoot(_ window: NSWindow, _ name: String, size: NSSize) throws {
    window.setFrame(NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), display: false)
    window.orderFront(nil)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
    window.contentView?.layoutSubtreeIfNeeded()
    let clipped = window.contentView!.allSubviews.compactMap { $0 as? NSTextField }.filter { field in
        guard !field.isHiddenOrHasHiddenAncestor, !field.isEditable, !field.isBezeled, !(field is Chip), !field.stringValue.isEmpty,
              field.bounds.width > 0, field.lineBreakMode != .byTruncatingMiddle, let cell = field.cell else { return false }
        let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: field.bounds.width, height: 10_000))
        return needed.height > field.bounds.height + 1.5 || (field.maximumNumberOfLines == 1 && cell.cellSize.width > field.bounds.width + 1.5)
    }.map(\.stringValue)
    for text in clipped { print("NOTE: \(name): text doesn't fit: \(text)") }
    try snapshot(window: window, name: name)
    check(clipped.isEmpty, "\(name): no interface text is cut off")
}
