import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var didFinishLaunching = false
    /// Links and files that arrived while launching; handled once shortcuts and the menu bar are ready.
    private var pendingURLs: [URL] = []
    private var retentionTimer: Timer?
    private let quitPreparation = AppQuitPreparation()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !Self.isAutomatedRun { Observability.shared.start() }
        LaunchAtLoginManager.shared.setupOnLaunch()
        if !Self.isAutomatedRun { AppUpdater.shared.start() }
        setupApplicationMainMenu()
        StatusBarController.shared.install()

        HotKeyManager.shared.onAction = { AppActions.perform($0) }
        HotKeyManager.shared.registerAll()
        if !HotKeyManager.shared.unavailable.isEmpty { showShortcutConflicts() }
        applyRetention()
        RecognitionLanguages.prepare()
        // Captures whose text wasn't read before the last quit are read in the background.
        CaptureRecognition.resumePendingIndexing()
        RecordingRecovery.run()
        // The first capture then doesn't wait for ScreenCaptureKit's window list.
        ShareableContentCache.prepare()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { ScreenshotCoordinator.shared.prewarm() }
        if !Self.isAutomatedRun {
            CaptureRecognition.prepareModelsForNewVersion(indexing: CaptureStore.shared.indexesText,
                                                          version: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        }
        // Record Screen lists the microphones as it opens; the first listing in a process loads the capture
        // plug-ins (about 45 ms), done here off the main thread instead.
        RecordingDevices.loadForSettings { _ in }
        // Listens for AI assistants (`NeatShot --mcp`) while Settings › Automation allows them.
        MCPService.install()
        NSApp.servicesProvider = ImageServices.shared
        NSUpdateDynamicServices()
        // NeatShot lives in the menu bar for weeks at a time, so expired captures are also removed while it runs.
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in self?.applyRetention() }
        timer.tolerance = 600
        RunLoop.main.add(timer, forMode: .common)
        retentionTimer = timer

        // Launched at login (--autostart), by an AI assistant's helper (--mcp-launch), for automated checks, or to open a
        // link or file (delivered before this method): stay quietly in the menu bar, so a capture started by a link
        // doesn't open over the main window.
        let quiet = CommandLine.arguments.contains("--autostart") || CommandLine.arguments.contains("--mcp-launch") || Self.isAutomatedRun
            || !pendingURLs.isEmpty
        if !AppSettings.shared.onboardingCompleted && !Self.isAutomatedRun && !CommandLine.arguments.contains("--autostart") {
            OnboardingWindowController.shared.show()
        } else if !quiet {
            MainWindowController.shared.show(.home)
        }
        didFinishLaunching = true
        let urls = pendingURLs
        pendingURLs = []
        handleOpened(urls)
        #if DEBUG
        RuntimeDiagnostics.runIfRequested()
        RuntimeE2E.runIfRequested()
        #endif
    }

    private func applyRetention() {
        // Drag copies outlive the drag (the receiving app may read them later), but not by more than a day.
        // Listing a day of copies takes tens of milliseconds: not on the main thread while launching.
        DispatchQueue.global(qos: .utility).async { QuickDrag.removeStaleCopies() }
        let days = AppSettings.shared.retentionDays
        guard days > 0 else { return }
        let cutoff = Date(timeIntervalSinceNow: -Double(days) * 86_400)
        // The cached list makes the hourly check free when nothing has expired.
        CaptureIndex.shared.load { result in
            guard AppSettings.shared.retentionDays == days,
                  let entries = try? result.get(), entries.contains(where: { $0.createdAt < cutoff }) else { return }
            CaptureWork.run(pixels: 0, title: L("Loading…"), background: true,
                            { CaptureStore.shared.applyRetention(days: days) }, done: { _ in })
        }
    }

    private static var isAutomatedRun: Bool {
        #if DEBUG
        return CommandLine.arguments.contains("--runtime-e2e-output") || CommandLine.arguments.contains("--diagnostics-output")
        #else
        return false
        #endif
    }

    /// Recorders finalize their files and outstanding exports and saves finish before NeatShot quits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ProjectEditorController.reviewUnsavedChangesBeforeQuit() else { return .terminateCancel }
        quitPreparation.prepare { NSApp.reply(toApplicationShouldTerminate: $0) }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if AppWindows.shared.reopen() { return true }
        if AppSettings.shared.onboardingCompleted { MainWindowController.shared.show() } else { OnboardingWindowController.shared.show() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { Observability.shared.stop() }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard didFinishLaunching else { pendingURLs += urls; return }
        handleOpened(urls)
    }

    private func handleOpened(_ urls: [URL]) {
        for url in OpenImage.openImages(in: urls) {
            guard url.isFileURL else { AppActions.handle(url); continue }
            if url.pathExtension.lowercased() == AppearancePreset.fileExtension { AppearancePreset.open(url); continue }
            // A guide opened with `open -a NeatShot` goes to the guide editor; everything else must be a project.
            if url.pathExtension.lowercased() == "enshotguide" {
                do {
                    // A FIFO or device with that name would block reading forever.
                    guard try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                        throw CaptureError.invalidProject
                    }
                    TutorialEditorWindow.open(try TutorialEditorWindow.guideForOpening(url))
                } catch { CaptureUI.show(error) }
            } else {
                CaptureActions.importProject(url)
            }
        }
    }

    private func showShortcutConflicts() {
        let names = HotKeyManager.shared.unavailable.sorted { $0.rawValue < $1.rawValue }
            .map { action in "\(action.title) \(HotKeyManager.shared.shortcut(for: action)?.displayString ?? "")" }
        NoticeCenter.shared.show(Notice(style: .warning, title: L("Some shortcuts are in use by another app"),
            message: L("These shortcuts weren't registered: %@. Choose different keys in Settings.", names.joined(separator: L(", "))),
            actions: [NoticeAction(title: L("Later"), handler: {}),
                      NoticeAction(title: L("Change Shortcuts"), isPrimary: true, handler: { SettingsWindowController.shared.show(.shortcuts) })],
            key: "shortcuts.conflict"))
    }

    @objc private func checkForUpdates() { AppUpdater.shared.checkForUpdates() }

    private func setupApplicationMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("About NeatShot"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        if AppUpdater.shared.isAvailable {
            let update = NSMenuItem(title: L("Check for Updates…"), action: #selector(checkForUpdates), keyEquivalent: "")
            update.target = self
            appMenu.addItem(update)
        }
        appMenu.addItem(Community.menuItem())
        appMenu.addItem(.separator())
        let settings = NSMenuItem(title: L("Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        let capture = NSMenuItem(title: L("Capture Area"), action: #selector(captureArea), keyEquivalent: "")
        capture.target = self
        appMenu.addItem(capture)
        appMenu.addItem(OpenImage.menuItem(keyEquivalent: "o"))
        appMenu.addItem(OpenImage.clipboardMenuItem())
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Hide Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: L("Quit NeatShot"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        // Standard editing commands for text fields, the OCR view and the editors.
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: L("Edit"))
        editMenu.addItem(withTitle: L("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: L("Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L("Find…"), action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: "f").tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
        editMenuItem.submenu = editMenu

        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: L("Window"))
        windowMenu.addItem(withTitle: L("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: L("Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func openSettings() { SettingsWindowController.shared.show(.general) }
    @objc private func captureArea() { AppActions.perform(.captureArea) }
}

// An AI assistant launched the MCP server, or the command line runs: relay to the app without starting its interface
// here (see ProcessMode).
#if DEBUG
if ObservabilityAcceptance.runIfRequested() { exit(0) }
#endif
// NeatShotKit reaches telemetry, sharing, the main window and Soniox through these, also in the MCP helper and the CLI.
HostHooks.install()
if let status = ProcessMode.runIfRequested(CommandLine.arguments) { exit(status) }

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
