import Cocoa

/// Snapshots of every main-window page and state, every Settings page, every onboarding step and the
/// menu bar's menu, in dark and light mode and in the densest languages ("it2-main-…" in build/tests),
/// plus checks for text that doesn't fit, layouts at the minimum window size and the Tab order.
func runMainVisualChecks() throws {
    let suite = "ENShotTests-main-visual-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    let hotKeys = HotKeyManager(settings: settings)
    defer { hotKeys.unregisterAll() }
    PinManager.shared.closeAll()

    let store = TestEnv.store("main-visual")
    let entries = try fillHistory(store)
    let guides = TestEnv.temporary.appendingPathComponent("main-visual-guides", isDirectory: true)
    try fillTutorials(guides)
    userContent = Set(try store.entries().map(\.title) + TutorialLibrary.summaries(in: guides).map(\.title))
    let emptyStore = TestEnv.store("main-visual-empty")
    let noGuides = TestEnv.temporary.appendingPathComponent("main-visual-no-guides", isDirectory: true)

    // Tutorials and Pins with nothing in them, before any pin exists ("ui-pages-empty-…").
    let emptyPages = MainWindowController(store: emptyStore, settings: settings, hotKeys: hotKeys, tutorialsDirectory: noGuides)
    for look in Look.allCases {
        for page in [MainPage.tutorials, .pins] {
            emptyPages.select(page)
            try shoot(emptyPages.window!, "empty-" + page.identifier.split(separator: ".").last!, look, prefix: "ui-pages")
        }
    }
    check(emptyPages.window?.contentView?.descendant("pins.empty") != nil && emptyPages.window?.contentView?.descendant("pins.unlockAll")?.isHidden == true
            && emptyPages.window?.contentView?.descendant("pins.closeAll")?.isHidden == true, "Pins with nothing pinned shows its empty state and hides Unlock All and Close All")
    emptyPages.window?.orderOut(nil)

    // Two pins: one shows a history capture, locked and translucent.
    let pinned = PinManager.shared.pin(image: NSImage(cgImage: mockImage(.chart, width: 640, height: 400), size: NSSize(width: 320, height: 200)),
                                       screenRect: NSRect(x: 40, y: 40, width: 320, height: 200), documentID: entries[0])
    pinned.isLocked = true
    pinned.opacity = 0.6
    PinManager.shared.pin(image: NSImage(cgImage: mockImage(.code, width: 480, height: 640), size: NSSize(width: 240, height: 320)),
                          screenRect: NSRect(x: 400, y: 40, width: 240, height: 320))
    for pin in PinManager.shared.controllers { pin.window?.orderOut(nil) }

    // Main window with captures, tutorials and pins.
    let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
    waitForHistory(main.index)
    let window = main.window!
    let library = main.library
    for look in Look.allCases {
        main.select(.home)
        try shoot(window, "home", look)
        // The test binary has no Screen Recording: also shoot the sidebar card as it looks once it's granted.
        if let card = window.contentView?.descendant("main.permissions", as: MainUI.PermissionSummary.self) {
            card.update(screenRecording: true, eventControl: true)
            try shoot(window, "home-ready", look)
            card.update()
        }
        main.select(.library)
        library.setQuery("")
        library.collectionView.selectionIndexPaths = [IndexPath(item: 0, section: 0)]
        library.collectionView(library.collectionView, didSelectItemsAt: [])
        try shoot(window, "history-selected", look)
        library.collectionView.selectionIndexPaths = [IndexPath(item: 0, section: 0), IndexPath(item: 1, section: 0), IndexPath(item: 2, section: 0)]
        library.collectionView(library.collectionView, didSelectItemsAt: [])
        try shoot(window, "history-multiple", look)
        library.setQuery("no capture is called this")
        try shoot(window, "history-no-results", look)
        library.setQuery("")
        main.select(.tutorials)
        try shoot(window, "tutorials", look)
        main.select(.pins)
        try shoot(window, "pins", look)
        let showButtons = window.contentView!.allSubviews.filter { $0.identifier?.rawValue == "pins.card.show" }
        let rows = Set(showButtons.map { Int($0.convert($0.bounds, to: nil).minY.rounded()) })
        check(showButtons.count == 2 && rows.count == 1, "pin cards line up their buttons whether or not they show chips")
        // The Locked and Opacity chips keep their 6 pt gap in the top-left corner of the pin's preview.
        let chips = window.contentView!.allSubviews.compactMap { $0 as? Chip }.filter { !$0.isHiddenOrHasHiddenAncestor }
            .map { $0.convert($0.bounds, to: nil) }.sorted { $0.minX < $1.minX }
        let previews = window.contentView!.allSubviews.filter { $0.identifier?.rawValue == "pins.card.preview" }.map { $0.convert($0.bounds, to: nil) }
        let chipGaps = zip(chips, chips.dropFirst()).map { $1.minX - $0.maxX }
        check(chips.count == 2 && chipGaps.allSatisfy { $0 >= 5.5 }
                && chips.first.map { first in previews.contains { abs($0.minX + 10 - first.minX) <= 0.5 && abs($0.maxY - 10 - first.maxY) <= 0.5 } } == true,
              "a pin card's chips are evenly spaced in its preview's corner (chips \(chips.map { "\(Int($0.minX))–\(Int($0.maxX))" }), previews \(previews.map { Int($0.minX) }))")
        check(window.contentView!.descendant("pins.another") != nil, "Pins ends with a tile on how to pin another capture")
    }
    check(library.selectedIDs.count == 1, "History keeps one capture selected after a search is cleared")

    // Tutorials' and Pins' headers in the smallest window, in both looks and the longest languages: the actions move
    // under the title and the subtitle wraps rather than clip ("ui-pages-…-min-…").
    let pagesSize = window.frame.size
    for look in Look.allCases {
        for page in [MainPage.tutorials, .pins] {
            main.select(page)
            try shoot(window, "min-" + page.identifier.split(separator: ".").last!, look, size: window.minSize, prefix: "ui-pages")
        }
    }
    for code in ["ja", "zh-Hans", "zh-Hant"] {
        try withLanguage(code) {
            let localized = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
            for page in [MainPage.tutorials, .pins] {
                localized.select(page)
                try shoot(localized.window!, "\(code)-min-" + page.identifier.split(separator: ".").last!, .light, size: localized.window!.minSize, prefix: "ui-pages")
            }
            localized.window?.orderOut(nil)
        }
    }
    window.setFrame(NSRect(origin: window.frame.origin, size: pagesSize), display: false)

    // Copy hands over the stored PNG as is, finishing after the read.
    let copiedID = library.selectedIDs.first!
    NSPasteboard.general.clearContents()
    library.copy(copiedID)
    let copyDeadline = Date(timeIntervalSinceNow: 3)
    while NSPasteboard.general.data(forType: .png) == nil, Date() < copyDeadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    check(NSPasteboard.general.data(forType: .png) == (try? Data(contentsOf: store.imageURL(copiedID))), "History's Copy puts the stored PNG on the clipboard")

    // History's grid and list, select mode with three captures picked, every filter and an empty result ("it3-lib-…").
    let picked = Set(entries.prefix(3))
    main.select(.library)
    for look in Look.allCases {
        library.setQuery("")
        library.setViewMode(.grid)
        try shoot(window, "grid", look, prefix: "it3-lib")
        library.setViewMode(.list)
        try shoot(window, "list", look, prefix: "it3-lib")
        library.setSelecting(true)
        library.setSelection(picked)
        try shoot(window, "list-select", look, prefix: "it3-lib")
        library.setViewMode(.grid)
        check(Set(library.selectedIDs) == picked, "\(look): select mode keeps the picked captures when switching to the grid")
        try shoot(window, "select", look, prefix: "it3-lib")
        library.setSelecting(false)
        for filter in LibraryViewController.Filter.allCases {
            library.setFilter(filter)
            try shoot(window, "filter-" + filter.rawValue, look, prefix: "it3-lib")
        }
        library.setFilter(.qr)
        library.setRange(.today)
        check(library.visibleEntries.isEmpty, "\(look): no QR code capture was taken today")
        try shoot(window, "empty-filter", look, prefix: "it3-lib")
        library.setRange(.anyTime)
        library.setFilter(.all)
    }

    // Legacy scroll bar (17 pt, as on a Mac with a mouse): LibraryInspector fits inside its clip view and wraps
    // multi-line detail values ("PNG … · editable project") at their real column width without cutting off lines.
    library.setFilter(.scrolling)
    window.contentView?.layoutSubtreeIfNeeded()
    if let inspector = window.contentView?.descendant("library.inspector"),
       let inspectorScroll = inspector.allSubviews.compactMap({ $0 as? NSScrollView }).first {
        let previousStyle = inspectorScroll.scrollerStyle
        let previousAutohides = inspectorScroll.autohidesScrollers
        inspectorScroll.scrollerStyle = .legacy
        inspectorScroll.autohidesScrollers = false
        inspectorScroll.tile()
        window.contentView?.layoutSubtreeIfNeeded()
        let clipWidth = inspectorScroll.contentView.bounds.width
        let documentWidth = inspectorScroll.documentView?.frame.width ?? .infinity
        let infoGrid = inspector.allSubviews.compactMap({ $0 as? NSGridView }).first { grid in
            grid.numberOfColumns == 2 && (0..<grid.numberOfRows).contains { (grid.row(at: $0).cell(at: 0).contentView as? NSTextField)?.stringValue == L("File") }
        }
        let fileValue = infoGrid.flatMap { grid in
            (0..<grid.numberOfRows).first { (grid.row(at: $0).cell(at: 0).contentView as? NSTextField)?.stringValue == L("File") }
                .flatMap { grid.row(at: $0).cell(at: 1).contentView as? NSTextField }
        }
        let inspectorClipped = clippedText(in: inspector)
        let inspectorOverlaps = overlaps(in: inspector)
        check(clipWidth < inspectorScroll.bounds.width
              && documentWidth <= clipWidth + 0.5
              && fileValue != nil
              && inspectorClipped.isEmpty
              && inspectorOverlaps.isEmpty,
              "with a legacy scroll bar, LibraryInspector fits its clip view and wraps details without clipping (doc \(Int(documentWidth)) pt, clip \(Int(clipWidth)) pt, clipped \(inspectorClipped), overlaps \(inspectorOverlaps))")
        inspectorScroll.scrollerStyle = previousStyle
        inspectorScroll.autohidesScrollers = previousAutohides
        inspectorScroll.tile()
        window.contentView?.layoutSubtreeIfNeeded()
    } else {
        check(false, "History's LibraryInspector has a vertical scroll view")
    }
    library.setFilter(.all)
    let defaultSize = window.frame.size
    library.setViewMode(.list)
    try shoot(window, "min-list", .dark, size: window.minSize, prefix: "it3-lib")
    library.setSelecting(true)
    library.setSelection(picked)
    try shoot(window, "min-select", .light, size: window.minSize, prefix: "it3-lib")
    library.setViewMode(.grid)
    try shoot(window, "min-select-grid", .dark, size: window.minSize, prefix: "it3-lib")
    library.setSelecting(false)
    check(Set(library.selectedIDs) == picked, "leaving select mode keeps the picked captures selected")
    library.setSelection([entries[0]])
    library.setSort(.name)
    try shoot(window, "by-name", .light, size: defaultSize, prefix: "it3-lib")
    library.setSort(.newest)

    // At the smallest size the window allows nothing may overlap; at a large size content keeps a sensible width.
    for page in MainPage.allCases {
        main.select(page)
        try shoot(window, "min-" + page.identifier.split(separator: ".").last!, .dark, size: window.minSize)
        if page == .library, let grid = window.contentView?.descendant("library.grid", as: NSCollectionView.self) {
            let first = grid.item(at: IndexPath(item: 0, section: 0))?.view.frame, second = grid.item(at: IndexPath(item: 1, section: 0))?.view.frame
            check(first != nil && second != nil && first!.minY == second!.minY && first!.maxX < second!.minX,
                  "History keeps two grid columns beside the inspector in the smallest window (\(String(describing: first)), \(String(describing: second)))")
        }
        if page == .library {
            check(clippedHistoryFilters(window).isEmpty, "History's filter chips, date range and sort wrap rather than clip in the smallest window (dark): \(clippedHistoryFilters(window))")
            try shoot(window, "min-library", .light, size: window.minSize)
            check(clippedHistoryFilters(window).isEmpty, "History's filter chips, date range and sort wrap rather than clip in the smallest window (light): \(clippedHistoryFilters(window))")
        }
    }
    // Every page's title starts at the same margin, so it doesn't jump when switching pages.
    for page in MainPage.allCases {
        main.select(page)
        window.contentView?.layoutSubtreeIfNeeded()
        func title(in view: NSView) -> NSTextField? {
            if let label = view as? NSTextField, !label.isHiddenOrHasHiddenAncestor, label.font?.pointSize == 26 { return label }
            return view.subviews.lazy.compactMap { title(in: $0) }.first
        }
        guard let label = title(in: window.contentView!) else { check(false, "\(page) shows a page title"); continue }
        // The page starts past the sidebar and its 1 pt divider; the text starts at the label's alignment rect.
        let x = label.convert(label.bounds, to: nil).minX + label.alignmentRectInsets.left - MainSidebarView.width - 1
        check(abs(x - MainUI.pageInsets.left) < 0.5, "the \(page) page title starts \(MainUI.pageInsets.left) pt from the page's leading edge (\(x))")
    }
    main.select(.home)
    try shoot(window, "wide-home", .light, size: NSSize(width: 1600, height: 900))
    // What's New, as someone who updated sees it, also in the smallest window and the densest languages.
    settings.onboardingCompleted = true
    main.select(.home)
    try shoot(window, "wide-home-whatsnew", .light, size: NSSize(width: 1600, height: 900))
    window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1080, height: 700)), display: false)
    for look in Look.allCases { try shoot(window, "home-whatsnew", look) }
    try shoot(window, "min-home-whatsnew", .light, size: window.minSize)
    window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1080, height: 700)), display: false)
    for code in ["ja", "zh-Hant"] {
        try withLanguage(code) {
            let localized = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
            waitForHistory(localized.index)
            try shoot(localized.window!, "\(code)-home-whatsnew", .dark)
            try shoot(localized.window!, "\(code)-min-home-whatsnew", .light, size: localized.window!.minSize)
            localized.window?.orderOut(nil)
        }
    }
    settings.onboardingCompleted = false
    main.select(.home)
    main.select(.library)
    try shoot(window, "wide-history", .light, size: NSSize(width: 1600, height: 900))
    check(window.frame.size == NSSize(width: 1600, height: 900), "the main window keeps the size it is given")
    window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1080, height: 700)), display: false)

    // The Tab key reaches the controls of the page that is showing, not the ones of the first page.
    main.select(.home)
    _ = keyLoop(window)
    main.select(.library)
    let historyLoop = keyLoop(window)
    check(historyLoop.first == "library.search" && historyLoop.contains("library.inspector.name"),
          "Tab reaches History's search field first, then the inspector, after switching pages (\(historyLoop.joined(separator: ", ")))")
    check(historyLoop.contains("library.grid") && !historyLoop.contains("library.list"), "Tab reaches the grid, not the hidden list")
    library.setViewMode(.list)
    let listLoop = keyLoop(window)
    check(listLoop.first == "library.search" && listLoop.contains("library.list") && !listLoop.contains("library.grid") && listLoop.contains("library.inspector.name"),
          "Tab reaches the list after switching views (\(listLoop.joined(separator: ", ")))")
    library.setSelecting(true)
    let selectLoop = keyLoop(window)
    check(selectLoop.contains("library.list") && !selectLoop.contains("library.inspector.name"), "Tab skips the hidden inspector in select mode")
    library.setSelecting(false)
    library.setViewMode(.grid)
    main.select(.home)
    let homeLoop = keyLoop(window)
    check(homeLoop.first == "home.search" && !homeLoop.contains("library.search"), "Tab skips the controls of pages that aren't showing")

    // Menu bar menu (the recent strip uses the fixture history).
    let menu = NSMenu()
    StatusBarController.shared.menuNeedsUpdate(menu)
    let items = menu.items.filter { $0.view == nil }
    check(items.contains { $0.title == L("History…") } && items.contains { $0.title == L("Quit NeatShot") }, "the menu bar menu lists History and Quit")
    // Join Discord opens the server's permanent invite; nothing opens during the checks.
    let previousOpen = Community.open
    var opened: [URL] = []
    Community.open = { opened.append($0) }
    check(Community.discord.absoluteString == "https://discord.gg/7dHQNgUmgc", "the Discord link is the server's permanent invite")
    let discordItem = items.first { $0.accessibilityIdentifier() == "menu.discord" }
    if let discordItem, let action = discordItem.action { NSApp.sendAction(action, to: discordItem.target, from: discordItem) }
    check(discordItem?.title == L("Join Discord") && opened == [Community.discord], "the menu bar menu's Join Discord opens the invite")
    check(!items.contains { $0.accessibilityIdentifier() == "menu.moreApps" }, "the menu bar menu no longer has More Apps")
    let appMenuItem = Community.menuItem()
    if let action = appMenuItem.action { NSApp.sendAction(action, to: appMenuItem.target, from: appMenuItem) }
    check(appMenuItem.title == L("Join Discord") && opened.last == Community.discord && opened.count == 2, "the app menu's Join Discord opens the invite")
    let recent = try store.entries().prefix(3)
    let strip = RecentStripView(entries: Array(recent), store: store, onSelect: { _ in }, onShowAll: {})
    for look in Look.allCases { try shoot(menuWindow(menu, strip: strip), "menu", look) }
    // "Screen Recording" is the permission's name, which ja/zh translate as "Screen & System Audio Recording".
    check(menu.items.contains { $0.isSectionHeader && $0.title == L("Video Recording") }
          && !menu.items.contains { $0.isSectionHeader && $0.title == L("Screen Recording") },
          "the menu's recording section is named after the feature, not the permission")
    StatusBarController.shared.menuDidClose(menu)

    // Settings, every page.
    let settingsUI = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
    let settingsWindow = settingsUI.window!
    for look in Look.allCases {
        for section in SettingsSection.allCases {
            settingsUI.select(section)
            try shoot(settingsWindow, "settings-" + section.identifier.split(separator: ".").last!, look,
                      waitFor: { section != .history || settingsWindow.contentView?.descendant("settings.usage", as: NSTextField.self)?.stringValue.isEmpty == false })
        }
    }
    for section in [SettingsSection.capture, .history, .permissions] {
        settingsUI.select(section)
        try shoot(settingsWindow, "min-settings-" + section.identifier.split(separator: ".").last!, .dark, size: settingsWindow.minSize)
    }
    settingsUI.select(.general)
    for id in ["settings.updates.autoCheck", "settings.updates.autoDownload"] {
        let control = settingsWindow.contentView?.descendant(id, as: NSSwitch.self)
        let title = control?.superview?.superview?.allSubviews.first { $0 is NSTextField } as? NSTextField
        check(control != nil && title?.textColor == (control!.isEnabled ? Theme.text : Theme.secondaryText),
              "Settings › General dims the title of \(id) exactly when its switch is disabled")
    }
    // The update controls follow the updater while the page is open: a check starting, Sparkle turning automatic checks off.
    let autoCheckSwitch = settingsWindow.contentView?.descendant("settings.updates.autoCheck", as: NSSwitch.self)
    let autoDownloadSwitch = settingsWindow.contentView?.descendant("settings.updates.autoDownload", as: NSSwitch.self)
    let checkNowButton = settingsWindow.contentView?.descendant("settings.updates.check", as: NSButton.self)
    let unavailableNote = settingsWindow.contentView!.allSubviews.first { ($0 as? NSTextField)?.stringValue == L("This build doesn't check for updates.") }
    let downloadTitle = autoDownloadSwitch?.superview?.superview?.allSubviews.first { $0 is NSTextField } as? NSTextField
    check(autoCheckSwitch?.isEnabled == false && checkNowButton?.isEnabled == false && unavailableNote?.isHiddenOrHasHiddenAncestor == false,
          "without the updater the update controls are off and say so")
    AppUpdater.shared.stubForTesting = .init(isAvailable: true, canCheckForUpdates: true, automaticallyChecksForUpdates: true, automaticallyDownloadsUpdates: true)
    check(autoCheckSwitch?.isEnabled == true && autoCheckSwitch?.state == .on && autoDownloadSwitch?.isEnabled == true && autoDownloadSwitch?.state == .on
          && checkNowButton?.isEnabled == true && unavailableNote?.isHiddenOrHasHiddenAncestor == true && downloadTitle?.textColor == Theme.text,
          "Settings › General picks up the updater becoming available")
    AppUpdater.shared.stubForTesting?.canCheckForUpdates = false
    check(checkNowButton?.isEnabled == false, "Check for Updates… is disabled while a check runs")
    AppUpdater.shared.stubForTesting?.canCheckForUpdates = true
    check(checkNowButton?.isEnabled == true, "Check for Updates… comes back when the check ends")
    AppUpdater.shared.stubForTesting?.automaticallyChecksForUpdates = false
    check(autoCheckSwitch?.state == .off && autoDownloadSwitch?.isEnabled == false && downloadTitle?.textColor == Theme.secondaryText,
          "turning automatic checks off elsewhere updates the switch and dims automatic installs")
    AppUpdater.shared.stubForTesting?.automaticallyDownloadsUpdates = false
    check(autoDownloadSwitch?.state == .off, "the automatic install switch follows the updater")
    autoCheckSwitch?.performClick(nil)
    check(AppUpdater.shared.automaticallyChecksForUpdates && autoDownloadSwitch?.isEnabled == true && downloadTitle?.textColor == Theme.text,
          "turning automatic checks on in Settings enables automatic installs")
    AppUpdater.shared.stubForTesting = nil
    check(autoCheckSwitch?.isEnabled == false && unavailableNote?.isHiddenOrHasHiddenAncestor == false, "the controls return to unavailable")
    let discordButton = settingsWindow.contentView?.descendant("settings.discord", as: ENButton.self)
    // Its own group: the closest ancestor of the button with a group heading has "Community", not "Updates".
    var communityGroup = discordButton?.superview
    func headings(_ view: NSView) -> [String] {
        view.allSubviews.filter { field in field is NSTextField && !sequence(first: field, next: \.superview).contains { $0 is NSButton } }
            .compactMap { ($0 as? NSTextField)?.stringValue }.filter { $0 == L("Updates").localizedUppercase || $0 == L("Community").localizedUppercase }
    }
    while let group = communityGroup, headings(group).isEmpty { communityGroup = group.superview }
    check(communityGroup.map(headings) == [L("Community").localizedUppercase], "Settings › General shows Community in its own group, not under Updates")
    check(settingsWindow.contentView?.descendant("settings.licenses", as: ENButton.self) != nil, "Settings › General links to the open source licenses")
    discordButton?.performClick(nil)
    check(discordButton?.title == L("Join Discord") && opened.last == Community.discord && opened.count == 3,
          "Settings › General has a Join Discord button that opens the invite")
    Community.open = previousOpen
    settingsUI.select(.capture)
    try shoot(settingsWindow, "wide-settings-capture", .light, size: NSSize(width: 1440, height: 900))
    settingsUI.select(.shortcuts)
    try shoot(settingsWindow, "wide-settings-shortcuts", .light, size: NSSize(width: 1440, height: 900))
    let shortcutRow = settingsWindow.contentView!.descendant("settings.shortcutRow.captureArea")!
    check(settingsWindow.frame.width == 1440 && shortcutRow.bounds.width <= SettingsWindowController.maxPageWidth,
              "Settings rows keep a readable width in a wide window, and the window keeps its size")
    settingsWindow.setFrame(NSRect(origin: settingsWindow.frame.origin, size: NSSize(width: 860, height: 640)), display: false)
    _ = keyLoop(settingsWindow)
    settingsUI.select(.history)
    check(keyLoop(settingsWindow).contains("settings.filename"), "Tab reaches the file name field after switching Settings pages")
    try runSettingsGridChecks(settings: settings, hotKeys: hotKeys, store: store)

    // Permission explanations share their row with an icon, status and a localized action button.
    // The remaining width changes substantially across languages and when the page becomes a grid.
    for code in L10n.supported.map(\.code) {
        try withLanguage(code) {
            let localized = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
            localized.select(.permissions)
            for look in Look.allCases {
                try shoot(localized.window!, "\(code)-min-settings-permissions", look, size: localized.window!.minSize)
                try shoot(localized.window!, "\(code)-wide-settings-permissions", look, size: NSSize(width: 1440, height: 900))
            }
            localized.window?.orderOut(nil)
        }
    }

    // Onboarding, every step.
    let onboardingSuite = suite + "-onboarding"
    defer { UserDefaults.standard.removePersistentDomain(forName: onboardingSuite) }
    // The test runner has no icon of its own: give it the app's, which onboarding shows instead of a drawn mark.
    let appIcon = NSImage(contentsOf: TestEnv.projectDirectory.appendingPathComponent("Resources/AppIcon.png"))
    if let appIcon { NSApp.applicationIconImage = appIcon }
    let onboarding = OnboardingWindowController(settings: AppSettings(defaults: UserDefaults(suiteName: onboardingSuite)!), hotKeys: hotKeys)
    let shownIcons = onboarding.window!.contentView!.allSubviews.compactMap { ($0 as? NSImageView)?.image }.filter { $0 === NSApp.applicationIconImage }
    check(appIcon != nil && !shownIcons.isEmpty, "onboarding shows the app's own icon")
    onboarding.onFinish = {}
    for look in Look.allCases {
        for step in 0..<OnboardingWindowController.stepCount {
            onboarding.goTo(step)
            try shoot(onboarding.window!, "onboarding-step\(step + 1)", look)
            check(onboarding.window!.frame.size == NSSize(width: 960, height: 680), "onboarding step \(step + 1) fits the window the design sets")
        }
    }

    // The densest pages in the languages with the longest text.
    for code in ["ja", "zh-Hant"] {
        try withLanguage(code) {
            let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
            waitForHistory(main.index)
            main.select(.home)
            try shoot(main.window!, "\(code)-home", .dark)
            main.select(.library)
            try shoot(main.window!, "\(code)-history", .dark)
            try shoot(main.window!, "\(code)-min-history", .light, size: main.window!.minSize)
            check(clippedHistoryFilters(main.window!).isEmpty, "\(code): History's filter chips wrap rather than clip in the smallest window: \(clippedHistoryFilters(main.window!))")
            main.library.setViewMode(.list)
            try shoot(main.window!, "\(code)-list", .dark, size: NSSize(width: 1080, height: 700), prefix: "it3-lib")
            main.library.setSelecting(true)
            main.library.setSelection(picked)
            try shoot(main.window!, "\(code)-list-select", .light, prefix: "it3-lib")
            main.library.setViewMode(.grid)
            try shoot(main.window!, "\(code)-select", .dark, prefix: "it3-lib")
            main.library.setSelecting(false)
            let settingsUI = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
            for section in SettingsSection.allCases {
                settingsUI.select(section)
                try shoot(settingsUI.window!, "\(code)-settings-" + section.identifier.split(separator: ".").last!, .dark,
                          waitFor: { section != .history || settingsUI.window?.contentView?.descendant("settings.usage", as: NSTextField.self)?.stringValue.isEmpty == false })
            }
            settingsUI.select(.capture)
            try shoot(settingsUI.window!, "\(code)-min-settings-capture", .light, size: settingsUI.window!.minSize)
            let onboarding = OnboardingWindowController(settings: AppSettings(defaults: UserDefaults(suiteName: onboardingSuite)!), hotKeys: hotKeys)
            onboarding.onFinish = {}
            for step in 0..<OnboardingWindowController.stepCount {
                onboarding.goTo(step)
                try shoot(onboarding.window!, "\(code)-onboarding-step\(step + 1)", .dark)
                check(onboarding.window!.frame.size == NSSize(width: 960, height: 680), "\(code): onboarding step \(step + 1) fits its window")
            }
            let menu = NSMenu()
            StatusBarController.shared.menuNeedsUpdate(menu)
            try shoot(menuWindow(menu, strip: RecentStripView(entries: Array(recent), store: store, onSelect: { _ in }, onShowAll: {})), "\(code)-menu", .dark)
            StatusBarController.shared.menuDidClose(menu)
            for window in [main.window, settingsUI.window, onboarding.window] { window?.orderOut(nil) }
        }
    }

    // Empty states: no captures, tutorials or pins.
    PinManager.shared.closeAll()
    let empty = MainWindowController(store: emptyStore, settings: settings, hotKeys: hotKeys, tutorialsDirectory: noGuides)
    waitForHistory(empty.index)
    for look in Look.allCases {
        for page in MainPage.allCases {
            empty.select(page)
            try shoot(empty.window!, "empty-" + page.identifier.split(separator: ".").last!, look)
        }
    }
    for window in [window, settingsWindow, onboarding.window, empty.window] { window?.orderOut(nil) }
}

