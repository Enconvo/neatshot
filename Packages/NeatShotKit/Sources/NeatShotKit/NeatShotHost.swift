import Cocoa

/// What the app around NeatShotKit does for it. NeatShot sets these as it starts (`HostHooks.install()` in
/// Sources/HostHooks.swift); Enconvo sets its own. The defaults do nothing, so the kit runs in an app without
/// NeatShot Cloud, NeatShot's main window or its telemetry.
enum NeatShotHost {
    /// A capture was saved to history, for usage counts.
    static var captureCompleted: (CaptureDocument) -> Void = { _ in }
    /// An error worth reporting.
    static var reportError: (Error) -> Void = { _ in }
    /// Runs a shortcut action (Capture Area, ...).
    static var perform: (AppAction) -> Void = { _ in }
    /// Starts a capture in `mode`.
    static var capture: (CaptureMode) -> Void = { _ in }
    /// Opens Settings > Recording.
    static var showRecordingSettings: () -> Void = {}
    /// Opens the capture history.
    static var showHistory: () -> Void = {}
    /// Quits and opens the app again, after a permission it needs a restart for.
    static var relaunch: () -> Void = {}
}

/// Share links and the system share popover, which the host app provides (`Sharing` in NeatShot). Without them
/// (Enconvo) menus have no share items and nothing uploads.
enum ShareHost {
    /// Posted with the capture's ID (`captureID`) as its upload goes on.
    static let progressChanged = Notification.Name("ENShot.ShareProgressChanged")

    static var makeMenuItems: (_ items: @escaping () -> [ShareItem], _ anchor: @escaping () -> (view: NSView, rect: NSRect)?,
                               _ store: CaptureStore, _ settings: AppSettings, _ prepare: ((@escaping () -> Void) -> Void)?,
                               _ onClose: ((NSSharingService?) -> Void)?) -> [NSMenuItem] = { _, _, _, _, _, _ in [] }
    static var isLinkSharingAvailable: () -> Bool = { false }
    static var copyLinkAction: (ShareItem, CaptureStore, AppSettings) -> Void = { _, _, _ in }
    static var picker: (_ items: [ShareItem], _ rect: NSRect, _ view: NSView, _ store: CaptureStore, _ settings: AppSettings,
                        _ onClose: ((NSSharingService?) -> Void)?) -> Void = { _, _, _, _, _, onClose in onClose?(nil) }
    /// How far a capture's upload is, nil when none runs.
    static var uploadProgress: (UUID) -> Double? = { _ in nil }

    static func menuItems(for items: @escaping () -> [ShareItem], anchor: @escaping () -> (view: NSView, rect: NSRect)?,
                          store: CaptureStore = .shared, settings: AppSettings = .shared,
                          prepare: ((@escaping () -> Void) -> Void)? = nil,
                          onClose: ((NSSharingService?) -> Void)? = nil) -> [NSMenuItem] {
        makeMenuItems(items, anchor, store, settings, prepare, onClose)
    }

    static func copyLink(_ item: ShareItem, store: CaptureStore = .shared, settings: AppSettings = .shared) {
        guard isLinkSharingAvailable() else { return }
        copyLinkAction(item, store, settings)
    }

    static func showPicker(_ items: [ShareItem], relativeTo rect: NSRect, of view: NSView, store: CaptureStore = .shared,
                           settings: AppSettings = .shared, onClose: ((NSSharingService?) -> Void)? = nil) {
        picker(items, rect, view, store, settings, onClose)
    }

    static func showPicker(_ items: [ShareItem], from button: NSView, onClose: ((NSSharingService?) -> Void)? = nil) {
        showPicker(items, relativeTo: button.bounds, of: button, onClose: onClose)
    }
}

/// The click ring colors a recording offers (Settings > Recording, the video editor).
enum RecordingClickColors {
    static let all: [(hex: String, name: String)] = [
        (Theme.annotationYellow.hexString, L("Yellow")), (Theme.annotationRed.hexString, L("Red")), (Theme.annotationBlue.hexString, L("Blue"))
    ]
}
