import Cocoa

/// Sections of the Settings window, in sidebar order.
enum SettingsSection: Int, CaseIterable {
    case general, capture, recording, shortcuts, annotation, history, sharing, permissions, automation

    var title: String {
        switch self {
        case .general: return L("General")
        case .capture: return L("Capture")
        case .shortcuts: return L("Shortcuts")
        case .recording: return L("Video Recording")
        case .annotation: return L("Annotation")
        case .history: return L("History & Storage")
        case .sharing: return L("Sharing")
        case .permissions: return L("Permissions")
        case .automation: return L("Automation")
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "gearshape.fill"
        case .capture: return "viewfinder"
        case .shortcuts: return "command"
        case .recording: return "video.fill"
        case .annotation: return "pencil"
        case .history: return "archivebox.fill"
        case .sharing: return "link"
        case .permissions: return "shield.fill"
        case .automation: return "chevron.left.forwardslash.chevron.right"
        }
    }

    /// The color of the section's icon tile in the sidebar.
    var tint: NSColor {
        switch self {
        case .general: return NSColor(hex: 0x7E8AA3)
        case .capture: return Theme.brand
        case .shortcuts: return NSColor(hex: 0x12A594)
        case .recording: return NSColor(hex: 0xE5484D)
        case .annotation: return NSColor(hex: 0xF2A23A)
        case .history: return Theme.success
        case .sharing: return NSColor(hex: 0x2F9BD8)
        case .permissions: return NSColor(hex: 0x5B6170)
        case .automation: return NSColor(hex: 0x8B5CF6)
        }
    }

    /// One line under the page title.
    var intro: String {
        switch self {
        case .general: return L("Language, startup and updates.")
        case .capture: return L("What happens after each capture, and how selecting works.")
        case .shortcuts: return L("Keys that capture or record from any app.")
        case .recording: return L("Format, what appears on screen, sound and camera.")
        case .annotation: return L("Defaults for new marks and the Beautify background.")
        case .history: return L("Where captures are saved and how long they are kept.")
        case .sharing: return Sharing.isLinkSharingEnabled ? L("Share links, and the links you've shared.") : L("Links you've shared.")
        case .permissions: return L("What NeatShot can access. Turn these on in System Settings.")
        case .automation: return L("Let scripts, launchers and AI assistants start captures.")
        }
    }

    var identifier: String {
        switch self {
        case .general: return "settings.section.general"
        case .capture: return "settings.section.capture"
        case .shortcuts: return "settings.section.shortcuts"
        case .recording: return "settings.section.recording"
        case .annotation: return "settings.section.annotation"
        case .history: return "settings.section.history"
        case .sharing: return "settings.section.sharing"
        case .permissions: return "settings.section.permissions"
        case .automation: return "settings.section.automation"
        }
    }
}

final class SettingsWindowController: WorkWindowController, NSWindowDelegate, NSTextFieldDelegate {
    static let shared = SettingsWindowController()

    let settings: AppSettings
    let hotKeys: HotKeyManager
    let store: CaptureStore
    let index: CaptureIndex
    private(set) var section: SettingsSection = .general
    private var rows: [SettingsSection: SettingsSectionRow] = [:]
    private let content = NSView()
    private var grid: SettingsGrid?
    private var page: NSView?
    private var observers: [NSObjectProtocol] = []
    /// Labels that depend on other values (folder and file name preview).
    private var refreshers: [() -> Void] = []
    /// Labels that depend on the history (capture count, storage used).
    private var storageRefreshers: [() -> Void] = []
    private struct CachedPage {
        let view: NSView
        let grid: SettingsGrid
        let refreshers: [() -> Void]
        let storageRefreshers: [() -> Void]
    }
    private var cachedPages: [SettingsSection: CachedPage] = [:]
    /// The macOS screenshot shortcuts Shortcuts was made with, to tell when System Settings changed them.
    private var shownScreenshotShortcuts: [SystemScreenshotShortcut] = []

