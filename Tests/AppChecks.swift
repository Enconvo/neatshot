import Cocoa
import Carbon

/// Main window, history library, settings and onboarding.
func runAppChecks() throws {
    let suites = ["ENShotTests-app-" + UUID().uuidString, "ENShotTests-onboarding-" + UUID().uuidString]
    defer { suites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) } }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suites[0])!)
    let hotKeys = HotKeyManager(settings: settings)
    let store = TestEnv.store("library")
    let guides = TestEnv.temporary.appendingPathComponent("guides", isDirectory: true)

    var browser = try TestEnv.document(title: "Release notes · Browser")
    browser.kind = .area
    browser.sourceApp = "Safari"
    try store.save(browser)
    var long = try TestEnv.document(title: "Changelog · Scrolling", annotations: [])
    long.kind = .scrolling
    long.frameCount = 6
    try store.save(long)
    var window = try TestEnv.document(title: "Settings · Window", annotations: [])
    window.kind = .window
    window.createdAt = Date(timeIntervalSinceNow: -86_400)
    try store.save(window)
    try store.updateRecognizedText("invoice 2026 total", qrCount: 1, for: window.id)

    // Main window and Home.
    let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
    waitForHistory(main.index)
    let content = main.window!.contentView!
    check(MainPage.allCases.allSatisfy { content.descendant($0.identifier) != nil } && content.descendant("main.sidebar.settings") != nil,
          "the sidebar offers Home, History, Tutorials, Pins and Settings")
    check(AppAction.allCases.filter(\.showsOnHome).allSatisfy { content.descendant("home.action." + $0.rawValue) != nil }
          && content.descendant("home.action.delay") != nil, "Home lists every capture mode, including delayed capture")
    check(content.descendant("home.recent." + browser.id.uuidString) != nil, "Home shows recent captures")
    let areaKey = hotKeys.shortcut(for: .captureArea)?.displayString ?? ""
    let homeTexts = content.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue }
    check(!areaKey.isEmpty && homeTexts.contains(L("Press %@ anywhere to capture an area. Everything lands in History.", areaKey)),
          "Home's hint names the current Capture Area shortcut")
    check(content.allSubviews.contains { ($0 as? KeyCapView)?.text == areaKey }
          && (content.descendant("home.action.captureArea") as? HomeActionCard)?.accessibilityLabel() == AppAction.captureArea.title + ", " + areaKey,
          "the Capture Area card shows its shortcut and VoiceOver reads it")
    check((content.descendant("home.allCaptures") as? NSButton)?.title == L("See all %d", 3), "Home's Recent strip links to all captures in History")
    main.performTextFinderAction(nil)
    check((main.window?.firstResponder as? NSTextView)?.delegate === main.home.searchField, "Edit ▸ Find… (⌘F) moves to Home's search field")
    main.window?.makeFirstResponder(nil)
    check(content.descendant("home.capture") == nil && content.descendant("home.banner.action") == nil,
          "Home has no header Capture button or permission banner: the sidebar card covers permissions")
    // The sidebar: app name and version, and the permission card in both states.
    check(homeTexts.contains("NeatShot") && content.descendant("main.sidebar.app") != nil, "the sidebar shows the app's icon, name and version")
    if let card = content.descendant("main.permissions", as: MainUI.PermissionSummary.self) {
        card.update(screenRecording: false, eventControl: false)
        let cardTexts = card.allSubviews.filter { !$0.isHiddenOrHasHiddenAncestor }.compactMap { ($0 as? NSTextField)?.stringValue }
        check(cardTexts.contains(L("One step left")) && card.allowButton.isHiddenOrHasHiddenAncestor == false && !card.isAccessibilityElement(),
              "without Screen Recording the sidebar card asks for it with Allow Access…")
        var allowed = false
        card.onAllow = { allowed = true }
        card.allowButton.performClick(nil)
        check(allowed, "Allow Access… asks for Screen Recording")
        card.update(screenRecording: true, eventControl: true)
        check(card.accessibilityLabel() == L("Ready to capture") + ", " + L("All permissions granted") && card.allowButton.isHidden
              && card.isAccessibilityElement() && card.accessibilityRole() == .button, "with every permission the card reads Ready to capture")
        card.update(screenRecording: true, eventControl: false)
        check(card.accessibilityLabel() == L("Ready to capture") + ", " + L("%@ off", Permissions.eventControlName),
              "the ready card doesn't claim every permission while event control is off")
        card.update()
    } else {
        check(false, "the sidebar shows the permission card")
    }
    try snapshot(main, name: "main-home")

    // History.
    main.select(.library)
    let library = main.library
    check(main.page == .library && library.visibleEntries.count == 3, "History lists every capture")
    check(library.sections.count == 2 && library.sections[0].entries.count == 2, "History groups captures by day")
    check(library.selectedIDs.count == 1, "History selects a capture for the inspector")
    library.setFilter(.area)
    check(library.visibleEntries.map(\.id) == [browser.id], "the Areas filter shows only area captures")
    library.setFilter(.scrolling)
    check(library.visibleEntries.map(\.id) == [long.id], "the Scrolling filter shows only scrolling captures")
    library.setFilter(.window)
    check(library.visibleEntries.map(\.id) == [window.id], "the Windows filter shows only window captures")
    library.setFilter(.qr)
    check(library.visibleEntries.map(\.id) == [window.id], "the QR filter uses recognition results")
    library.setFilter(.annotated)
    check(library.visibleEntries.map(\.id) == [browser.id], "the Annotated filter shows captures with annotations")
    library.setFilter(.all)
    library.setQuery("invoice")
    check(library.visibleEntries.map(\.id) == [window.id], "History search matches recognized text")
    library.setQuery("nothing-matches-this")
    check(library.visibleEntries.isEmpty && content.descendant("library.empty") != nil, "a search without results explains how to recover")
    library.setQuery("")
    library.setRange(.today)
    check(library.visibleEntries.count == 2 && !library.visibleEntries.contains { $0.id == window.id }, "the date range hides older captures")
    library.setRange(.anyTime)
    try store.rename(browser.id, to: "Renamed capture")
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    check(library.visibleEntries.contains { $0.title == "Renamed capture" }, "History refreshes when a capture changes")
    check(library.contextMenu(for: [browser.id]).items.count >= 8 && library.contextMenu(for: [browser.id, long.id]).items.contains { $0.title.contains("2") },
          "History offers single and multi-selection actions")
    // Share… hands the selection to the system popover.
    var sharedFiles: [URL]?
    Sharing.pickerForTesting = { files, close in sharedFiles = files; close(nil) }
    let shareMenu = library.contextMenu(for: [browser.id, long.id])
    if let more = shareMenu.items.first(where: { $0.identifier?.rawValue == "share.picker" }),
       let action = more.action { NSApp.sendAction(action, to: more.target, from: more) }
    let shareDeadline = Date(timeIntervalSinceNow: 5)
    while sharedFiles == nil && Date() < shareDeadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    Sharing.pickerForTesting = nil
    check(library.contextMenu(for: [browser.id]).items.contains { $0.identifier?.rawValue == "share.picker" } && sharedFiles?.count == 2,
          "History shares a capture or a selection through Share…")
    let dragged = library.collectionView(library.collectionView, pasteboardWriterForItemAt: IndexPath(item: 0, section: 0)) as? NSURL
    check(dragged?.pathExtension == "png" && dragged?.lastPathComponent != "image.png" && (dragged as URL?).map { FileManager.default.fileExists(atPath: $0.path) } == true,
          "History drags deliver a PNG named after the capture, not image.png")

    // The cached history index behind History, Home, the sidebar and the menu bar.
    let index = CaptureIndex(store: store)
    waitForHistory(index)
    check(index.entries().count == 3 && index.entries(matching: "INVOICE total").map(\.id) == [window.id], "the history index matches every word in memory")
    var indexChanged = false
    let indexToken = NotificationCenter.default.addObserver(forName: .captureIndexChanged, object: index, queue: nil) { _ in indexChanged = true }
    let fourth = try TestEnv.document(title: "Fourth")
    try store.save(fourth)
    NotificationCenter.default.removeObserver(indexToken)
    check(indexChanged && index.entries().count == 4 && library.visibleEntries.count == 4, "the history index and History refresh when the store changes")
    try store.delete(fourth.id)
    let scans = index.fullScanCountForTesting
    let incremental = try TestEnv.document(title: "Incremental insert")
    try store.save(incremental)
    try store.updateRecognizedText("fresh indexed words", qrCount: 1, for: incremental.id)
    try store.rename(incremental.id, to: "Incrementally renamed")
    check(index.entries(matching: "fresh indexed words").map(\.id) == [incremental.id]
          && index.entries().first(where: { $0.id == incremental.id })?.title == "Incrementally renamed"
          && index.fullScanCountForTesting == scans,
          "OCR and rename update only changed metadata without a full history rescan")
    try store.delete([incremental.id, incremental.id])
    check(!index.entries().contains { $0.id == incremental.id } && index.fullScanCountForTesting == scans,
          "save and batch delete update the cached history without rescanning or duplicating entries")
    let repaired = try TestEnv.document(title: "Before repair")
    try store.save(repaired)
    try Data("broken metadata".utf8).write(to: store.directory.appendingPathComponent(repaired.id.uuidString).appendingPathComponent("metadata.json"))
    try store.rename(repaired.id, to: "After repair")
    check(index.entries().first(where: { $0.id == repaired.id })?.title == "After repair" && store.entry(repaired.id) != nil,
          "incremental updates repair damaged metadata instead of hiding the capture")
    try store.delete(repaired.id)
    var usage = -1
    index.usage { usage = $0 }
    let usageDeadline = Date(timeIntervalSinceNow: 5)
    while usage < 0 && Date() < usageDeadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    check(usage > 0, "storage use is added up in the background")
    let preview = ThumbnailLoader.decode(store.imageURL(browser.id), maxPixelSize: 200)
    check(preview.map { max($0.image.size.width, $0.image.size.height) <= 200 } == true, "previews are downsampled instead of decoding the full image")
    var loaded: NSImage?
    ThumbnailLoader.shared.load(store.thumbnailURL(long.id), version: Date()) { loaded = $0 }
    let thumbnailDeadline = Date(timeIntervalSinceNow: 5)
    while loaded == nil && Date() < thumbnailDeadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    check(loaded != nil, "history thumbnails load in the background")
    try snapshot(main, name: "main-library")
    try runLibraryModeChecks(main, store: store, settings: settings, hotKeys: hotKeys, guides: guides, ids: (browser.id, long.id, window.id))
    try runLibraryPerformanceChecks(settings: settings, hotKeys: hotKeys, guides: guides)
    try runIncrementalIndexPerformanceChecks()

    // Tutorials and pins.
    let png = pngData(testImage())
    var guide = TutorialDocument()
    guide.title = "Export the weekly report"
    guide.steps = [TutorialStep(sequence: 0, title: "Open Reports", imagePNG: png, logicalSize: NSSize(width: 300, height: 200), clickPoint: NSPoint(x: 80, y: 80), isRightClick: false)]
    try guide.save(in: guides)
    main.select(.tutorials)
    content.layoutSubtreeIfNeeded()
    check(main.tutorials.summaries.map(\.id) == [guide.id] && content.descendant("tutorials.row." + guide.id.uuidString) != nil, "Tutorials lists saved guides")
    let guideCard = content.descendant("tutorials.row." + guide.id.uuidString)?.accessibilityLabel() ?? ""
    check(guideCard.contains("Edited just now · Recorded today"), "a tutorial card's dates read mid-sentence (\(guideCard))")
    try snapshot(main, name: "main-tutorials")
    // The Record Steps shortcut follows a change made in Settings while the page is open.
    let recordSteps = hotKeys.shortcut(for: .recordSteps)
    hotKeys.setShortcut(nil, for: .recordSteps)
    check(content.descendant("tutorials.record", as: ENButton.self)?.shortcutHint == nil
          && content.allSubviews.contains { ($0 as? NSTextField)?.stringValue == L("Use the button above") },
          "Tutorials drops a removed Record Steps shortcut from its button and first step")
    hotKeys.setShortcut(recordSteps, for: .recordSteps)
    check(recordSteps == nil || content.descendant("tutorials.record", as: ENButton.self)?.shortcutHint == recordSteps?.displayString,
          "Tutorials shows the Record Steps shortcut again when it is restored")
    main.select(.pins)
    if PinManager.shared.controllers.isEmpty {
        check(content.descendant("pins.empty") != nil, "Pins explains how to pin when nothing is pinned")
    }
    try snapshot(main, name: "main-pins")

    // Settings.
    let settingsUI = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
    let settingsContent = settingsUI.window!.contentView!
    try snapshot(settingsUI, name: "settings-general")
    settingsUI.select(.capture)
    check(settingsUI.section == .capture && settingsContent.descendant("settings.afterCapture.copy") != nil, "Settings opens the requested section")
    // The arrow keys move through the section list, as in a list.
    if let captureRow = settingsContent.descendant(SettingsSection.capture.identifier) {
        captureRow.keyDown(with: keyEvent(String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), code: 125, window: settingsUI.window!))
        let down = settingsUI.section
        settingsContent.descendant(SettingsSection.recording.identifier)?
            .keyDown(with: keyEvent(String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), code: 126, window: settingsUI.window!))
        check(down == .recording && settingsUI.section == .capture, "Down and Up Arrow move through Settings' sections (\(down), \(settingsUI.section))")
    } else {
        check(false, "Settings lists its sections")
    }
    let captureHints = settingsContent.descendant("settings.showCaptureHints", as: NSSwitch.self)!
    check(captureHints.state == .on, "Settings shows the default capture hint preference")
    captureHints.performClick(nil)
    check(!AppSettings(defaults: settings.defaults).showCaptureHints, "Settings can persistently turn off capture hints")
    settingsUI.select(.capture)
    let restoreHints = settingsContent.descendant("settings.showCaptureHints", as: NSSwitch.self)!
    check(restoreHints.state == .off, "Settings reads the saved capture hint preference when reopened")
    restoreHints.performClick(nil)
    check(settings.showCaptureHints, "Settings can restore dismissed capture hints")
    try snapshot(settingsUI, name: "settings-capture")
    settingsUI.select(.shortcuts)
    try snapshot(settingsUI, name: "settings-shortcuts")
    let recorder = settingsContent.descendant("settings.shortcut.captureWindow", as: ShortcutRecorderButton.self)!
    let settingsWindow = settingsUI.window!
    check(!recorder.handle(keyEvent("z", code: 6, window: settingsWindow)) && hotKeys.shortcut(for: .captureWindow)?.displayString == "⌥⇧Z",
          "the shortcut recorder rejects a plain letter")
    recorder.startRecording()
    check(!recorder.handle(keyEvent("\u{1b}", code: 53, window: settingsWindow)) && !recorder.isRecording && hotKeys.shortcut(for: .captureWindow)?.displayString == "⌥⇧Z",
          "Escape cancels shortcut recording")
    check(recorder.handle(keyEvent("k", code: 40, window: settingsWindow, modifiers: [.control, .option])) && hotKeys.shortcut(for: .captureWindow)?.displayString == "⌃⌥K",
          "the shortcut recorder saves a new shortcut")
    let areaRecorder = settingsContent.descendant("settings.shortcut.captureArea", as: ShortcutRecorderButton.self)!
    check(areaRecorder.handle(keyEvent("\u{7f}", code: 51, window: settingsWindow)) && hotKeys.shortcut(for: .captureArea) == nil, "Delete removes a shortcut")
    let listening = settingsContent.descendant("settings.shortcut.pickColor", as: ShortcutRecorderButton.self)!
    listening.startRecording()
    check(listening.isRecording && hotKeys.isSuspended, "recording a shortcut pauses the global shortcuts")
    listening.removeFromSuperview()
    check(!listening.isRecording && !hotKeys.isSuspended, "a recorder that leaves its window resumes the global shortcuts")
    let detached = ShortcutRecorderButton(action: .pickColor, hotKeys: hotKeys)
    detached.startRecording()
    check(!detached.isRecording && !hotKeys.isSuspended, "a recorder outside a window never pauses the global shortcuts")
    check(KeyCombo(kVK_F5, []).menuKeyEquivalent == String(Character(UnicodeScalar(NSF5FunctionKey)!)) && KeyCombo(kVK_ANSI_Z, [.option]).menuKeyEquivalent == "z",
          "menus show function-key shortcuts as keys")
    hotKeys.resetToDefaults()
    hotKeys.unregisterAll()
    settingsUI.select(.history)
    let template = settingsContent.descendant("settings.filename", as: NSTextField.self)!
    template.stringValue = "Shot {app}"
    settingsUI.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: template))
    check(settings.filenameTemplate == "Shot {app}" && settingsContent.descendant("settings.filename.example", as: NSTextField.self)?.stringValue.contains("Shot Safari.png") == true,
          "the file name template previews its result")
    try snapshot(settingsUI, name: "settings-history")
    settingsUI.select(.permissions)
    check(settingsContent.descendant("settings.permission.screen") != nil && settingsContent.descendant("settings.permission.events") != nil,
          "Permissions shows both privacy switches")
    try snapshot(settingsUI, name: "settings-permissions")
    settingsUI.select(.automation)
    check(settingsContent.descendant("settings.urlAutomation", as: NSSwitch.self)?.state == .off, "URL automation starts off in Settings")
    settings.allowURLAutomation = true
    for link in ["enshot://capture?mode=everything", "enshot://capture?mode=area&then=delete", "enshot://capture?delay=soon",
                 "enshot://capture?delay=nan", "enshot://format-disk", "https://capture?mode=area"] {
        check(!AppActions.handle(URL(string: link)!, settings: settings), "URL automation ignores \(link)")
    }
    settings.allowURLAutomation = false

    // Onboarding.
    let onboardingSettings = AppSettings(defaults: UserDefaults(suiteName: suites[1])!)
    let onboarding = OnboardingWindowController(settings: onboardingSettings, hotKeys: hotKeys)
    var finished = false
    onboarding.onFinish = { finished = true }
    check(onboarding.step == 0 && !onboardingSettings.onboardingCompleted, "onboarding starts at the first step")
    try snapshot(onboarding, name: "onboarding")
    onboarding.next()
    check(onboarding.step == 1, "Continue moves to the next onboarding step")
    try snapshot(onboarding, name: "onboarding-step2")
    onboarding.goTo(2)
    try snapshot(onboarding, name: "onboarding-step3")
    onboarding.goTo(OnboardingWindowController.stepCount - 1)
    onboarding.next()
    check(finished && onboardingSettings.onboardingCompleted, "finishing onboarding is remembered")
    try runAccessibilityChecks(store: store, settings: settings, hotKeys: hotKeys, guides: guides)
    runMainTeardownChecks(store: store, settings: settings, hotKeys: hotKeys, guides: guides)
    hotKeys.unregisterAll()
}

