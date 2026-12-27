import Cocoa
import Carbon

/// The steps of the first-run guide, in order. Saved by name, so a later version can add or reorder steps.
enum OnboardingStep: String, CaseIterable, Codable {
    case welcome, screenRecording, permissions, shortcuts, captureStyle, tryCapture, tour, done

    var title: String {
        switch self {
        case .welcome: return L("Welcome")
        case .screenRecording: return Permissions.name(.screenRecording)
        case .permissions: return L("Optional Permissions")
        case .shortcuts: return L("Shortcuts")
        case .captureStyle: return L("Capture Style")
        case .tryCapture: return L("Try It")
        case .tour: return L("Quick Tour")
        case .done: return L("All Set")
        }
    }

    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    var next: OnboardingStep? { index + 1 < Self.allCases.count ? Self.allCases[index + 1] : nil }
    var previous: OnboardingStep? { index > 0 ? Self.allCases[index - 1] : nil }
    /// The steps that show a switch, so they follow System Settings as it changes.
    var showsPermissions: Bool { ![.welcome, .shortcuts, .captureStyle, .tour].contains(self) }
}

extension Permission {
    /// The name the guide saves a permission under.
    var storageName: String { String(describing: self) }
}

/// How far the guide got. Turning on Screen Recording (and Input Monitoring) makes macOS quit and reopen NeatShot,
/// as Restart NeatShot does: the guide then opens again at the saved step. Shortcuts and the after-capture choices are
/// settings, saved the moment they change; this keeps what only the guide knows.
struct OnboardingProgress: Codable, Equatable {
    var step: OnboardingStep = .welcome
    /// Permissions asked for in the guide.
    var requested: Set<String> = []
    /// Permissions that were on when this was saved. One that is on now but not then was turned on while NeatShot was closed.
    var granted: Set<String> = []
    /// The user went on without Screen Recording.
    var skippedScreenRecording = false
    /// A capture was taken on the Try It step.
    var captured = false

    static let defaultsKey = "ENShot.OnboardingProgress"

    init() {}

    /// A field missing or of another type (another version, `defaults write`) reads as its default, a step this
    /// version doesn't have as the first one.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        step = (try? container.decodeIfPresent(OnboardingStep.self, forKey: .step)) ?? .welcome
        requested = (try? container.decodeIfPresent(Set<String>.self, forKey: .requested)) ?? []
        granted = (try? container.decodeIfPresent(Set<String>.self, forKey: .granted)) ?? []
        skippedScreenRecording = (try? container.decodeIfPresent(Bool.self, forKey: .skippedScreenRecording)) ?? false
        captured = (try? container.decodeIfPresent(Bool.self, forKey: .captured)) ?? false
    }

    static func load(from defaults: UserDefaults) -> OnboardingProgress? {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(OnboardingProgress.self, from: $0) }
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    static func clear(in defaults: UserDefaults) { defaults.removeObject(forKey: defaultsKey) }
}

/// A screenshot shortcut of macOS (System Settings › Keyboard › Keyboard Shortcuts › Screenshots). While one is on,
/// macOS takes its keys before NeatShot sees them, and only the user can turn it off.
struct SystemScreenshotShortcut: Equatable {
    /// Its number among the shortcuts macOS keeps for itself.
    let id: Int
    let combo: KeyCombo
    let isEnabled: Bool

    /// ⌘⇧3, ⌃⌘⇧3, ⌘⇧4, ⌃⌘⇧4 and ⌘⇧5, as macOS ships them.
    static let defaults: [(id: Int, combo: KeyCombo)] = [
        (28, KeyCombo(kVK_ANSI_3, [.command, .shift])), (29, KeyCombo(kVK_ANSI_3, [.command, .shift, .control])),
        (30, KeyCombo(kVK_ANSI_4, [.command, .shift])), (31, KeyCombo(kVK_ANSI_4, [.command, .shift, .control])),
        (184, KeyCombo(kVK_ANSI_5, [.command, .shift]))
    ]
    /// The ones people know, shown on the Shortcuts step; the copy-to-clipboard variants are only checked.
    static let shownIDs: [Int] = [28, 30, 184]