    init(settings: AppSettings = .shared, hotKeys: HotKeyManager = .shared, store: CaptureStore = .shared) {
        self.settings = settings
        self.hotKeys = hotKeys
        self.store = store
        self.index = CaptureIndex.of(store)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = L("Settings")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 760, height: 520)
        window.isReleasedWhenClosed = false
        // Pages are rebuilt on every switch, and Tab must follow the groups column by column rather than AppKit's
        // row-by-row order, which would jump between two columns: `updateKeyViewLoop()` links the controls.
        window.autorecalculatesKeyViewLoop = false
        window.center()
        super.init(window: window)
        window.delegate = self
        buildLayout(in: window)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .shortcutsChanged, object: hotKeys, queue: .main) { [weak self] _ in
            self?.cachedPages.removeAll()
            if self?.section == .shortcuts || self?.section == .recording, self?.isRecordingShortcut == false { self?.rebuild() }
        })
        observers.append(center.addObserver(forName: .permissionsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.cachedPages.removeAll()
            self?.refreshAttention()
            // The Recording page warns about switches its choices need.
            if self?.section == .permissions || self?.section == .recording { self?.rebuild() }
        })
        // Hidden Settings don't recount the history on every capture; showing it rebuilds the page.
        observers.append(center.addObserver(forName: .captureIndexChanged, object: index, queue: .main) { [weak self] _ in
            // Only pages that show the history's size depend on it; the others stay built (Video Recording takes ~100 ms).
            guard let self else { return }
            self.cachedPages = self.cachedPages.filter { $0.value.storageRefreshers.isEmpty }
            guard self.window?.isVisible == true else { return }
            self.storageRefreshers.forEach { $0() }
        })
        observers.append(center.addObserver(forName: .settingsChanged, object: settings, queue: .main) { [weak self] _ in
            self?.cachedPages.removeAll()
        })
        observers.append(center.addObserver(forName: .updaterStateChanged, object: nil, queue: .main) { [weak self] _ in
            // Only General shows the updater; a cached General page runs its refreshers again when shown.
            guard let self, self.section == .general else { return }
            self.refreshers.forEach { $0() }
        })
        observers.append(center.addObserver(forName: .sharedLinksChanged, object: nil, queue: .main) { [weak self] note in
            guard let self, note.object as AnyObject === Sharing.links else { return }
            self.refreshSharingVisibility()
        })
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Permissions.refresh()
            // Back from System Settings: a macOS screenshot shortcut may have been turned off there.
            guard let self, self.section == .shortcuts, !self.isRecordingShortcut,
                  Self.screenshotShortcuts() != self.shownScreenshotShortcuts else { return }
            self.rebuild()
        })
        refreshSharingVisibility()
        select(.general)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// The widest a column of setting groups gets.
    static let maxPageWidth: CGFloat = 680

    private var isRecordingShortcut: Bool {
        (page?.allSubviews.contains { ($0 as? ShortcutRecorderButton)?.isRecording == true }) ?? false
    }

    /// Global shortcuts stay paused while a recorder listens, so never leave one listening.
    private func stopShortcutRecording() {
        page?.allSubviews.compactMap { $0 as? ShortcutRecorderButton }.forEach { $0.stopRecording() }
    }

    func windowDidResignKey(_ notification: Notification) { stopShortcutRecording() }

    func windowWillClose(_ notification: Notification) {
        stopShortcutRecording()
        page?.allSubviews.compactMap { $0 as? SonioxKeySettingsRow }.forEach { $0.clearDraft() }
    }

    /// The design's 230 pt, or wider so the longest section title fits in this language (Japanese): its row
    /// adds the 24 pt tile, the warning dot, their gaps and insets (80 pt) and the list's own insets (20 pt).
    static var sidebarWidth: CGFloat {
        let widest = SettingsSection.allCases.map { ($0.title as NSString).size(withAttributes: [.font: Theme.font(13.5, .semibold)]).width }.max() ?? 0
        return max(230, ceil(widest) + 100)
    }

    private func buildLayout(in window: NSWindow) {
        let root = CardView(fill: MainUI.settingsBackground, border: nil, radius: 0)
        window.contentView = root
        let sidebar = CardView(fill: MainUI.settingsSidebar, border: nil, radius: 0)
        let divider = CardView(fill: Theme.surfaceLine, border: nil, radius: 0)
        let nav = NSStackView.vertical([], spacing: 2)
        nav.setAccessibilityElement(true)
        nav.setAccessibilityRole(.list)
        nav.setAccessibilityLabel(L("Settings Sections"))
        for section in SettingsSection.allCases {
            let row = SettingsSectionRow(symbol: section.symbolName, title: section.title, tint: section.tint)
            row.identifier = NSUserInterfaceItemIdentifier(section.identifier)
            row.onClick = { [weak self] in self?.select(section) }
            row.onMove = { [weak self] step in
                guard let self else { return }
                let sections = self.visibleSections
                guard let index = sections.firstIndex(of: section), sections.indices.contains(index + step) else { return }
                let next = sections[index + step]
                self.select(next)
                self.window?.makeFirstResponder(self.rows[next])
            }
            rows[section] = row
            nav.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: nav.widthAnchor).isActive = true
        }
        sidebar.addSubview(nav)
        nav.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        for view in [sidebar, divider, content] as [NSView] { root.addSubview(view) }
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),
            nav.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 52),
            nav.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
            nav.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -10),
            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            content.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
    }

    /// Sharing is shown whenever a share server is configured, or when there are still saved links to open or delete.
    var showsSharingSection: Bool {
        Sharing.isLinkSharingEnabled || !Sharing.links.links.isEmpty
    }

    private var visibleSections: [SettingsSection] {
        SettingsSection.allCases.filter { $0 != .sharing || showsSharingSection }
    }

    private func refreshSharingVisibility() {
        let visible = showsSharingSection
        rows[.sharing]?.isHidden = !visible
        cachedPages[.sharing] = nil
        if !visible, section == .sharing {
            select(.general)
        } else {
            updateKeyViewLoop()
        }
    }

    func show(_ section: SettingsSection = .general) {
        let target = (section == .sharing && !showsSharingSection) ? .general : section
        Observability.current.track(.settingsOpened, section: target)
        cachedPages.removeAll()
        refreshSharingVisibility()
        select(target)
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func select(_ requested: SettingsSection) {
        let visible = showsSharingSection
        rows[.sharing]?.isHidden = !visible
        let section = (requested == .sharing && !visible) ? .general : requested
        self.section = section
        for (rowSection, row) in rows { row.isSelected = rowSection == section }
        refreshAttention()
        window?.title = section.title
        rebuild(reuseCached: true)
    }

    /// The warning dot on Permissions while either privacy switch every capture relies on is off.
    private func refreshAttention() {
        rows[.permissions]?.needsAttention = !Permissions.screenRecording || !Permissions.eventControl
    }

    private func rebuild(reuseCached: Bool = false) {
        stopShortcutRecording()
        if reuseCached, let cached = cachedPages[section] {
            if page !== cached.view {
                page?.removeFromSuperview()
                content.addSubview(cached.view)
                cached.view.pinEdges(to: content)
            }
            page = cached.view
            grid = cached.grid
            refreshers = cached.refreshers
            storageRefreshers = cached.storageRefreshers
            refreshers.forEach { $0() }
            storageRefreshers.forEach { $0() }
            updateKeyViewLoop()
            return
        }
        refreshers = []
        storageRefreshers = []
        stopShortcutRecording()
        page?.removeFromSuperview()
        let body: [NSView]
        switch section {
        case .general: body = generalPage()
        case .capture: body = capturePage()
        case .shortcuts: body = shortcutsPage()
        case .recording: body = recordingPage()
        case .annotation: body = annotationPage()
        case .history: body = historyPage()
        case .sharing: body = sharingPage()
        case .permissions: body = permissionsPage()
        case .automation: body = automationPage()
        }
        // One column of groups in a narrow window, two (or more) side by side in a wide one, like the design.
        let grid = SettingsGrid(groups: body, maxColumnWidth: Self.maxPageWidth)
        let title = MainUI.pageTitle(section.title)
        title.font = Theme.font(22, .bold)
        let header = NSStackView.vertical([title, makeLabel(section.intro, size: 13, color: Theme.mutedText, lines: 2)], spacing: 4)
        let stack = NSStackView.vertical([header, grid], spacing: 22)
        for view in [header, grid] { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        let column = NSView()
        column.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let fill = stack.widthAnchor.constraint(equalTo: column.widthAnchor)
        // Below the window's own size priority, or Auto Layout would narrow the window to the content.
        fill.priority = NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.windowSizeStayPut.rawValue - 10)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: column.topAnchor), stack.bottomAnchor.constraint(equalTo: column.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: column.leadingAnchor), stack.trailingAnchor.constraint(lessThanOrEqualTo: column.trailingAnchor), fill
        ])
        let scroll = MainUI.verticalScroll(column, insets: NSEdgeInsets(top: 26, left: 36, bottom: 36, right: 36))
        scroll.identifier = NSUserInterfaceItemIdentifier("settings.page." + String(section.identifier.split(separator: ".").last ?? ""))
        content.addSubview(scroll)
        scroll.pinEdges(to: content)
        page = scroll
        self.grid = grid
        cachedPages[section] = CachedPage(view: scroll, grid: grid, refreshers: refreshers, storageRefreshers: storageRefreshers)
        grid.onArrange = { [weak self] in self?.updateKeyViewLoop() }
        updateKeyViewLoop()
    }

    /// Tab goes through the sections, then the page in reading order: group by group, down one column and
    /// then the next. Controls the keyboard can't reach right now (buttons without Full Keyboard Access) are
    /// skipped by AppKit.
    private func updateKeyViewLoop() {
        guard let window, let root = window.contentView else { return }
        let sections = visibleSections.compactMap { rows[$0] }
        let groups = grid?.columns.flatMap { $0 } ?? []
        let controls = groups.flatMap(\.allSubviews).filter { view in
            if let field = view as? NSTextField { return field.isEditable || field.isSelectable }
            return (view is NSControl && !(view is NSScroller)) || view is MainUI.PressableView
        }
        let loop: [NSView] = sections + controls
        guard !loop.isEmpty else { return }
        for (index, view) in loop.enumerated() { view.nextKeyView = loop[(index + 1) % loop.count] }
        root.nextKeyView = loop[0]
        // Without an initial first responder AppKit would rebuild the loop in its own order when the window shows.
        window.initialFirstResponder = loop[0]
    }

    // MARK: General

    private func generalPage() -> [NSView] {
        let languages = [L("System Default")] + L10n.supported.map(\.name)
        let current = L10n.overrideCode.flatMap { code in L10n.supported.firstIndex { $0.code == code }.map { $0 + 1 } } ?? 0
        let language = SettingsUI.popup(languages, selected: current, identifier: "settings.language", label: L("Language")) { index in
            let code = index == 0 ? nil : L10n.supported[index - 1].code
            guard code != L10n.overrideCode else { return }
            L10n.setOverride(code)
            NoticeCenter.shared.show(Notice(style: .info, title: L("Restart to change the language"),
                message: L("NeatShot will use the new language the next time it opens."),
                actions: [NoticeAction(title: L("Later"), handler: {}),
                          NoticeAction(title: L("Restart Now"), isPrimary: true, handler: { SettingsWindowController.relaunch() })],
                key: "settings.language"))
        }
        weak var launchSwitch: NSSwitch?
        let launch = SettingsUI.toggle(identifier: "settings.launchAtLogin", label: L("Open at login"), isOn: LaunchAtLoginManager.shared.isEnabled) { on in
            LaunchAtLoginManager.shared.setEnabled(on)
            // Writing the login item can fail; show what is actually in effect.
            launchSwitch?.state = LaunchAtLoginManager.shared.isEnabled ? .on : .off
        }
        launchSwitch = launch
        let welcome = SettingsUI.button(L("Show…"), identifier: "settings.showWelcome") { OnboardingWindowController.shared.show() }
        let updater = AppUpdater.shared
        var refreshUpdates: () -> Void = {}
        let autoCheck = SettingsUI.toggle(identifier: "settings.updates.autoCheck", label: L("Automatically check for updates"),
                                          isOn: updater.automaticallyChecksForUpdates) { on in
            updater.automaticallyChecksForUpdates = on
            refreshUpdates()
        }
        let autoDownload = SettingsUI.toggle(identifier: "settings.updates.autoDownload", label: L("Automatically download and install"),
                                             isOn: updater.automaticallyDownloadsUpdates) { updater.automaticallyDownloadsUpdates = $0 }
        let checkNow = SettingsUI.button(L("Check for Updates…"), identifier: "settings.updates.check") { updater.checkForUpdates() }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let discord = SettingsUI.button(L("Join Discord"), identifier: "settings.discord") { Community.showDiscord() }
        // Written into the app by build-assets.sh: Sparkle's and libcaesium's licenses, and those of the libraries in it.
        let licenses = SettingsUI.button(L("Show…"), identifier: "settings.licenses") {
            if let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt") { NSWorkspace.shared.open(url) }
        }
        let autoCheckRow = SettingsUI.row(L("Automatically check for updates"), control: autoCheck)
        let autoDownloadRow = SettingsUI.row(L("Automatically download and install"), detail: L("Updates install the next time NeatShot quits."), control: autoDownload)
        let unavailable = L("This build doesn't check for updates.")
        let versionRow = SettingsUI.row(L("Version %@", version), detail: unavailable, control: checkNow)
        let unavailableLabel = versionRow.allSubviews.first { ($0 as? NSTextField)?.stringValue == unavailable }
        // Sparkle changes these on its own (a check starts or ends, its first-launch prompt), so they are read again
        // on `.updaterStateChanged`, not only when the page is built.
        refreshUpdates = { [weak autoCheck, weak autoDownload, weak checkNow, weak autoCheckRow, weak autoDownloadRow, weak unavailableLabel] in
            guard let autoCheck, let autoDownload, let checkNow, let autoCheckRow, let autoDownloadRow else { return }
            let checks = updater.automaticallyChecksForUpdates
            autoCheck.state = checks ? .on : .off
            autoCheck.isEnabled = updater.isAvailable
            autoDownload.state = updater.automaticallyDownloadsUpdates ? .on : .off
            autoDownload.isEnabled = updater.isAvailable && checks
            checkNow.isEnabled = updater.canCheckForUpdates
            SettingsUI.setTitleDimmed(!autoCheck.isEnabled, in: autoCheckRow)
            SettingsUI.setTitleDimmed(!autoDownload.isEnabled, in: autoDownloadRow)
            unavailableLabel?.isHidden = updater.isAvailable
        }
        refreshers.append(refreshUpdates)
        refreshUpdates()
        return [
            SettingsUI.group(L("Language"), rows: [SettingsUI.row(L("Interface language"), control: language)],
                             footer: L("Text recognition prefers the interface language, then the other supported languages.")),
            SettingsUI.group(L("Startup"), rows: [
                SettingsUI.row(L("Open NeatShot at login"), detail: L("Starts quietly in the menu bar."), control: launch),
                SettingsUI.row(L("Welcome guide"), detail: L("Permissions, shortcuts, a first capture and a quick tour."), control: welcome)
            ]),
            SettingsUI.group(L("Updates"), rows: [
                autoCheckRow,
                autoDownloadRow,
                versionRow
            ]),
            SettingsUI.group(L("Privacy & Diagnostics"), rows: [
                SettingsUI.checkbox(L("Share anonymous usage statistics"), identifier: "settings.privacy.usage",
                                     isOn: settings.sendsUsageStatistics) { [settings] in settings.sendsUsageStatistics = $0 },
                SettingsUI.checkbox(L("Send crash and error reports"), identifier: "settings.privacy.crashes",
                                     isOn: settings.sendsCrashReports) { [settings] in settings.sendsCrashReports = $0 },
                SettingsUI.row(L("Privacy policy"), control: SettingsUI.button(L("Open…"), identifier: "settings.privacy.policy") {
                    NSWorkspace.shared.open(URL(string: "https://neatshot.app/privacy/")!)
                })
            ], footer: L("Both are off by default. PostHog receives feature names and app/system versions. Sentry receives error codes and crash stacks. No screenshots, recordings, OCR text or file paths. You can turn either off at any time.")),
            SettingsUI.group(L("Menu Bar"), rows: [
                SettingsUI.row(L("NeatShot lives in the menu bar"),
                               detail: L("Closing this window keeps NeatShot running so your shortcuts keep working. Quit from the menu bar icon."), control: nil)
            ]),
            SettingsUI.group(L("Community"), rows: [SettingsUI.row(L("NeatShot on Discord"), detail: L("Ask questions, report bugs and suggest features."), control: discord)]),
            SettingsUI.group(L("Acknowledgements"), rows: [
                SettingsUI.row(L("Open source licenses"), detail: L("The libraries NeatShot includes, and their licenses."), control: licenses)
            ])
        ]
    }

    /// Opens a new copy of the app once this one has quit. Waits for this process to exit (a fixed
    /// delay could reopen the old instance while it is still quitting), and gives up after 10 seconds
    /// so cancelling the quit, e.g. to keep unsaved work, doesn't relaunch the app at some later quit.
    static func relaunch() {
        let script = "i=0; while [ $i -lt 50 ]; do kill -0 \"$1\" 2>/dev/null || exec /usr/bin/open \"$0\"; sleep 0.2; i=$((i+1)); done"
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", script, Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier)]
        try? task.run()
        NSApp.terminate(nil)
    }

    // MARK: Capture

    private func capturePage() -> [NSView] {
        let settings = self.settings
        let corners: [OverlayCorner] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
        let corner = SettingsUI.popup(corners.map(\.title), selected: corners.firstIndex(of: settings.overlayCorner) ?? 3,
                                      identifier: "settings.overlayCorner", label: L("Quick overlay position")) { index in
            settings.overlayCorner = corners[index]
        }
        let overlaySize = SettingsUI.segmented(QuickOverlaySize.allCases.map(\.title), selected: settings.overlaySize == .compact ? 1 : 0,
                                               identifier: "settings.overlaySize", label: L("Quick overlay size")) { index in
            settings.overlaySize = QuickOverlaySize.allCases[index]
        }
        let hideOptions: [TimeInterval] = [3, 6, 10, 20, 0]
        let hideTitles = hideOptions.map { $0 == 0 ? L("Never") : L("After %d s", Int($0)) }
        let hide = SettingsUI.popup(hideTitles, selected: hideOptions.firstIndex(of: settings.overlayAutoHide) ?? 1,
                                    identifier: "settings.overlayAutoHide", label: L("Hide the quick overlay")) { index in
            settings.overlayAutoHide = hideOptions[index]
        }
        let timer = SettingsUI.popup(AppSettings.selfTimerDelays.map { L("Delay %d s", Int($0)) },
                                     selected: AppSettings.selfTimerDelays.firstIndex(of: settings.selfTimerDelay) ?? 1,
                                     identifier: "settings.selfTimerDelay", label: L("Self-timer")) { index in
            settings.selfTimerDelay = AppSettings.selfTimerDelays[index]
        }
        let cursor = SettingsUI.toggle(identifier: "settings.showCursor", label: L("Show the pointer in captures"), isOn: settings.showCursor) { settings.showCursor = $0 }
        // Where automatic saving puts captures, beside the switch; History & Storage has the rest of saving.
        let saveFolder = SettingsUI.button(L("Change…"), identifier: "settings.afterCapture.folder") { [weak self] in self?.chooseFolder() }
        let save = SettingsUI.toggle(identifier: "settings.afterCapture.save", label: L("Save to folder automatically"),
                                     isOn: settings.saveAfterCapture) { settings.saveAfterCapture = $0 }
        let folderPath = (settings.saveFolder.path as NSString).abbreviatingWithTildeInPath
        // After Capture first: it is what most people come here to change.
        return [
            SettingsUI.group(L("After Capture"), rows: [
                SettingsUI.checkbox(L("Copy to clipboard"), identifier: "settings.afterCapture.copy", isOn: settings.copyAfterCapture) { settings.copyAfterCapture = $0 },
                SettingsUI.checkbox(L("Show the quick overlay"), identifier: "settings.afterCapture.overlay", isOn: settings.showQuickOverlay) { settings.showQuickOverlay = $0 },
                SettingsUI.row(L("Save to folder automatically"), detail: L("Saves to %@", folderPath),
                               control: NSStackView.horizontal([saveFolder, save], spacing: 10), identifier: "settings.afterCapture.saveRow"),
                SettingsUI.checkbox(L("Open the editor right away"), identifier: "settings.afterCapture.edit", isOn: settings.openEditorAfterCapture) { settings.openEditorAfterCapture = $0 },
                SettingsUI.row(L("Quick overlay position"), control: corner),
                SettingsUI.row(L("Quick overlay size"), control: overlaySize),
                SettingsUI.row(L("Hide the quick overlay"), control: hide)
            ], footer: L("Every capture is also kept in History, where you can edit or export it later.")),
            SettingsUI.group(L("Screenshot Overlay"), rows: [
                SettingsUI.checkbox(L("Show capture hints"), identifier: "settings.showCaptureHints", isOn: settings.showCaptureHints) { settings.showCaptureHints = $0 },
                SettingsUI.row(L("Show crosshair lines"), detail: L("Lines through the pointer, across the screen, help you line up a selection."),
                               control: SettingsUI.toggle(identifier: "settings.crosshair", label: L("Show crosshair lines"),
                                                          isOn: settings.showsCrosshair) { settings.showsCrosshair = $0 }),
                SettingsUI.row(L("Capture when you release the mouse"), detail: L("Hold ⌥ as you release to annotate the area first."),
                               control: SettingsUI.toggle(identifier: "settings.captureOnRelease", label: L("Capture when you release the mouse"),
                                                          isOn: settings.captureOnRelease) { settings.captureOnRelease = $0 }),
                SettingsUI.row(L("Freeze the screen while selecting"),
                               detail: L("When off, the screen keeps moving, so a video keeps playing, and is captured when you finish."),
                               control: SettingsUI.toggle(identifier: "settings.freezeScreen", label: L("Freeze the screen while selecting"),
                                                          isOn: settings.freezesScreenWhileSelecting) { settings.freezesScreenWhileSelecting = $0 })
            ]),
            SettingsUI.group(L("Screenshots"), rows: [
                SettingsUI.row(L("Include the window shadow"), detail: L("Window captures keep their rounded corners on a transparent background."),
                               control: SettingsUI.toggle(identifier: "settings.windowShadow", label: L("Include the window shadow"),
                                                          isOn: settings.windowCaptureShadow) { settings.windowCaptureShadow = $0 }),
                SettingsUI.row(L("Copy recognized text at once"), detail: L("Capture Text puts the text on the clipboard and tells you, instead of opening the Recognized Text window."),
                               control: SettingsUI.toggle(identifier: "settings.copyTextAtOnce", label: L("Copy recognized text at once"),
                                                          isOn: settings.copiesTextAtOnce) { settings.copiesTextAtOnce = $0 }),
                SettingsUI.checkbox(L("Hide desktop icons in screenshots"), identifier: "settings.hideDesktopIcons",
                                    isOn: settings.hidesDesktopIconsInScreenshots) { settings.hidesDesktopIconsInScreenshots = $0 },
                SettingsUI.row(L("Show the pointer in captures"), control: cursor),
                SettingsUI.row(L("Self-timer"), detail: L("How long Self-Timer Capture counts down before you select an area."), control: timer)
            ])
        ]
    }

    // MARK: Shortcuts

    /// The macOS screenshot shortcuts, read again when NeatShot comes back to the front. Tests pass their own.
    static var screenshotShortcuts: () -> [SystemScreenshotShortcut] = SystemScreenshotShortcut.current
    /// Opens Keyboard in System Settings, where the macOS screenshot shortcuts are. Tests replace it.
    static var openKeyboardSettings: () -> Void = { NSWorkspace.shared.open(SystemScreenshotShortcut.settingsURL) }

    private func shortcutsPage() -> [NSView] {
        let system = Self.screenshotShortcuts()
        shownScreenshotShortcuts = system
        var rows: [NSView] = []
        for action in AppAction.allCases {
            let recorder = ShortcutRecorderButton(action: action, hotKeys: hotKeys)
            recorder.onChange = { [weak self] in self?.rebuild() }
            // Keys macOS keeps for its own screenshots never reach NeatShot while they're on there, as the guide warns.
            let warning = SystemScreenshotShortcut.clash(hotKeys.shortcut(for: action), in: system)
                ?? (recorder.isConflicting ? L("Another app uses this shortcut, so it may not work. Choose different keys.") : nil)
            rows.append(SettingsUI.row(action.title, detail: warning, detailColor: Theme.warningText, control: recorder,
                                       identifier: "settings.shortcutRow." + action.rawValue))
        }
        let restore = ENButton(L("Restore Defaults"), style: .link, size: .small)
        restore.identifier = NSUserInterfaceItemIdentifier("settings.shortcuts.restore")
        ClosureTarget.shared.register(restore) { [weak self] in self?.hotKeys.resetToDefaults(); self?.rebuild() }
        return [
            SettingsUI.group(L("NeatShot Shortcuts"), accessory: restore, rows: rows,
                             footer: L("Click a shortcut, then press the new keys. Delete removes it, Escape cancels.")),
            SettingsUI.group(L("macOS Screenshot Shortcuts"), rows: [
                SystemScreenshotShortcut.overview(system, prefix: "settings", buttonBelow: true) { Self.openKeyboardSettings() }
            ])
        ]
    }

    // MARK: Recording

    /// Click ring colors offered in Settings, as in the design: yellow, red, blue.
    static var clickColors: [(hex: String, name: String)] { RecordingClickColors.all }

    private func recordingPage() -> [NSView] {
        let settings = self.settings
        let options = settings.recordingOptions
        /// Every choice writes the whole options back, read fresh so two controls never undo each other.
        func update(_ change: @escaping (inout RecordingOptions) -> Void) {
            var current = settings.recordingOptions
            change(&current)
            settings.recordingOptions = current
        }

        // Recording
        var recordingRows: [NSView] = []
        let recorder = ShortcutRecorderButton(action: .recordScreen, hotKeys: hotKeys)
        recorder.onChange = { [weak self] in self?.rebuild() }
        recordingRows.append(SettingsUI.row(AppAction.recordScreen.title,
                                            detail: recorder.isConflicting ? L("Another app uses this shortcut, so it may not work. Choose different keys.") : nil,
                                            detailColor: Theme.warningText, control: recorder, identifier: "settings.recording.shortcutRow"))
        let format = SettingsUI.segmented([L("Video (MP4)"), L("GIF")], selected: options.format == .gif ? 1 : 0,
                                          identifier: "settings.recording.format", label: L("Default format")) { [weak self] index in
            update { $0.format = index == 1 ? .gif : .video }
            self?.refreshers.forEach { $0() }
        }
        let rates = RecordingOptions.offeredFrameRates()
        let fps = SettingsUI.segmented(rates.map { L("%d fps", $0) },
                                       selected: rates.firstIndex(of: RecordingOptions.shownFrameRate(options.framesPerSecond, offered: rates)) ?? 0,
                                       identifier: "settings.recording.fps", label: L("Frame rate")) { index in update { $0.framesPerSecond = rates[index] } }
        let qualities: [VideoQuality] = [.high, .standard, .small]
        let quality = SettingsUI.segmented([L("High"), L("Standard"), L("Smaller")], selected: qualities.firstIndex(of: options.quality) ?? 1,
                                           identifier: "settings.recording.quality", label: L("Quality")) { index in update { $0.quality = qualities[index] } }
        let codecs: [VideoCodec] = [.h264, .hevc]
        let codec = SettingsUI.segmented(["H.264", "HEVC"], selected: codecs.firstIndex(of: options.codec) ?? 0,
                                         identifier: "settings.recording.codec", label: L("Codec")) { index in update { $0.codec = codecs[index] } }
        let countdowns = RecordingOptions.countdowns
        let countdown = SettingsUI.popup(countdowns.map { $0 == 0 ? L("None") : L("%d s", $0) }, selected: countdowns.firstIndex(of: options.countdown) ?? 1,
                                         identifier: "settings.recording.countdown", label: L("Countdown before recording")) { index in
            update { $0.countdown = countdowns[index] }
        }
        recordingRows += [
            SettingsUI.row(L("Default format"), control: format),
            SettingsUI.row(L("Frame rate"), detail: rates.contains(120)
                           ? L("120 fps records areas and windows up to about 2560 × 1440 pixels; larger ones record at 60 fps.") : nil, control: fps),
            SettingsUI.row(L("Quality"), control: quality),
            SettingsUI.row(L("Codec"), detail: L("H.264 plays in almost every chat app and web page. HEVC files are about half the size."), control: codec),
            SettingsUI.row(L("Countdown before recording"), control: countdown)
        ]
        // Only with a display that shows HDR (macOS 15 or later, Apple silicon).
        if RecordingOptions.offersHDR, RecordingOptions.hdrAvailable() {
            let hdr = SettingsUI.toggle(identifier: "settings.recording.hdr", label: L("Record in HDR"), isOn: options.recordsHDR) { on in update { $0.recordsHDR = on } }
            recordingRows.insert(SettingsUI.row(L("Record in HDR"),
                                                detail: L("On an HDR display, bright video and photos keep their highlights. HDR recordings are HEVC, and look dull in apps that don't show HDR. GIFs are never HDR."),
                                                control: hdr, identifier: "settings.recording.hdrRow"), at: recordingRows.count - 1)
        }

        // On screen
        let cursor = SettingsUI.toggle(identifier: "settings.recording.cursor", label: L("Show the pointer"), isOn: options.showsCursor) { on in update { $0.showsCursor = on } }
        let pointerInPicture = SettingsUI.toggle(identifier: "settings.recording.pointerInPicture", label: L("Draw it into the recording file"),
                                                 isOn: options.pointerInPicture) { on in update { $0.pointerInPicture = on } }
        var swatches: [SwatchButton] = []
        for (index, entry) in Self.clickColors.enumerated() {
            let swatch = SwatchButton(color: NSColor(hexString: entry.hex) ?? .systemYellow, name: entry.name, side: 20)
            swatch.isChosen = entry.hex.caseInsensitiveCompare(options.clickColor) == .orderedSame
            swatch.identifier = NSUserInterfaceItemIdentifier("settings.recording.clickColor.\(index)")
            swatches.append(swatch)
        }
        let swatchStack = NSStackView.horizontal(swatches, spacing: 6)
        swatchStack.setAccessibilityElement(true)
        swatchStack.setAccessibilityRole(.group)
        swatchStack.setAccessibilityLabel(L("Click ring color"))
        for (index, swatch) in swatches.enumerated() {
            // Weak: a handler holding the swatches would keep this page alive for the life of the app.
            ClosureTarget.shared.register(swatch) { [weak swatchStack] in
                update { $0.clickColor = Self.clickColors[index].hex }
                for (other, view) in (swatchStack?.arrangedSubviews ?? []).enumerated() { (view as? SwatchButton)?.isChosen = other == index }
            }
        }
        let clicks = SettingsUI.toggle(identifier: "settings.recording.clicks", label: L("Show a ring at each click"), isOn: options.showsClicks) { on in
            update { $0.showsClicks = on }
        }
        let keystrokes = SettingsUI.toggle(identifier: "settings.recording.keystrokes", label: L("Show keystrokes"), isOn: options.showsKeystrokes) { on in
            update { $0.showsKeystrokes = on }
            // Keystrokes need Input Monitoring: the system prompt when they are turned on, if it can still come up;
            // the page shows the switch's state, and Turn On… beside it.
            if on, !Permissions.inputMonitoring, PermissionPrompt.action(.inputMonitoring, settings: settings) == .ask {
                PermissionPrompt.ask(.inputMonitoring, settings: settings)
            }
        }
        let scopes: [KeystrokeScope] = [.combinations, .all]
        let scope = SettingsUI.segmented([L("Shortcuts only"), L("All keys")], selected: scopes.firstIndex(of: options.keystrokeScope) ?? 0,
                                         identifier: "settings.recording.keystrokeScope", label: L("Which keys")) { index in update { $0.keystrokeScope = scopes[index] } }
        let keysNeedPermission = options.showsKeystrokes && !Permissions.inputMonitoring
        let keystrokeDetail = keysNeedPermission
            ? L("Needs %@ in System Settings › Privacy & Security. Until then, keystrokes aren't shown.", Permissions.name(.inputMonitoring)) : nil
        var keystrokeControls: [NSView] = [keystrokes]
        if keysNeedPermission {
            keystrokeControls.insert(SettingsUI.button(PermissionPrompt.buttonTitle(.inputMonitoring, settings: settings), style: .primary,
                                                       identifier: "settings.recording.keystrokes.permission") { [weak self] in
                PermissionPrompt.ask(.inputMonitoring, settings: settings)
                self?.rebuild()
            }, at: 0)
        }
        let screenRows: [NSView] = [
            SettingsUI.row(L("Show the pointer"), control: cursor),
            SettingsUI.row(L("Draw it into the recording file"),
                           detail: L("When this is off, the pointer is kept beside the video and drawn when you share or edit it, so the editor can enlarge, smooth or hide it. The editor can't restyle a pointer drawn into the file. GIFs always have it drawn in."),
                           control: pointerInPicture),
            SettingsUI.row(L("Show a ring at each click"), control: NSStackView.horizontal([swatchStack, clicks], spacing: 12)),
            SettingsUI.row(L("Show keystrokes"), detail: keystrokeDetail, detailColor: Theme.warningText,
                           control: NSStackView.horizontal(keystrokeControls, spacing: 8), identifier: "settings.recording.keystrokesRow"),
            SettingsUI.row(L("Which keys"), detail: L("Shortcuts are keys pressed with ⌘, ⌥ or ⌃. Keys are never shown while you type a password."), control: scope),
            SettingsUI.checkbox(L("Hide desktop icons while recording"), identifier: "settings.recording.hideIcons", isOn: options.hidesDesktopIcons) { on in
                update { $0.hidesDesktopIcons = on }
            }
        ]

        // Sound
        let cachedDevices = RecordingDevices.cachedForSettings
        var microphones = RecordingDevices.menu(cachedDevices?.microphones ?? [], first: L("Don't record the microphone"), selectedID: options.microphoneID)
        let microphone = SettingsUI.popup(microphones.titles, selected: microphones.selected, identifier: "settings.recording.microphone", label: L("Microphone")) { index in
            let id = microphones.ids[index]
            update { $0.microphoneID = id }
            // Asking right away, rather than when a recording starts, keeps the system prompt out of the video.
            if id != nil, Permissions.canAsk(.microphone) { Permissions.requestAccess(.microphone) { _ in } }
        }
        let microphoneBlocked = options.microphoneID != nil && !Permissions.microphone && !Permissions.canAsk(.microphone)
        var microphoneControls: [NSView] = [microphone]
        if microphoneBlocked {
            microphoneControls.insert(SettingsUI.button(L("Open System Settings"), identifier: "settings.recording.microphone.permission") {
                Permissions.open(.microphone)
            }, at: 0)
        }
        let systemAudio = SettingsUI.toggle(identifier: "settings.recording.systemAudio", label: L("Record system sound"), isOn: options.recordsSystemAudio) { on in
            update { $0.recordsSystemAudio = on }
        }
        let separate = SettingsUI.toggle(identifier: "settings.recording.separateTracks", label: L("Save the microphone and system sound as two tracks"),
                                         isOn: options.separateAudioTracks) { on in update { $0.separateAudioTracks = on } }
        let soundRows: [NSView] = [
            SettingsUI.row(L("Microphone"), detail: microphoneBlocked ? L("NeatShot isn't allowed to use the microphone, so recordings won't have your voice.") : nil,
                           detailColor: Theme.warningText, control: NSStackView.horizontal(microphoneControls, spacing: 8), identifier: "settings.recording.microphoneRow"),
            SettingsUI.row(L("Record system sound"), control: systemAudio),
            SettingsUI.row(L("Save the microphone and system sound as two tracks"), detail: L("So you can mute either one when editing."), control: separate)
        ]

        // Camera
        var cameras = RecordingDevices.menu(cachedDevices?.cameras ?? [], first: L("Default Camera"), selectedID: options.cameraID)
        let camera = SettingsUI.popup(cameras.titles, selected: cameras.selected, identifier: "settings.recording.camera", label: L("Camera")) { index in
            let id = cameras.ids[index]
            update { $0.cameraID = id }
        }
        microphone.isEnabled = cachedDevices != nil
        camera.isEnabled = cachedDevices != nil
        RecordingDevices.loadForSettings { [weak microphone, weak camera] devices in
            let current = settings.recordingOptions
            microphones = RecordingDevices.menu(devices.microphones, first: L("Don't record the microphone"), selectedID: current.microphoneID)
            cameras = RecordingDevices.menu(devices.cameras, first: L("Default Camera"), selectedID: current.cameraID)
            microphone?.removeAllItems(); microphone?.addItems(withTitles: microphones.titles)
            microphone?.selectItem(at: microphones.selected); microphone?.isEnabled = true
            camera?.removeAllItems(); camera?.addItems(withTitles: cameras.titles)
            camera?.selectItem(at: cameras.selected); camera?.isEnabled = true
        }
        let shapes: [CameraShape] = [.circle, .roundedRect]
        let shape = SettingsUI.segmented([L("Circle"), L("Rounded Rectangle")], selected: shapes.firstIndex(of: options.cameraShape) ?? 0,
                                         identifier: "settings.recording.cameraShape", label: L("Shape")) { index in update { $0.cameraShape = shapes[index] } }
        let sizes: [CameraSize] = [.small, .medium, .large]
        let size = SettingsUI.segmented([L("Small"), L("Medium"), L("Large")], selected: sizes.firstIndex(of: options.cameraSize) ?? 1,
                                        identifier: "settings.recording.cameraSize", label: L("Size")) { index in update { $0.cameraSize = sizes[index] } }
        let cameraBlocked = !Permissions.camera && !Permissions.canAsk(.camera)
        var cameraControls: [NSView] = [camera]
        if cameraBlocked {
            cameraControls.insert(SettingsUI.button(L("Open System Settings"), identifier: "settings.recording.camera.permission") { Permissions.open(.camera) }, at: 0)
        }
        let cameraRows: [NSView] = [
            SettingsUI.row(L("Camera"), detail: cameraBlocked ? L("NeatShot isn't allowed to use the camera.") : nil, detailColor: Theme.warningText,
                           control: NSStackView.horizontal(cameraControls, spacing: 8), identifier: "settings.recording.cameraRow"),
            SettingsUI.row(L("Shape"), control: shape),
            SettingsUI.row(L("Size"), control: size)
        ]

        // Saving
        let folderLabel = makeLabel("", size: 12, color: Theme.secondaryText)
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let change = SettingsUI.button(L("Change…"), identifier: "settings.recording.folder.change") { [weak self] in self?.chooseFolder(forRecordings: true) }
        let showFolder = SettingsUI.button(L("Show"), identifier: "settings.recording.folder.show") {
            try? FileManager.default.createDirectory(at: settings.recordingFolder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(settings.recordingFolder)
        }
        let folder = NSStackView.horizontal([folderLabel, change, showFolder], spacing: 8)
        let template = NSTextField(string: settings.recordingFilenameTemplate)
        template.font = Theme.mono(12)
        template.identifier = NSUserInterfaceItemIdentifier("settings.recording.filename")
        template.setAccessibilityLabel(L("File name"))
        template.delegate = self
        template.placeholderString = FileNaming.defaultRecordingTemplate
        template.translatesAutoresizingMaskIntoConstraints = false
        template.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        let example = makeLabel("", size: 12, color: Theme.secondaryText, lines: 2)
        example.identifier = NSUserInterfaceItemIdentifier("settings.recording.filename.example")
        let tokens = makeLabel(L("Tokens: %@", FileNaming.recordingTokens.joined(separator: " ")), size: 12, color: Theme.tertiaryText)
        let nameColumn = NSStackView.vertical([template, example, tokens], spacing: 4, alignment: .trailing)
        let refresh = { [weak template] in
            folderLabel.stringValue = (settings.recordingFolder.path as NSString).abbreviatingWithTildeInPath
            folderLabel.toolTip = settings.recordingFolder.path
            let typed = template?.stringValue ?? ""
            let base = FileNaming.name(template: typed.isEmpty ? FileNaming.defaultRecordingTemplate : typed,
                                       app: L("Safari"), title: L("Product demo"), size: NSSize(width: 1920, height: 1080))
            example.stringValue = L("Example: %@", base + (settings.recordingOptions.format == .gif ? ".gif" : ".mp4"))
        }
        refreshers.append(refresh)
        refresh()

        // After recording
        let afterRows: [NSView] = [
            SettingsUI.checkbox(L("Show the quick overlay"), identifier: "settings.afterRecording.overlay", isOn: settings.recordingShowsQuickOverlay) {
                settings.recordingShowsQuickOverlay = $0
            },
            SettingsUI.checkbox(L("Save to folder automatically"), identifier: "settings.afterRecording.save", isOn: settings.recordingSavesToFolder) {
                settings.recordingSavesToFolder = $0
            },
            SettingsUI.checkbox(L("Copy to clipboard"), identifier: "settings.afterRecording.copy", isOn: settings.recordingCopiesToClipboard) {
                settings.recordingCopiesToClipboard = $0
            },
            SettingsUI.checkbox(L("Open the video editor right away"), identifier: "settings.afterRecording.edit", isOn: settings.recordingOpensEditor) {
                settings.recordingOpensEditor = $0
            }
        ]

        // In the design's order down two columns: recording and sound and saving on the left, the picture, camera and
        // what happens afterwards on the right. The grid puts each group in the shorter column.
        return [
            SettingsUI.group(L("Format & Quality"), rows: recordingRows),
            SettingsUI.group(L("On Screen"), rows: screenRows),
            SettingsUI.group(L("Sound"), rows: soundRows),
            SettingsUI.group(L("Camera"), rows: cameraRows, footer: L("Drag the camera bubble while recording to move it. The next recording keeps the spot.")),
            SettingsUI.group(L("Saving"), rows: [
                SettingsUI.row(L("Folder"), control: folder),
                SettingsUI.row(L("File name"), control: nameColumn)
            ]),
            SettingsUI.group(L("After Recording"), rows: afterRows,
                             footer: L("GIFs are at most %d seconds long and %d pixels wide. Export longer clips as video.",
                                       Int(RecordingOptions.gifMaxDuration), RecordingOptions.gifMaxPixelWidth))
        ]
    }

    // MARK: Annotation

    private func annotationPage() -> [NSView] {
        let settings = self.settings
        var swatches: [SwatchButton] = []
        for (index, entry) in Theme.palette.enumerated() {
            let swatch = SwatchButton(color: entry.color, name: entry.name, side: 24)
            swatch.isChosen = index == settings.annotationColorIndex
            swatch.identifier = NSUserInterfaceItemIdentifier("settings.color.\(index)")
            swatches.append(swatch)
        }
        let colors = NSStackView.horizontal(swatches, spacing: 6)
        // Weak: ClosureTarget keeps handlers until their control is released, so a handler holding
        // the swatches would keep this page's swatches alive for the life of the app.
        for (index, swatch) in swatches.enumerated() {
            ClosureTarget.shared.register(swatch) { [weak colors] in
                settings.annotationColorIndex = index
                for (other, view) in (colors?.arrangedSubviews ?? []).enumerated() { (view as? SwatchButton)?.isChosen = other == index }
            }
        }
        let sizes = SettingsUI.segmented(StrokeSize.allCases.map(\.title), selected: settings.annotationSize.rawValue,
                                         identifier: "settings.strokeSize", label: L("Stroke")) { index in
            settings.annotationSize = StrokeSize(rawValue: index) ?? .medium
        }
        // The built-in presets, then those saved in the editor (a menu keeps one item per title), then the editor's own
        // Save as Default when it's none of them.
        var presets: [(name: String, style: BeautifyStyle)] = []
        for entry in BeautifyStyle.presets.map({ ($0.name, $0.style) }) + settings.beautifyPresets.map({ ($0.name, $0.style) })
        where !presets.contains(where: { $0.name == entry.0 }) { presets.append(entry) }
        if !presets.contains(where: { $0.style == settings.defaultBeautify }) { presets.append((L("Custom"), settings.defaultBeautify)) }
        let currentPreset = presets.firstIndex { $0.style == settings.defaultBeautify } ?? 0
        let preset = SettingsUI.popup(presets.map(\.name), selected: currentPreset, identifier: "settings.beautifyPreset", label: L("Default style")) { index in
            settings.defaultBeautify = presets[index].style
        }
        let onlyWindows = SettingsUI.toggle(identifier: "settings.autoBeautifyWindowsOnly", label: L("Only window captures"),
                                            isOn: settings.autoBeautifiesWindowsOnly) { settings.autoBeautifiesWindowsOnly = $0 }
        let onlyWindowsRow = SettingsUI.row(L("Only window captures"), detail: L("Area, full-screen and scrolling captures stay plain."), control: onlyWindows)
        func enableOnlyWindows(_ on: Bool) { onlyWindows.isEnabled = on; SettingsUI.setTitleDimmed(!on, in: onlyWindowsRow) }
        let auto = SettingsUI.toggle(identifier: "settings.autoBeautify", label: L("Apply to every new capture"), isOn: settings.autoApplyBeautify) { on in
            settings.autoApplyBeautify = on
            enableOnlyWindows(on)
        }
        // The editor's Beautify pane changes both too.
        let refreshAuto = { [weak auto] in
            auto?.state = settings.autoApplyBeautify ? .on : .off
            onlyWindows.state = settings.autoBeautifiesWindowsOnly ? .on : .off
            enableOnlyWindows(settings.autoApplyBeautify)
        }
        refreshers.append(refreshAuto)
        refreshAuto()
        let speak = SpokenLabelSettingsSwitch(settings: settings)
        let keyStore = (SpokenLabelController.services.cloud as? SonioxKeyStore)
            ?? SonioxKeyStore(secrets: MemorySecrets(), watchesNetwork: false)
        let keyRow = SonioxKeySettingsRow(keyStore: keyStore, local: SpokenLabelController.services.local)
        refreshers.append { [weak keyRow] in keyRow?.refresh() }
        return [
            SettingsUI.group(L("New Annotations"), rows: [
                SettingsUI.row(L("Color"), control: colors),
                SettingsUI.row(L("Stroke"), control: sizes)
            ], footer: L("The editor and the capture toolbar start with these. Changing them there doesn't change the defaults.")),
            SettingsUI.group(L("Beautify"), rows: [
                SettingsUI.row(L("Default style"), detail: L("Background, padding, corners and shadow."), control: preset),
                SettingsUI.row(L("Apply to every new capture"), detail: L("The original pixels are kept; you can remove the background in the editor."), control: auto),
                onlyWindowsRow
            ]),
            SettingsUI.group(L("Spoken Labels"), rows: [
                SettingsUI.row(L("Speak After Each Shape"), detail: L("After you draw a shape, NeatShot listens and adds what you say beside it."), control: speak),
                keyRow
            ], footer: L("Without a key, your voice stays on this Mac. With a Soniox API key, audio is sent to Soniox and billed to your own Soniox account."))
        ]
    }

    // MARK: History & Storage

    private func historyPage() -> [NSView] {
        let settings = self.settings
        let store = self.store
        let index = self.index
        let format = SettingsUI.segmented(ImageFormat.allCases.map(\.title), selected: ImageFormat.allCases.firstIndex(of: settings.imageFormat) ?? 0,
                                          identifier: "settings.format", label: L("Format")) { [weak self] choice in
            settings.imageFormat = ImageFormat.allCases[choice]
            self?.refreshers.forEach { $0() }
        }
        let folderLabel = makeLabel("", size: 12, color: Theme.secondaryText)
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let change = SettingsUI.button(L("Change…"), identifier: "settings.folder.change") { [weak self] in self?.chooseFolder() }
        let showFolder = SettingsUI.button(L("Show"), identifier: "settings.folder.show") {
            try? FileManager.default.createDirectory(at: settings.saveFolder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(settings.saveFolder)
        }
        let folder = NSStackView.horizontal([folderLabel, change, showFolder], spacing: 8)
        let template = NSTextField(string: settings.filenameTemplate)
        template.font = Theme.mono(12)
        template.identifier = NSUserInterfaceItemIdentifier("settings.filename")
        template.setAccessibilityLabel(L("File name"))
        template.delegate = self
        template.placeholderString = FileNaming.defaultTemplate
        template.translatesAutoresizingMaskIntoConstraints = false
        template.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        let example = makeLabel("", size: 12, color: Theme.secondaryText, lines: 2)
        example.identifier = NSUserInterfaceItemIdentifier("settings.filename.example")
        let tokens = makeLabel(L("Tokens: %@", FileNaming.tokens.joined(separator: " ")), size: 12, color: Theme.tertiaryText)
        // With {counter} in the template: the number the next save gets, and a way back to 1.
        let counterLabel = makeLabel("", size: 12, color: Theme.secondaryText)
        counterLabel.identifier = NSUserInterfaceItemIdentifier("settings.filename.counter")
        let resetCounter = SettingsUI.button(L("Reset"), identifier: "settings.filename.counterReset") { [weak self] in
            settings.nextFileCounter = 1
            self?.refreshers.forEach { $0() }
        }
        resetCounter.setAccessibilityLabel(L("Reset the number to 1"))
        let counterRow = NSStackView.horizontal([counterLabel, resetCounter], spacing: 8)
        let nameColumn = NSStackView.vertical([template, example, counterRow, tokens], spacing: 4, alignment: .trailing)
        let askName = SettingsUI.toggle(identifier: "settings.askFileName", label: L("Ask for a name when saving"), isOn: settings.asksForFileName) {
            settings.asksForFileName = $0
        }
        let full = SettingsUI.toggle(identifier: "settings.fullResolution", label: L("Save at full resolution"), isOn: settings.saveAtFullResolution) {
            settings.saveAtFullResolution = $0
        }
        // Compression presets: quality, or lossless.
        let presets = ImageCompression.presets
        let presetIndex = { presets.firstIndex(of: ImageCompression(quality: settings.compressionQuality, lossless: settings.compressesLosslessly))
            ?? presets.firstIndex { !$0.lossless && $0.quality >= settings.compressionQuality } ?? 1 }
        let compressionLevel = SettingsUI.segmented([L("Smaller [compression]"), L("Balanced [compression]"), L("Best Quality [compression]"), L("Lossless")],
                                                    selected: presetIndex(), identifier: "settings.compressionLevel", label: L("Compression")) { choice in
            settings.compressionQuality = presets[choice].quality
            settings.compressesLosslessly = presets[choice].lossless
        }
        compressionLevel.isEnabled = settings.compressesImages
        let compress = SettingsUI.toggle(identifier: "settings.compressImages", label: L("Compress images automatically"),
                                         isOn: settings.compressesImages) { [weak compressionLevel] on in
            settings.compressesImages = on
            compressionLevel?.isEnabled = on
        }
        let retentionOptions = [0, 7, 30, 90, 365]
        let retentionTitles = retentionOptions.map { $0 == 0 ? L("Until I delete them") : ($0 == 365 ? L("1 year") : L("%d days", $0)) }
        weak var retentionPopup: NSPopUpButton?
        let retention = SettingsUI.popup(retentionTitles, selected: retentionOptions.firstIndex(of: settings.retentionDays) ?? 0,
                                         identifier: "settings.retention", label: L("Keep captures")) { choice in
            let days = retentionOptions[choice]
            guard days != settings.retentionDays else { return }
            retentionPopup?.isEnabled = false
            index.load { result in
                retentionPopup?.isEnabled = true
                do {
                    let cutoff = Date(timeIntervalSinceNow: -Double(days) * 86_400)
                    let old = try days > 0 ? result.get().filter { $0.createdAt < cutoff } : []
                    if !old.isEmpty, !CaptureUI.confirm(L("Delete %d older captures now?", old.count),
                        message: L("Captures older than %d days will be deleted now and from then on. Exported files aren't affected.", days), confirmTitle: L("Delete")) {
                        retentionPopup?.selectItem(at: retentionOptions.firstIndex(of: settings.retentionDays) ?? 0)
                        return
                    }
                    settings.retentionDays = days
                    CaptureWork.run(pixels: 0, title: L("Loading…"), background: true,
                                    { store.applyRetention(days: days) }, done: { _ in })
                } catch {
                    retentionPopup?.selectItem(at: retentionOptions.firstIndex(of: settings.retentionDays) ?? 0)
                    CaptureUI.show(error)
                }
            }
        }
        retentionPopup = retention
        let usage = makeLabel("", size: 12, color: Theme.secondaryText)
        usage.identifier = NSUserInterfaceItemIdentifier("settings.usage")
        let showHistory = SettingsUI.button(L("Show History Folder"), identifier: "settings.history.show") {
            try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(store.directory)
        }
        let clear = SettingsUI.button(L("Clear History…"), style: .danger, identifier: "settings.history.clear") {
            index.load { result in
                do {
                    let ids = try result.get().map(\.id)
                    guard !ids.isEmpty, CaptureUI.confirm(L("Delete all %d captures?", ids.count),
                        message: L("Every image and editable project in History will be deleted and can't be recovered. Exported files aren't affected."), confirmTitle: L("Delete All")) else { return }
                    CaptureWork.run(pixels: 0, title: L("Loading…"), background: true, { Result { try store.delete(ids) } }) { result in
                        if case .failure(let error) = result { CaptureUI.show(error) }
                    }
                } catch { CaptureUI.show(error) }
            }
        }
        let refresh = { [weak template] in
            folderLabel.stringValue = (settings.saveFolder.path as NSString).abbreviatingWithTildeInPath
            folderLabel.toolTip = settings.saveFolder.path
            let typed = template?.stringValue ?? ""
            let numbered = FileNaming.usesCounter(typed)
            let base = FileNaming.name(template: typed.isEmpty ? FileNaming.defaultTemplate : typed,
                                       app: L("Safari"), title: L("Screenshot"), size: NSSize(width: 1680, height: 772),
                                       counter: numbered ? settings.nextFileCounter : nil)
            example.stringValue = L("Example: %@", base + "." + settings.imageFormat.fileExtension)
            counterRow.isHidden = !numbered
            counterLabel.stringValue = L("Next number: %d", settings.nextFileCounter)
            resetCounter.isEnabled = settings.nextFileCounter > 1
        }
        refreshers.append(refresh)
        refresh()
        // Counted separately: the preview above updates on every keystroke, adding up the history's files doesn't.
        let refreshStorage = { [weak usage] in
            _ = index.entries()
            index.usage { bytes in
                usage?.stringValue = index.hasLoaded ? L("%@ · %d captures", Format.bytes(bytes), index.entries().count)
                    : index.loadError?.localizedDescription ?? L("Loading…")
            }
        }
        storageRefreshers.append(refreshStorage)
        refreshStorage()
        return [
            SettingsUI.group(L("Saving"), rows: [
                SettingsUI.row(L("Format"), control: format),
                SettingsUI.row(L("Folder"), control: folder),
                SettingsUI.row(L("File name"), control: nameColumn),
                SettingsUI.row(L("Ask for a name when saving"), detail: L("Save and automatic saving ask what to call the file first."), control: askName),
                SettingsUI.row(L("Save at full resolution"), detail: L("Keeps Retina pixels. Turn off to save at the size shown on screen."), control: full),
                SettingsUI.row(L("Compress images automatically"),
                               detail: L("Saved, copied, dragged and exported PNG, JPEG and WebP images are made smaller. History keeps the originals; HEIC is left as it is."),
                               control: compress),
                SettingsUI.row(L("Compression"), detail: L("PNGs always keep every pixel. Lossless does the same for JPEGs and WebPs; the other choices lower the quality of JPEGs and WebPs, which is rarely visible."),
                               control: compressionLevel),
                SettingsUI.row(L("Convert to sRGB"),
                               detail: L("Saved, dragged and exported images use sRGB instead of your display's colors, for websites and apps that ignore color profiles. WebP is always sRGB."),
                               control: SettingsUI.toggle(identifier: "settings.convertToSRGB", label: L("Convert to sRGB"), isOn: settings.convertsToSRGB) {
                                   settings.convertsToSRGB = $0
                               })
            ], footer: L("Used by Save, automatic saving and URL automation.")),
            SettingsUI.group(L("History"), rows: [
                SettingsUI.row(L("Keep captures"), control: retention),
                SettingsUI.row(L("Storage used"), control: usage),
                SettingsUI.row(L("Captures are stored on this Mac."), detail: L("Shared links are copies."),
                               control: NSStackView.horizontal([showHistory, clear], spacing: 8))
            ])
        ]
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        switch field.identifier?.rawValue {
        case "settings.filename": settings.filenameTemplate = field.stringValue
        case "settings.recording.filename": settings.recordingFilenameTemplate = field.stringValue
        default: return
        }
        refreshers.forEach { $0() }
    }

    private func chooseFolder(forRecordings: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Choose")
        panel.directoryURL = forRecordings ? settings.recordingFolder : settings.saveFolder
        let apply: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            if forRecordings { self.settings.recordingFolder = url } else { self.settings.saveFolder = url }
            // Capture shows the folder in a row's explanation, which is made with the page.
            if self.section == .capture { self.rebuild() } else { self.refreshers.forEach { $0() } }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: apply) } else { apply(panel.runModal()) }
    }

    // MARK: Permissions

    private func permissionsPage() -> [NSView] {
        let settings = self.settings
        let screenOn = Permissions.screenRecording, eventsOn = Permissions.eventControl
        let microphoneOn = Permissions.microphone, cameraOn = Permissions.camera, keysOn = Permissions.inputMonitoring
        func permissionRow(_ permission: Permission, on: Bool, detail: String) -> NSView {
            // A green dot when the switch is on, amber while it is off. VoiceOver reads it as On or Off.
            let status = MainUI.Dot(diameter: 10)
            status.color = on ? Theme.readyMark : Theme.attentionMark
            status.setAccessibilityElement(true)
            status.setAccessibilityRole(.staticText)
            status.setAccessibilityLabel(on ? L("On") : L("Off"))
            let title = makeLabel(Permissions.name(permission), size: 13.5, weight: .medium, lines: 0)
            let explanation = makeLabel(detail, size: 12, color: Theme.mutedText, lines: 0)
            let text = NSStackView.vertical([title, explanation], spacing: 2)
            // The dot and localized button determine the text's remaining width. Both labels must
            // measure that width, without a line cap, so a narrow row grows rather than clipping its explanation.
            NSLayoutConstraint.activate([title.widthAnchor.constraint(equalTo: text.widthAnchor),
                                         explanation.widthAnchor.constraint(equalTo: text.widthAnchor)])
            text.setContentHuggingPriority(.defaultLow, for: .horizontal)
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let identifier = "settings.permission." + Self.permissionIdentifier(permission)
            status.identifier = NSUserInterfaceItemIdentifier(identifier + ".status")
            let buttonTitle = on ? L("Open System Settings") : PermissionPrompt.buttonTitle(permission, settings: settings)
            let button = SettingsUI.button(buttonTitle, style: on ? .secondary : .primary, identifier: identifier) { [weak self] in
                // The row says why; then the system prompt the first time, System Settings after that, never both.
                PermissionPrompt.ask(permission, settings: settings)
                self?.rebuild()
            }
            return SettingsUI.padded(NSStackView.horizontal([status, text, Spacer(), button], spacing: 14), vertical: 12, minHeight: 52)
        }
        // The status column is as wide as its longest text in the current language.
        let statusWidth = [L("Available"), L("Needs permission")].map { makeLabel($0, size: 12, weight: .semibold).intrinsicContentSize.width }.max() ?? 104
        func featureRow(_ feature: String, needs: String, available: Bool) -> NSView {
            let status = makeLabel(available ? L("Available") : L("Needs permission"), size: 12, weight: .semibold,
                                   color: available ? Theme.successText : Theme.warningText)
            let needsLabel = makeLabel(needs, size: 12, color: Theme.secondaryText, lines: 3)
            let featureLabel = makeLabel(feature, size: 13, lines: 3)
            featureLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let row = NSStackView.horizontal([featureLabel, Spacer(), needsLabel, status], spacing: 12)
            needsLabel.widthAnchor.constraint(equalToConstant: 150).isActive = true
            status.widthAnchor.constraint(equalToConstant: ceil(statusWidth)).isActive = true
            return SettingsUI.padded(row, vertical: 6)
        }
        let screenName = Permissions.name(.screenRecording), eventsName = Permissions.eventControlName
        let both = L("%@ + %@", screenName, eventsName)
        let footer = L("The two switches are independent. After turning on Screen Recording, macOS may ask you to reopen NeatShot.")
        let refresh = SettingsUI.button(L("Check Again"), style: .link, identifier: "settings.permission.refresh") { [weak self] in
            Permissions.refresh()
            self?.rebuild()
        }
        return [
            SettingsUI.group(L("Privacy Switches"), accessory: refresh, rows: [
                permissionRow(.screenRecording, on: screenOn,
                              detail: L("Needed for every capture. Without it, only the desktop background can be captured.")),
                permissionRow(.eventControl, on: eventsOn,
                              detail: L("Lets scrolling capture scroll the page for you. NeatShot never records what you type."))
            ], footer: footer),
            SettingsUI.group(L("Recording, Spoken Labels and Phones"), rows: [
                permissionRow(.microphone, on: microphoneOn, detail: L("Records your voice with a screen recording, and hears spoken labels for shapes.")),
                permissionRow(.camera, on: cameraOn, detail: L("Shows you in a camera bubble while recording, and shows an iPhone or iPad you connect.")),
                permissionRow(.inputMonitoring, on: keysOn,
                              detail: L("Shows the keys you press in a recording. Never while you type a password."))
            ], footer: L("Only needed for the features each one lists. Everything else works without them.")),
            SettingsUI.group(L("What Each Feature Needs"), rows: [
                featureRow(L("Area, window and full-screen captures"), needs: screenName, available: screenOn),
                featureRow(L("Scrolling capture, scrolling by hand"), needs: screenName, available: screenOn),
                featureRow(L("Automatic scrolling"), needs: both, available: screenOn && eventsOn),
                featureRow(L("Recording steps"), needs: screenName, available: screenOn),
                featureRow(L("Screen recording"), needs: screenName, available: screenOn),
                featureRow(L("Your voice in recordings"), needs: Permissions.name(.microphone), available: screenOn && microphoneOn),
                featureRow(L("Camera in recordings"), needs: Permissions.name(.camera), available: screenOn && cameraOn),
                featureRow(L("Keystrokes in recordings"), needs: Permissions.name(.inputMonitoring), available: screenOn && keysOn),
                featureRow(L("Spoken labels for shapes"), needs: Permissions.name(.microphone), available: microphoneOn),
                featureRow(L("iPhone and iPad screens"), needs: Permissions.name(.camera), available: cameraOn),
                featureRow(L("Text recognition, pins and history"), needs: L("No permission"), available: true)
            ])
        ]
    }

    static func permissionIdentifier(_ permission: Permission) -> String {
        switch permission {
        case .screenRecording: return "screen"
        case .eventControl: return "events"
        case .microphone: return "microphone"
        case .camera: return "camera"
        case .inputMonitoring: return "input"
        }
    }

    // MARK: Automation

    private func automationPage() -> [NSView] {
        let settings = self.settings
        let allow = SettingsUI.toggle(identifier: "settings.urlAutomation", label: L("Allow other apps to start captures"), isOn: settings.allowURLAutomation) {
            settings.allowURLAutomation = $0
        }
        let confirm = SettingsUI.toggle(identifier: "settings.urlAutomation.confirm", label: L("Ask before sensitive links run"),
                                        isOn: settings.confirmUnattendedURLActions) {
            settings.confirmUnattendedURLActions = $0
        }
        var rows: [NSView] = [SettingsUI.row(L("Allow other apps to start captures with neatshot:// links"),
                                             detail: L("Scripts, launchers and shortcuts can then capture and choose what happens next."), control: allow),
                              SettingsUI.row(L("Ask before sensitive links run"),
                                             detail: L("Links that capture the full screen, record steps, pin the clipboard or open History ask you first."),
                                             control: confirm)]
        for (index, example) in AppActions.urlExamples.enumerated() {
            let code = makeLabel(example.url, size: 12, selectable: true)
            code.font = Theme.mono(12)
            let copy = SettingsUI.button(L("Copy"), identifier: "settings.automation.copy.\(index)") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(example.url, forType: .string)
                Toast.show(L("Link copied"), detail: example.url, symbol: "link")
            }
            copy.setAccessibilityLabel(L("Copy link"))
            rows.append(SettingsUI.padded(NSStackView.horizontal([NSStackView.vertical([code, makeLabel(example.title, size: 12, color: Theme.secondaryText)], spacing: 2),
                                                                  Spacer(), copy], spacing: 12)))
        }
        return [SettingsUI.group(L("URL Scheme"), rows: rows,
                                 footer: L("Add then=copy, save, pin or edit to choose what happens after the capture. Links do nothing while this is off. Full-screen, recording, clipboard-pin and history links ask first unless you turn that off.")),
                assistantsGroup()]
    }

    /// AI assistants (MCP) and the `neatshot` command line: `NeatShot --mcp` and `neatshot` relay their calls while this is on
    /// (see MCPService).
    private func assistantsGroup() -> NSView {
        let settings = self.settings
        var refresh: () -> Void = {}
        let allow = SettingsUI.toggle(identifier: "settings.mcp", label: L("Allow AI assistants and the command line"), isOn: settings.allowMCP) {
            settings.allowMCP = $0
            refresh()
        }
        let record = SettingsUI.toggle(identifier: "settings.mcp.recording", label: L("Allow screen recording from AI assistants"),
                                       isOn: settings.allowMCPRecording) { settings.allowMCPRecording = $0 }
        let copy = SettingsUI.button(L("Copy Configuration"), identifier: "settings.mcp.copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(MCPService.configuration(), forType: .string)
            Toast.show(L("Configuration copied"), detail: L("Paste it into your AI assistant's MCP settings."), symbol: "doc.on.doc")
        }
        weak var installing: ENButton?
        let install = SettingsUI.button(L("Install Command Line Tool"), identifier: "settings.mcp.install") {
            installing?.isEnabled = false
            CommandLineInstaller.install { outcome in
                installing?.isEnabled = true
                Self.report(outcome)
            }
        }
        installing = install
        let command = CommandLineInstaller.command()
        let code = makeLabel(command, size: 12, selectable: true)
        code.font = Theme.mono(12)
        code.lineBreakMode = .byCharWrapping
        code.maximumNumberOfLines = 0
        let copyCommand = SettingsUI.button(L("Copy"), identifier: "settings.mcp.command.copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            Toast.show(L("Command copied"), detail: L("Paste it into Terminal."), symbol: "terminal")
        }
        copyCommand.setAccessibilityLabel(L("Copy command"))
        let recordRow = SettingsUI.row(L("Allow screen recording from AI assistants"),
                                       detail: L("Recordings show NeatShot's recording frame and controls, so you always see them."), control: record)
        refresh = { [weak record, weak recordRow] in
            guard let record, let recordRow else { return }
            record.isEnabled = settings.allowMCP
            SettingsUI.setTitleDimmed(!settings.allowMCP, in: recordRow)
        }
        refreshers.append(refresh)
        refresh()
        return SettingsUI.group(L("AI Assistants and Command Line"), rows: [
            SettingsUI.row(L("Allow AI assistants and the command line"),
                           detail: L("Claude, Cursor and other assistants, and the neatshot command, can then capture your screen and read the text on it. You're told the first time each one does."),
                           control: allow),
            recordRow,
            SettingsUI.row(L("Assistant configuration"), detail: L("Paste it into the MCP settings of Claude Desktop, Cursor or a similar app."), control: copy),
            SettingsUI.row(L("Command line tool"), detail: L("Adds the neatshot command to /usr/local/bin. NeatShot asks for your password."), control: install),
            SettingsUI.padded(NSStackView.horizontal([NSStackView.vertical([code, makeLabel(L("Or run this in Terminal yourself."), size: 12, color: Theme.secondaryText)],
                                                                           spacing: 2),
                                                      Spacer(), copyCommand], spacing: 12))
        ], footer: L("Captures made by assistants appear in your history. Screen Recording permission stays with NeatShot, not the assistant."))
    }

    private static func report(_ outcome: CommandLineInstaller.Outcome) {
        switch outcome {
        case .system:
            Toast.show(L("Command line tool installed"), detail: L("Run neatshot help in Terminal to get started."), symbol: "terminal")
        case .user:
            NoticeCenter.shared.show(Notice(style: .info, title: L("Command line tool installed in your home folder"),
                message: L("It's in %@. If your shell doesn't find neatshot, add this line to ~/.zshrc: %@", "~/.local/bin", CommandLineInstaller.pathLine),
                actions: [NoticeAction(title: L("Close"), handler: {}),
                          NoticeAction(title: L("Copy Line"), isPrimary: true, handler: {
                              NSPasteboard.general.clearContents()
                              NSPasteboard.general.setString(CommandLineInstaller.pathLine, forType: .string)
                          })],
                key: "cli.install"))
        case .failed(let reason):
            NoticeCenter.shared.show(Notice(style: .error, title: L("The command line tool couldn't be installed"), message: reason,
                                            actions: [NoticeAction(title: L("Close"), handler: {})], key: "cli.install"))
        }
    }
}