/// A page can outlive the main window controller: AppKit autoreleases view controllers it hands out (a view's next
/// responder), and a check's or VoiceOver's traversal keeps them until the pool drains. Its `unowned` reference to the
/// gone controller must not be read then, by a notification or by a search finishing late.
private func runMainTeardownChecks(store: CaptureStore, settings: AppSettings, hotKeys: HotKeyManager, guides: URL) {
    weak var gone: MainWindowController?
    var pages: [NSViewController] = []
    var index: CaptureIndex?
    autoreleasepool {
        let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
        waitForHistory(main.index)
        for page in MainPage.allCases { main.select(page) }
        main.select(.library)
        main.library.searchField.stringValue = "invoice"
        main.library.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: main.library.searchField))
        pages = [main.home, main.library, main.tutorials, main.pins]
        index = main.index
        gone = main
        main.window?.orderOut(nil)
    }
    check(gone == nil && pages.count == 4, "the main window controller goes away while its pages are still held")
    for name in [Notification.Name.tutorialChanged, .shortcutsChanged, .permissionsChanged, .pinsChanged, .settingsChanged,
                 NSApplication.didBecomeActiveNotification] {
        NotificationCenter.default.post(name: name, object: nil)
    }
    NotificationCenter.default.post(name: .captureIndexChanged, object: index)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
    check(true, "pages that outlive the main window ignore later notifications and a search finishing late")
    pages = []
}

