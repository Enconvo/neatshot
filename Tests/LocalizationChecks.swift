import Cocoa

/// Every language loads, and the main screens are rendered in each one for layout review.
func runLocalizationChecks() throws {
    let suite = "ENShotTests-l10n-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    let hotKeys = HotKeyManager(settings: settings)
    let store = TestEnv.store("l10n")
    try store.save(try TestEnv.document(title: "Release notes"))
    let expected = ["en": "Settings", "zh-Hans": "设置", "zh-Hant": "設定", "ja": "設定"]
    for (code, settingsTitle) in expected.sorted(by: { $0.key < $1.key }) {
        try withLanguage(code) {
            check(L("Settings") == settingsTitle, "\(code): interface text is translated")
            check(L("%d steps", 3).contains("3"), "\(code): format arguments survive translation")
            check(L10n.currentCode == code, "\(code): dates and numbers follow the interface language")
            // Translations may reorder arguments with %2$@; every argument still appears exactly once.
            let reordered = L("%@-click the %@ in %@", "⌘", "Button", "Safari")
            check(["⌘", "Button", "Safari"].allSatisfy { reordered.components(separatedBy: $0).count == 2 } && !reordered.contains("%"),
                  "\(code): reordered format arguments are filled in")
            guard code != "en" else { return }
            let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys,
                                            tutorialsDirectory: TestEnv.temporary.appendingPathComponent("l10n-guides", isDirectory: true))
            waitForHistory(main.index)
            try snapshot(main, name: "l10n-\(code)-home")
            let settingsUI = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
            settingsUI.select(.capture)
            try snapshot(settingsUI, name: "l10n-\(code)-settings")
            let editor = ProjectEditorController(document: try store.load(store.entries()[0].id))
            try snapshot(editor, name: "l10n-\(code)-editor")
            for window in [main.window, settingsUI.window, editor.window] { window?.close() }
        }
    }
    // Strings tables must not drift from the source; scripts/l10n.py check enforces the same rule.
    let languages = ["en", "zh-Hans", "zh-Hant", "ja"]
    let tables = languages.map { code -> [String: String] in
        let url = TestEnv.projectDirectory.appendingPathComponent("Resources/Localization/\(code).lproj/Localizable.strings")
        return (NSDictionary(contentsOf: url) as? [String: String]) ?? [:]
    }
    check(tables.allSatisfy { $0.count == tables[0].count && !$0.isEmpty }, "every language has the same number of strings")
    // macOS shows these in its own prompts, in the interface language when a translation is there.
    let plistURL = TestEnv.projectDirectory.appendingPathComponent("Resources/Info.plist")
    let plist = (NSDictionary(contentsOf: plistURL) as? [String: Any]) ?? [:]
    let usage = plist.keys.filter { $0.hasSuffix("UsageDescription") }.sorted()
    for code in languages {
        let url = TestEnv.projectDirectory.appendingPathComponent("Resources/Localization/\(code).lproj/InfoPlist.strings")
        let table = (NSDictionary(contentsOf: url) as? [String: String]) ?? [:]
        let missing = usage.filter { table[$0]?.isEmpty != false }
        check(!usage.isEmpty && missing.isEmpty, "\(code): every permission prompt is translated (missing: \(missing.joined(separator: ", ")))")
    }
}
