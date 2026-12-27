import Cocoa

/// Asks for a permission the way the first-run guide does, wherever NeatShot asks: after its own explanation (the
/// Home card, a Settings row, a notice), the macOS prompt the first time and System Settings after that, never both
/// at once. The prompt has an Open System Settings button of its own and lists NeatShot under the switch.
enum PermissionPrompt {
    /// The macOS side; tests pass a fake, so no prompt or System Settings window comes up.
    static var system: OnboardingSystem = .live
    /// How long the macOS prompt gets to take focus after it was asked for. macOS shows it once per app; asked again,
    /// it shows nothing, and System Settings opens instead once this has passed.
    static let promptWait: TimeInterval = 1.5

    /// What asking does now.
    static func action(_ permission: Permission, settings: AppSettings = .shared, system: OnboardingSystem = PermissionPrompt.system) -> OnboardingPermissionAction {
        .choose(granted: system.isGranted(permission), canAsk: system.canAsk(permission),
                askedBefore: OnboardingPrompts.asked(in: settings.defaults).contains(permission.storageName))
    }

    /// Brings up the macOS prompt or the switch in System Settings, as `action` says, and returns which.
    /// For a switch whose prompt macOS doesn't report (all but the microphone and camera), a prompt that never took
    /// focus was one macOS had shown before NeatShot kept track, so System Settings opens after `promptWait`.
    @discardableResult
    static func ask(_ permission: Permission, settings: AppSettings = .shared, system: OnboardingSystem = PermissionPrompt.system) -> OnboardingPermissionAction {
        let next = action(permission, settings: settings, system: system)
        switch next {
        case .ask:
            OnboardingPrompts.record(permission, in: settings.defaults)
            system.request(permission)
            guard system.canAsk(permission) == nil else { break }
            system.promptShown { shown in
                guard shown == false, !system.isGranted(permission), let url = Permissions.settingsURL(permission) else { return }
                system.open(url)
            }
        case .openSettings:
            if let url = Permissions.settingsURL(permission) { system.open(url) }
        }
        return next
    }

    /// Our explanation first, as a notice, for a feature that needs the switch now (scrolling capture, step
    /// recording, a recording's keystrokes or window size): Continue brings up the macOS prompt, or System Settings
    /// once only it can turn the switch on; Not Now asks nothing and leaves the feature off.
    static func explain(_ permission: Permission, title: String, message: String, notNow: String = L("Not Now"), key: String,
                        settings: AppSettings = .shared, system: OnboardingSystem = PermissionPrompt.system,
                        onNotNow: @escaping () -> Void = {}) {
        NoticeCenter.shared.show(Notice(style: .permission, title: title, message: message, actions: [
            NoticeAction(title: notNow, handler: onNotNow),
            NoticeAction(title: action(permission, settings: settings, system: system) == .ask ? L("Continue") : L("Open System Settings"),
                         isPrimary: true, handler: { ask(permission, settings: settings, system: system) })
        ], key: key))
    }

    /// Something else just brought up the prompt (a capture without Screen Recording): asking again opens System Settings.
    static func noteAsked(_ permission: Permission, settings: AppSettings = .shared) {
        OnboardingPrompts.record(permission, in: settings.defaults)
    }

    /// A button's title for asking while the switch is off: Turn On… while the prompt can still come up, Open System
    /// Settings once only System Settings can turn it on.
    static func buttonTitle(_ permission: Permission, settings: AppSettings = .shared, system: OnboardingSystem = PermissionPrompt.system) -> String {
        action(permission, settings: settings, system: system) == .ask ? L("Turn On…") : L("Open System Settings")
    }

    /// Calls back on the main thread with whether the macOS prompt appeared, judged by focus: it takes focus from
    /// NeatShot, or from the app in front, within `promptWait`. Nil when that can't be told, in tests.
    static func watchForPrompt(_ done: @escaping (Bool?) -> Void) {
        guard !Permissions.promptsDisabledForTesting else { done(nil); return }
        let center = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        var observers: [(NotificationCenter, NSObjectProtocol)] = []
        var finished = false
        func finish(_ shown: Bool) {
            guard !finished else { return }
            finished = true
            observers.forEach { $0.0.removeObserver($0.1) }
            done(shown)
        }
        observers.append((center, center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            finish(true)
        }))
        observers.append((workspace, workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.processIdentifier != ProcessInfo.processInfo.processIdentifier { finish(true) }
        }))
        DispatchQueue.main.asyncAfter(deadline: .now() + promptWait) { finish(false) }
    }
}