// MARK: - Settings columns

/// Settings like the design: one column of groups in a narrow window, two side by side in a wide one
/// ("it4-settings-<section>-narrow|wide-<look>"), with Tab going down a column before the next.
private func runSettingsGridChecks(settings: AppSettings, hotKeys: HotKeyManager, store: CaptureStore) throws {
    let narrow = NSSize(width: 860, height: 640), wide = NSSize(width: 1440, height: 900)
    func grid(_ window: NSWindow) -> SettingsGrid? { window.contentView?.allSubviews.first { $0 is SettingsGrid } as? SettingsGrid }
    func name(_ section: SettingsSection) -> String { String(section.identifier.split(separator: ".").last!) }
    func usage(_ window: NSWindow, _ section: SettingsSection) -> () -> Bool {
        { section != .history || window.contentView?.descendant("settings.usage", as: NSTextField.self)?.stringValue.isEmpty == false }
    }
    let settingsUI = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
    let window = settingsUI.window!
    for look in Look.allCases {
        for section in SettingsSection.allCases {
            settingsUI.select(section)
            try shoot(window, name(section) + "-narrow", look, size: narrow, prefix: "it4-settings", waitFor: usage(window, section))
            check(grid(window)?.columns.count == 1, "\(name(section)): one column of groups in a narrow window")
            try shoot(window, name(section) + "-wide", look, size: wide, prefix: "it4-settings", waitFor: usage(window, section))
            window.contentView?.layoutSubtreeIfNeeded()
            guard let columns = grid(window)?.columns else { check(false, "\(name(section)) has a grid of groups"); continue }
            let groups = columns.flatMap { $0 }
            check(columns.count == min(2, groups.count), "\(name(section)): groups sit in \(min(2, groups.count)) columns in a wide window (\(columns.count))")
            check(groups.allSatisfy { $0.frame.width <= SettingsWindowController.maxPageWidth + 0.5 }, "\(name(section)): a column stays readable")
            if columns.count == 2 {
                let left = columns[0][0].frame, right = columns[1][0].frame
                // Within a point and a half: frames are rounded to whole pixels, and an odd width splits unevenly at 1×.
                check(abs(left.width - right.width) < 1.5 && abs(left.maxY - right.maxY) < 1.5 && abs(right.minX - left.maxX - SettingsGrid.spacing) < 1.5,
                      "\(name(section)): the two columns are equally wide, top-aligned and 24 pt apart (\(left), \(right))")
            }
        }
    }
    // Increase Contrast keeps the cards' borders and row dividers visible.
    Theme.increaseContrastForTesting = true
    settingsUI.select(.capture)
    for look in Look.allCases {
        window.contentView?.allSubviews.forEach { $0.needsDisplay = true }
        try shoot(window, "capture-wide-contrast", look, size: wide, prefix: "it4-settings")
    }
    Theme.increaseContrastForTesting = nil
    window.contentView?.allSubviews.forEach { $0.needsDisplay = true }

    // Tab goes through the sections, then down the first column and on to the second.
    settingsUI.select(.capture)
    window.setFrame(NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: wide), display: false)
    window.makeKeyAndOrderFront(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    var chain: [NSView] = []
    var next = window.initialFirstResponder
    while let view = next, !chain.contains(where: { $0 === view }), chain.count < 200 {
        chain.append(view)
        next = view.nextKeyView
    }
    let names = chain.map { $0.identifier?.rawValue ?? String(describing: type(of: $0)) }
    if let columns = grid(window)?.columns, columns.count == 2 {
        let lastLeft = chain.lastIndex { view in columns[0].contains { view.isDescendant(of: $0) } } ?? -1
        let firstRight = chain.firstIndex { view in columns[1].contains { view.isDescendant(of: $0) } } ?? -1
        check(names.first == "settings.section.general" && lastLeft >= 0 && firstRight > lastLeft
              && chain.last?.nextKeyView === chain.first && names.filter { $0.hasPrefix("settings.afterCapture.") }.count >= 5,
              "Tab goes down the first column of Settings before the second (\(names.joined(separator: ", ")))")
    } else {
        check(false, "Capture settings show two columns in a wide window")
    }
    window.orderOut(nil)

    // The widest pages in the languages with the longest text.
    for code in ["ja", "zh-Hant"] {
        try withLanguage(code) {
            let localized = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
            for section in SettingsSection.allCases {
                localized.select(section)
                try shoot(localized.window!, "\(code)-\(name(section))-wide", .dark, size: wide, prefix: "it4-settings", waitFor: usage(localized.window!, section))
            }
            localized.window?.orderOut(nil)
        }
    }
}

