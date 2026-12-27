import Cocoa

extension EmbeddedCapture {
    /// A host app with a Dock icon of its own decides it here: true when the first work window opens, false after the
    /// last one closes. Nil (NeatShot), the app is in the Dock only while a work window is open.
    public static var workWindowsShown: ((Bool) -> Void)?
}

/// Registers all ordinary presentation paths, including callers that use NSWindowController directly.
class WorkWindowController: NSWindowController {
    override func showWindow(_ sender: Any?) {
        AppWindows.shared.prepareToShow(window)
        super.showWindow(sender)
    }
}

/// Ordinary work windows share one Dock presence. Capture panels and quick cards never register here.
final class AppWindows {
    static let shared = AppWindows()
    private final class Entry {
        weak var window: NSWindow?
        let temporarilyHidden: Bool
        init(_ window: NSWindow, temporarilyHidden: Bool = false) {
            self.window = window; self.temporarilyHidden = temporarilyHidden
        }
        var participates: Bool { window.map { temporarilyHidden || $0.isVisible || $0.isMiniaturized } == true }
    }
    private var windows: [Entry] = []
    private var observers: [NSObjectProtocol] = []
    private let center: NotificationCenter
    private let apply: (NSApplication.ActivationPolicy) -> Void
    private var regular = false

    init(center: NotificationCenter = .default,
         apply: @escaping (NSApplication.ActivationPolicy) -> Void = { policy in
             if let host = EmbeddedCapture.workWindowsShown { host(policy == .regular) } else { NSApp.setActivationPolicy(policy) }
         }) {
        self.center = center
        self.apply = apply
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let window = note.object as? NSWindow,
                  self.windows.contains(where: { $0.window === window }) else { return }
            self.windows.removeAll { $0.window == nil || $0.window === window }
            self.windows.append(Entry(window))
        })
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            self?.forget(window)
        })
        observers.append(center.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        })
    }

    deinit { observers.forEach(center.removeObserver) }

    /// Call just before ordering a normal window on screen; changing policy here never activates the app.
    func prepareToShow(_ window: NSWindow?) {
        guard let window else { return }
        windows.removeAll { $0.window == nil || $0.window === window }
        windows.append(Entry(window))
        setRegular(true)
    }

    /// Selecting an image temporarily hides its destination editor. Keep its application policy steady: switching
    /// to accessory while the nonactivating capture panel takes focus can leave a key panel unable to receive keys.
    func prepareToHideTemporarily(_ window: NSWindow) {
        windows.removeAll { $0.window == nil || $0.window === window }
        windows.append(Entry(window, temporarilyHidden: true))
        setRegular(true)
    }

    func forget(_ window: NSWindow) {
        windows.removeAll { $0.window == nil || $0.window === window }
        refresh()
    }

    func refresh() {
        windows.removeAll { $0.window == nil }
        setRegular(windows.contains { $0.participates })
    }

    private func setRegular(_ value: Bool) {
        guard regular != value else { return }
        regular = value
        apply(value ? .regular : .accessory)
    }

    /// Dock clicks return to the most recently used work window, including one minimized into the Dock.
    var mostRecentWindow: NSWindow? {
        windows.reversed().first { $0.participates }?.window
    }

    @discardableResult
    func reopen() -> Bool {
        guard let window = mostRecentWindow else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return true
    }
}