private func runIncrementalIndexPerformanceChecks() throws {
    let store = TestEnv.store("incremental-index-5000")
    try writeSyntheticHistory(store, count: 5000)
    let index = CaptureIndex(store: store)
    let fullStart = CFAbsoluteTimeGetCurrent()
    waitForHistory(index)
    let entries = index.entries()
    let fullMilliseconds = (CFAbsoluteTimeGetCurrent() - fullStart) * 1000
    let scans = index.fullScanCountForTesting
    let updateStart = CFAbsoluteTimeGetCurrent()
    for entry in entries.prefix(10) { try store.updateRecognizedText("updated searchable text", qrCount: 1, for: entry.id) }
    let updateMilliseconds = (CFAbsoluteTimeGetCurrent() - updateStart) * 100
    print(String(format: "History index 5000 entries: full scan %.2f ms; incremental OCR update mean %.2f ms", fullMilliseconds, updateMilliseconds))
    check(index.entries(matching: "updated searchable text").count == 10 && index.fullScanCountForTesting == scans,
          "ten OCR updates in a 5000-entry history cause zero full metadata rescans")
}

// MARK: - History views, select mode and a long history

/// The grid and the list, sorting, the sidebar's types, select mode with its batch actions, and the
/// choices History remembers. `ids` are the fixture's area, scrolling and window captures.
private func runLibraryModeChecks(_ main: MainWindowController, store: CaptureStore, settings: AppSettings, hotKeys: HotKeyManager,
                                  guides: URL, ids: (area: UUID, scrolling: UUID, window: UUID)) throws {
    let library = main.library
    let content = main.window!.contentView!
    let window = main.window!
    main.select(.library)
    check(library.viewMode == .grid && library.filter == .all && library.sort == .newest, "History starts as a grid of every capture, newest first")

    // The redesign: the count beside the title, a chip for every filter, "Today · N" headers, hover actions and ⌘F.
    content.layoutSubtreeIfNeeded()
    check(content.descendant("library.count", as: NSTextField.self)?.stringValue == L("%d captures", 3), "History's title shows how many captures there are")
    check(LibraryViewController.Filter.allCases.allSatisfy { content.descendant("library.filter." + $0.rawValue) != nil },
          "every filter has a chip above the captures")
    let firstHeader = library.collectionView.supplementaryView(forElementKind: NSCollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: 0))
    check((firstHeader as? LibrarySectionHeader)?.label.stringValue == library.sections[0].title + " · \(library.sections[0].entries.count)",
          "a day header says how many captures the day holds")
    if let item = library.collectionView.item(at: IndexPath(item: 0, section: 0)) as? LibraryItem {
        item.showActions(true)
        let copy = item.view.descendant("library.item.copy", as: NSButton.self), pin = item.view.descendant("library.item.pin", as: NSButton.self)
        check(copy?.isHiddenOrHasHiddenAncestor == false && copy?.accessibilityLabel() == L("Copy") && pin?.isHiddenOrHasHiddenAncestor == false
              && copy?.canBecomeKeyView == false, "hovering a capture shows Copy, Edit and Pin, which stay out of the Tab order")
        item.showActions(false)
        check(copy?.isHiddenOrHasHiddenAncestor == true, "the hover actions hide when the pointer leaves")
        let spoken = item.view.accessibilityCustomActions()?.map(\.name) ?? []
        check(spoken == (item.isRecording ? [L("Copy Video"), L("Edit & Export…")] : [L("Copy"), L("Edit"), L("Pin to Screen")]) + [L("Quick Look")],
              "VoiceOver offers a capture's hover actions, and Quick Look, as its actions (\(spoken))")
    } else {
        check(false, "the grid shows its first capture")
    }
    window.makeFirstResponder(library.collectionView)
    // As the menu sends it: up the responder chain from the focused grid.
    _ = library.collectionView.tryToPerform(#selector(NSResponder.performTextFinderAction(_:)), with: nil)
    check((window.firstResponder as? NSText)?.delegate === library.searchField, "Edit ▸ Find… (⌘F) moves to History's search field")
    window.makeFirstResponder(library.collectionView)

    // Grid and list keep the selection; the list has a header row for each day.
    library.setSelection([ids.area])
    library.setViewMode(.list)
    check(library.selectedIDs == [ids.area] && !library.tableView.isHiddenOrHasHiddenAncestor && library.collectionView.isHiddenOrHasHiddenAncestor,
          "switching History to the list keeps the selection")
    check(library.rows.count == 5 && library.rows.filter { $0.entry == nil }.count == 2, "the list shows a header for each day")
    let tableColumns = library.tableView.tableColumns.map(\.identifier.rawValue)
    check(tableColumns == ["name", "type", "size", "file", "time"], "the list has name, type, size, file and time columns")
    // Up and Down step over the day headers.
    let headerRow = library.rows.lastIndex { $0.entry == nil }!
    library.tableView.selectRowIndexes([headerRow - 1], byExtendingSelection: false)
    library.tableView.keyDown(with: keyEvent(String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), code: 125, window: window))
    check(library.selectedIDs == [ids.window], "Down moves past a day header to the next capture")
    library.tableView.keyDown(with: keyEvent(String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), code: 126, window: window))
    check(library.selectedIDs == [library.rows[headerRow - 1].entry!.id], "Up moves back past the day header")
    let proposed = library.tableView(library.tableView, selectionIndexesForProposedSelection: [headerRow])
    check(proposed == library.tableView.selectedRowIndexes && library.tableView(library.tableView, isGroupRow: headerRow),
          "clicking a day header keeps the selection")
    library.setSelection([ids.area])

    // Sorting, from the menu or the column headers.
    library.setSort(.name)
    let titles = library.visibleEntries.map(\.title)
    check(titles == titles.sorted { $0.localizedStandardCompare($1) == .orderedAscending } && library.rows.allSatisfy { $0.entry != nil }
          && library.tableView.sortDescriptors.first?.key == "name", "By Name lists captures alphabetically, without day headers")
    library.setSort(.oldest)
    check(library.visibleEntries.first?.id == ids.window && library.sections.first?.title.isEmpty == false, "Oldest First starts with the oldest day")
    library.tableView.sortDescriptors = [NSSortDescriptor(key: "time", ascending: false)]
    check(library.sort == .newest && library.visibleEntries.last?.id == ids.window, "clicking the Time column sorts newest first")
    library.tableView.sortDescriptors = [NSSortDescriptor(key: "file", ascending: true)]
    check(library.sort == .size && library.tableView.sortDescriptors.first?.ascending == false, "the File column sorts the largest files first")
    library.setSort(.newest)

    // History's filter chips replace the sidebar's type list.
    check(LibraryViewController.counts(main.index.entries(), pinned: [ids.scrolling]) == [.area: 1, .window: 1, .scrolling: 1, .recordings: 0, .text: 1, .pinned: 1],
          "capture types are counted from the history index")
    check(content.descendant("main.sidebar.types") == nil && content.descendant("main.storage") == nil,
          "the sidebar no longer lists capture types or storage use")
    library.setFilter(.window)
    check(library.filter == .window && library.visibleEntries.map(\.id) == [ids.window], "the Windows filter shows only window captures")
    library.setFilter(.all)
    check(library.filter == .all && library.visibleEntries.count == 3, "All shows every capture again")

    // The view, filter and order are remembered for the next window.
    library.setFilter(.scrolling)
    library.setSort(.name)
    let reopened = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
    waitForHistory(reopened.index)
    check(reopened.library.viewMode == .list && reopened.library.filter == .scrolling && reopened.library.sort == .name
          && settings.defaults.string(forKey: LibraryViewController.DefaultsKey.viewMode) == "list",
          "History remembers the view, the filter and the order (ENShot.Library.* defaults)")
    reopened.window?.orderOut(nil)
    library.setFilter(.all)
    library.setSort(.newest)

    // Select mode: nothing selected at first, batch actions instead of the inspector.
    for mode in [LibraryViewController.ViewMode.grid, .list] {
        library.setViewMode(mode)
        let activeView: NSView = mode == .grid ? library.collectionView : library.tableView
        library.setSelecting(true)
        let bar = content.descendant("library.batch")!
        let count = content.descendant("library.batch.count", as: NSTextField.self)!
        let copyButton = content.descendant("library.batch.copy", as: NSButton.self)!
        check(library.isSelecting && library.selectedIDs.isEmpty && !bar.isHiddenOrHasHiddenAncestor && !copyButton.isEnabled
              && content.descendant("library.inspector")?.isHidden == true && count.stringValue == L("%d selected", 0),
              "\(mode): select mode starts with nothing selected and shows the batch actions instead of the inspector")
        // ⌘A (Edit ▸ Select All) reaches the grid or list.
        activeView.perform(#selector(NSResponder.selectAll(_:)), with: nil)
        check(library.selectedIDs.count == 3 && count.stringValue == L("%d selected", 3) && copyButton.isEnabled
              && content.descendant("library.batch.selectAll", as: NSButton.self)?.title == L("Deselect All"),
              "\(mode): ⌘A selects every capture in select mode")
        // Delete asks first, and nothing is deleted when the answer is no.
        var asked: String?
        library.confirmDeletion = { title, _ in asked = title; return false }
        activeView.keyDown(with: keyEvent("\u{7f}", code: 51, window: window))
        check(asked == L("Delete %d screenshots?", 3) && library.visibleEntries.count == 3, "\(mode): Delete asks before deleting the selected captures")
        library.deselectAllCaptures()
        check(library.selectedIDs.isEmpty && !copyButton.isEnabled, "\(mode): Deselect All empties the selection and disables the batch actions")
        activeView.keyDown(with: keyEvent("\u{1b}", code: 53, window: window))
        check(!library.isSelecting && bar.isHidden && content.descendant("library.inspector")?.isHidden == false && library.selectedIDs.count == 1,
              "\(mode): Esc leaves select mode and selects a capture for the inspector again")
    }
    library.setViewMode(.grid)

    // Batch export writes one image per capture, never replacing a file.
    let exportFolder = TestEnv.temporary.appendingPathComponent("library-batch-export", isDirectory: true)
    var exported: [URL]?
    library.export(library.visibleEntries, to: exportFolder) { exported = try? $0.get() }
    library.export(Array(library.visibleEntries.prefix(1)), to: exportFolder) { _ in }
    let exportDeadline = Date(timeIntervalSinceNow: 5)
    while exported == nil && Date() < exportDeadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
    let files = (try? FileManager.default.contentsOfDirectory(atPath: exportFolder.path))?.filter { $0.hasSuffix(".png") } ?? []
    check(exported?.count == 3 && files.count == 4 && Set(files).count == 4, "batch export writes every selected image without replacing files")

    // A confirmed Delete removes the capture.
    let extra = try TestEnv.document(title: "Delete me")
    try store.save(extra)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    library.setSelection([extra.id])
    library.confirmDeletion = { _, _ in true }
    library.collectionView.keyDown(with: keyEvent("\u{7f}", code: 51, window: window))
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    check(store.entry(extra.id) == nil && !library.visibleEntries.contains { $0.id == extra.id } && library.selectedIDs.count == 1,
          "a confirmed Delete removes the capture and History selects another")
    library.confirmDeletion = { CaptureUI.confirm($0, message: $1, confirmTitle: L("Delete")) }
}

