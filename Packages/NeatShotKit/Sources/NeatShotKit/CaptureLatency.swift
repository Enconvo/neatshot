import Foundation
import os

/// Named steps of one run, each in milliseconds after the run started, the first time it happens. Thread-safe.
final class StepTimeline {
    private let lock = NSLock()
    private var origin: TimeInterval?
    private var steps: [(name: String, ms: Double)] = []
    private var count = 0
    /// A run still open this long after it started is over: what happens later belongs to something else.
    private let limit: TimeInterval

    init(limit: TimeInterval) { self.limit = limit }

    /// The latest run, for diagnostics.
    var lastRun: [(name: String, ms: Double)] {
        lock.lock(); defer { lock.unlock() }
        return steps
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return origin != nil
    }

    /// Runs started so far: a run read after an input is that input's once this has gone up.
    var started: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }

    /// A run starts at the input: `eventTime` is its event's uptime, when it has one.
    func start(at eventTime: TimeInterval? = nil, _ first: String) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        origin = eventTime.flatMap { $0 > 0 && $0 <= now ? $0 : nil } ?? now
        steps = []
        count += 1
        lock.unlock()
        mark(first)
    }

    /// Whether this is the first `name` in an open run. Outside a run it does nothing.
    @discardableResult func mark(_ name: String) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { lock.unlock() }
        guard let origin, !steps.contains(where: { $0.name == name }) else { return false }
        guard now - origin < limit else { self.origin = nil; return false }
        steps.append((name, (now - origin) * 1000))
        return true
    }

    func end() {
        lock.lock(); origin = nil; lock.unlock()
    }
}

/// When each step from a capture shortcut to a usable overlay happened, in milliseconds after the key press.
/// Each step is also an os_signpost in the "Capture" category (free unless Instruments records it), and the run is
/// logged once, at info level, when the overlay becomes usable. Steps just after that (the window server reporting the
/// overlay on screen) are still recorded, until the overlay closes. Thread-safe.
enum CaptureLatency {
    private static let log = OSLog(subsystem: "com.lionheart.enshort", category: "Capture")
    private static let logger = Logger(subsystem: "com.lionheart.enshort", category: "Capture")
    /// A shortcut that opened no overlay (Pin Clipboard, a countdown): a later capture isn't timed from it.
    private static let timeline = StepTimeline(limit: 5)
    /// The latest run, for diagnostics.
    static var lastRun: [(name: String, ms: Double)] { timeline.lastRun }

    /// A run starts at the key press: `eventTime` is the event's uptime (Carbon's GetEventTime), when it has one.
    static func start(at eventTime: TimeInterval? = nil) {
        timeline.start(at: eventTime, "key")
    }

    /// The first time `name` happens in this run. Outside a run (a capture started from the menu) it does nothing.
    static func mark(_ name: StaticString) {
        if timeline.mark("\(name)") { os_signpost(.event, log: log, name: name) }
    }

    /// The overlay closed: the run ends.
    static func cancel() { timeline.end() }

    /// The overlay shows the frozen screen and takes input.
    static func finish() {
        mark("usable")
        guard timeline.isRunning else { return }
        let summary = timeline.lastRun.map { "\($0.name) \(String(format: "%.1f", $0.ms))" }.joined(separator: ", ")
        logger.info("Shortcut to overlay (ms): \(summary, privacy: .public)")
    }
}

/// After the overlay: from Done, or a click on a window, to the capture in the quick overlay, in milliseconds after
/// that input. The installed app times it (RuntimeE2E's latency run, with ENSHOT_RUNTIME_ONLY=latency);
/// outside a run, steps do nothing. Thread-safe.
enum DeliveryLatency {
    private static let timeline = StepTimeline(limit: 10)
    static var lastRun: [(name: String, ms: Double)] { timeline.lastRun }
    static var runsStarted: Int { timeline.started }

    /// `input`: "done" (an area), "window" (a click in window mode) or "window.done" (Done on a window clicked in area
    /// mode). `eventTime`: the uptime of the event being handled, which is the input's unless it's older than a second.
    static func start(_ input: StaticString, at eventTime: TimeInterval?) {
        let now = ProcessInfo.processInfo.systemUptime
        timeline.start(at: eventTime.flatMap { now - $0 < 1 ? $0 : nil }, "\(input)")
    }

    static func mark(_ name: StaticString) { timeline.mark("\(name)") }

    /// The capture is in the quick overlay: the run ends.
    static func finish() {
        timeline.mark("quick")
        timeline.end()
    }
}
