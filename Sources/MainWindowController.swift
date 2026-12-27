import Cocoa

/// The main window: sidebar navigation between Home, History, Tutorials and Pins.
final class MainWindowController: WorkWindowController, NSWindowDelegate {
    static let shared = MainWindowController(initialPage: nil)

    let store: CaptureStore
    /// Cached history metadata; pages observe `.captureIndexChanged` instead of the store.
    let index: CaptureIndex
    let settings: AppSettings
    let hotKeys: HotKeyManager
    let tutorialsDirectory: URL
    private(set) var page: MainPage = .home
    private(set) lazy var home = loaded(HomeViewController(main: self))
    private(set) lazy var library = loaded(LibraryViewController(main: self))
    private(set) lazy var tutorials = loaded(TutorialsViewController(main: self))
    private(set) lazy var pins = loaded(PinsViewController(main: self))
    /// The pages made so far. A page can outlive this controller (AppKit autoreleases view controllers it hands
    /// out, e.g. as a view's next responder); its `unowned` reference back must not be used then.
    private var loadedPages: [MainPageRefreshable] = []
    private let sidebar = MainSidebarView()
    private let container = NSView()
    private var current: NSViewController?
    private var observers: [NSObjectProtocol] = []
    /// The guide list, read once until a guide changes or NeatShot comes back to the front (a guide may have been
    /// removed in Finder meanwhile). Home and Guides show it on every visit; a few hundred sidecars take tens of ms.
    private var cachedTutorials: [TutorialSummary]?
    var tutorialSummaries: [TutorialSummary] {
        if let cachedTutorials { return cachedTutorials }
        let summaries = TutorialLibrary.summaries(in: tutorialsDirectory)
        cachedTutorials = summaries
        return summaries
    }
    /// Called before a page reloads for `.tutorialChanged`, whichever observer runs first.
    func forgetTutorialSummaries() { cachedTutorials = nil }

    init(store: CaptureStore = .shared, settings: AppSettings = .shared, hotKeys: HotKeyManager = .shared,
         tutorialsDirectory: URL = TutorialDocument.directory, initialPage: MainPage? = .home) {
        self.store = store
        self.index = CaptureIndex.of(store)
        self.settings = settings
        self.hotKeys = hotKeys
        self.tutorialsDirectory = tutorialsDirectory
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "NeatShot"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 860, height: 580)
        window.isReleasedWhenClosed = false
        // Pages are swapped in and out; Tab must reach the controls of the page that is showing.
        window.autorecalculatesKeyViewLoop = true
        window.setFrameAutosaveName("ENShot.MainWindow")
        if window.frame.origin == .zero { window.center() }
        super.init(window: window)
        window.delegate = self
        buildLayout(in: window)
        sidebar.onSelect = { [weak self] page in self?.select(page) }
        sidebar.onSettings = { SettingsWindowController.shared.show(.general) }
        sidebar.onPermissions = { SettingsWindowController.shared.show(.permissions) }
        // The card says why; then the system prompt the first time, System Settings after that.
        sidebar.settings = settings
        sidebar.onAllowAccess = { [weak self] in
            guard let self else { return }
            PermissionPrompt.ask(.screenRecording, settings: self.settings)
            self.refreshSidebar()
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .captureIndexChanged, object: index, queue: .main) { [weak self] _ in self?.refreshSidebar() })
        observers.append(center.addObserver(forName: .tutorialChanged, object: nil, queue: .main) { [weak self] _ in
            self?.forgetTutorialSummaries()
            self?.refreshSidebar()
        })
        // Settings change on every keystroke in some fields; the sidebar only reads cached values.
        for name in [Notification.Name.pinsChanged, .permissionsChanged, .settingsChanged] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refreshSidebar() })
        }
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.forgetTutorialSummaries()
            Permissions.refresh()
        })
        if let initialPage { select(initialPage) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        loadedPages.forEach { $0.detach() }
    }

    private func loaded<Page: MainPageRefreshable>(_ page: Page) -> Page {
        loadedPages.append(page)
        return page
    }

    private func buildLayout(in window: NSWindow) {
        let root = CardView(fill: MainUI.contentBackground, border: nil, radius: 0)
        window.contentView = root
        let divider = CardView(fill: Theme.surfaceLine, border: nil, radius: 0)
        container.translatesAutoresizingMaskIntoConstraints = false
        for view in [sidebar, divider, container] as [NSView] { root.addSubview(view) }
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: MainSidebarView.width),
            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            container.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.topAnchor.constraint(equalTo: root.topAnchor),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
    }

    /// Closing hides the window; NeatShot keeps running in the menu bar.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        AppWindows.shared.refresh()
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) { Permissions.refresh() }

    /// Edit ▸ Find… (⌘F) moves to the search field of Home or History, also when nothing on the page has focus.
    override func performTextFinderAction(_ sender: Any?) {
        switch page {
        case .home: home.performTextFinderAction(sender)
        case .library: library.performTextFinderAction(sender)
        default: super.performTextFinderAction(sender)
        }
    }

    func show(_ page: MainPage = .home) {
        select(page)
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Opens History with a search already typed.
    func showLibrary(query: String) {
        show(.library)
        library.setQuery(query)
        window?.makeFirstResponder(library.searchField)
    }

    /// Switches pages without bringing the window forward.
    func select(_ page: MainPage) {
        self.page = page
        let controller: NSViewController
        switch page {
        case .home: controller = home
        case .library: controller = library
        case .tutorials: controller = tutorials
        case .pins: controller = pins
        }
        if current !== controller {
            current?.view.removeFromSuperview()
            container.addSubview(controller.view)
            controller.view.pinEdges(to: container)
            current = controller
        }
        (controller as? MainPageRefreshable)?.reload()
        refreshSidebar()
        // Reused controls don't mark AppKit's key loop dirty when their page is reattached.
        window?.recalculateKeyViewLoop()
    }

    func refreshSidebar() {
        sidebar.update(page: page, captures: index.entries().count, tutorials: tutorialSummaries.count, pins: PinManager.shared.controllers.count)
    }
}