// MARK: - Snapshot helpers

private enum Look: String, CaseIterable {
    case dark, light
    var appearance: NSAppearance? { NSAppearance(named: self == .dark ? .darkAqua : .aqua) }
}

/// Snapshots the window as build/tests/<prefix>-<name>-<look>.png after background work settles,
/// and lists text that doesn't fit its label.
private func shoot(_ window: NSWindow, _ name: String, _ look: Look, size: NSSize? = nil, prefix: String = "it2-main",
                   waitFor ready: () -> Bool = { true }) throws {
    window.appearance = look.appearance
    if let size { window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false) }
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    // Thumbnails, previews and the storage total load in the background.
    let deadline = Date(timeIntervalSinceNow: 3)
    repeat { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) } while !ready() && Date() < deadline
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
    window.contentView?.layoutSubtreeIfNeeded()
    let fullName = "\(prefix)-\(name)-\(look.rawValue)"
    let clipped = clippedText(in: window.contentView!)
    for text in clipped { print("NOTE: \(fullName): text doesn't fit: \(text)") }
    let overlapping = overlaps(in: window.contentView!)
    for pair in overlapping { print("NOTE: \(fullName): overlap: \(pair)") }
    try snapshot(window: window, name: fullName)
    check(clipped.isEmpty, "\(fullName): no interface text is cut off")
    check(overlapping.isEmpty, "\(fullName): no controls or labels overlap")
    if let size { check(window.frame.size == size, "\(fullName): the content fits the window at this size") }
}

