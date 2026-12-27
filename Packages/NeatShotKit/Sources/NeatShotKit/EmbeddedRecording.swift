import Cocoa

/// A screen recording a host app opened (`EmbeddedCapture`, mode `.recording` or Record in the mode bar): NeatShot's
/// recording, with a pen to draw on the live screen while recording, and the finished file handed to the host.
final class EmbeddedRecording {
    weak var session: EmbeddedCaptureSession?
    private var pen: [EmbeddedPenWindow] = []
    private var penOn = false
    private weak var pill: RecordingControlPill?
    private var ended = false
    private var shownSecond = -1, shownPaused = false

    init(session: EmbeddedCaptureSession) { self.session = session }

    var isRecording: Bool {
        let state = RecordingCoordinator.shared.state
        return state == .recording || state == .paused || state == .starting
    }

    /// The windows the recording keeps although NeatShot's own: the pen's marks are recorded.
    var keptWindowNumbers: Set<CGWindowID> {
        Set(pen.compactMap(\.cgWindowID))
    }

    func begin(on screen: NSScreen?) {
        let coordinator = RecordingCoordinator.shared
        coordinator.embedded = self
        // On screen before the recording starts, so its filter keeps them; they take no clicks until the pen is on.
        pen = NSScreen.screens.map { EmbeddedPenWindow(screen: $0, color: session?.toolbarState.color ?? .systemYellow) }
        pen.forEach { $0.orderFrontRegardless() }
        coordinator.begin(on: screen ?? ScreenshotCoordinator.screen(containing: NSEvent.mouseLocation), restoringLastSource: false)
        if coordinator.state == .idle { end(nil, duration: 0) }
    }

    func controlsMade(_ pill: RecordingControlPill) {
        self.pill = pill
        pill.onPen = { [weak self] in self?.togglePen() }
    }

    private func togglePen() {
        penOn.toggle()
        pill?.penIsOn = penOn
        pen.forEach { $0.drawing = penOn }
    }

    func stateChanged(from old: RecordingCoordinator.State, to new: RecordingCoordinator.State) {
        guard new == .idle else { return }
        if old == .finishing {
            // `finished` comes on this turn when the file was added; otherwise it failed.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.ended else { return }
                self.end(nil, duration: 0)
            }
        } else {
            end(nil, duration: 0)
        }
    }

    func finished(_ entry: CaptureEntry) {
        let url = CaptureStore.shared.mediaURL(entry.id, entry: entry) ?? CaptureStore.shared.fileURL(entry.id)
        end(url, duration: entry.duration ?? 0)
    }

    func stop() { RecordingCoordinator.shared.stop() }

    /// Each tick of the recording's controls: the host's menu bar timer hears of each new second and of pausing.
    func tick(elapsed: TimeInterval, paused: Bool) {
        let second = Int(elapsed)
        guard second != shownSecond || paused != shownPaused else { return }
        shownSecond = second
        shownPaused = paused
        EmbeddedCapture.recordingStatusChanged?(EmbeddedCapture.RecordingStatus(elapsed: TimeInterval(second), isPaused: paused,
                                                                                text: Format.duration(TimeInterval(second))))
    }

    func discard() {
        let coordinator = RecordingCoordinator.shared
        if coordinator.state == .selecting { coordinator.cancelSelection() } else { coordinator.discard() }
        end(nil, duration: 0)
    }

    private func end(_ url: URL?, duration: TimeInterval) {
        guard !ended else { return }
        ended = true
        if shownSecond >= 0 { EmbeddedCapture.recordingStatusChanged?(nil) }
        if RecordingCoordinator.shared.embedded === self { RecordingCoordinator.shared.embedded = nil }
        pen.forEach { $0.orderOut(nil) }
        pen.removeAll()
        session?.recordingEnded(url, duration: duration)
    }
}

/// A clear window over one display: while the pen is on it takes the pointer, and each mark fades out after 3 s.
final class EmbeddedPenWindow: NSPanel {
    private let canvas: EmbeddedPenView

    init(screen: NSScreen, color: NSColor) {
        canvas = EmbeddedPenView(frame: NSRect(origin: .zero, size: screen.frame.size), color: color)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        contentView = canvas
    }

    var drawing = false {
        didSet {
            ignoresMouseEvents = !drawing
            if drawing { NSCursor.crosshair.push() } else { NSCursor.pop() }
        }
    }

    override var canBecomeKey: Bool { false }
}

final class EmbeddedPenView: NSView {
    static let lifetime: TimeInterval = 3
    static let fade: TimeInterval = 0.6
    private struct Mark { var points: [NSPoint]; var endedAt: Date? }
    private var marks: [Mark] = []
    private var timer: Timer?
    private let color: NSColor

    init(frame: NSRect, color: NSColor) {
        self.color = color
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        marks.append(Mark(points: [convert(event.locationInWindow, from: nil)], endedAt: nil))
        startTimer()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !marks.isEmpty else { return }
        marks[marks.count - 1].points.append(convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !marks.isEmpty else { return }
        marks[marks.count - 1].endedAt = Date()
    }

    /// How visible a mark is now: whole for its lifetime, then fading.
    static func opacity(endedAt: Date?, now: Date) -> CGFloat {
        guard let endedAt else { return 1 }
        let age = now.timeIntervalSince(endedAt)
        if age <= lifetime - fade { return 1 }
        return CGFloat(max(0, (lifetime - age) / fade))
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Date()
            self.marks.removeAll { Self.opacity(endedAt: $0.endedAt, now: now) <= 0 }
            self.needsDisplay = true
            if self.marks.isEmpty { self.timer?.invalidate(); self.timer = nil }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    override func draw(_ dirtyRect: NSRect) {
        let now = Date()
        for mark in marks {
            guard let first = mark.points.first else { continue }
            let path = NSBezierPath()
            path.lineWidth = 4
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: first)
            for point in mark.points.dropFirst() { path.line(to: point) }
            if mark.points.count == 1 { path.line(to: NSPoint(x: first.x + 0.1, y: first.y)) }
            color.withAlphaComponent(0.9 * Self.opacity(endedAt: mark.endedAt, now: now)).setStroke()
            path.stroke()
        }
    }
}
