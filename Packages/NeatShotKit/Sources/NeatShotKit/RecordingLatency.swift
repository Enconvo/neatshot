import Foundation
import os

/// When each step of a screen recording's start and stop happened, in milliseconds after it began, as `CaptureLatency`
/// times a capture shortcut:
/// - `.start`: from Start Recording (the selection's Start, its shortcut, or `RecordingCoordinator.start`) to the first
///   frame in the file. With a countdown, "go" is when it ended.
/// - `.stop`: from Stop to the quick card or the editor.
/// Each step is also an os_signpost in the "Recording" category (free unless Instruments records it), and each run is
/// logged once, at info level, when it ends. Thread-safe.
enum RecordingLatency {
    enum Run: String { case start, stop }

    private static let log = OSLog(subsystem: "com.lionheart.enshort", category: "Recording")
    private static let logger = Logger(subsystem: "com.lionheart.enshort", category: "Recording")
    private static let lock = NSLock()
    private static var origins: [Run: TimeInterval] = [:]
    private static var steps: [Run: [(name: String, ms: Double)]] = [:]
    /// A countdown can run 10 s, and a GIF can take a while to convert: a run left open longer than this is dropped.
    private static let limit: TimeInterval = 60

    /// The latest run of `run`, for diagnostics.
    static func lastRun(_ run: Run) -> [(name: String, ms: Double)] {
        lock.withLock { steps[run] ?? [] }
    }

    /// When `name` happened in the latest run of `run`; nil when it didn't.
    static func ms(_ run: Run, _ name: String) -> Double? {
        lastRun(run).first { $0.name == name }?.ms
    }

    static func begin(_ run: Run) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            origins[run] = now
            steps[run] = []
        }
        os_signpost(.event, log: log, name: "begin", "%{public}s", run.rawValue)
    }

    /// The first time `name` happens in this run of `run`. Outside a run it does nothing.
    static func mark(_ run: Run, _ name: StaticString) {
        let now = ProcessInfo.processInfo.systemUptime
        let label = "\(name)"
        let marked = lock.withLock { () -> Bool in
            guard let origin = origins[run], !(steps[run] ?? []).contains(where: { $0.name == label }) else { return false }
            guard now - origin < limit else { origins[run] = nil; return false }
            steps[run, default: []].append((label, (now - origin) * 1000))
            return true
        }
        if marked { os_signpost(.event, log: log, name: name, "%{public}s", run.rawValue) }
    }

    /// The last step of `run`: it is marked, the run ends, and is logged.
    static func end(_ run: Run, _ name: StaticString) {
        mark(run, name)
        let finished = lock.withLock { () -> [(name: String, ms: Double)]? in
            guard origins.removeValue(forKey: run) != nil else { return nil }
            return steps[run]
        }
        guard let finished else { return }
        let summary = finished.map { "\($0.name) \(String(format: "%.1f", $0.ms))" }.joined(separator: ", ")
        logger.info("Recording \(run.rawValue, privacy: .public) (ms): \(summary, privacy: .public)")
    }

    /// The run ended without reaching its last step (cancelled, failed).
    static func cancel(_ run: Run) {
        lock.withLock { _ = origins.removeValue(forKey: run) }
    }
}
