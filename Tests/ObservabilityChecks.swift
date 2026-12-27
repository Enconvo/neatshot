import Cocoa

private final class TelemetryRecorder: ObservabilityBackend {
    var consents: [(Bool, Bool)] = []
    var events: [(String, [String: String])] = []
    var errors: [(Int, String)] = []
    var closed = false
    func configure(analytics: Bool, diagnostics: Bool, token: String, host: String, dsn: String) { consents.append((analytics, diagnostics)) }
    func capture(_ event: String, properties: [String: String]) { events.append((event, properties)) }
    func report(code: Int, kind: String) -> String? { errors.append((code, kind)); return "test-event-id" }
    func close() { closed = true }
}

func runObservabilityChecks() {
    let suite = "NeatShot.ObservabilityTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults)
    let backend = TelemetryRecorder()
    let telemetry = Observability(settings: settings, config: .init(token: "phc_test", host: "https://example.com", dsn: "https://key@example.com/1"), client: backend)
    check(!settings.sendsUsageStatistics && !settings.sendsCrashReports, "new and upgraded installs require separate opt-ins")
    telemetry.start(); telemetry.start()
    telemetry.track(.featureInvoked, action: .openHistory)
    telemetry.report(CaptureError.folderUnavailable("/Users/private/secret.png"))
    check(backend.consents.count == 1 && backend.events.isEmpty && backend.errors.isEmpty, "off defaults initialize once without collecting events or errors")
    settings.sendsUsageStatistics = true
    telemetry.track(.featureInvoked, action: .openHistory)
    check(backend.events.last?.0 == "feature_invoked" && backend.events.last?.1 == ["action": "openHistory"], "feature usage carries only a fixed action identifier")
    telemetry.report(CaptureError.imageUnavailable)
    check(backend.errors.isEmpty, "usage consent does not enable diagnostics")
    settings.sendsCrashReports = true
    telemetry.report(NSError(domain: "user@example.com", code: 17, userInfo: [NSLocalizedDescriptionKey: "/Users/private/secret.png OCR secret", "image": Data([1, 2])]))
    check(backend.errors.last?.0 == 17 && backend.errors.last?.1 == "other", "error reporting excludes arbitrary domain, description, attachments and userInfo")
    settings.sendsUsageStatistics = false
    let before = backend.events.count
    telemetry.track(.appOpened)
    telemetry.report(CaptureError.captureFailed)
    check(backend.events.count == before && backend.errors.count == 2, "usage can stop while diagnostics remain enabled")
    settings.sendsCrashReports = false
    telemetry.report(CaptureError.captureFailed)
    check(backend.errors.count == 2 && backend.consents.last?.0 == false && backend.consents.last?.1 == false, "withdrawing both consents stops new collection immediately")
    telemetry.stop()
    settings.sendsUsageStatistics = true
    telemetry.track(.appOpened)
    check(backend.closed && backend.events.count == before, "stopping removes consent observers and prevents further capture")
    let restored = AppSettings(defaults: defaults)
    check(restored.sendsUsageStatistics && !restored.sendsCrashReports, "consent survives relaunch independently")
    let unconfigured = TelemetryRecorder()
    let unavailable = Observability(settings: settings, config: nil, client: unconfigured)
    unavailable.start(); unavailable.track(.appOpened)
    check(unconfigured.consents.isEmpty && unconfigured.events.isEmpty, "missing configuration never contacts a fallback project")
    unavailable.stop()

    let controller = SettingsWindowController(settings: settings)
    guard let root = controller.window?.contentView,
          let usage = root.descendant("settings.privacy.usage", as: NSSwitch.self),
          let crash = root.descendant("settings.privacy.crashes", as: NSSwitch.self) else { check(false, "privacy switches are visible in General"); return }
    usage.performClick(nil); crash.performClick(nil)
    check(!settings.sendsUsageStatistics && settings.sendsCrashReports, "native privacy switches persist the selected independent consents")
    controller.close()

    runBuildScriptPackagingChecks()
}