/// History with 2000 captures: filtering, sorting, searching and switching views stay quick.
private func runLibraryPerformanceChecks(settings: AppSettings, hotKeys: HotKeyManager, guides: URL) throws {
    let store = TestEnv.store("library-2000")
    try writeSyntheticHistory(store, count: 2000)
    let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
    waitForHistory(main.index)
    let window = main.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    main.select(.library)
    let library = main.library
    window.contentView?.layoutSubtreeIfNeeded()
    check(library.visibleEntries.count == 2000 && library.sections.count > 100, "History lists 2000 captures in day sections")
    var timings: [(String, Double)] = []
    func measure(_ name: String, _ body: () -> Void) {
        let start = CFAbsoluteTimeGetCurrent()
        body()
        window.contentView?.layoutSubtreeIfNeeded()
        window.contentView?.displayIfNeeded()
        timings.append((name, (CFAbsoluteTimeGetCurrent() - start) * 1000))
    }
    measure("filter Has Text") { library.setFilter(.text) }
    measure("filter All") { library.setFilter(.all) }
    measure("list view") { library.setViewMode(.list) }
    measure("sort by name") { library.setSort(.name) }
    measure("sort newest") { library.setSort(.newest) }
    measure("filter Windows (list)") { library.setFilter(.window) }
    measure("filter All (list)") { library.setFilter(.all) }
    measure("grid view") { library.setViewMode(.grid) }
    measure("select mode") { library.setSelecting(true) }
    measure("select all") { library.selectAllCaptures() }
    measure("end select mode") { library.setSelecting(false) }
    measure("search") { library.setQuery("invoice 1") }
    measure("clear search") { library.setQuery("") }
    print("History with 2000 captures (ms): " + timings.map { "\($0.0) \(String(format: "%.1f", $0.1))" }.joined(separator: ", "))
    let slowest = timings.max { $0.1 < $1.1 }!
    check(slowest.1 < 100, "filtering, sorting and switching modes with 2000 captures each take under 100 ms (slowest: \(slowest.0), \(Int(slowest.1)) ms)")
    library.setViewMode(.grid)
    library.setFilter(.all)
    window.orderOut(nil)
}