/// Settings › Annotation › Spoken Labels: optional user Soniox API key row (secure field, Save, Remove, Retry, live
/// status line, and link to the Soniox console). A saved key is never placed back into the field.
final class SonioxKeySettingsRow: NSView, NSTextFieldDelegate {
    private let keyStore: SonioxKeyStore
    private let local: LocalSpeechSource?
    let field = NSSecureTextField()
    let saveButton: ENButton
    let removeButton: ENButton
    let retryButton: ENButton
    let consoleButton: ENButton
    let statusLabel = makeLabel("", size: 12, color: Theme.mutedText, lines: 0)
    private var busy = false
    private var inlineError: String?
    private var observer: NSObjectProtocol?

    init(keyStore: SonioxKeyStore, local: LocalSpeechSource?) {
        self.keyStore = keyStore
        self.local = local
        saveButton = SettingsUI.button(L("Save"), style: .primary, identifier: "settings.soniox.save") {}
        removeButton = SettingsUI.button(L("Remove"), style: .secondary, identifier: "settings.soniox.remove") {}
        retryButton = SettingsUI.button(L("Retry"), style: .secondary, identifier: "settings.soniox.retry") {}
        consoleButton = SettingsUI.button(L("Soniox Console…"), style: .link, identifier: "settings.soniox.console") {
            NSWorkspace.shared.open(SonioxKeyStore.consoleURL)
        }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("settings.soniox.row")

        field.identifier = NSUserInterfaceItemIdentifier("settings.soniox.key")
        field.setAccessibilityLabel(L("Soniox API key"))
        field.font = Theme.mono(12)
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true

        ClosureTarget.shared.register(saveButton) { [weak self] in self?.saveKey() }
        ClosureTarget.shared.register(removeButton) { [weak self] in self?.removeKey() }
        ClosureTarget.shared.register(retryButton) { [weak self] in self?.retryService() }

        let title = makeLabel(L("Soniox API key"), size: 13.5, weight: .medium, lines: 2)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let headerRow = NSStackView.horizontal([title, Spacer(), consoleButton], spacing: 8, alignment: .centerY)
        let inputRow = NSStackView.horizontal([field, saveButton, removeButton, retryButton], spacing: 8, alignment: .centerY)
        statusLabel.identifier = NSUserInterfaceItemIdentifier("settings.soniox.status")
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView.vertical([headerRow, inputRow, statusLabel], spacing: 6)
        for view in [headerRow, inputRow, statusLabel] as [NSView] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        addSubview(stack)
        stack.pinEdges(to: self, insets: NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16))
        heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true