/// Names of captures and tutorials: like Finder, the grids and the list shorten them (and their details) with "…".
private var userContent: Set<String> = []

private func isUserContent(_ field: NSTextField) -> Bool {
    if userContent.contains(field.stringValue) { return true }
    var ancestor = field.superview
    while let view = ancestor {
        if view is MainUI.CaptureTile || view is LibraryItemView || view is LibraryNameCell { return true }
        ancestor = view.superview
    }
    return false
}

/// Interface labels whose text is cut off: single-line labels shortened with "…" and wrapping labels cut at the bottom.
private func clippedText(in root: NSView) -> [String] {
    root.allSubviews.compactMap { $0 as? NSTextField }.compactMap { field -> String? in
        guard !field.isHiddenOrHasHiddenAncestor, !field.isEditable, !field.isBezeled, !(field is Chip), !isUserContent(field),
              !field.stringValue.isEmpty, field.bounds.width > 0, let cell = field.cell else { return nil }
        let width = field.bounds.width
        if field.maximumNumberOfLines == 1 {
            return cell.cellSize.width > width + 1 ? "“\(field.stringValue)” needs \(Int(cell.cellSize.width)) pt, has \(Int(width))" : nil
        }
        let probe = NSTextField(wrappingLabelWithString: "")
        probe.attributedStringValue = field.attributedStringValue
        probe.font = field.font
        probe.maximumNumberOfLines = 0
        let needed = probe.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height
        return needed > field.bounds.height + 1 ? "“\(field.stringValue)” needs \(Int(needed)) pt high, has \(Int(field.bounds.height))" : nil
    }
}

