#if DEBUG
import Cocoa
import NeatShotTelemetry

/// Deliberate crash coverage is restricted to a separately launched Debug process on the build mini.
enum ObservabilityAcceptance {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let at = args.firstIndex(of: "--observability-acceptance-output"), args.indices.contains(at + 3),
              ProcessInfo.processInfo.environment["ENSHOT_OBSERVABILITY_ACCEPTANCE"] == "1" else { return false }
        let directory = URL(fileURLWithPath: args[at + 1], isDirectory: true)
        let phase = args[at + 2], runID = args[at + 3]
        guard ["exercise", "crash", "recover", "disabled"].contains(phase),
              let config = ObservabilityConfiguration() else { fputs("Invalid acceptance phase/configuration\n", stderr); exit(2) }
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "NeatShot.ObservabilityAcceptance." + runID
        let defaults = UserDefaults(suiteName: suite)!
        if phase == "exercise" { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let client = SDKClient(environment: "acceptance", release: "neatshot-native-acceptance@" + runID,
                               cache: directory.appendingPathComponent("sentry-cache"), acceptanceRunID: runID)
        let recordLock = NSLock()
        var events: [[String: Any]] = []
        client.eventObserver = { event, properties in
            recordLock.lock(); defer { recordLock.unlock() }
            events.append(["event": event, "payload": properties])
        }
        func count() -> Int { recordLock.lock(); defer { recordLock.unlock() }; return events.count }
        func wait(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let telemetry = Observability(settings: settings, config: config, client: client)
        Observability.acceptance = telemetry
        defer { Observability.acceptance = nil }
        var checks: [String] = []
        var errorID: String?
        func require(_ condition: Bool, _ label: String) {
            guard condition else { fputs("FAIL: \(label)\n", stderr); exit(1) }
            checks.append(label)
        }
        if phase == "disabled" {
            settings.sendsUsageStatistics = false
            settings.sendsCrashReports = false
            telemetry.start()
            AppActions.perform(.openHistory)
            telemetry.report(CaptureError.imageUnavailable)
            wait(2)
            require(count() == 0, "disabled launch collects no SDK events or errors")
        } else if phase == "exercise" {
            telemetry.start()
            telemetry.track(.appOpened)
            telemetry.report(CaptureError.imageUnavailable)
            require(count() == 0, "default-off collects nothing")
            let controller = SettingsWindowController(settings: settings)
            let root = controller.window!.contentView!
            let usage = root.descendant("settings.privacy.usage", as: NSSwitch.self)!
            let crash = root.descendant("settings.privacy.crashes", as: NSSwitch.self)!
            usage.performClick(nil); crash.performClick(nil)
            require(settings.sendsUsageStatistics && settings.sendsCrashReports, "native switches enable separate SDKs")
            AppActions.perform(.openHistory)
            require(MainWindowController.shared.window?.isVisible == true, "real Open History action opens the app window")
            errorID = telemetry.report(NSError(domain: "private@example.com", code: 901,
                userInfo: [NSLocalizedDescriptionKey: "PRIVATE-CANARY /Users/private/secret.png OCR-TEXT"] ))
            require(errorID != nil, "native Sentry SDK returns an error event ID")
            client.flush(); wait(8)
            let before = count()
            usage.performClick(nil); crash.performClick(nil)
            telemetry.track(.featureInvoked, action: .openHistory)
            telemetry.report(CaptureError.imageUnavailable)
            wait(2)
            require(count() == before, "switching both off blocks new events and errors")
            // Leave only this run's isolated preferences enabled for crash/relaunch coverage.
            usage.performClick(nil); crash.performClick(nil)
            controller.close()
        } else {
            require(settings.sendsUsageStatistics && settings.sendsCrashReports, "isolated consent survives relaunch")
            telemetry.start()
            if phase == "crash" {
                client.flush(); wait(2)
                defaults.synchronize()
                // A real native crash, outside a debugger, in this disposable process only.
                acceptanceCrash()
            }
            wait(10)
            client.flush(); wait(3)
            recordLock.lock()
            let recovered = events.contains { item in
                guard item["event"] as? String == "sentry", let payload = item["payload"] as? [String: Any] else { return false }
                return payload["exception"] != nil
            }
            recordLock.unlock()
            require(recovered, "native crash recovered by SDK on the next launch")
        }
        client.flush(); wait(2)
        telemetry.stop()
        recordLock.lock(); let captured = events; recordLock.unlock()
        let data = try! JSONSerialization.data(withJSONObject: captured, options: [.sortedKeys])
        require(!String(decoding: data, as: UTF8.self).contains("PRIVATE-CANARY") && !String(decoding: data, as: UTF8.self).contains("/Users/"), "sanitized SDK payloads exclude private canary and user paths")
        try! data.write(to: directory.appendingPathComponent(phase + "-events.json"))
        var report: [String: Any] = ["phase": phase, "runID": runID, "status": "passed", "checks": checks,
                                    "sdkEventCount": captured.count, "appSDK": true]
        if let errorID { report["sentryErrorEventID"] = errorID }
        try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent(phase + "-report.json"))
        print("PASS: \(phase) native SDK acceptance (\(checks.count) checks)")
        NSApp.windows.forEach { $0.orderOut(nil) }
        if phase == "disabled" { defaults.removePersistentDomain(forName: suite) }
        return true
    }

    @inline(never) private static func acceptanceCrash() -> Never {
        fatalError("NeatShot acceptance crash PRIVATE-CANARY /Users/private/crash.txt")
    }
}
#endif