        observer = NotificationCenter.default.addObserver(forName: .spokenLabelServiceChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        keyStore.prepare()
        local?.look()
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { observer.map(NotificationCenter.default.removeObserver) }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { clearDraft() }
        super.viewWillMove(toWindow: newWindow)
    }

    func clearDraft() {
        if !field.stringValue.isEmpty { field.stringValue = "" }
        inlineError = nil
        refresh()
    }

    func controlTextDidChange(_ obj: Notification) {
        inlineError = nil
        refreshButtons()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)), saveButton.isEnabled {
            saveKey()
            return true
        }
        return false
    }

    private func saveKey() {
        guard !busy else { return }
        let draft = field.stringValue
        busy = true
        inlineError = nil
        refreshButtons()
        keyStore.save(draft) { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success:
                self.field.stringValue = ""
                self.inlineError = nil
            case .failure(let error):
                self.inlineError = error.localizedDescription
            }
            self.refresh()
        }
    }

    private func removeKey() {
        guard !busy else { return }
        busy = true
        inlineError = nil
        refreshButtons()
        keyStore.remove { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success:
                self.field.stringValue = ""
                self.inlineError = nil
            case .failure(let error):
                self.inlineError = error.localizedDescription
            }
            self.refresh()
        }
    }

    private func retryService() {
        inlineError = nil
        keyStore.retry()
        refresh()
    }

    func refresh() {
        let hasKey = keyStore.hasSavedKey || keyStore.isKeyUnreadable
        field.placeholderString = hasKey
            ? L("Saved in Keychain — enter a new key to replace")
            : L("Optional — leave empty for on-device recognition")
        let (text, color, canRetry) = statusPresentation()
        statusLabel.stringValue = text
        statusLabel.textColor = color
        retryButton.isHidden = !canRetry
        refreshButtons()
    }

    private func refreshButtons() {
        let hasDraft = !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        saveButton.isEnabled = !busy && hasDraft
        let hasKey = keyStore.hasSavedKey || keyStore.isKeyUnreadable
        removeButton.isHidden = !hasKey
        removeButton.isEnabled = !busy && hasKey
        retryButton.isEnabled = !busy
    }

    private func statusPresentation() -> (String, NSColor, Bool) {
        if let inlineError { return (inlineError, Theme.warningText, false) }
        switch keyStore.state {
        case .loading:
            return (L("Checking your Soniox API key…"), Theme.mutedText, false)
        case .ready:
            return (L("Using your Soniox API key. Your voice is sent to Soniox."), Theme.successText, false)
        case .invalidKey:
            return (L("Your Soniox API key wasn't accepted. Save a new key or remove it."), Theme.warningText, false)
        case .permissionDenied:
            return (L("Your Soniox API key doesn't allow real-time transcription. Check its permissions in Soniox."), Theme.warningText, false)
        case .billingExhausted:
            return (L("Your Soniox account is out of credit or reached its budget."), Theme.warningText, true)
        case .rateLimited:
            return (L("Soniox rate limit reached. Retrying shortly."), Theme.warningText, true)
        case .serverUnavailable:
            return (L("Soniox isn't available right now. Retrying shortly."), Theme.warningText, true)
        case .offline:
            return (L("Couldn't reach Soniox. Will retry when you're back online."), Theme.warningText, true)
        case .keyStoreError:
            return (L("Couldn't read your Soniox API key from Keychain."), Theme.warningText, true)
        case .unconfigured:
            switch local?.availability ?? .requiresMacOS26 {
            case .available:
                return (L("Using on-device recognition. Your voice stays on this Mac."), Theme.mutedText, false)
            case .checking:
                return (L("Checking on-device recognition…"), Theme.mutedText, false)
            case .modelNotInstalled:
                return (L("On-device recognition needs a downloaded speech model for this language, or add a Soniox API key."), Theme.warningText, false)
            case .requiresMacOS26:
                return (L("On-device recognition requires macOS 26. Add a Soniox API key to use spoken labels."), Theme.warningText, false)
            }
        }
    }
}