/// Visible controls and labels whose frames overlap, as "a × b".
private func overlaps(in root: NSView) -> [String] {
    func isLeaf(_ view: NSView) -> Bool {
        guard !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 1, view.bounds.height > 1 else { return false }
        if let field = view as? NSTextField { return field.isEditable || !field.stringValue.isEmpty }
        return view is NSButton || view is NSSwitch || view is NSSegmentedControl || view is KeyCapView
    }
    // Only the part inside every scroll view counts: rows scrolled out of sight don't overlap anything.
    func visibleFrame(_ view: NSView) -> NSRect {
        var rect = view.convert(view.bounds, to: nil)
        var ancestor = view.superview
        while let clip = ancestor {
            if clip is NSClipView { rect = rect.intersection(clip.convert(clip.bounds, to: nil)) }
            ancestor = clip.superview
        }
        return rect
    }
    func describe(_ view: NSView) -> String {
        let text = (view as? NSTextField)?.stringValue ?? (view as? NSButton)?.title ?? ""
        return (view.identifier?.rawValue ?? String(describing: type(of: view))) + (text.isEmpty ? "" : " “\(text.prefix(30))”")
    }
    let leaves = root.allSubviews.filter(isLeaf).map { ($0, visibleFrame($0)) }.filter { !$0.1.isEmpty }
    var result: [String] = []
    for (index, (first, firstFrame)) in leaves.enumerated() {
        for (second, secondFrame) in leaves[(index + 1)...] where !first.isDescendant(of: second) && !second.isDescendant(of: first) {
            let overlap = firstFrame.intersection(secondFrame)
            if overlap.width > 2 && overlap.height > 2 { result.append(describe(first) + " × " + describe(second)) }
        }
    }
    return result
}