    /// Reads the `AppleSymbolicHotKeys` of `com.apple.symbolichotkeys`. A shortcut the user never changed isn't listed
    /// there: it keeps its default keys and is on. Entries of an unexpected shape read the same way.
    static func read(_ hotKeys: [String: Any]?) -> [SystemScreenshotShortcut] {
        defaults.map { shipped in
            let id = shipped.id
            guard let entry = hotKeys?[String(id)] as? [String: Any] else { return SystemScreenshotShortcut(id: id, combo: shipped.combo, isEnabled: true) }
            var keys = shipped.combo
            // The character, the virtual key code and NSEvent's modifier flags; 65535 is "no key".
            if let parameters = (entry["value"] as? [String: Any])?["parameters"] as? [NSNumber], parameters.count == 3,
               parameters[1].intValue != 0xFFFF, (0...Int(UInt16.max)).contains(parameters[1].intValue) {
                let flags = NSEvent.ModifierFlags(rawValue: UInt(truncatingIfNeeded: parameters[2].int64Value))
                let custom = KeyCombo(parameters[1].intValue, flags)
                if custom.isValid { keys = custom }
            }
            return SystemScreenshotShortcut(id: id, combo: keys, isEnabled: (entry["enabled"] as? NSNumber)?.boolValue ?? true)
        }
    }

    static func current() -> [SystemScreenshotShortcut] {
        let domain = "com.apple.symbolichotkeys" as CFString
        // System Settings writes them while NeatShot runs; the cached copy would miss the change.
        CFPreferencesAppSynchronize(domain)
        return read(CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? [String: Any])
    }

    /// System Settings › Keyboard, which holds Keyboard Shortcuts… › Screenshots.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!

    /// The warning for a NeatShot shortcut that a macOS screenshot shortcut which is on already takes, or nil.
    static func clash(_ combo: KeyCombo?, in shortcuts: [SystemScreenshotShortcut]) -> String? {
        guard let combo, shortcuts.contains(where: { $0.isEnabled && $0.combo == combo }) else { return nil }
        return L("macOS uses %@ for its own screenshots, so it may not reach NeatShot. Turn it off in Keyboard Settings, or choose other keys.",
                 combo.displayString)
    }

    /// The row showing whether the macOS screenshot shortcuts are on, with Open Keyboard Settings, as the guide and
    /// Settings › Shortcuts show it. Identifiers start with `prefix`. `buttonBelow` puts the button under the text, so
    /// the row fits a column of Settings as narrow as `SettingsGrid.minColumnWidth`.
    static func overview(_ shortcuts: [SystemScreenshotShortcut], prefix: String, buttonBelow: Bool = false,
                         openKeyboardSettings: @escaping () -> Void) -> NSView {
        let shown = shortcuts.filter { shownIDs.contains($0.id) }
        let anyOn = shortcuts.contains { $0.isEnabled }
        let keys = shown.map { shortcut -> NSView in
            let key = KeyCapView(shortcut.combo.displayString, large: true)
            key.alphaValue = shortcut.isEnabled ? 1 : 0.45
            key.setAccessibilityLabel(shortcut.combo.displayString + ", " + (shortcut.isEnabled ? L("On") : L("Off")))
            return key
        }
        let macStatus = Chip(anyOn ? L("On in macOS") : L("Off in macOS"), kind: anyOn ? .neutral : .success, size: 11)
        let explanation = makeLabel(anyOn
            ? L("macOS keeps these for its own screenshot tool. To use one for NeatShot, turn it off in Keyboard › Keyboard Shortcuts… › Screenshots, then choose it here.")
            : L("The macOS screenshot shortcuts are off, so NeatShot can use their keys."), size: 12, color: Theme.mutedText, lines: 0)
        explanation.identifier = NSUserInterfaceItemIdentifier(prefix + ".systemShortcuts.text")
        let openKeyboard = SettingsUI.button(L("Open Keyboard Settings"), identifier: prefix + ".keyboardSettings", openKeyboardSettings)
        let status = NSStackView.horizontal(keys + [macStatus, Spacer()] + (buttonBelow ? [] : [openKeyboard]), spacing: 8)
        let row = NSStackView.vertical([status, explanation] + (buttonBelow ? [openKeyboard] : []), spacing: 10)
        for view in [status, explanation] { view.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true }
        return SettingsUI.padded(row, identifier: prefix + ".systemShortcuts", vertical: 12)
    }
}