/// Writes only the metadata of `count` captures, as the history index reads it: enough for browsing.
private func writeSyntheticHistory(_ store: CaptureStore, count: Int) throws {
    let encoder = JSONEncoder()
    let now = Date()
    let kinds: [CaptureKind] = [.area, .window, .scrolling, .fullscreen, .area]
    let apps = ["Safari", "Xcode", "Mail", "Figma", "Terminal"]
    for index in 0..<count {
        let entry = CaptureEntry(id: UUID(), title: "Capture \(index) · \(apps[index % apps.count])", createdAt: now.addingTimeInterval(-Double(index) * 10_800),
                                 updatedAt: now, pixelWidth: 1440, pixelHeight: 900 + index % 7 * 100,
                                 recognizedText: index % 3 == 0 ? "invoice \(index) total due" : "", kind: kinds[index % kinds.count],
                                 annotationCount: index % 4, sourceApp: apps[index % apps.count], qrCount: index % 10 == 0 ? 1 : nil,
                                 byteCount: 120_000 + index * 37, frameCount: kinds[index % kinds.count] == .scrolling ? 4 : nil)
        let folder = store.folder(entry.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try encoder.encode(entry).write(to: folder.appendingPathComponent("metadata.json"))
    }
}

// MARK: - Accent color

/// Native switches, checkboxes and focus rings take the NeatShot blue: Info.plist names AccentColor, and the build
/// scripts compile it from Resources/Assets.xcassets into Assets.car. Tests don't run from the bundle, so the
/// catalog is compiled here with the same script and read back.
private func checkAccentColorAsset() {
    let project = TestEnv.projectDirectory
    let plist = NSDictionary(contentsOf: project.appendingPathComponent("Resources/Info.plist"))
    check(plist?["NSAccentColorName"] as? String == "AccentColor", "Info.plist names AccentColor as the accent color")
    for script in ["scripts/build-debug.sh", "scripts/build-release.sh"] {
        let text = (try? String(contentsOf: project.appendingPathComponent(script), encoding: .utf8)) ?? ""
        check(text.contains("scripts/build-assets.sh\" \"$APP_BUNDLE/Contents/Resources\""), "\(script) compiles the asset catalog into the app")
    }
    let bundle = TestEnv.temporary.appendingPathComponent("AccentColor-\(UUID().uuidString).bundle", isDirectory: true)
    let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/zsh")
    task.arguments = [project.appendingPathComponent("scripts/build-assets.sh").path, resources.path]
    task.standardOutput = FileHandle.nullDevice
    guard (try? task.run()) != nil else { check(false, "build-assets.sh runs"); return }
    task.waitUntilExit()
    check(task.terminationStatus == 0 && FileManager.default.fileExists(atPath: resources.appendingPathComponent("Assets.car").path),
          "build-assets.sh compiles Assets.car (status \(task.terminationStatus))")
    // NSBundle reads the catalog only from a bundle with an Info.plist.
    try? FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    NSDictionary(dictionary: ["CFBundleIdentifier": "com.lionheart.enshort.tests.accent", "CFBundlePackageType": "BNDL"])
        .write(to: bundle.appendingPathComponent("Contents/Info.plist"), atomically: true)
    guard let accent = Bundle(url: bundle).flatMap({ NSColor(named: "AccentColor", bundle: $0) }) else {
        check(false, "the compiled catalog has an AccentColor"); return
    }
    for (name, expected) in [(NSAppearance.Name.aqua, "#1F5BFF"), (.darkAqua, "#6F9BFF")] {
        var hex: String?
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance { hex = accent.usingColorSpace(.sRGB)?.hexString }
        check(hex == expected, "the accent color is \(expected) in \(name.rawValue) (\(hex ?? "none"))")
    }
    try? FileManager.default.removeItem(at: bundle)
}

// MARK: - Accessibility

/// VoiceOver names for every control, keyboard routes to hover-only actions, text contrast from the Theme,
/// Increase Contrast borders, Reduce Motion, and the History sidebar at the smallest window size.
private func runAccessibilityChecks(store: CaptureStore, settings: AppSettings, hotKeys: HotKeyManager, guides: URL) throws {
    checkAccentColorAsset()
    // Every window and state: no control VoiceOver would read as just "button".
    var unnamed: [String] = []
    func audit(_ window: NSWindow?, _ name: String) {
        guard let window, let root = window.contentView else { return }
        root.layoutSubtreeIfNeeded()
        unnamed += unnamedControls(in: root).map { "\(name): \($0)" }
    }
    PinManager.shared.closeAll()
    let pinImage = NSImage(cgImage: testImage(width: 480, height: 320), size: NSSize(width: 240, height: 160))
    let pin = PinManager.shared.pin(image: pinImage, screenRect: NSRect(x: 200, y: 200, width: 240, height: 160), documentID: UUID())
    let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
    waitForHistory(main.index)
    for page in MainPage.allCases {
        main.select(page)
        audit(main.window, "main " + page.identifier)
    }
    main.select(.library)
    main.library.setViewMode(.list)
    audit(main.window, "History list")
    main.library.setSelecting(true)
    audit(main.window, "History select mode")
    main.library.setSelecting(false)
    main.library.setViewMode(.grid)

    let settingsUI = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
    let settingsWindow = settingsUI.window!
    for section in SettingsSection.allCases {
        settingsUI.select(section)
        audit(settingsWindow, section.identifier)
    }
    let onboardingSuite = "ENShotTests-a11y-onboarding-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: onboardingSuite) }
    let onboarding = OnboardingWindowController(settings: AppSettings(defaults: UserDefaults(suiteName: onboardingSuite)!), hotKeys: hotKeys)
    onboarding.onFinish = {}
    for step in 0..<OnboardingWindowController.stepCount {
        onboarding.goTo(step)
        audit(onboarding.window, "onboarding step \(step + 1)")
    }

    let quick = QuickCapturePanel(store: store, settings: settings)
    let entries = try store.entries()
    for entry in entries.prefix(3) { quick.present(try store.load(entry.id), copied: false) }
    quick.setHoveredForTesting(true)
    audit(quick.window, "quick overlay")
    quick.closeAll()

    pin.window?.orderFront(nil)
    pin.showToolbarForTesting()
    audit(pin.window, "pin")
    audit(pin.toolbarWindowForTesting, "pin toolbar")
    pin.isLocked = true
    audit(pin.lockHintWindowForTesting, "pin lock hint")
    pin.isLocked = false

    let inspector = PixelInspectorWindow(image: testImage(), title: "Inspector", settings: settings, store: store)
    inspector.showWindow(nil)
    for mode in ["measure", "color"] {
        (inspector.window?.contentView?.descendant("inspector.mode." + mode) as? NSButton)?.performClick(nil)
        audit(inspector.window, "inspector \(mode)")
    }
    // Compare mode without an overlay opens its picker menu, which would wait for a choice: set one directly.
    inspector.setOverlay(testImage())
    audit(inspector.window, "inspector compare with overlay")

    let ocr = OCRWindowController(settings: settings)
    let recognized = CaptureRecognitionResult(
        blocks: [RecognizedBlock(text: "Launch Event", box: CGRect(x: 0.1, y: 0.7, width: 0.5, height: 0.1), lines: ["Launch Event"])],
        codes: [RecognizedCode(payload: "https://enshot.app", box: CGRect(x: 0.7, y: 0.1, width: 0.2, height: 0.3))])
    ocr.showForTesting(image: NSImage(cgImage: testImage(), size: NSSize(width: 600, height: 400)), result: recognized, title: "Poster")
    audit(ocr.window, "OCR")

    let hud = StepRecorderHUD()
    hud.update(elapsed: 42, steps: 5, paused: false, saving: 0)
    audit(hud.capsule, "recorder")
    hud.update(elapsed: 42, steps: 5, paused: true, saving: 0)
    audit(hud.capsule, "recorder paused")
    hud.showStep(number: 5, title: "Click Export", source: "Safari", thumbnail: pinImage)
    audit(hud.card, "recorder step card")
    hud.hide()

    NoticeCenter.shared.dismissAll()
    var opened = false
    let notice = NoticeCenter.shared.show(Notice(style: .permission, title: "Screen Recording", message: "Allow it in System Settings.",
                                                 actions: [NoticeAction(title: "Later", handler: {}),
                                                           NoticeAction(title: "Open Settings", isPrimary: true, handler: { opened = true })]))
    audit(notice, "notice")
    for line in unnamed { print("NOTE: unnamed control: \(line)") }
    check(unnamed.isEmpty, "every control in every window has an accessibility name (\(unnamed.count) without)")

    // A notice with actions can take the keyboard: Return runs its main action, Escape closes it.
    check(notice.canBecomeKey, "a notice with actions can be reached with the keyboard")
    let buttons = notice.contentView?.allSubviews.compactMap { $0 as? NSButton } ?? []
    check(buttons.contains { $0.keyEquivalent == "\r" && $0.title == "Open Settings" } && buttons.contains { $0.keyEquivalent == "\u{1b}" },
          "Return runs a notice's main action and Escape closes it")
    _ = notice.performKeyEquivalent(with: keyEvent("\r", code: 36, window: notice))
    check(opened && NoticeCenter.shared.visibleCountForTesting == 0, "pressing Return on a notice runs its main action and closes it")

    // Hover-only actions have VoiceOver equivalents.
    // The pin's image view is the window's content view.
    let pinActions = pin.window?.contentView?.accessibilityCustomActions()?.map(\.name) ?? []
    check(pin.window?.contentView?.identifier?.rawValue == "pin.image", "the pin's image is its window's content")
    check([L("Copy Image"), L("Save As…"), L("Recognize Text & QR Codes"), L("Open in Editor"), L("Lock and Click Through"), L("Close Pin")]
            .allSatisfy(pinActions.contains), "a pin offers its toolbar's actions to VoiceOver (\(pinActions))")
    quick.present(try store.load(entries[0].id), copied: false)
    let quickActions = quick.window?.contentView?.descendant("quick.drag")?.accessibilityCustomActions()?.map(\.name) ?? []
    check([L("Copy Image"), L("Save to Folder"), L("Open Editor"), L("Pin to Screen"), L("Recognize Text & QR Codes"), L("Beautify"), L("Close")]
            .allSatisfy(quickActions.contains), "the quick overlay's hover buttons are VoiceOver actions too (\(quickActions))")
    quick.closeAll()
    main.select(.tutorials)
    let tutorialRow = main.window?.contentView?.allSubviews.first { $0.identifier?.rawValue.hasPrefix("tutorials.row.") == true }
    check(tutorialRow == nil || tutorialRow?.accessibilityCustomActions()?.contains { $0.name == L("Delete Tutorial") } == true,
          "a tutorial's Delete button is offered as a VoiceOver action of its row")

    // The pixel inspector reads colors without a mouse: arrows move the point, Return picks its color.
    inspector.window?.makeKeyAndOrderFront(nil)
    (inspector.window?.contentView?.descendant("inspector.mode.color") as? NSButton)?.performClick(nil)
    let canvas = inspector.canvas
    let position = inspector.window?.contentView?.descendant("inspector.position", as: NSTextField.self)
    canvas.keyDown(with: keyEvent(String(Character(UnicodeScalar(NSRightArrowFunctionKey)!)), code: 124, window: inspector.window!, modifiers: [.shift]))
    canvas.keyDown(with: keyEvent(String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), code: 126, window: inspector.window!))
    let bottom = canvas.cg.height - 1
    check(position?.stringValue == L("X %d · Y %d", 10, bottom - 1) && canvas.currentColor == PixelSampler.color(canvas.cg, x: 10, y: bottom - 1),
          "arrow keys move the inspector's sampling point (\(position?.stringValue ?? ""))")
    NSPasteboard.general.clearContents()
    canvas.keyDown(with: keyEvent("\r", code: 36, window: inspector.window!))
    check(NSPasteboard.general.string(forType: .string) == canvas.currentColor?.copyText(settings.colorFormat), "Return picks the color at the sampling point")
    inspector.close()

    // Text and background pairs of the Theme meet 4.5:1 in light and dark mode.
    let surfaces: [(String, NSColor)] = [("card", Theme.card), ("sidebar", Theme.sidebar), ("canvas", Theme.canvas), ("cardHover", Theme.cardHover),
                                         ("fill", Theme.fill), ("brandTint", Theme.brandTint), ("inspector", MainUI.inspectorBackground),
                                         ("settings", MainUI.settingsBackground), ("settingsSidebar", MainUI.settingsSidebar),
                                         ("selectedRow", MainUI.selectedRow), ("primaryCard", MainUI.primaryCardFill),
                                         ("windowBackground", Theme.windowBackground), ("windowSidebar", Theme.windowSidebar), ("surface", Theme.surface),
                                         ("surfaceHover", Theme.surfaceHover), ("keyFill", Theme.keyFill), ("tileFill", Theme.tileFill),
                                         ("hoveredRow", MainUI.hoveredRow), ("attentionTint", Theme.attentionTint), ("readyTint", Theme.readyTint)]
    let texts: [(String, NSColor)] = [("text", Theme.text), ("secondaryText", Theme.secondaryText), ("tertiaryText", Theme.tertiaryText),
                                      ("brandText", Theme.brandText), ("mutedText", Theme.mutedText)]
    var pairs: [(String, NSColor, NSColor)] = []
    for (textName, text) in texts { for (surfaceName, surface) in surfaces { pairs.append(("\(textName) on \(surfaceName)", text, surface)) } }
    for (name, text, tint) in [("info", Theme.infoText, Theme.infoTint), ("warning", Theme.warningText, Theme.warningTint),
                               ("success", Theme.successText, Theme.successTint), ("danger", Theme.dangerText, Theme.dangerTint)] {
        pairs += [("\(name)Text on \(name)Tint", text, tint), ("\(name)Text on card", text, Theme.card)]
    }
    pairs += [("onBrand on brand", Theme.onBrand, Theme.brand), ("onBrand on brandPressed", Theme.onBrand, Theme.brandPressed),
              ("onBrand on brandHover", Theme.onBrand, Theme.brandHover), ("brandText on brandTint", Theme.brandText, Theme.brandTint),
              ("hudBrand on hudBrandTint", Theme.hudBrand, Theme.hudBrandTint),
              ("white on dangerFill", .white, Theme.dangerFill), ("white on recordFill", .white, Theme.recordFill)]
    for (name, text) in [("hudText", Theme.hudText), ("hudSecondaryText", Theme.hudSecondaryText), ("hudWarningText", Theme.hudWarningText),
                         ("hudSuccessText", Theme.hudSuccessText), ("hudBrand", Theme.hudBrand)] {
        pairs += [("\(name) on hudBackground", text, Theme.hudBackground), ("\(name) on hudHover", text, Theme.hudHover),
                  ("\(name) on hudSelected", text, Theme.hudSelected)]
    }
    pairs.append(("hudWarningText on hudWarningTint", Theme.hudWarningText, Theme.hudWarningTint))
    var lowContrast: [String] = []
    for (look, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let appearance = NSAppearance(named: appearanceName)!
        for (name, text, background) in pairs {
            let ratio = contrastRatio(text, on: background, in: appearance)
            if ratio < 4.5 { lowContrast.append(String(format: "%@ (%@): %.2f", name, look, ratio)) }
        }
    }
    check(lowContrast.isEmpty, "Theme text colors reach 4.5:1 on the surfaces they are drawn on \(lowContrast)")
    // Rings, underlines, bars and status dots are not text: 3:1 against what they are drawn on.
    var marks: [(String, NSColor, NSColor)] = []
    for (surfaceName, surface) in surfaces where surfaceName != "brandTint" && surfaceName != "selectedRow" && surfaceName != "primaryCard" {
        marks += [("brandMark on \(surfaceName)", Theme.brandMark, surface), ("success on \(surfaceName)", Theme.success, surface)]
    }
    marks += [("brandMark on brandTint", Theme.brandMark, Theme.brandTint), ("hudBrand on hudBackground", Theme.hudBrand, Theme.hudBackground),
              ("hudBrand on hudSelected", Theme.hudBrand, Theme.hudSelected), ("success on hudBackground", Theme.success, Theme.hudBackground)]
    var faintMarks: [String] = []
    for (look, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        for (name, mark, background) in marks {
            let ratio = contrastRatio(mark, on: background, in: NSAppearance(named: appearanceName)!)
            if ratio < 3 { faintMarks.append(String(format: "%@ (%@): %.2f", name, look, ratio)) }
        }
    }
    check(faintMarks.isEmpty, "brand and status marks reach 3:1 on the surfaces they are drawn on \(faintMarks)")

    // Increase Contrast: borders and dividers reach 3:1 on every surface, and cards redraw with them.
    let borderSurfaces = surfaces.filter { !["brandTint", "selectedRow", "primaryCard"].contains($0.0) }
    var faintBorders: [String] = []
    Theme.increaseContrastForTesting = true
    for (look, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let appearance = NSAppearance(named: appearanceName)!
        for (lineName, line) in [("line", Theme.line), ("strongLine", Theme.strongLine), ("divider", Theme.divider)] {
            for (surfaceName, surface) in borderSurfaces {
                let ratio = contrastRatio(line, on: surface, in: appearance)
                if ratio < 3 { faintBorders.append(String(format: "%@ on %@ (%@): %.2f", lineName, surfaceName, look, ratio)) }
            }
        }
        let hudRatio = contrastRatio(Theme.hudBorder, on: Theme.hudBackground, in: appearance)
        if hudRatio < 3 { faintBorders.append(String(format: "hudBorder (%@): %.2f", look, hudRatio)) }
    }
    let bordered = CardView(fill: Theme.card, border: Theme.line, radius: 8)
    let borderWindow = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 120, height: 80), styleMask: [.borderless], backing: .buffered, defer: false)
    borderWindow.appearance = NSAppearance(named: .aqua)
    borderWindow.contentView = bordered
    bordered.needsDisplay = true
    bordered.displayIfNeeded()
    let contrastBorder = bordered.layer?.borderColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB)?.hexString
    Theme.increaseContrastForTesting = false
    bordered.needsDisplay = true
    bordered.displayIfNeeded()
    let normalBorder = bordered.layer?.borderColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB)?.hexString
    Theme.increaseContrastForTesting = nil
    check(faintBorders.isEmpty, "with Increase Contrast, borders stand out from every surface \(faintBorders)")
    check(contrastBorder == "#848484" && normalBorder == "#E4E4E4", "cards draw the stronger border with Increase Contrast (\(contrastBorder ?? "none"), \(normalBorder ?? "none"))")

    // Reduce Motion: HUD panels, toasts, the recorder's step card and a pin's flash don't animate.
    Motion.reduceForTesting = true
    defer { Motion.reduceForTesting = nil }
    let panel = HUDPanel()
    panel.orderFrontRegardless()
    let reducedBehavior = panel.animationBehavior
    panel.orderOut(nil)
    Motion.reduceForTesting = false
    panel.orderFrontRegardless()
    check(reducedBehavior == .none && panel.animationBehavior == .utilityWindow, "HUD panels fade in and out only without Reduce Motion")
    panel.orderOut(nil)
    func toastPanel(_ message: String) -> NSWindow? {
        NSApp.windows.first { window in
            window is HUDPanel && window.isVisible && window.contentView?.allSubviews.contains { ($0 as? NSTextField)?.stringValue == message } == true
        }
    }
    Toast.show("Fading toast", duration: 0.05)
    let fading = toastPanel("Fading toast")
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.12))
    let stillFading = fading?.isVisible == true
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
    Motion.reduceForTesting = true
    Toast.show("Reduced toast", duration: 0.05)
    let reduced = toastPanel("Reduced toast")
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.12))
    check(stillFading && reduced != nil && reduced?.isVisible == false, "with Reduce Motion a toast goes at once instead of fading")
    let stepHUD = StepRecorderHUD()
    stepHUD.update(elapsed: 3, steps: 1, paused: false, saving: 0)
    stepHUD.showStep(number: 1, title: "Click Export", source: nil, thumbnail: pinImage)
    let shown = stepHUD.card.isVisible
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 2.72))
    check(!shown || !stepHUD.card.isVisible, "with Reduce Motion the recorder's step card goes at once instead of fading")
    stepHUD.hide()
    pin.opacity = 0.6
    pin.reveal()
    let flash = pin.window?.alphaValue ?? 1
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
    check(abs(flash - 0.3) < 0.01 && abs((pin.window?.alphaValue ?? 0) - 0.6) < 0.01, "with Reduce Motion a pin blinks once instead of fading")
    PinManager.shared.closeAll()

    // Reduce Transparency: the see-through HUD surfaces become opaque, also on a HUD drawn again without rebuilding it.
    func alpha(_ color: NSColor) -> CGFloat {
        var resolved: CGFloat = -1
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB)?.alphaComponent ?? -1 }
        return resolved
    }
    let hudFills = [Theme.hudBackground, OverlayStyle.barFill, OverlayStyle.panelFill]
    Theme.reduceTransparencyForTesting = false
    let seeThrough = hudFills.map(alpha)
    Theme.reduceTransparencyForTesting = true
    let opaque = hudFills.map(alpha)
    Theme.reduceTransparencyForTesting = nil
    check(seeThrough.allSatisfy { $0 > 0.8 && $0 < 1 } && opaque.allSatisfy { $0 == 1 },
          "HUD surfaces are opaque with Reduce Transparency (\(seeThrough) → \(opaque))")

    // The sidebar at the smallest window: the permission card and Settings stay below the pages without overlap.
    let window = main.window!
    window.setFrame(NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: window.minSize), display: false)
    window.orderFront(nil)
    for page in MainPage.allCases {
        main.select(page)
        for _ in 0..<3 { window.contentView?.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        let card = window.contentView?.descendant("main.permissions")
        let lastPage = window.contentView?.descendant(MainPage.pins.identifier)
        let cardTop = card.map { $0.convert($0.bounds, to: nil).maxY } ?? 0, pagesBottom = lastPage.map { $0.convert($0.bounds, to: nil).minY } ?? 0
        check(card?.isHiddenOrHasHiddenAncestor == false && cardTop <= pagesBottom && window.frame.size == window.minSize,
              "\(page): the permission card fits below the pages in the smallest window (\(cardTop) ≤ \(pagesBottom))")
    }

    // The recorder's outlined 32 pt buttons use 12 pt text like the design; the main ones 13 pt.
    check(RecPillButton("Auto", kind: .outline, height: 32).labelFont.pointSize == 12 && RecPillButton("Add", kind: .outline, height: 32).labelFont.pointSize == 12
          && RecPillButton("Finish", kind: .primary, height: 34).labelFont.pointSize == 13 && RecPillButton("Pause", kind: .plain).labelFont.pointSize == 13,
          "recorder pill buttons use the design's text sizes")

    for window in [main.window, settingsWindow, onboarding.window, ocr.window] { window?.orderOut(nil) }
}