/// Identifiers of the views Tab visits from the window's start, in order.
/// History's filter chips, date range and sort buttons that are cut off: narrower than their content or not fully on screen.
private func clippedHistoryFilters(_ window: NSWindow) -> [String] {
    window.contentView?.layoutSubtreeIfNeeded()
    let ids = LibraryViewController.Filter.allCases.map { "library.filter." + $0.rawValue } + ["library.range", "library.sort"]
    return ids.compactMap { id -> String? in
        guard let button = window.contentView?.descendant(id, as: NSButton.self) else { return id + " (missing)" }
        // The part of the button inside every ancestor's bounds, in the button's coordinates.
        var visible = button.bounds
        var ancestor = button.superview
        while let view = ancestor, !visible.isEmpty {
            visible = visible.intersection(button.convert(view.bounds, from: view))
            ancestor = view.superview
        }
        let cut = button.isHiddenOrHasHiddenAncestor || button.frame.width + 0.5 < button.intrinsicContentSize.width
            || abs(visible.width - button.bounds.width) > 0.5 || abs(visible.height - button.bounds.height) > 0.5
        return cut ? "\(button.title) (shows \(Int(visible.width))×\(Int(visible.height)) of \(Int(button.bounds.width))×\(Int(button.bounds.height)))" : nil
    }
}

