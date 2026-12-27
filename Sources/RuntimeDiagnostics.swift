#if DEBUG
import Cocoa

/// Explicit developer diagnostics from the signed app's own privacy identity.
/// A missing permission is reported as unverified rather than a successful capture.
enum RuntimeDiagnostics {
    static func runIfRequested() {
        guard let index = CommandLine.arguments.firstIndex(of: "--diagnostics-output"),
              CommandLine.arguments.indices.contains(index + 1) else { return }
        let destination = URL(fileURLWithPath: CommandLine.arguments[index + 1])
        var report: [String: Any] = [
            "host": ProcessInfo.processInfo.hostName,
            "bundleID": Bundle.main.bundleIdentifier ?? "",
            "screenRecording": CGPreflightScreenCaptureAccess(),
            "accessibility": AXIsProcessTrusted(),
            "postEvents": CGPreflightPostEventAccess(),
            "listenEvents": CGPreflightListenEventAccess(),
            "displayCount": NSScreen.screens.count,
            "captureStatus": "unverified: screen recording permission required"
        ]
        func write() {
            do {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: destination, options: .atomic)
            } catch { NSLog("ENShot diagnostics: %@", error.localizedDescription) }
        }
        // Keep the explicit diagnostic session current when the user changes a
        // system permission, without replacing the app or restarting its identity.
        func refreshPermissions() {
            report["checkedAt"] = ISO8601DateFormatter().string(from: Date())
            report["screenRecording"] = CGPreflightScreenCaptureAccess()
            report["accessibility"] = AXIsProcessTrusted()
            report["postEvents"] = CGPreflightPostEventAccess()
            report["listenEvents"] = CGPreflightListenEventAccess()
        }
        refreshPermissions()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            refreshPermissions()
            write()
        }
        guard CGPreflightScreenCaptureAccess(), let screen = NSScreen.screens.first else { write(); return }
        ScreenCaptureManager.shared.captureScreen(screen) { _, cg in
            if let cg {
                report["captureStatus"] = "passed"
                report["capturedPixelWidth"] = cg.width
                report["capturedPixelHeight"] = cg.height
            } else { report["captureStatus"] = "failed: no image returned" }
            write()
        }
    }
}
#endif