extension MainPage {
    var title: String {
        switch self {
        case .home: return L("Home")
        case .library: return L("History")
        case .tutorials: return L("Tutorials")
        case .pins: return L("Pins on Screen")
        }
    }

    var symbolName: String {
        switch self {
        case .home: return "house"
        case .library: return "photo.on.rectangle"
        case .tutorials: return "book"
        case .pins: return "pin"
        }
    }

    var identifier: String {
        switch self {
        case .home: return "main.sidebar.home"
        case .library: return "main.sidebar.history"
        case .tutorials: return "main.sidebar.tutorials"
        case .pins: return "main.sidebar.pins"
        }
    }
}

// MARK: - Sidebar

final class MainSidebarView: NSView {
    /// The sidebar's width; pages start past it and its 1 pt divider.
    static let width: CGFloat = 240
    var onSelect: ((MainPage) -> Void)?
    var onSettings: (() -> Void)?
    var onPermissions: (() -> Void)?
    var onAllowAccess: (() -> Void)?
    /// Where the permission card reads whether the system prompt was shown.
    var settings: AppSettings {
        get { permissionBox.settings }
        set { permissionBox.settings = newValue; permissionBox.update() }
    }
    private var rows: [MainPage: MainUI.NavRow] = [:]
    private let permissionBox = MainUI.PermissionSummary()

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        // The app's icon, name and version under the window buttons.
        let appIcon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        appIcon.imageScaling = .scaleProportionallyUpOrDown
        appIcon.size(width: 30, height: 30)
        appIcon.setAccessibilityElement(false)
        let name = makeLabel("NeatShot", size: 15, weight: .semibold)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let versionLabel = makeLabel(version.map { L("Version %@", $0) } ?? "", size: 11.5, color: Theme.mutedText)
        versionLabel.isHidden = version == nil
        let brand = NSStackView.horizontal([appIcon, NSStackView.vertical([name, versionLabel], spacing: 0)], spacing: 10)
        brand.identifier = NSUserInterfaceItemIdentifier("main.sidebar.app")
        let nav = NSStackView.vertical([], spacing: 4, alignment: .leading)
        nav.setAccessibilityElement(true)
        nav.setAccessibilityRole(.list)
        nav.setAccessibilityLabel(L("Main Navigation"))
        for page in MainPage.allCases {
            let row = MainUI.NavRow(symbol: page.symbolName, title: page.title)
            row.identifier = NSUserInterfaceItemIdentifier(page.identifier)
            row.onClick = { [weak self] in self?.onSelect?(page) }
            rows[page] = row
            nav.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: nav.widthAnchor).isActive = true
        }
        permissionBox.onClick = { [weak self] in self?.onPermissions?() }
        permissionBox.onAllow = { [weak self] in self?.onAllowAccess?() }
        let settings = MainUI.NavRow(symbol: "gearshape", title: L("Settings"))
        settings.trailingText = "⌘,"
        settings.identifier = NSUserInterfaceItemIdentifier("main.sidebar.settings")
        settings.onClick = { [weak self] in self?.onSettings?() }
        let footer = NSStackView.vertical([permissionBox, settings], spacing: 6, alignment: .leading)
        for view in [brand, nav, footer] as [NSView] { addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            // Below the window buttons, as in the design.
            brand.topAnchor.constraint(equalTo: topAnchor, constant: 50),
            brand.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            brand.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            nav.topAnchor.constraint(equalTo: brand.bottomAnchor, constant: 18),
            nav.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            nav.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            footer.topAnchor.constraint(greaterThanOrEqualTo: nav.bottomAnchor, constant: 24),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            permissionBox.widthAnchor.constraint(equalTo: footer.widthAnchor),
            settings.widthAnchor.constraint(equalTo: footer.widthAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.windowSidebar.cgColor }

    func update(page: MainPage, captures: Int, tutorials: Int, pins: Int) {
        for (rowPage, row) in rows { row.isSelected = rowPage == page }
        rows[.library]?.trailingText = captures > 0 ? "\(captures)" : nil
        rows[.tutorials]?.trailingText = tutorials > 0 ? "\(tutorials)" : nil
        rows[.pins]?.trailingText = pins > 0 ? "\(pins)" : nil
        permissionBox.update()
    }
}

extension MainWindowController: LibraryHost {}