private func keyLoop(_ window: NSWindow) -> [String] {
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    window.makeFirstResponder(nil)
    var visited: [String] = []
    var current: NSView?
    for _ in 0..<40 {
        // Like Tab: from a text field being edited, focus moves on from the field, not from its field editor.
        if let current { window.selectKeyView(following: current) } else { window.selectNextKeyView(nil) }
        var responder = window.firstResponder
        if let editor = responder as? NSTextView, editor.isFieldEditor { responder = editor.delegate as? NSResponder }
        guard let view = responder as? NSView, view !== current else { break }
        let name = view.identifier?.rawValue ?? String(describing: type(of: view))
        if visited.first == name { break }
        visited.append(name)
        current = view
    }
    window.makeFirstResponder(nil)
    window.orderOut(nil)
    return visited
}

/// The menu's items drawn the way the menu bar shows them, so text and shortcuts can be reviewed off-screen.
private func menuWindow(_ menu: NSMenu, strip: NSView) -> NSWindow {
    let width = strip.frame.width
    let stack = NSStackView.vertical([], spacing: 0, alignment: .leading)
    stack.edgeInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
    var rows: [NSView] = [strip]
    strip.translatesAutoresizingMaskIntoConstraints = false
    strip.size(width: strip.frame.width, height: strip.frame.height)
    for item in menu.items where item.view == nil {
        if item.isSeparatorItem {
            let line = CardView(fill: Theme.line, border: nil, radius: 0)
            line.size(height: 1)
            let holder = NSView()
            holder.addSubview(line)
            line.pinEdges(to: holder, insets: NSEdgeInsets(top: 5, left: 14, bottom: 5, right: 14))
            rows.append(holder)
        } else if item.isSectionHeader {
            let header = makeLabel(item.title, size: 11, weight: .bold, color: Theme.secondaryText)
            let holder = NSView()
            holder.addSubview(header)
            header.pinEdges(to: holder, insets: NSEdgeInsets(top: 4, left: 14, bottom: 2, right: 14))
            rows.append(holder)
        } else {
            let icon = NSImageView()
            icon.image = item.image
            icon.size(width: 16, height: 16)
            var keys = ""
            if !item.keyEquivalent.isEmpty {
                let mask = item.keyEquivalentModifierMask
                keys = (mask.contains(.control) ? "⌃" : "") + (mask.contains(.option) ? "⌥" : "") + (mask.contains(.shift) ? "⇧" : "")
                    + (mask.contains(.command) ? "⌘" : "") + item.keyEquivalent.uppercased()
            }
            let title = makeLabel((item.state == .on ? "✓ " : "") + item.title, size: 13, color: item.isEnabled ? Theme.text : Theme.tertiaryText)
            let trailing = makeLabel(item.submenu != nil ? "›" : keys, size: 12, color: Theme.secondaryText)
            let row = NSStackView.horizontal([icon, title, Spacer(), trailing], spacing: 8)
            let holder = NSView()
            holder.addSubview(row)
            row.pinEdges(to: holder, insets: NSEdgeInsets(top: 3, left: 14, bottom: 3, right: 14))
            holder.heightAnchor.constraint(equalToConstant: 24).isActive = true
            rows.append(holder)
        }
    }
    for row in rows {
        stack.addArrangedSubview(row)
        if row !== strip { row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    }
    let root = CardView(fill: Theme.card, border: Theme.line, radius: 0)
    root.addSubview(stack)
    stack.pinEdges(to: root)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = root
    root.widthAnchor.constraint(equalToConstant: width).isActive = true
    root.layoutSubtreeIfNeeded()
    window.setContentSize(NSSize(width: width, height: stack.fittingSize.height))
    return window
}

// MARK: - Fixtures

private enum MockKind { case chart, form, code, document, poster, terminal }

/// A screenshot-like picture so the snapshots read like real use.
private func mockImage(_ kind: MockKind, width: Int, height: Int) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let w = CGFloat(width), h = CGFloat(height)
    func fill(_ hex: UInt32, _ rect: CGRect) { context.setFillColor(NSColor(hex: hex).cgColor); context.fill(rect) }
    func lines(_ hex: UInt32, from top: CGFloat, count: Int, gap: CGFloat, height: CGFloat = 10) {
        for index in 0..<count {
            let length = w * (0.45 + 0.4 * CGFloat((index * 37) % 10) / 10)
            fill(hex, CGRect(x: w * 0.08, y: h - top - CGFloat(index) * gap, width: length, height: height))
        }
    }
    switch kind {
    case .chart:
        fill(0xFFFFFF, CGRect(x: 0, y: 0, width: w, height: h))
        for (index, value) in [0.3, 0.45, 0.42, 0.7, 0.85, 0.55, 0.4].enumerated() {
            fill(index == 4 ? 0x07C160 : 0xA3DFBF, CGRect(x: w * (0.06 + CGFloat(index) * 0.13), y: h * 0.08, width: w * 0.1, height: h * 0.8 * value))
        }
        fill(0x171A19, CGRect(x: w * 0.06, y: h * 0.9, width: w * 0.3, height: h * 0.04))
    case .form:
        fill(0xF6F7F6, CGRect(x: 0, y: 0, width: w, height: h))
        fill(0x171A19, CGRect(x: w * 0.08, y: h * 0.86, width: w * 0.35, height: h * 0.05))
        for index in 0..<4 { fill(0xFFFFFF, CGRect(x: w * 0.08, y: h * (0.66 - CGFloat(index) * 0.17), width: w * 0.84, height: h * 0.1)) }
    case .code:
        fill(0x1F2120, CGRect(x: 0, y: 0, width: w, height: h))
        for (index, color) in [0xE879B9, 0xDDDDDD, 0x7CB8F2, 0xDDDDDD, 0xF5B66B, 0xDDDDDD, 0x7CE0A8].enumerated() {
            fill(UInt32(color), CGRect(x: w * 0.08, y: h * (0.86 - CGFloat(index) * 0.11), width: w * (0.3 + 0.08 * CGFloat(index % 4)), height: h * 0.04))
        }
    case .document:
        fill(0xFFFFFF, CGRect(x: 0, y: 0, width: w, height: h))
        fill(0x171A19, CGRect(x: w * 0.08, y: h - 60, width: w * 0.5, height: 22))
        lines(0xC9CECB, from: 110, count: Int(h / 36), gap: 32, height: 12)
    case .poster:
        fill(0xFFFFFF, CGRect(x: 0, y: 0, width: w, height: h))
        let cell = min(w, h) / 12
        for row in 0..<5 { for column in 0..<5 where (row * 3 + column * 7) % 4 != 1 {
            fill(0x171A19, CGRect(x: w / 2 - cell * 2.5 + CGFloat(column) * cell, y: h / 2 - cell * 2.5 + CGFloat(row) * cell, width: cell * 0.9, height: cell * 0.9))
        } }
    case .terminal:
        fill(0xFFF5F5, CGRect(x: 0, y: 0, width: w, height: h))
        fill(0xA61F1F, CGRect(x: w * 0.08, y: h * 0.84, width: w * 0.6, height: h * 0.05))
        for index in 0..<5 { fill(0xD9A5A5, CGRect(x: w * 0.08, y: h * (0.7 - CGFloat(index) * 0.1), width: w * (0.4 + 0.1 * CGFloat(index % 3)), height: h * 0.035)) }
    }
    return context.makeImage()!
}

