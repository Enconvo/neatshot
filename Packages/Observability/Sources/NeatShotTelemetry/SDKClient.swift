import Foundation
internal import PostHog
internal import Sentry

/// Only fixed event names and category values cross this bridge. No document or NSError is accepted.
public final class SDKClient {
    private let lock = NSRecursiveLock()
    private var analytics: PostHogSDK?
    private var diagnosticsEnabled = false
    private let cache: URL
    private let environment: String
    private let release: String
    private let runID: String?
    public var eventObserver: ((String, [String: Any]) -> Void)?

    public init(environment: String, release: String, cache: URL, acceptanceRunID: String? = nil) {
        self.environment = environment
        self.release = release
        self.cache = cache
        self.runID = acceptanceRunID
    }

    public func configure(analytics enabled: Bool, diagnostics: Bool, token: String, host: String, dsn: String) {
        lock.lock(); defer { lock.unlock() }
        if enabled && analytics == nil && !token.isEmpty {
            let config = PostHogConfig(projectToken: token, host: host)
            config.captureApplicationLifecycleEvents = false
            config.captureScreenViews = false
            config.enableSwizzling = false
            config.preloadFeatureFlags = false
            config.sendFeatureFlagEvent = false
            config.personProfiles = .never
            config.setDefaultPersonProperties = false
            config.disableGeoIp = true
            config.errorTrackingConfig.autoCapture = false
            config.setBeforeSend { [weak self] event in
                guard let self else { return nil }
                guard ["app_opened", "feature_invoked", "settings_opened", "capture_completed"].contains(event.event) else { return nil }
                // SDK defaults are stripped too (for example host/device names or screen titles).
                let allowed: Set<String> = ["$lib", "$lib_version", "$os", "$os_version", "$app_version", "$app_build",
                    "$process_person_profile", "$geoip_disable", "environment", "release", "action", "kind", "section", "acceptance_run_id"]
                event.properties = event.properties.filter { allowed.contains($0.key) }
                self.eventObserver?(event.event, event.properties)
                return event
            }
            analytics = PostHogSDK.with(config)
            analytics?.optIn()
        } else if !enabled, let analytics {
            analytics.optOut()
            analytics.close()
            self.analytics = nil
        }
        if diagnostics && !diagnosticsEnabled && !dsn.isEmpty {
            diagnosticsEnabled = true
            SentrySDK.start { options in
                options.dsn = dsn
                options.environment = self.environment
                options.releaseName = self.release
                options.cacheDirectoryPath = self.cache.path
                options.sendDefaultPii = false
                options.sendClientReports = false
                options.enableAutoSessionTracking = false
                options.enableAutoPerformanceTracing = false
                options.enableSwizzling = false
                options.enableNetworkTracking = false
                options.enableNetworkBreadcrumbs = false
                options.enableAutoBreadcrumbTracking = false
                options.enableCaptureFailedRequests = false
                options.enableAppHangTracking = false
                options.enableMemoryIntrospection = false
                options.enableMetrics = false
                options.maxBreadcrumbs = 0
                options.beforeSend = { [weak self] event in self?.sanitize(event) }
            }
        } else if !diagnostics {
            if diagnosticsEnabled {
                diagnosticsEnabled = false
                SentrySDK.close()
            }
            // Also erase a previous launch's crash when the user has withdrawn consent.
            try? FileManager.default.removeItem(at: cache)
        }
    }

    public func capture(_ event: String, properties: [String: String] = [:]) {
        lock.lock(); defer { lock.unlock() }
        var values: [String: Any] = properties
        values["environment"] = environment
        values["release"] = release
        if let runID { values["acceptance_run_id"] = runID }
        analytics?.capture(event, properties: values)
    }

    @discardableResult
    public func report(code: Int, kind: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard diagnosticsEnabled else { return nil }
        let event = Event(level: .error)
        event.message = SentryMessage(formatted: "NeatShot operation failed")
        event.tags = ["error_kind": kind, "error_code": String(code)]
        event.fingerprint = ["neatshot-operation", kind, String(code)]
        return SentrySDK.capture(event: event).sentryIdString
    }

    public func flush() {
        lock.lock()
        let analytics = self.analytics, diagnostics = diagnosticsEnabled
        lock.unlock()
        analytics?.flush()
        if diagnostics { SentrySDK.flush(timeout: 5) }
    }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        analytics?.flush()
        analytics?.close()
        analytics = nil
        if diagnosticsEnabled { SentrySDK.close() }
        diagnosticsEnabled = false
    }

    private func sanitize(_ event: Event) -> Event? {
        lock.lock(); defer { lock.unlock() }
        guard diagnosticsEnabled else { return nil }
        event.user = nil
        event.request = nil
        event.breadcrumbs = nil
        event.extra = nil
        event.serverName = nil
        event.transaction = nil
        event.modules = nil
        event.error = nil
        event.message = SentryMessage(formatted: event.exceptions?.isEmpty == false ? "NeatShot native crash" : "NeatShot operation failed")
        let allowedTags: Set<String> = ["error_kind", "error_code"]
        event.tags = (event.tags ?? [:]).filter { allowedTags.contains($0.key) }
        if let runID { event.tags?["acceptance_run_id"] = runID }
        let allowedContext: [String: Set<String>] = [
            "os": ["name", "version", "build", "kernel_version"],
            "app": ["app_identifier", "app_version", "app_build"],
            "device": ["arch", "family", "model", "memory_size"]
        ]
        event.context = (event.context ?? [:]).reduce(into: [:]) { result, item in
            if let allowed = allowedContext[item.key] { result[item.key] = item.value.filter { allowed.contains($0.key) } }
        }
        func scrub(_ stack: SentryStacktrace?) {
            for frame in stack?.frames ?? [] {
                frame.fileName = frame.fileName.map { ($0 as NSString).lastPathComponent }
                frame.package = frame.package.map { ($0 as NSString).lastPathComponent }
                frame.module = frame.module.map { ($0 as NSString).lastPathComponent }
                frame.vars = nil
                frame.contextLine = nil
                frame.preContext = nil
                frame.postContext = nil
            }
        }
        scrub(event.stacktrace)
        for thread in event.threads ?? [] { thread.name = nil; scrub(thread.stacktrace) }
        for exception in event.exceptions ?? [] {
            exception.value = "<redacted>"
            exception.module = nil
            exception.mechanism?.desc = nil
            exception.mechanism?.data = nil
            scrub(exception.stacktrace)
        }
        for image in event.debugMeta ?? [] {
            image.codeFile = image.codeFile.map { ($0 as NSString).lastPathComponent }
        }
        eventObserver?("sentry", event.serialize())
        return event
    }
}
