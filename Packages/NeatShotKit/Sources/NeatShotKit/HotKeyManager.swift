import Cocoa
import Carbon
import ServiceManagement

// MARK: - Registration

extension Notification.Name {
    static let shortcutsChanged = Notification.Name("ENShot.ShortcutsChanged")
}

/// Registers one Carbon hot key per action and reports keys the system refused.
final class HotKeyManager {
    static let shared = HotKeyManager()
    private static let signature = OSType(0x57435354) // 'WCST'
    private static let legacyPresetKey = "ENShot.ShortcutPreset"

    var onAction: ((AppAction) -> Void)?
    private var refs: [AppAction: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private(set) var unavailable: Set<AppAction> = []
    private(set) var isSuspended = false
    private let settings: AppSettings

    init(settings: AppSettings = .shared) {
        self.settings = settings
        migrateLegacyPreset()
    }

    func shortcut(for action: AppAction) -> KeyCombo? { settings.shortcut(for: action) }

    /// The action already using `combo`, if any.
    func action(using combo: KeyCombo, except: AppAction? = nil) -> AppAction? {
        AppAction.allCases.first { $0 != except && shortcut(for: $0) == combo }
    }

    /// Assigns a shortcut. A combination used by another action moves to this one.
    func setShortcut(_ combo: KeyCombo?, for action: AppAction) {
        if let combo, let other = self.action(using: combo, except: action) { settings.setShortcut(nil, for: other) }
        settings.setShortcut(combo, for: action)
        registerAll()
    }

    func resetToDefaults() {
        settings.resetShortcuts()
        registerAll()
    }

    /// While recording a new shortcut, keys must reach the recorder instead of firing actions.
    func suspend() { isSuspended = true; unregisterAll() }
    func resume() { isSuspended = false; registerAll() }

    func registerAll() {
        unregisterAll()
        guard !isSuspended else { return }
        installHandlerIfNeeded()
        unavailable = []
        for (index, action) in AppAction.allCases.enumerated() {
            guard let combo = shortcut(for: action) else { continue }
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, EventHotKeyID(signature: Self.signature, id: UInt32(index + 1)),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs[action] = ref } else { unavailable.insert(action) }
        }
        NotificationCenter.default.post(name: .shortcutsChanged, object: self)
    }

    func unregisterAll() {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        refs.removeAll()
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, eventRef, _ -> OSStatus in
            guard let eventRef else { return noErr }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(eventRef, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            // Another signature is a recording's own shortcut (`RecordingHotKeys`), handled by its own handler.
            guard status == noErr, hotKeyID.signature == HotKeyManager.signature else { return OSStatus(eventNotHandledErr) }
            guard AppAction.allCases.indices.contains(Int(hotKeyID.id) - 1) else { return noErr }
            let action = AppAction.allCases[Int(hotKeyID.id) - 1]
            CaptureLatency.start(at: GetEventTime(eventRef))
            DispatchQueue.main.async {
                CaptureLatency.mark("handler")
                HotKeyManager.shared.onAction?(action)
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, nil, &handler)
    }

    /// Versions before 2.0 offered six fixed presets for the area shortcut. Anything else stored there is dropped.
    private func migrateLegacyPreset() {
        let defaults = settings.defaults
        guard let stored = defaults.object(forKey: Self.legacyPresetKey) else { return }
        defer { defaults.removeObject(forKey: Self.legacyPresetKey) }
        guard let raw = stored as? String else { return }
        let presets: [String: KeyCombo] = [
            "opt_z": KeyCombo(kVK_ANSI_Z, [.option]), "opt_a": KeyCombo(kVK_ANSI_A, [.option]),
            "ctrl_cmd_a": KeyCombo(kVK_ANSI_A, [.control, .command]), "shift_cmd_a": KeyCombo(kVK_ANSI_A, [.shift, .command]),
            "shift_cmd_x": KeyCombo(kVK_ANSI_X, [.shift, .command]), "opt_s": KeyCombo(kVK_ANSI_S, [.option])
        ]
        if let combo = presets[raw], combo != AppAction.captureArea.defaultShortcut {
            // Runs inside `HotKeyManager.shared`'s initializer: a settings notification here would make observers read
            // `shared` again and trap on the re-entrant initialization (a launch crash for users of the old preset).
            if let other = action(using: combo, except: .captureArea) { settings.setShortcut(nil, for: other, notifies: false) }
            settings.setShortcut(combo, for: .captureArea, notifies: false)
        }
    }
}

// MARK: - Launch At Login

final class LaunchAtLoginManager {
    static let shared = LaunchAtLoginManager()

    private let label = "com.lionheart.enshort"
    private let initDefaultsKey = "ENShot.LaunchAtLoginInitialized"
    var onStateChanged: ((Bool) -> Void)?

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    var isEnabled: Bool { FileManager.default.fileExists(atPath: launchAgentURL.path) }

    /// Enabled by default on first run; keeps the agent pointing at the current app with `--autostart`.
    func setupOnLaunch() {
        #if DEBUG
        // Never enable login startup just because a Debug/test build was launched.
        if isEnabled { setEnabled(true) }
        #else
        if !UserDefaults.standard.bool(forKey: initDefaultsKey) {
            UserDefaults.standard.set(true, forKey: initDefaultsKey)
            setEnabled(true)
        } else if isEnabled {
            setEnabled(true)
        }
        #endif
    }

    func setEnabled(_ enabled: Bool) {
        let fm = FileManager.default
        try? fm.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if enabled {
            let installed = "/Applications/NeatShot.app/Contents/MacOS/NeatShot"
            let executable = fm.fileExists(atPath: installed) ? installed : (Bundle.main.executablePath ?? installed)
            let plist: [String: Any] = ["Label": label, "ProgramArguments": [executable, "--autostart"], "RunAtLoad": true, "ProcessType": "Interactive"]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: launchAgentURL, options: .atomic)
            }
        } else {
            try? fm.removeItem(at: launchAgentURL)
            if #available(macOS 13.0, *) { try? SMAppService.mainApp.unregister() }
        }
        onStateChanged?(isEnabled)
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    func toggle() { setEnabled(!isEnabled) }
}
