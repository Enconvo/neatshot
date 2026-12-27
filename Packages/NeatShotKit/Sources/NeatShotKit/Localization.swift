import Foundation

/// Localized UI text. The English source string is the key, so untranslated
/// text still reads correctly. Always pass a string literal as the key, and use
/// `%@` / `%d` arguments instead of interpolation, so `scripts/l10n.py` can
/// extract every key and verify each translation.
func L(_ key: String, _ arguments: CVarArg...) -> String {
    let format = L10n.string(key)
    return arguments.isEmpty ? format : String(format: format, locale: Locale.current, arguments: arguments)
}

enum L10n {
    /// Languages with complete translations, in the order shown in Settings.
    static let supported: [(code: String, name: String)] = [
        ("en", "English"), ("zh-Hans", "简体中文"), ("zh-Hant", "繁體中文"), ("ja", "日本語")
    ]

    /// The app reads its own bundle. Tests point this at `Resources/Localization`
    /// or at a single `.lproj` directory to check one language.
    static var bundle: Bundle = {
        #if SWIFT_PACKAGE
        // Inside a host app (Enconvo builds the package): NeatShot's strings come with the package, in all 12 of the
        // host's languages.
        return packageBundle ?? .main
        #else
        return .main
        #endif
    }()

    /// The package's resource bundle, looked up where Xcode and SwiftPM put it, without `Bundle.module`, which stops
    /// the app when the bundle is missing. nil when it isn't there (NeatShot's own build has none).
    static var packageBundle: Bundle? {
        let name = "NeatShotKit_NeatShotKit.bundle"
        let own = Bundle(for: BundleToken.self)
        let places = [Bundle.main.resourceURL, Bundle.main.bundleURL, own.resourceURL, own.bundleURL,
                      own.bundleURL.deletingLastPathComponent(), Bundle.main.bundleURL.deletingLastPathComponent()]
        for place in places {
            if let url = place?.appendingPathComponent(name), let bundle = Bundle(url: url) { return bundle }
        }
        return nil
    }

    private final class BundleToken {}

    /// A key can end in a context, as in "Off [countdown]": a label of its own where a language words it differently.
    /// English (the key itself) shows it without the context.
    static func string(_ key: String) -> String {
        let value = EmbeddedCapture.hostText(key) ?? bundle.localizedString(forKey: key, value: key, table: nil)
        guard value.hasSuffix("]"), let context = value.range(of: " [", options: .backwards) else { return value }
        return String(value[..<context.lowerBound])
    }

    /// The language the interface is currently shown in.
    static var currentCode: String {
        // A single `.lproj` directory (as tests use) is named after its language.
        if bundle.bundleURL.pathExtension == "lproj" { return bundle.bundleURL.deletingPathExtension().lastPathComponent }
        return bundle.preferredLocalizations.first ?? "en"
    }

    private static let overrideKey = "AppleLanguages"

    /// `nil` follows the system language order.
    static var overrideCode: String? {
        guard UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[overrideKey] != nil,
              let first = UserDefaults.standard.stringArray(forKey: overrideKey)?.first else { return nil }
        return supported.first(where: { first.hasPrefix($0.code) })?.code
    }

    /// Takes effect the next time the app starts.
    static func setOverride(_ code: String?) {
        if let code { UserDefaults.standard.set([code], forKey: overrideKey) }
        else { UserDefaults.standard.removeObject(forKey: overrideKey) }
    }

    /// What text is read in unless a language is picked in the Recognized Text window: every language Vision reads,
    /// the user's first, told apart from the text (Capture Text, History search, the smart highlighter, MCP). With
    /// detection, an English Mac reads Chinese and Japanese too, as fast as before.
    static var recognitionLanguages: RecognitionLanguages { .automatic() }
}