private func runBuildScriptPackagingChecks() {
    let project = TestEnv.projectDirectory
    let work = TestEnv.temporary.appendingPathComponent("ObservabilityPackaging-\(UUID().uuidString)", isDirectory: true)
    let fakeSDK = work.appendingPathComponent("sdk", isDirectory: true)
    let fakeApp = work.appendingPathComponent("Fake.app", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: work) }
    try? FileManager.default.createDirectory(at: fakeSDK, withIntermediateDirectories: true)
    try? Data("stub".utf8).write(to: fakeSDK.appendingPathComponent("libNeatShotTelemetry.dylib"))
    try? Data("Notices\n".utf8).write(to: fakeSDK.appendingPathComponent("Acknowledgements-observability.txt"))

    func runEmbed(configPath: String, required: Bool = false) -> (status: Int32, stdout: String, stderr: String, plist: [String: Any]?) {
        try? FileManager.default.removeItem(at: fakeApp)
        try? FileManager.default.createDirectory(at: fakeApp.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/zsh")
        task.arguments = ["-eu", "-c", """
            PROJECT_DIR="$1"
            source "$PROJECT_DIR/scripts/observability.zsh"
            OBSERVABILITY_DIR="$2"
            embed_observability "$3"
            """, "--", project.path, fakeSDK.path, fakeApp.path]
        var env = ProcessInfo.processInfo.environment
        env["ENSHOT_OBSERVABILITY_CONFIG"] = configPath
        env["ENSHOT_REQUIRE_OBSERVABILITY"] = required ? "1" : "0"
        task.environment = env
        let outPipe = Pipe(), errPipe = Pipe()
        task.standardOutput = outPipe; task.standardError = errPipe
        guard (try? task.run()) != nil else { return (-1, "", "failed to launch", nil) }
        task.waitUntilExit()
        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let embeddedURL = fakeApp.appendingPathComponent("Contents/Resources/Observability.plist")
        let plist = (try? Data(contentsOf: embeddedURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        return (task.terminationStatus, stdout, stderr, plist)
    }

    // 1. Missing config is optional by default, produces one clear output line, and embeds no plist.
    let missing = runEmbed(configPath: work.appendingPathComponent("does-not-exist.plist").path)
    check(missing.status == 0 && missing.plist == nil && missing.stdout.contains("Observability: disabled"),
          "embed_observability allows missing Config/Observability.plist with clear output and no embedded plist")

    // 2. Example config with empty keys is also optional and embeds no plist.
    let example = runEmbed(configPath: project.appendingPathComponent("Config/Observability.example.plist").path)
    check(example.status == 0 && example.plist == nil && example.stdout.contains("Observability: disabled"),
          "embed_observability treats Config/Observability.example.plist empty values as disabled")

    // 3. Official releases require the config (missing or empty must fail).
    let reqMissing = runEmbed(configPath: work.appendingPathComponent("does-not-exist.plist").path, required: true)
    let reqExample = runEmbed(configPath: project.appendingPathComponent("Config/Observability.example.plist").path, required: true)
    check(reqMissing.status != 0 && reqExample.status != 0,
          "ENSHOT_REQUIRE_OBSERVABILITY=1 fails when observability config is missing or empty")

    // 4. Partial or invalid values must fail even when optional.
    let partialURL = work.appendingPathComponent("partial.plist")
    NSDictionary(dictionary: [
        "PostHogProjectToken": "phc_validtoken",
        "PostHogHost": "https://us.i.posthog.com",
        "SentryDSN": ""
    ]).write(to: partialURL, atomically: true)
    check(runEmbed(configPath: partialURL.path).status != 0,
          "embed_observability rejects partially filled telemetry configuration")

    let badHostURL = work.appendingPathComponent("badhost.plist")
    NSDictionary(dictionary: [
        "PostHogProjectToken": "",
        "PostHogHost": "http://insecure.example",
        "SentryDSN": ""
    ]).write(to: badHostURL, atomically: true)
    check(runEmbed(configPath: badHostURL.path).status != 0,
          "embed_observability rejects invalid PostHogHost even when token and DSN are empty")

    // 5. Valid config embeds ONLY the known public client keys and strips unexpected fields.
    let validURL = work.appendingPathComponent("valid.plist")
    NSDictionary(dictionary: [
        "PostHogProjectToken": "phc_validtoken123",
        "PostHogHost": "https://us.i.posthog.com",
        "SentryDSN": "https://public@o123.ingest.us.sentry.io/456",
        "UnexpectedSecret": "sntrys_must_never_be_copied"
    ]).write(to: validURL, atomically: true)
    let valid = runEmbed(configPath: validURL.path)
    let keys = Set(valid.plist?.keys.map { $0 } ?? [])
    check(valid.status == 0 && keys == ["PostHogProjectToken", "PostHogHost", "SentryDSN"] && valid.plist?["UnexpectedSecret"] == nil,
          "embed_observability copies only known public client keys into the app bundle")

    // 6. Release build script does not inject a default owner feed URL; official release script requires observability.
    let buildRelease = (try? String(contentsOf: project.appendingPathComponent("scripts/build-release.sh"), encoding: .utf8)) ?? ""
    check(!buildRelease.contains("https://neatshot.app/appcast.xml") && buildRelease.contains("if [[ -n \"$FEED_URL\" ]]"),
          "scripts/build-release.sh omits SUFeedURL unless arg 2 or ENSHOT_FEED_URL is given")
    let buildDebug = (try? String(contentsOf: project.appendingPathComponent("scripts/build-debug.sh"), encoding: .utf8)) ?? ""
    let releaseMiniURL = project.appendingPathComponent("scripts/release-mini.sh")
    let hasReleaseMini = FileManager.default.fileExists(atPath: releaseMiniURL.path)
    let releaseMini = hasReleaseMini ? ((try? String(contentsOf: releaseMiniURL, encoding: .utf8)) ?? "") : ""
    if hasReleaseMini {
        check(releaseMini.contains("ENSHOT_REQUIRE_OBSERVABILITY=1") && releaseMini.contains("build-release.sh\" \"$VERSION\" \"$FEED_URL\""),
              "scripts/release-mini.sh requires observability config and passes the official feed URL")
    } else {
        print("NOTE: scripts/release-mini.sh is not present; skipping release-mini observability and ShareServer checks")
    }

    // 7. Share server build configuration: unset/empty omits ShareServer with a clear line; valid https origin writes it; invalid values fail.
    func runShareServer(_ value: String?) -> (status: Int32, stdout: String, stderr: String, shareServer: String?) {
        let plistURL = work.appendingPathComponent("ShareServer-\(UUID().uuidString).plist")
        try? FileManager.default.copyItem(at: project.appendingPathComponent("Resources/Info.plist"), to: plistURL)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/zsh")
        task.arguments = ["-eu", "-c", """
            PROJECT_DIR="$1"
            source "$PROJECT_DIR/scripts/share-server.zsh"
            configure_share_server "$2"
            """, "--", project.path, plistURL.path]
        var env = ProcessInfo.processInfo.environment
        if let value {
            env["ENSHOT_SHARE_SERVER"] = value
        } else {
            env.removeValue(forKey: "ENSHOT_SHARE_SERVER")
        }
        task.environment = env
        let outPipe = Pipe(), errPipe = Pipe()
        task.standardOutput = outPipe; task.standardError = errPipe
        guard (try? task.run()) != nil else { return (-1, "", "failed to launch", nil) }
        task.waitUntilExit()
        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let plist = (try? Data(contentsOf: plistURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        return (task.terminationStatus, stdout, stderr, plist?["ShareServer"] as? String)
    }

    let shareUnset = runShareServer(nil)
    check(shareUnset.status == 0 && shareUnset.shareServer == nil
          && shareUnset.stdout.contains("Share server: disabled") && shareUnset.stdout.localizedCaseInsensitiveContains("link sharing is off"),
          "configure_share_server omits ShareServer and prints a clear disabled line when ENSHOT_SHARE_SERVER is unset")
    let shareEmpty = runShareServer("")
    check(shareEmpty.status == 0 && shareEmpty.shareServer == nil && shareEmpty.stdout.contains("Share server: disabled"),
          "configure_share_server omits ShareServer when ENSHOT_SHARE_SERVER is empty")
    let shareValid = runShareServer("https://share.example.com")
    let shareValidPort = runShareServer("https://share.example.com:8443")
    check(shareValid.status == 0 && shareValid.shareServer == "https://share.example.com"
          && shareValidPort.status == 0 && shareValidPort.shareServer == "https://share.example.com:8443",
          "configure_share_server writes valid https:// origins to Info.plist as ShareServer")

    let refusedShareServers = [
        "http://share.example.com",
        "https://share.example.com/",
        "https://share.example.com/api",
        "https://share.example.com?a=1",
        "https://share.example.com?",
        "https://share.example.com#frag",
        "https://user:pass@share.example.com",
        "https://@share.example.com",
        "https://",
        "share.example.com",
        "   ",
        "https://share.example.com:99999",
        "https://share.example.com:",
        "https://bad host.example",
    ]
    var allRefused = true
    for candidate in refusedShareServers {
        let result = runShareServer(candidate)
        if result.status == 0 || result.shareServer != nil {
            allRefused = false
            check(false, "configure_share_server should refuse \(candidate.debugDescription)")
        }
    }
    check(allRefused, "configure_share_server refuses non-https, path, query, fragment, credential and malformed ENSHOT_SHARE_SERVER values")

    check(!buildRelease.contains("https://share.neatshot.app") && buildRelease.contains("configure_share_server")
          && !buildDebug.contains("https://share.neatshot.app") && buildDebug.contains("configure_share_server"),
          "scripts/build-release.sh and scripts/build-debug.sh configure ShareServer from ENSHOT_SHARE_SERVER with no hard-coded default")
    if hasReleaseMini {
        check(releaseMini.contains("ENSHOT_SHARE_SERVER=\"https://share.neatshot.app\"")
              && releaseMini.contains("Print :ShareServer") && releaseMini.contains("== \"https://share.neatshot.app\""),
              "scripts/release-mini.sh sets ENSHOT_SHARE_SERVER=https://share.neatshot.app and checks ShareServer in Info.plist")
    }
    let ciWorkflow = (try? String(contentsOf: project.appendingPathComponent(".github/workflows/ci.yml"), encoding: .utf8)) ?? ""
    let releaseWorkflow = (try? String(contentsOf: project.appendingPathComponent(".github/workflows/release.yml"), encoding: .utf8)) ?? ""
    check(!ciWorkflow.contains("ENSHOT_SHARE_SERVER") && ciWorkflow.contains("Print :ShareServer")
          && !releaseWorkflow.contains("ENSHOT_SHARE_SERVER") && releaseWorkflow.contains("Print :ShareServer"),
          "CI and release workflows leave ENSHOT_SHARE_SERVER unset and verify ShareServer is absent")

    // 8. Signing scripts fail cleanly without falling back to ad-hoc and explain ENSHOT_SIGNING_IDENTITY=- and its cost.
    for script in ["scripts/sign-app.sh", "scripts/sign-release.sh"] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/zsh")
        task.arguments = [project.appendingPathComponent(script).path, fakeApp.path]
        var env = ProcessInfo.processInfo.environment
        env["ENSHOT_SIGNING_IDENTITY"] = "NeatShot-Missing-Cert-Test-0000"
        task.environment = env
        let errPipe = Pipe()
        task.standardOutput = FileHandle.nullDevice; task.standardError = errPipe
        guard (try? task.run()) != nil else { check(false, "\(script) launches"); continue }
        task.waitUntilExit()
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        check(task.terminationStatus != 0 && stderr.contains("ENSHOT_SIGNING_IDENTITY=-")
              && stderr.localizedCaseInsensitiveContains("privacy") && stderr.localizedCaseInsensitiveContains("keychain"),
              "\(script) refuses missing cert without ad-hoc fallback and documents ENSHOT_SIGNING_IDENTITY=-, privacy and Keychain cost")
    }

    // 9. appcast.py escapes quotes in link attributes without double-escaping ampersands.
    let appcastTask = Process()
    appcastTask.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    appcastTask.arguments = ["-B", "-c", """
        import sys
        sys.path.insert(0, sys.argv[1])
        import appcast
        assert appcast.inline('[a](https://example.com/?x=1&y=2)') == '<a href="https://example.com/?x=1&amp;y=2">a</a>'
        assert appcast.inline('[a](https://example.com/"onclick="x)') == '<a href="https://example.com/&quot;onclick=&quot;x">a</a>'
        assert appcast.inline("[a](https://example.com/'x')") == '<a href="https://example.com/&#x27;x&#x27;">a</a>'
        """, project.appendingPathComponent("scripts").path]
    guard (try? appcastTask.run()) != nil else { check(false, "appcast.py check runs"); return }
    appcastTask.waitUntilExit()
    check(appcastTask.terminationStatus == 0, "scripts/appcast.py escapes quotes in Markdown link attributes")
}