/// Captures of every kind, newest first, as in the design; returns their IDs in that order.
private func fillHistory(_ store: CaptureStore) throws -> [UUID] {
    let now = Date()
    let specs: [(String, MockKind, Int, Int, CaptureKind, String?, TimeInterval, Bool, String, Int?, Int?)] = [
        ("Release notes · Browser", .chart, 1680, 772, .area, "Safari", 0, true,
         "Weekly active users · feedback handled · overlay covered the input field, fixed · blurry history thumbnails, fixed · repeated top of scrolling captures, in progress", nil, nil),
        ("Settings page · System Settings", .form, 1440, 900, .window, "System Settings", -60, false, "", nil, nil),
        ("Changelog · Scrolling capture of the whole release page", .document, 820, 3200, .scrolling, "Safari", -900, false, "", nil, 6),
        ("LoginView.swift · Xcode", .code, 1200, 760, .area, "Xcode", -1800, true, "func login() async throws", nil, nil),
        ("Error log · Terminal", .terminal, 1100, 700, .area, "Terminal", -3600, false, "error: build failed", nil, nil),
        ("Event poster · Preview", .poster, 900, 1200, .area, "Preview", -86_400 - 600, false, "https://example.com/event", 1, nil),
        ("Export the weekly report PDF · step 3", .form, 1280, 800, .window, "Numbers", -86_400 - 7200, true, "", nil, nil),
        ("Requirements · Draft", .document, 1000, 1300, .fullscreen, "Pages", -86_400 * 3, false, "", nil, nil)
    ]
    var ids: [UUID] = []
    for spec in specs {
        let image = mockImage(spec.1, width: spec.2 / 2, height: spec.3 / 2)
        let rectangle = AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 40, y: 40), endPoint: NSPoint(x: 160, y: 120))
        var document = try CaptureDocument(image: image, logicalSize: NSSize(width: spec.2 / 2, height: spec.3 / 2),
                                           annotations: spec.7 ? [rectangle] : [], title: spec.0)
        document.kind = spec.4
        document.sourceApp = spec.5
        document.createdAt = now.addingTimeInterval(spec.6)
        document.frameCount = spec.10
        try store.save(document)
        if !spec.8.isEmpty || spec.9 != nil { try store.updateRecognizedText(spec.8, qrCount: spec.9, for: document.id) }
        ids.append(document.id)
    }
    return ids
}

private func fillTutorials(_ directory: URL) throws {
    let png = pngData(mockImage(.form, width: 640, height: 400))
    for (title, steps) in [("Export the weekly report as PDF", 8), ("Create an internal account for a new colleague", 12)] {
        var guide = TutorialDocument()
        guide.title = title
        guide.steps = (0..<steps).map { TutorialStep(sequence: $0, title: "Step \($0 + 1)", imagePNG: png, logicalSize: NSSize(width: 640, height: 400),
                                                    clickPoint: NSPoint(x: 120, y: 90), isRightClick: false) }
        try guide.save(in: directory)
    }
}
