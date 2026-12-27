import AppKit

/// The capture history in a window of its own, for a host app (`EmbeddedCapture.Feature.history`). NeatShot shows the
/// same page in its main window.
final class HistoryWindowController: WorkWindowController, NSWindowDelegate, LibraryHost {
    static var shared: HistoryWindowController?

    let store: CaptureStore
    let index: CaptureIndex
    let settings: AppSettings
    let hotKeys: HotKeyManager
    private(set) lazy var library = LibraryViewController(main: self)

    init(store: CaptureStore = .shared, settings: AppSettings = .shared, hotKeys: HotKeyManager = .shared) {
        self.store = store
        self.index = CaptureIndex.of(store)
        self.settings = settings
        self.hotKeys = hotKeys
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = L("History")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 640, height: 480)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        window.setFrameAutosaveName("NeatShotKit.HistoryWindow")
        if window.frame.origin == .zero { window.center() }
        super.init(window: window)
        window.delegate = self
        let root = CardView(fill: MainUI.contentBackground, border: nil, radius: 0)
        window.contentView = root
        root.addSubview(library.view)
        library.view.pinEdges(to: root)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { library.detach() }

    /// Opens the history window, making it the first time.
    static func show() {
        let controller = shared ?? HistoryWindowController()
        shared = controller
        controller.library.reload()
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        // Searches and observers stop; the next open builds it again.
        library.detach()
        if Self.shared === self { Self.shared = nil }
    }
}
