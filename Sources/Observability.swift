import Foundation
import NeatShotTelemetry

struct ObservabilityConfiguration {
    let token: String
    let host: String
    let dsn: String

    init(token: String, host: String, dsn: String) { self.token = token; self.host = host; self.dsn = dsn }

    init?(bundle: Bundle = .main) {
        guard let url = bundle.url(forResource: "Observability", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String],
              let token = values["PostHogProjectToken"], token.hasPrefix("phc_"),
              let host = values["PostHogHost"], let hostURL = URL(string: host), hostURL.scheme == "https",
              let dsn = values["SentryDSN"], let dsnURL = URL(string: dsn), dsnURL.scheme == "https", dsnURL.user != nil else { return nil }
        self.token = token; self.host = host; self.dsn = dsn
    }
}

protocol ObservabilityBackend: AnyObject {
    func configure(analytics: Bool, diagnostics: Bool, token: String, host: String, dsn: String)
    func capture(_ event: String, properties: [String: String])
    func report(code: Int, kind: String) -> String?
    func close()
}
extension SDKClient: ObservabilityBackend {}

/// An allowlist at the app boundary: callers cannot supply names, paths, OCR text, or arbitrary event properties.
final class Observability {
    static let shared = Observability()
    enum Event: String { case appOpened = "app_opened", featureInvoked = "feature_invoked", settingsOpened = "settings_opened", captureCompleted = "capture_completed" }
    private let settings: AppSettings
    private let client: ObservabilityBackend
    private let config: ObservabilityConfiguration?
    private var observer: NSObjectProtocol?
    private var started = false
    private var reportsErrors = false
    private var collectsUsage = false

    init(settings: AppSettings = .shared, config: ObservabilityConfiguration? = ObservabilityConfiguration(),
         client: ObservabilityBackend? = nil) {
        self.settings = settings
        self.config = config
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? version
        #if DEBUG
        let environment = "development"
        #else
        let environment = "production"
        #endif
        self.client = client ?? SDKClient(environment: environment, release: "com.lionheart.enshort@\(version)+\(build)",
            cache: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("NeatShot/Diagnostics"))
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// Helpers, tests and automated acceptance never initialize the production singleton's SDKs.
    func start() {
        guard !started else { return }
        started = true
        updateConsent()
        observer = NotificationCenter.default.addObserver(forName: .settingsChanged, object: settings, queue: .main) { [weak self] _ in self?.updateConsent() }
        track(.appOpened)
    }

    private func updateConsent() {
        guard let config else { return }
        collectsUsage = settings.sendsUsageStatistics
        reportsErrors = settings.sendsCrashReports
        client.configure(analytics: collectsUsage, diagnostics: reportsErrors, token: config.token, host: config.host, dsn: config.dsn)
    }

    func track(_ event: Event, action: AppAction? = nil, kind: CaptureKind? = nil, section: SettingsSection? = nil) {
        guard started, collectsUsage else { return }
        var properties: [String: String] = [:]
        if let action { properties["action"] = action.rawValue }
        if let kind { properties["kind"] = kind.rawValue }
        if let section { properties["section"] = section.identifier }
        client.capture(event.rawValue, properties: properties)
    }

    @discardableResult
    func report(_ error: Error) -> String? {
        guard started, reportsErrors else { return nil }
        let ns = error as NSError
        // NSError.userInfo and localizedDescription often contain file paths or document text.
        let kind: String
        if error is CaptureError { kind = "capture" }
        else if error is RecognitionError { kind = "recognition" }
        else if error is VideoExportError { kind = "export" }
        else if ns.domain == NSCocoaErrorDomain || ns.domain == NSPOSIXErrorDomain { kind = "io" }
        else if ns.domain == NSURLErrorDomain { kind = "network" }
        else { kind = "other" }
        return client.report(code: ns.code, kind: kind)
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        started = false
        collectsUsage = false
        reportsErrors = false
        client.close()
    }

    #if DEBUG
    /// Acceptance uses a separate instance and preferences; it never changes a user's consent.
    static var acceptance: Observability?
    #endif
    static var current: Observability {
        #if DEBUG
        if let acceptance { return acceptance }
        #endif
        return shared
    }
}