/// What the guide reads from and asks of macOS. Tests pass their own, so no prompt, System Settings window or relaunch
/// comes up, and the switches can be in any state.
struct OnboardingSystem {
    var isGranted: (Permission) -> Bool
    /// Reads the switches again for the rest of the app; posts `.permissionsChanged` when one changed.
    var refresh: () -> Void
    /// Whether macOS would still show its prompt. Known for the microphone and camera; nil for the others, whose
    /// prompt macOS shows once per app without saying whether it did.
    var canAsk: (Permission) -> Bool?
    /// Brings up the system prompt; `open` shows System Settings.
    var request: (Permission) -> Void
    var open: (URL) -> Void
    var relaunch: () -> Void
    var captureArea: () -> Void
    var screenshotShortcuts: () -> [SystemScreenshotShortcut]
    /// macOS 15 renamed the Screen Recording switch Screen & System Audio Recording.
    var isMacOS15OrLater: () -> Bool
    /// Calls back with whether the prompt `request` just asked for appeared (nil when that can't be told).
    var promptShown: (@escaping (Bool?) -> Void) -> Void = PermissionPrompt.watchForPrompt

    static let live = OnboardingSystem(
        isGranted: Permissions.isGranted,
        refresh: Permissions.refresh,
        canAsk: { $0 == .microphone || $0 == .camera ? Permissions.canAsk($0) : nil },
        request: { _ = Permissions.request($0) },
        open: { NSWorkspace.shared.open($0) },
        relaunch: { NeatShotHost.relaunch() },
        captureArea: { NeatShotHost.perform(.captureArea) },
        screenshotShortcuts: { SystemScreenshotShortcut.current() },
        isMacOS15OrLater: {
            if #available(macOS 15, *) { return true }
            return false
        })
}

/// What a permission button does, in the guide and wherever `PermissionPrompt` asks. The system prompt has an Open
/// System Settings button of its own and lists NeatShot under the switch, so System Settings doesn't open beside it.
enum OnboardingPermissionAction: Equatable {
    /// Brings up the system prompt.
    case ask
    /// Opens the switch in System Settings.
    case openSettings

    /// `canAsk` as `OnboardingSystem` reads it. Where macOS doesn't say, the guide asks the first time and opens System
    /// Settings after that. If another part of NeatShot asked first, that first click brings up nothing.
    static func choose(granted: Bool, canAsk: Bool?, askedBefore: Bool) -> Self {
        if granted { return .openSettings }
        if let canAsk { return canAsk ? .ask : .openSettings }
        return askedBefore ? .openSettings : .ask
    }
}

/// The permissions whose system prompt NeatShot brought up, from the guide or `PermissionPrompt`. Kept after the guide
/// is finished: Settings › General can show it again, and macOS doesn't prompt a second time.
enum OnboardingPrompts {
    static let defaultsKey = "ENShot.OnboardingPrompted"

    static func asked(in defaults: UserDefaults) -> Set<String> { Set(defaults.stringArray(forKey: defaultsKey) ?? []) }

    static func record(_ permission: Permission, in defaults: UserDefaults) {
        defaults.set(asked(in: defaults).union([permission.storageName]).sorted(), forKey: defaultsKey)
    }
}
