import Cocoa
#if canImport(Sparkle)
import Sparkle
#endif

extension Notification.Name {
    /// Updates became available, a check started or finished, or an automatic setting changed (also from Sparkle's own prompt).
    static let updaterStateChanged = Notification.Name("ENShot.UpdaterStateChanged")
}

/// Sparkle 2 updates. Only Release builds link Sparkle.framework and carry `SUFeedURL`;
/// Debug and test builds compile this without Sparkle, where updates are unavailable and the controls are disabled.
final class AppUpdater: NSObject {
    static let shared = AppUpdater()

    #if canImport(Sparkle)
    private var controller: SPUStandardUpdaterController?
    private var updater: SPUUpdater? { controller?.updater }
    #endif
    private var observations: [NSKeyValueObservation] = []

    #if DEBUG
    /// What tests see instead of Sparkle, which test builds don't link. Changing it posts `.updaterStateChanged`.
    struct StubState {
        var isAvailable = true
        var canCheckForUpdates = true
        var automaticallyChecksForUpdates = true
        var automaticallyDownloadsUpdates = false
    }
    var stubForTesting: StubState? { didSet { stateChanged() } }
    #endif

    private func stateChanged() {
        let post = { NotificationCenter.default.post(name: .updaterStateChanged, object: self) }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }

    /// Starts scheduled checks. Without a feed URL (a local build) Sparkle isn't started at all.
    func start() {
        #if canImport(Sparkle)
        guard controller == nil, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") is String else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
        if let updater {
            // Sparkle changes these itself: a check starts or ends, or its first-launch prompt turns automatic checks on.
            observations = [
                updater.observe(\.canCheckForUpdates) { [weak self] _, _ in self?.stateChanged() },
                updater.observe(\.automaticallyChecksForUpdates) { [weak self] _, _ in self?.stateChanged() },
                updater.observe(\.automaticallyDownloadsUpdates) { [weak self] _, _ in self?.stateChanged() }
            ]
        }
        stateChanged()
        #endif
    }

    var isAvailable: Bool {
        #if DEBUG
        if let stub = stubForTesting { return stub.isAvailable }
        #endif
        #if canImport(Sparkle)
        return controller != nil
        #else
        return false
        #endif
    }

    /// False while a check or an install is already in progress.
    var canCheckForUpdates: Bool {
        #if DEBUG
        if let stub = stubForTesting { return stub.canCheckForUpdates }
        #endif
        #if canImport(Sparkle)
        return updater?.canCheckForUpdates ?? false
        #else
        return false
        #endif
    }

    func checkForUpdates() {
        #if canImport(Sparkle)
        // A menu bar app is not active when its menu is used: bring Sparkle's window to the front.
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
        #endif
    }

    var automaticallyChecksForUpdates: Bool {
        get {
            #if DEBUG
            if let stub = stubForTesting { return stub.automaticallyChecksForUpdates }
            #endif
            #if canImport(Sparkle)
            return updater?.automaticallyChecksForUpdates ?? false
            #else
            return false
            #endif
        }
        set {
            #if DEBUG
            if stubForTesting != nil { stubForTesting?.automaticallyChecksForUpdates = newValue; return }
            #endif
            #if canImport(Sparkle)
            updater?.automaticallyChecksForUpdates = newValue
            #endif
        }
    }

    var automaticallyDownloadsUpdates: Bool {
        get {
            #if DEBUG
            if let stub = stubForTesting { return stub.automaticallyDownloadsUpdates }
            #endif
            #if canImport(Sparkle)
            return updater?.automaticallyDownloadsUpdates ?? false
            #else
            return false
            #endif
        }
        set {
            #if DEBUG
            if stubForTesting != nil { stubForTesting?.automaticallyDownloadsUpdates = newValue; return }
            #endif
            #if canImport(Sparkle)
            updater?.automaticallyDownloadsUpdates = newValue
            #endif
        }
    }
}

#if canImport(Sparkle)
extension AppUpdater: SPUStandardUserDriverDelegate {
    // NeatShot has no Dock icon, so a scheduled update alert would otherwise open behind the frontmost app.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        true
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if handleShowingUpdate { NSApp.activate(ignoringOtherApps: true) }
    }
}
#endif