/// Controls VoiceOver would read without a name (just "button", "pop-up button"), as "identifier (Type)".
private func unnamedControls(in root: NSView) -> [String] {
    func named(_ text: String?) -> Bool { !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    let interactive: Set<NSAccessibility.Role> = [.button, .checkBox, .radioButton, .popUpButton, .menuButton, .slider, .incrementor,
                                                   .textField, .image, .link, .comboBox, .radioGroup, .list]
    return root.allSubviews.compactMap { view -> String? in
        guard !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 1, view.bounds.height > 1, !(view is NSScroller) else { return nil }
        let hasName: Bool
        switch view {
        case let popUp as NSPopUpButton:
            // Its title is the chosen item: the value, not a name.
            hasName = named(popUp.accessibilityLabel()) || popUp.accessibilityTitleUIElement() != nil
        case let segmented as NSSegmentedControl:
            let segments = (0..<segmented.segmentCount).allSatisfy {
                named(segmented.label(forSegment: $0)) || named(segmented.image(forSegment: $0)?.accessibilityDescription) || named(segmented.toolTip(forSegment: $0))
            }
            hasName = named(segmented.accessibilityLabel()) && segments
        case let button as NSButton:
            hasName = named(button.accessibilityLabel()) || named(button.title)
        case let field as NSTextField:
            guard field.isEditable else { return nil }
            hasName = named(field.accessibilityLabel()) || named(field.placeholderString) || named(field.placeholderAttributedString?.string)
                || field.accessibilityTitleUIElement() != nil
        case is NSSlider, is NSSwitch, is NSStepper, is NSColorWell, is NSTableView, is NSDatePicker:
            hasName = named(view.accessibilityLabel()) || view.accessibilityTitleUIElement() != nil
        case is NSControl:
            return nil
        default:
            guard view.isAccessibilityElement(), let role = view.accessibilityRole(), interactive.contains(role) else { return nil }
            hasName = named(view.accessibilityLabel()) || named(view.accessibilityTitle())
        }
        return hasName ? nil : "\(view.identifier?.rawValue ?? "-") (\(type(of: view)))"
    }
}

/// WCAG contrast of `text` drawn on `background` in an appearance; translucent colors are blended first.
private func contrastRatio(_ text: NSColor, on background: NSColor, in appearance: NSAppearance) -> CGFloat {
    func components(_ color: NSColor) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        var result: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 1)
        appearance.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB) ?? .black
            result = (c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent)
        }
        return result
    }
    // A translucent background (HUDs) over the worst case: a white desktop.
    var back = components(background)
    back = (back.0 * back.3 + (1 - back.3), back.1 * back.3 + (1 - back.3), back.2 * back.3 + (1 - back.3), 1)
    let front = components(text)
    let blended = (front.0 * front.3 + back.0 * (1 - front.3), front.1 * front.3 + back.1 * (1 - front.3), front.2 * front.3 + back.2 * (1 - front.3))
    func linear(_ c: CGFloat) -> CGFloat { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    func luminance(_ c: (CGFloat, CGFloat, CGFloat)) -> CGFloat { 0.2126 * linear(c.0) + 0.7152 * linear(c.1) + 0.0722 * linear(c.2) }
    let a = luminance(blended), b = luminance((back.0, back.1, back.2))
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
}
