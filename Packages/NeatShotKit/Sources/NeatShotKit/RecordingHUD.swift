import Cocoa
import AVFoundation

// The recording HUD views: the setup bar under the selection, its menus, the countdown and the control pill.
// They are always dark, like the capture overlay, and laid out by frame.

// MARK: - Devices and permissions

/// The permissions recording needs, as seams checks replace. Devices are listed by `RecordingDevices`.
enum RecordingAccess {
    static var authorization: (AVMediaType) -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: $0) }
    static var requestAccess: (AVMediaType, @escaping (Bool) -> Void) -> Void = { media, completion in
        Permissions.requestAccess(media == .audio ? .microphone : .camera, completion: completion)
    }
    /// Screen Recording, asked for when it hasn't been given.
    static var screenRecording: () -> Bool = {
        ScreenCaptureManager.shared.hasScreenRecordingPermission || ScreenCaptureManager.shared.requestPermission()
    }
    /// Input Monitoring, which the keystroke display needs.
    static var inputMonitoring: () -> Bool = { Permissions.inputMonitoring }
    /// Whether the camera bubble and the microphone meter open capture devices (off in checks).
    static var opensDevices = true

    /// The name shown for the chosen microphone.
    static func microphoneName(_ id: String?, in devices: [RecordingDevices.Device]) -> String {
        guard let id else { return L("No Microphone") }
        return devices.first { $0.id == id }?.name ?? L("Microphone Not Connected")
    }
}

/// The width a one-line label needs for its whole text.
func textWidth(_ label: NSTextField) -> CGFloat {
    ceil((label.stringValue as NSString).size(withAttributes: [.font: label.font ?? Theme.font(13)]).width) + 4
}

/// Sound level for meters: RMS of samples in -1…1 mapped from -50…0 dB to 0…1.
enum RecordingLevel {
    static func normalized(rms: Float) -> Float {
        guard rms.isFinite, rms > 0 else { return 0 }
        let decibels = 20 * log10(rms)
        return max(0, min(1, (decibels + 50) / 50))
    }

    static func rms(_ samples: UnsafeBufferPointer<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for sample in samples { sum += sample * sample }
        return (sum / Float(samples.count)).squareRoot()
    }
}

/// The live level of a microphone while the setup bar is open (the engine reports it while recording).
final class MicrophoneLevelMonitor: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "ENShot.MicrophoneLevel")
    private let lock = NSLock()
    private var current: Float = 0
    let deviceID: String

    /// nil without permission or when the device is gone. Never asks for permission.
    init?(deviceID: String) {
        guard RecordingAccess.opensDevices, RecordingAccess.authorization(.audio) == .authorized,
              let device = AVCaptureDevice(uniqueID: deviceID), let input = try? AVCaptureDeviceInput(device: device) else { return nil }
        self.deviceID = deviceID
        super.init()
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddInput(input), session.canAddOutput(output) else { return nil }
        session.addInput(input)
        session.addOutput(output)
        // Starting a capture session blocks for a moment.
        queue.async { [session] in session.startRunning() }
    }

    var level: Float {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func stop() {
        queue.async { [session] in session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr,
              let pointer, length >= MemoryLayout<Float>.size else { return }
        let rms = pointer.withMemoryRebound(to: Float.self, capacity: length / MemoryLayout<Float>.size) {
            RecordingLevel.rms(UnsafeBufferPointer(start: $0, count: length / MemoryLayout<Float>.size))
        }
        let value = RecordingLevel.normalized(rms: rms)
        lock.lock()
        // Falls slowly, so the meter doesn't flicker between words.
        current = max(value, current * 0.8)
        lock.unlock()
    }
}

// MARK: - Menus

/// A dropdown under a setup bar button: a checked list, optionally with a header, level meters and a footer row.
final class RecordingChoiceMenu: OverlayHUDBar {
    struct Row {
        var title: String
        var isChecked = false
        var identifier: String
        /// Shown on the checked microphone.
        var showsLevel = false
        var isFooter = false
        var handler: () -> Void
    }

    private(set) var rows: [Row]
    private var buttons: [OverlayHUDButton] = []

    init(header: String?, rows: [Row], identifier: String, minWidth: CGFloat = 150) {
        self.rows = rows
        super.init(frame: .zero)
        cornerRadius = 10
        setOverlayIdentifier(identifier)
        setAccessibilityElement(true)
        setAccessibilityRole(.menu)
        setAccessibilityLabel(header ?? "")
        var width = minWidth
        for row in rows {
            let button = OverlayHUDButton(kind: .iconText, symbol: row.isChecked ? "checkmark" : nil, text: row.title, label: row.title,
                                          identifier: row.identifier, target: self, action: #selector(choose(_:)))
            button.leadingAligned = true
            // Unchecked rows keep the checkmark's space, so the names line up.
            if !row.isChecked { button.glyph = { _, _ in } }
            if row.showsLevel { button.level = 0 }
            button.setAccessibilityRole(.menuItem)
            button.tag = buttons.count
            buttons.append(button)
            width = max(width, button.intrinsicContentSize.width + 16)
        }
        width = min(width, 320)
        let headerHeight: CGFloat = header == nil ? 0 : 24
        let footerGap: CGFloat = rows.contains(where: \.isFooter) ? 9 : 0
        var y: CGFloat = 4
        for (button, row) in zip(buttons, rows).reversed() {
            button.frame = NSRect(x: 4, y: y, width: width - 8, height: 30)
            addSubview(button)
            y += 30
            if row.isFooter { dividerY = y + 4; y += footerGap }
        }
        if let header {
            let label = makeLabel(header, size: 11, weight: .semibold, color: Theme.hudSecondaryText)
            label.frame = NSRect(x: 14, y: y + 4, width: width - 28, height: 16)
            addSubview(label)
        }
        setFrameSize(NSSize(width: width, height: y + headerHeight + 4))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var dividerY: CGFloat?

    /// Updates the meter of the checked microphone.
    var level: Float = 0 {
        didSet { for (button, row) in zip(buttons, rows) where row.showsLevel { button.level = level } }
    }

    func button(_ identifier: String) -> OverlayHUDButton? { buttons.first { $0.identifier?.rawValue == identifier } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let dividerY {
            OverlayStyle.keyFill.setFill()
            NSRect(x: 10, y: dividerY - 4.5, width: bounds.width - 20, height: 1).fill()
        }
    }

    @objc private func choose(_ sender: OverlayHUDButton) {
        guard rows.indices.contains(sender.tag) else { return }
        rows[sender.tag].handler()
    }
}

// The setup bar is in RecordingSetup.swift.

// MARK: - Card

/// The setup bar's surface for the countdown and the control pill: its fill and border over a blur of the desktop, and a
/// soft shadow from a path. Drawn once per size; what sits on it changes without redrawing it.
class RecordingHUDCard: NSView {
    let radius: CGFloat
    /// x positions of the dividers between groups.
    var dividers: [CGFloat] {
        get { background.dividers }
        set { if newValue != background.dividers { background.dividers = newValue; background.needsDisplay = true } }
    }
    private let blur: NSVisualEffectView
    private let background = RecordingHUDCardBackground()
    private let shadowBlur: CGFloat, shadowOffset: CGFloat

    init(radius: CGFloat, shadowBlur: CGFloat = 18, shadowOffset: CGFloat = 10) {
        self.radius = radius
        self.shadowBlur = shadowBlur
        self.shadowOffset = shadowOffset
        blur = makeBlur(radius: radius)
        super.init(frame: .zero)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        background.radius = radius
        addSubview(blur)
        addSubview(background)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// A host app's board colors (Recording board) for the card's fill and border.
    func setSurface(fill: NSColor, border: NSColor) {
        background.surface = (fill, border)
        background.needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed else { return }
        blur.frame = bounds
        background.frame = bounds
        setLayerShadow(self, radius: radius, blur: shadowBlur, offset: shadowOffset, opacity: 0.4)
    }

    #if DEBUG
    var drawsForTesting: Int { background.drawsForTesting }
    /// The card drawn alone, without its blur, as an image.
    func surfaceSnapshotForTesting() -> NSBitmapImageRep? {
        guard let bitmap = background.bitmapImageRepForCachingDisplay(in: background.bounds) else { return nil }
        background.cacheDisplay(in: background.bounds, to: bitmap)
        return bitmap
    }
    #endif
}

private final class RecordingHUDCardBackground: NSView {
    var radius: CGFloat = 20
    /// A host app's board colors, in place of the recording surface's.
    var surface: (fill: NSColor, border: NSColor)?
    var dividers: [CGFloat] = []
    #if DEBUG
    private(set) var drawsForTesting = 0
    #endif

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        #if DEBUG
        drawsForTesting += 1
        #endif
        let radius = min(self.radius, bounds.height / 2)
        (surface?.fill ?? RecSurfaceStyle.fill).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        (surface?.border ?? RecordingBarStyle.border).setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        border.lineWidth = 1
        border.stroke()
        RecordingBarStyle.border.setFill()
        for x in dividers { NSRect(x: x, y: round(bounds.midY - 12), width: 1, height: 24).fill() }
    }
}

// MARK: - Countdown

/// The number counted down before recording starts, over the middle of the selection. Each second the number scales and
/// fades into the next while a ring drains; how to cancel is under it. Reduce Motion keeps only the fades.
final class RecordingCountdownView: NSView {
    var seconds: Int { didSet { if seconds != oldValue { show(seconds, after: oldValue) } } }
    var onCancel: (() -> Void)?
    var onStartNow: (() -> Void)?
    static let side: CGFloat = 148
    /// Room around the card and the hint for their shadows; the view is centered on the selection.
    static let margin: CGFloat = 36
    private let card = RecordingHUDCard(radius: side / 2, shadowBlur: 25, shadowOffset: 14)
    private let ring = RecordingCountdownRing()
    private let number = NSTextField(labelWithString: "")
    /// The number before, scaling up and fading as the new one comes in.
    private let leaving = NSTextField(labelWithString: "")
    private let hintCard = RecordingHUDCard(radius: 14, shadowBlur: 12, shadowOffset: 6)
    private let hint = makeLabel("", size: 12, weight: .medium, color: RecordingBarStyle.secondary)
    #if DEBUG
    private(set) var transitionsForTesting = 0
    #endif

    init(seconds: Int) {
        self.seconds = seconds
        super.init(frame: .zero)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        setOverlayIdentifier("rec.countdown")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        for label in [number, leaving] {
            label.font = Theme.digits(68, .semibold)
            label.textColor = .white
            label.alignment = .center
        }
        leaving.isHidden = true
        hint.alignment = .center
        hint.stringValue = L("Esc to cancel · Space to start now")
        addSubview(hintCard)
        hintCard.addSubview(hint)
        addSubview(card)
        card.addSubview(ring)
        card.addSubview(leaving)
        card.addSubview(number)

        let side = Self.side, margin = Self.margin
        let hintSize = NSSize(width: textWidth(hint) + 28, height: 28)
        let width = max(side, hintSize.width) + margin * 2
        frame = NSRect(x: 0, y: 0, width: width, height: margin + hintSize.height + 14 + side + margin)
        hintCard.frame = NSRect(x: round((width - hintSize.width) / 2), y: margin, width: hintSize.width, height: hintSize.height)
        hint.frame = NSRect(x: 8, y: 5, width: hintSize.width - 16, height: 17)
        card.frame = NSRect(x: round((width - side) / 2), y: margin + hintSize.height + 14, width: side, height: side)
        ring.frame = card.bounds
        let numberHeight = ceil(number.intrinsicContentSize.height)
        for label in [number, leaving] { label.frame = NSRect(x: 0, y: round((side - numberHeight) / 2) - 1, width: side, height: numberHeight) }
        show(seconds, after: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }

    /// Clicks around the card and the hint reach what's under them.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    /// The card grows in and the hint rises; the first second's ring starts to drain.
    func animateIn() {
        RecordingMotion.appear(card, scale: 0.88, duration: 0.3)
        RecordingMotion.appear(hintCard, rise: 6, duration: 0.3)
        ring.drain(over: 1)
    }

    private func show(_ seconds: Int, after previous: Int?) {
        number.stringValue = "\(seconds)"
        setAccessibilityLabel(L("Recording starts in %d s", seconds))
        guard let previous, window != nil else { return }
        #if DEBUG
        transitionsForTesting += 1
        #endif
        let reduce = RecordingMotion.reduceMotion
        leaving.stringValue = "\(previous)"
        leaving.isHidden = false
        if let layer = leaving.layer {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = 0.24
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: "rec.leave.opacity")
            layer.removeAnimation(forKey: "rec.leave.transform")
            if !reduce {
                let grow = CABasicAnimation(keyPath: "transform")
                grow.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
                grow.toValue = NSValue(caTransform3D: RecordingMotion.scale(1.35, of: leaving))
                grow.duration = 0.24
                grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(grow, forKey: "rec.leave.transform")
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.opacity = 0
            CATransaction.commit()
        }
        if let layer = number.layer {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.2
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: "rec.enter.opacity")
            layer.removeAnimation(forKey: "rec.enter.transform")
            if !reduce {
                let spring = CASpringAnimation(keyPath: "transform")
                spring.fromValue = NSValue(caTransform3D: RecordingMotion.scale(0.7, of: number))
                spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                spring.stiffness = 420
                spring.damping = 24
                spring.duration = spring.settlingDuration
                layer.add(spring, forKey: "rec.enter.transform")
            }
        }
        ring.drain(over: 1)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onCancel?()
        case 49, 36, 76: onStartNow?()
        default: super.keyDown(with: event)
        }
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    #if DEBUG
    var isRingDrainingForTesting: Bool { ring.isDraining }
    var leavingTextForTesting: String? { leaving.isHidden ? nil : leaving.stringValue }
    var numberScalesForTesting: Bool { number.layer?.animation(forKey: "rec.enter.transform") != nil }
    var numberFadesForTesting: Bool { number.layer?.animation(forKey: "rec.enter.opacity") != nil }
    #endif
}

/// The countdown's ring: a track, and the second's red arc that drains around it. Reduce Motion keeps it full.
private final class RecordingCountdownRing: NSView {
    private let track = CAShapeLayer(), arc = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for (layer, color) in [(track, NSColor(white: 1, alpha: 0.10)), (arc, RecordingBarStyle.record)] {
            layer.fillColor = nil
            layer.strokeColor = color.cgColor
            layer.lineWidth = 3
            layer.lineCap = .round
            layer.actions = RecordingMotion.noActions.merging(["path": NSNull(), "strokeEnd": NSNull()]) { $1 }
            self.layer?.addSublayer(layer)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // From twelve o'clock, clockwise.
        let path = CGMutablePath()
        let radius = min(bounds.width, bounds.height) / 2 - 7
        path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: radius, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for layer in [track, arc] {
            layer.frame = bounds
            layer.path = path
        }
    }

    /// Sharp on a Retina display: shape layers rasterize at their own scale.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        track.contentsScale = scale
        arc.contentsScale = scale
    }

    var isDraining: Bool { arc.animation(forKey: "rec.drain") != nil }

    func drain(over duration: CFTimeInterval) {
        guard window != nil, !RecordingMotion.reduceMotion else { arc.removeAnimation(forKey: "rec.drain"); arc.strokeEnd = 1; return }
        let drain = CABasicAnimation(keyPath: "strokeEnd")
        drain.fromValue = 1
        drain.toValue = 0
        drain.duration = duration
        drain.timingFunction = CAMediaTimingFunction(name: .linear)
        arc.add(drain, forKey: "rec.drain")
        arc.strokeEnd = 0
    }
}

// MARK: - Control pill

/// Lets NeatShot set the pointer while another app is in front, which macOS otherwise ignores even over NeatShot's own
/// windows. On while the recording controls show, so the pointer over them is an arrow rather than whatever the app
/// underneath last set. It's the window server's private "SetsCursorInBackground" property: without it, nothing changes.
enum BackgroundCursor {
    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetConnectionProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private static let functions: (DefaultConnection, SetConnectionProperty)? = {
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
        guard let connection = dlsym(everywhere, "_CGSDefaultConnection"), let set = dlsym(everywhere, "CGSSetConnectionProperty") else { return nil }
        return (unsafeBitCast(connection, to: DefaultConnection.self), unsafeBitCast(set, to: SetConnectionProperty.self))
    }()

    static var isAllowed = false {
        didSet {
            guard isAllowed != oldValue, let functions else { return }
            let id = functions.0()
            let value: CFBoolean = isAllowed ? kCFBooleanTrue : kCFBooleanFalse
            _ = functions.1(id, id, "SetsCursorInBackground" as CFString, value)
        }
    }
}

/// Under the recording frame: state, time, format, microphone level and the controls, in the setup bar's look.
/// Ticks change only what they show: the time once a second, the meter when a bar lights, never the layout.
final class RecordingControlPill: NSView {
    /// `starting`: the capture hasn't begun yet (rare: it warms up during the countdown).
    enum Phase: Equatable { case starting, recording, paused }

    var onPause: (() -> Void)?
    var onRestart: (() -> Void)?
    var onDiscard: (() -> Void)?
    var onStop: (() -> Void)?
    var onMarker: (() -> Void)?

    let options: RecordingOptions
    private(set) var phase: Phase = .recording
    private(set) var elapsed: TimeInterval = 0
    static let height: CGFloat = 52
    /// Room around the controls for their shadow: the window is this much larger than what shows.
    static let insets = NSEdgeInsets(top: 10, left: 20, bottom: 28, right: 20)
    private let card: RecordingHUDCard
    /// Inside a host app the bar is the Recording board's: timer, Pen, Pause, Discard, Stop, as text buttons in a pill.
    let board: Bool
    private var boardButtons: [String: EmbeddedBoardButton] = [:]
    static let boardHeight: CGFloat = 40
    private let dot = RecordingDotView()
    private let state = makeLabel("", size: 13, weight: .semibold, color: Theme.hudWarningText)
    private let time = NSTextField(labelWithString: "00:00")
    private let detail = makeLabel("", size: 12, weight: .medium, color: RecordingBarStyle.secondary)
    private let gifBadge = makeLabel("GIF", size: 11, weight: .bold, color: Theme.onBrand)
    private let progress = RecordingProgressView()
    private let meter = RecordingMeterView()
    private let noteCard = RecordingHUDCard(radius: 13, shadowBlur: 10, shadowOffset: 4)
    private let note = makeLabel("", size: 12, color: RecordingBarStyle.text)
    private var markerButton: RecordingPillButton!
    /// Drawing on the live screen while recording (`EmbeddedCapture`); hidden without `onPen`.
    private var penButton: RecordingPillButton!
    var onPen: (() -> Void)? {
        didSet {
            if board { boardButtons["pen"]?.isHidden = onPen == nil } else { penButton.isHidden = onPen == nil }
            shown = nil
            layoutContent()
        }
    }
    var penIsOn = false { didSet { penButton.isOn = penIsOn; boardButtons["pen"]?.isOn = penIsOn } }
    private var pauseButton: RecordingPillButton!
    private var restartButton: RecordingPillButton!
    private var discardButton: RecordingPillButton!
    private var stopButton: RecordingPillButton!
    /// What the phase and the GIF limit were last shown for; nil before the first update.
    private var shown: (phase: Phase, nearLimit: Bool, hours: Bool)?
    #if DEBUG
    private(set) var layoutsForTesting = 0, timeUpdatesForTesting = 0
    #endif
    /// The "frame and controls aren't recorded" note under the pill.
    var showsNote = false { didSet { if showsNote != oldValue { noteChanged() } } }
    /// The shortcut that pauses and resumes, named in Pause's tooltip.
    var pauseShortcut: String? { didSet { updatePauseTip() } }
    /// The Add Recording Marker shortcut, named in Add Marker's tooltip.
    var markerShortcut: String? { didSet { updateMarkerTip() } }
    private var markerFlash: DispatchWorkItem?

    init(options: RecordingOptions, stopShortcut: String?, board: Bool = false) {
        self.options = options
        self.board = board
        card = RecordingHUDCard(radius: board ? Self.boardHeight / 2 : 18)
        super.init(frame: .zero)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        setOverlayIdentifier("rec.pill")
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.toolbar)
        card.setAccessibilityLabel(L("Recording Controls"))
        addSubview(noteCard)
        addSubview(card)
        time.font = Theme.digits(15, .semibold)
        time.textColor = RecordingBarStyle.text
        time.setOverlayIdentifier("rec.pill.time")
        gifBadge.alignment = .center
        gifBadge.wantsLayer = true
        gifBadge.layer?.backgroundColor = Theme.brand.cgColor
        gifBadge.layer?.cornerRadius = 5
        note.alignment = .center
        noteCard.addSubview(note)
        for view in [dot, state, time, detail, gifBadge, progress, meter] as [NSView] { card.addSubview(view) }
        func button(_ style: RecordingPillButton.Style, _ symbol: String, _ text: String, _ label: String, _ id: String, _ action: Selector) -> RecordingPillButton {
            let button = RecordingPillButton(style: style, symbol: symbol, text: text, label: label, identifier: "rec.pill." + id, target: self, action: action)
            card.addSubview(button)
            return button
        }
        penButton = button(.control, "pencil.tip", L("Pen"), L("Draw on the Screen"), "pen", #selector(penClicked))
        penButton.toolTip = L("Draw on the screen; marks fade after 3 seconds")
        penButton.isHidden = true
        markerButton = button(.control, "flag", "", L("Add Marker"), "marker", #selector(markerClicked))
        markerButton.toolTip = L("Add Marker")
        pauseButton = button(.control, "pause.fill", L("Pause"), L("Pause Recording"), "pause", #selector(pauseClicked))
        // Pause and Resume take the same room, so the controls stay put.
        pauseButton.textSlot = max(RecordingPillButton.width(L("Pause")), RecordingPillButton.width(L("Resume")))
        restartButton = button(.control, "arrow.counterclockwise", "", L("Restart Recording"), "restart", #selector(restartClicked))
        discardButton = button(.control, "trash", "", L("Discard Recording"), "discard", #selector(discardClicked))
        stopButton = button(.stop, "stop.fill", L("Stop"), L("Stop Recording"), "stop", #selector(stopClicked))
        stopButton.trailingKey = stopShortcut
        stopButton.shortcut = stopShortcut
        if board { makeBoardControls(stopShortcut: stopShortcut) }
        card.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        update(phase: .recording, elapsed: 0, level: 0)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // The window is never key and another app is usually in front, so cursor rects don't apply: over the controls
    // the pointer is set by hand (BackgroundCursor lets it through).
    override func mouseEntered(with event: NSEvent) { NSCursor.arrow.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.arrow.set() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Only the controls take clicks; the note and the shadow's margin let them through.
        guard let view = super.hitTest(point), view !== self, !view.isDescendant(of: noteCard) else { return nil }
        return view
    }

    private var isGIF: Bool { options.format == .gif }
    /// The last seconds of a GIF, when the pill warns that it stops by itself.
    var isNearGIFLimit: Bool { isGIF && elapsed >= RecordingOptions.gifMaxDuration - 5 }
    /// The visible controls in the pill's coordinates; the window is placed by them.
    var controlsFrame: NSRect { card.frame }
    /// The controls and, while it shows, the note.
    var contentFrame: NSRect { noteCard.isHidden ? card.frame : card.frame.union(noteCard.frame) }

    func update(phase: Phase, elapsed: TimeInterval, level: Float) {
        self.phase = phase
        self.elapsed = elapsed
        let paused = phase == .paused, starting = phase == .starting
        let timeText = isGIF ? Format.duration(min(elapsed, RecordingOptions.gifMaxDuration)) + " / " + Format.duration(RecordingOptions.gifMaxDuration)
            : Format.duration(elapsed)
        if timeText != time.stringValue || shown == nil {
            time.stringValue = timeText
            card.setAccessibilityValue(paused ? L("Paused, %@", timeText) : starting ? L("Starting…") : timeText)
            #if DEBUG
            timeUpdatesForTesting += 1
            #endif
        }
        if isGIF { progress.fraction = CGFloat(min(1, elapsed / RecordingOptions.gifMaxDuration)) }
        meter.level = level
        let look = (phase: phase, nearLimit: isNearGIFLimit, hours: !isGIF && elapsed >= 3600)
        guard shown.map({ $0 != look }) ?? true else { return }
        let first = shown == nil
        shown = look
        dot.color = paused ? Theme.hudWarningText : starting ? RecordingBarStyle.muted : Theme.recording
        dot.pulses = phase == .recording
        state.stringValue = paused ? L("Paused") : starting ? L("Starting…") : ""
        state.textColor = starting ? RecordingBarStyle.secondary : Theme.hudWarningText
        // Nothing to pause or restart until it records; a marker only while it records.
        pauseButton.isEnabled = !starting
        restartButton.isEnabled = !starting
        markerButton.isEnabled = phase == .recording
        time.textColor = look.nearLimit ? Theme.hudWarningText : RecordingBarStyle.text
        progress.color = look.nearLimit ? Theme.hudWarningText : Theme.hudBrand
        detail.stringValue = L("MP4 · %d fps", options.framesPerSecond)
        pauseButton.symbol = paused ? "play.fill" : "pause.fill"
        pauseButton.text = paused ? L("Resume") : L("Pause")
        pauseButton.label = paused ? L("Resume Recording") : L("Pause Recording")
        pauseButton.emphasized = paused
        if let pause = boardButtons["pause"] {
            pause.title = paused ? L("Resume") : L("Pause")
            pause.setAccessibilityLabel(pauseButton.label)
            pause.isEnabled = !starting
        }
        updatePauseTip()
        card.setAccessibilityValue(paused ? L("Paused, %@", timeText) : starting ? L("Starting…") : timeText)
        note.stringValue = look.nearLimit ? L("A GIF stops at 30 seconds. Record a video for anything longer.")
            : L("The frame and these controls aren't recorded; clicks, keystrokes and the camera are.")
        layoutContent()
        if !first, look.nearLimit, window != nil { RecordingMotion.appear(noteCard, rise: 4, duration: 0.22) }
    }

    private func makeBoardControls(stopShortcut: String?) {
        card.setSurface(fill: EmbeddedBoardStyle.bar, border: EmbeddedBoardStyle.barBorder)
        time.font = Theme.digits(13)
        let controls: [(String, String, String, EmbeddedBoardButton.Look, Selector)] = [
            ("pen", L("Pen"), L("Draw on the screen; marks fade after 3 seconds"), .pen, #selector(penClicked)),
            ("pause", L("Pause"), L("Pause Recording"), .clear, #selector(pauseClicked)),
            ("discard", L("Discard"), L("Discard Recording"), .clear, #selector(discardClicked)),
            ("stop", L("Stop"), L("Stop Recording") + (stopShortcut.map { "  " + $0 } ?? ""), .primary, #selector(stopClicked))
        ]
        for (id, title, tip, look, action) in controls {
            let button = EmbeddedBoardButton(title: title, look: look, radius: 15, fontSize: 12, identifier: "rec.pill.board." + id, target: self, action: action)
            button.toolTip = tip
            card.addSubview(button)
            boardButtons[id] = button
        }
        boardButtons["pen"]?.isHidden = true
        for button in [markerButton, penButton, pauseButton, restartButton, discardButton, stopButton] { button?.isHidden = true }
    }

    private func updatePauseTip() {
        pauseButton.shortcut = pauseShortcut
        pauseButton.toolTip = pauseShortcut.map { pauseButton.label + "  " + $0 }
    }

    private func updateMarkerTip() {
        markerButton.shortcut = markerShortcut
        markerButton.toolTip = L("Add Marker") + (markerShortcut.map { "  " + $0 } ?? "")
    }

    /// A marker was added: the flag fills for a moment.
    func showMarkerAdded() {
        markerFlash?.cancel()
        markerButton.symbol = "flag.fill"
        markerButton.emphasized = true
        let work = DispatchWorkItem { [weak self] in
            self?.markerButton.symbol = "flag"
            self?.markerButton.emphasized = false
        }
        markerFlash = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func noteChanged() {
        if showsNote || isNearGIFLimit || window?.isVisible != true || noteCard.isHidden {
            noteCard.alphaValue = 1
            layoutContent()
            if showsNote, window != nil { RecordingMotion.appear(noteCard, rise: 4, duration: 0.22) }
            return
        }
        // The note fades before the pill gets smaller.
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            noteCard.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.showsNote else { return }
            self.layoutContent()
            self.noteCard.alphaValue = 1
        })
    }

    private func layoutContent() {
        #if DEBUG
        layoutsForTesting += 1
        #endif
        if board { layoutBoard(); return }
        let height = Self.height
        var x: CGFloat = 16
        var dividers: [CGFloat] = []
        func place(_ view: NSView, width: CGFloat, height h: CGFloat, gap: CGFloat) {
            view.frame = NSRect(x: x, y: round((height - h) / 2), width: width, height: h)
            x += width + gap
        }
        func divider() { x += 2; dividers.append(x); x += 1 + 10 }
        let showsState = phase != .recording
        if isGIF {
            dot.isHidden = true
            place(gifBadge, width: 34, height: 20, gap: 10)
            time.font = Theme.digits(13, .semibold)
            let timeWidth = RecordingPillButton.width("00:00 / 00:30", time.font!) + 2
            time.frame = NSRect(x: x, y: 22, width: timeWidth, height: 18)
            progress.frame = NSRect(x: x + 1, y: 13, width: timeWidth - 2, height: 4)
            progress.isHidden = false
            x += timeWidth + 12
            state.isHidden = true
            detail.isHidden = true
            meter.isHidden = true
        } else {
            gifBadge.isHidden = true
            progress.isHidden = true
            dot.isHidden = false
            place(dot, width: 10, height: 10, gap: 10)
            state.isHidden = !showsState
            if showsState { place(state, width: textWidth(state), height: 18, gap: 8) }
            // Wide enough for any time it will show, in digits of one width: it never moves as it counts.
            let timeWidth = RecordingPillButton.width(elapsed >= 3600 ? "00:00:00" : "00:00", time.font!) + 2
            place(time, width: timeWidth, height: 20, gap: 10)
            detail.isHidden = showsState
            if !showsState { place(detail, width: textWidth(detail), height: 17, gap: 6) }
            meter.isHidden = showsState || options.microphoneID == nil
            if !meter.isHidden {
                divider()
                place(meter, width: RecordingMeterView.width, height: 16, gap: 6)
            }
        }
        divider()
        let pen: [(RecordingPillButton, CGFloat)] = penButton.isHidden ? [] : [(penButton!, 2)]
        for (button, gap) in pen + [(markerButton!, 2), (pauseButton!, 2), (restartButton!, 2), (discardButton!, 6), (stopButton!, 0)] as [(RecordingPillButton, CGFloat)] {
            let size = button.intrinsicContentSize
            place(button, width: size.width, height: size.height, gap: gap)
        }
        let cardWidth = x + 8
        card.dividers = dividers

        let insets = Self.insets
        noteCard.isHidden = !(showsNote || isNearGIFLimit)
        let noteWidth = noteCard.isHidden ? 0 : textWidth(note) + 28
        let contentWidth = max(cardWidth, noteWidth)
        var y = insets.bottom
        if !noteCard.isHidden {
            noteCard.frame = NSRect(x: insets.left + round((contentWidth - noteWidth) / 2), y: y, width: noteWidth, height: 26)
            note.frame = NSRect(x: 10, y: 5, width: noteWidth - 20, height: 16)
            y += 26 + 8
        }
        card.frame = NSRect(x: insets.left + round((contentWidth - cardWidth) / 2), y: y, width: cardWidth, height: height)
        setFrameSize(NSSize(width: insets.left + contentWidth + insets.right, height: y + height + insets.top))
        onResize?()
    }

    /// The Recording board's bar: a pulsing dot, the time, the microphone's level, then Pen, Pause, Discard and Stop.
    private func layoutBoard() {
        let height = Self.boardHeight
        var x: CGFloat = 12
        var dividers: [CGFloat] = []
        for view in [state, detail, gifBadge, progress] as [NSView] { view.isHidden = true }
        dot.isHidden = false
        dot.frame = NSRect(x: x, y: round((height - 9) / 2), width: 9, height: 9)
        x += 9 + 6
        let timeWidth = RecordingPillButton.width(isGIF ? "00:00 / 00:00" : elapsed >= 3600 ? "00:00:00" : "00:00", time.font!) + 2
        time.frame = NSRect(x: x, y: round((height - 18) / 2), width: timeWidth, height: 18)
        x += timeWidth + 8
        meter.isHidden = options.microphoneID == nil
        if !meter.isHidden {
            // The meter view draws its bars 16 points in.
            meter.frame = NSRect(x: x + 6 - 16, y: round((height - 16) / 2), width: RecordingMeterView.width, height: 16)
            x += 6 + RecordingBarMeter.size.width + 6
        }
        dividers.append(x + 4)
        x += 4 + 1 + 4
        for id in ["pen", "pause", "discard", "stop"] {
            guard let button = boardButtons[id], !button.isHidden else { continue }
            let width = id == "pause" ? max(button.naturalWidth, ceil((L("Resume") as NSString).size(withAttributes: [.font: button.font12]).width) + 20)
                : button.naturalWidth
            button.frame = NSRect(x: x, y: 5, width: width, height: 30)
            x += width + 4
        }
        let cardWidth = x - 4 + 6
        card.dividers = dividers
        let insets = Self.insets
        noteCard.isHidden = !(showsNote || isNearGIFLimit)
        let noteWidth = noteCard.isHidden ? 0 : textWidth(note) + 28
        let contentWidth = max(cardWidth, noteWidth)
        var y = insets.bottom
        if !noteCard.isHidden {
            noteCard.frame = NSRect(x: insets.left + round((contentWidth - noteWidth) / 2), y: y, width: noteWidth, height: 26)
            note.frame = NSRect(x: 10, y: 5, width: noteWidth - 20, height: 16)
            y += 26 + 8
        }
        card.frame = NSRect(x: insets.left + round((contentWidth - cardWidth) / 2), y: y, width: cardWidth, height: height)
        setFrameSize(NSSize(width: insets.left + contentWidth + insets.right, height: y + height + insets.top))
        onResize?()
    }

    #if DEBUG
    /// The board bar's buttons in order, by title, as shown.
    var boardTitlesForTesting: [String] {
        ["pen", "pause", "discard", "stop"].compactMap { id in boardButtons[id].flatMap { $0.isHidden ? nil : $0.title } }
    }
    var visibleNeatShotButtonsForTesting: Int { buttonsForTesting.filter { !$0.isHidden }.count + (penButton.isHidden ? 0 : 1) }
    func pressBoardForTesting(_ id: String) { boardButtons[id]?.performClick(nil) }
    #endif

    /// The pill changed size; the window follows.
    var onResize: (() -> Void)?

    /// The controls rise into place as recording starts.
    func animateIn() {
        RecordingMotion.appear(card, rise: 8, scale: 0.97, duration: 0.28)
        if !noteCard.isHidden { RecordingMotion.appear(noteCard, rise: 4, duration: 0.3) }
    }

    @objc private func pauseClicked() { onPause?() }
    @objc private func restartClicked() { onRestart?() }
    @objc private func discardClicked() { onDiscard?() }
    @objc private func stopClicked() { onStop?() }
    @objc private func markerClicked() { onMarker?() }
    @objc private func penClicked() { onPen?() }

    #if DEBUG
    func pressForTesting(_ name: String) { descendant("rec.pill." + name, as: OverlayHUDButton.self)?.performClick(nil) }
    var timeTextForTesting: String { time.stringValue }
    var isNoteVisibleForTesting: Bool { !noteCard.isHidden }
    var isDotPulsingForTesting: Bool { dot.isPulsing }
    var meterRedrawsForTesting: Int { meter.redrawsForTesting }
    var cardDrawsForTesting: Int { card.drawsForTesting }
    var buttonDrawsForTesting: Int { [pauseButton, restartButton, discardButton, stopButton, markerButton].reduce(0) { $0 + $1.drawsForTesting } }
    /// Pause, Restart, Discard, Stop, then Add Marker.
    var buttonsForTesting: [RecordingPillButton] { [pauseButton, restartButton, discardButton, stopButton, markerButton] }
    var isMarkerFlashingForTesting: Bool { markerButton.emphasized }
    var timeFrameForTesting: NSRect { time.frame }
    #endif
}

/// A control of the pill, in the setup bar's look. Its resting fill is drawn with its content, once; hover fades a layer
/// over it (Stop also glows), and a press scales it to 0.96 and springs back. Neither redraws it.
final class RecordingPillButton: OverlayHUDButton {
    enum Style { case control, stop }

    let style: Style
    /// Resume: the pause control in its on look, as the setup bar's audio toggle.
    var emphasized = false { didSet { if emphasized != oldValue { needsDisplay = true } } }
    /// Room kept for the text, so Pause and Resume are the same width.
    var textSlot: CGFloat = 0 { didSet { invalidateIntrinsicContentSize() } }
    private let hoverLayer = CALayer()
    static let font = Theme.font(13, .semibold)
    static let keyFont = Theme.mono(11, .semibold)
    static let radius: CGFloat = 10
    #if DEBUG
    private(set) var drawsForTesting = 0
    #endif

    static func width(_ text: String, _ font: NSFont = font) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }

    init(style: Style, symbol: String?, text: String, label: String, identifier: String, target: AnyObject?, action: Selector) {
        self.style = style
        super.init(kind: style == .stop ? .primaryText : .iconText, symbol: symbol, text: text, label: label, identifier: identifier, target: target, action: action)
        // The base's press: scale to 0.96 and spring back, on the layer.
        animatesStates = true
        hoverLayer.actions = RecordingMotion.noActions
        hoverLayer.opacity = 0
        hoverLayer.cornerRadius = Self.radius
        hoverLayer.backgroundColor = NSColor(white: 1, alpha: style == .stop ? 0.12 : text.isEmpty ? 0.10 : 0.05).cgColor
        layer?.addSublayer(hoverLayer)
        if style == .stop, let layer {
            layer.shadowColor = RecordingBarStyle.record.cgColor
            layer.shadowRadius = 12
            layer.shadowOffset = CGSize(width: 0, height: -3)
            layer.shadowOpacity = 0
        }
        frame.size = intrinsicContentSize
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { false }

    private var keyCapWidth: CGFloat { trailingKey.map { max(20, Self.width($0, Self.keyFont) + 10) } ?? 0 }

    override var intrinsicContentSize: NSSize {
        switch style {
        case .control where text.isEmpty: return NSSize(width: 36, height: 36)
        case .control: return NSSize(width: 12 + 16 + 6 + max(textSlot, Self.width(text)) + 14, height: 36)
        case .stop: return NSSize(width: 13 + 10 + 8 + Self.width(text) + (trailingKey == nil ? 14 : 8 + keyCapWidth + 8), height: 36)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.frame = bounds
        if style == .stop { layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil) }
        CATransaction.commit()
    }

    /// Fades the hover layer (and Stop's glow): quicker in than out.
    override func hoverDidChange() {
        let hot = hovering && isEnabled
        let duration: CFTimeInterval = hot ? 0.12 : 0.18
        RecordingMotion.animate(hoverLayer, "opacity", to: Float(hot ? 1 : 0), duration: duration)
        hoverLayer.opacity = hot ? 1 : 0
        guard style == .stop, let layer else { return }
        RecordingMotion.animate(layer, "shadowOpacity", to: Float(hot ? 0.5 : 0), duration: duration)
        layer.shadowOpacity = hot ? 0.5 : 0
    }
    /// The press shows on the layer; NSButton's own highlight would redraw.
    override func highlightDidChange() {}

    #if DEBUG
    var isHoverShownForTesting: Bool { hoverLayer.opacity > 0 }
    #endif

    override func draw(_ dirtyRect: NSRect) {
        #if DEBUG
        drawsForTesting += 1
        #endif
        let path = NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius)
        switch style {
        case .stop:
            RecordingBarStyle.record.setFill()
            path.fill()
            NSColor.white.setFill()
            NSBezierPath(roundedRect: NSRect(x: 13, y: round(bounds.midY - 5), width: 10, height: 10), xRadius: 2.5, yRadius: 2.5).fill()
            let textWidth = Self.width(text)
            drawText(text, at: 31, color: .white)
            if let trailingKey {
                let cap = NSRect(x: 31 + textWidth + 8, y: round(bounds.midY - 10), width: keyCapWidth, height: 20)
                NSColor(white: 1, alpha: 0.22).setFill()
                NSBezierPath(roundedRect: cap, xRadius: 5, yRadius: 5).fill()
                let attributes: [NSAttributedString.Key: Any] = [.font: Self.keyFont, .foregroundColor: NSColor.white]
                let size = (trailingKey as NSString).size(withAttributes: attributes)
                (trailingKey as NSString).draw(at: NSPoint(x: round(cap.midX - size.width / 2), y: round(cap.midY - size.height / 2)), withAttributes: attributes)
            }
        case .control:
            if emphasized { RecordingBarStyle.audioOn.setFill(); path.fill() }
            else if !text.isEmpty { RecordingBarStyle.well.setFill(); path.fill() }
            let color = !isEnabled ? RecordingBarStyle.muted : emphasized ? RecordingBarStyle.audioOnGlyph : RecordingBarStyle.text
            // Icon and text centered together, in the room kept for the longer of Pause and Resume.
            let start = text.isEmpty ? bounds.midX - 8 : round((bounds.width - (16 + 6 + Self.width(text))) / 2)
            if let symbol, let image = NSImage.symbol(symbol, size: 14, weight: .semibold)?.tinted(color) {
                image.draw(in: NSRect(x: round(start + 8 - image.size.width / 2), y: round(bounds.midY - image.size.height / 2),
                                      width: image.size.width, height: image.size.height))
            }
            if !text.isEmpty { drawText(text, at: start + 22, color: emphasized ? .white : RecordingBarStyle.text) }
        }
    }

    private func drawText(_ text: String, at x: CGFloat, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: x, y: round(bounds.midY - size.height / 2)), withAttributes: attributes)
    }
}

/// The red (or, paused, amber) recording dot. While recording it pulses gently on its layer; never with Reduce Motion.
final class RecordingDotView: NSView {
    var color: NSColor = Theme.recording { didSet { if color != oldValue { needsDisplay = true } } }
    var pulses = false { didSet { if pulses != oldValue { updatePulse() } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePulse()
    }

    var isPulsing: Bool { layer?.animation(forKey: "rec.pulse") != nil }

    private func updatePulse() {
        guard let layer else { return }
        guard pulses, window != nil, !RecordingMotion.reduceMotion else { layer.removeAnimation(forKey: "rec.pulse"); return }
        guard !isPulsing else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.4
        pulse.duration = 0.9
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Kept while the window is off screen, so it carries on when it comes back.
        pulse.isRemovedOnCompletion = false
        layer.add(pulse, forKey: "rec.pulse")
    }

    override func draw(_ dirtyRect: NSRect) {
        let side = min(bounds.width, bounds.height)
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)).fill()
    }
}

/// The thin bar of a GIF's time against its limit; redrawn only when its fill moves by a pixel.
final class RecordingProgressView: NSView {
    var fraction: CGFloat = 0 {
        didSet { if abs(fraction - oldValue) * bounds.width * (window?.backingScaleFactor ?? 2) >= 1 || fraction == 0 || fraction == 1 { needsDisplay = true } }
    }
    var color: NSColor = Theme.hudBrand { didSet { if color != oldValue { needsDisplay = true } } }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 1, alpha: 0.16).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        color.setFill()
        let filled = NSRect(x: 0, y: 0, width: bounds.width * max(0, min(1, fraction)), height: bounds.height)
        NSBezierPath(roundedRect: filled, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}

/// Microphone icon with the setup bar's four-bar meter, which redraws only when the number of lit bars changes.
final class RecordingMeterView: NSView {
    static let width: CGFloat = 16 + RecordingBarMeter.size.width
    private let bars = RecordingBarMeter()
    var level: Float {
        get { bars.level }
        set { bars.level = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addSubview(bars)
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
        setAccessibilityLabel(L("Microphone Level"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let size = RecordingBarMeter.size
        bars.frame = NSRect(x: 16, y: round((newSize.height - size.height) / 2), width: size.width, height: size.height)
    }

    #if DEBUG
    var redrawsForTesting: Int { bars.redrawsForTesting }
    #endif

    override func draw(_ dirtyRect: NSRect) {
        guard let mic = NSImage.symbol("mic.fill", size: 11, weight: .medium) else { return }
        mic.tinted(RecordingBarStyle.secondary).draw(in: NSRect(x: 0, y: round(bounds.midY - mic.size.height / 2), width: mic.size.width, height: mic.size.height))
    }
}

// MARK: - Finishing

/// In the controls' place while a stopped recording is saved, or made into a GIF: a ring and what is happening, shown
/// only when that takes a moment. The ring turns while the file is written and fills with the GIF's progress; Reduce
/// Motion keeps it still and lets it breathe. Progress changes the ring and the percentage, never the layout.
final class RecordingFinishingView: NSView {
    static let height: CGFloat = 40
    /// Room around the card for its shadow, as the pill's.
    static let insets = RecordingControlPill.insets
    private let card = RecordingHUDCard(radius: 20, shadowBlur: 16, shadowOffset: 8)
    private let ring = RecordingFinishingRing()
    private let label = makeLabel("", size: 13, weight: .semibold, color: RecordingBarStyle.text)
    private let percent = NSTextField(labelWithString: "")
    /// The GIF's progress, 0…1; nil while the video file is written.
    var progress: Double? { didSet { if progress != oldValue { update(relayout: (progress == nil) != (oldValue == nil)) } } }
    /// The card changed size; the window follows.
    var onResize: (() -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        setOverlayIdentifier("rec.finishing")
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.progressIndicator)
        percent.font = Theme.digits(12, .semibold)
        percent.textColor = RecordingBarStyle.secondary
        percent.alignment = .right
        addSubview(card)
        for view in [ring, label, percent] as [NSView] { card.addSubview(view) }
        update(relayout: true)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The visible card in the view's coordinates; the window is placed by it.
    var cardFrame: NSRect { card.frame }

    private static func percentText(_ value: Double) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: max(0, min(1, value))), number: .percent)
    }

    private func update(relayout: Bool) {
        ring.progress = progress
        label.stringValue = progress == nil ? L("Saving recording…") : L("Making GIF…")
        percent.stringValue = progress.map(Self.percentText) ?? ""
        percent.isHidden = progress == nil
        card.setAccessibilityLabel(label.stringValue)
        card.setAccessibilityValue(progress == nil ? nil : percent.stringValue)
        guard relayout else { return }
        let height = Self.height
        var x: CGFloat = 14
        ring.frame = NSRect(x: x, y: round((height - 16) / 2), width: 16, height: 16)
        x += 16 + 9
        let labelWidth = textWidth(label)
        label.frame = NSRect(x: x, y: round((height - 18) / 2), width: labelWidth, height: 18)
        x += labelWidth
        if progress != nil {
            // As wide as the widest it shows, so it never moves as it counts.
            let width = RecordingPillButton.width(Self.percentText(1), percent.font!) + 2
            percent.frame = NSRect(x: x + 8, y: round((height - 17) / 2), width: width, height: 17)
            x += 8 + width
        }
        let insets = Self.insets
        card.frame = NSRect(x: insets.left, y: insets.bottom, width: x + 16, height: height)
        setFrameSize(NSSize(width: insets.left + card.frame.width + insets.right, height: insets.bottom + height + insets.top))
        onResize?()
    }

    func animateIn() { RecordingMotion.appear(card, rise: 4, scale: 0.97, duration: 0.22) }

    #if DEBUG
    var textForTesting: String { label.stringValue }
    var percentTextForTesting: String? { percent.isHidden ? nil : percent.stringValue }
    var isSpinningForTesting: Bool { ring.isSpinning }
    var isBreathingForTesting: Bool { ring.isBreathing }
    var ringFillForTesting: CGFloat { ring.fill }
    #endif
}

/// The finishing card's ring: a track, and an arc that turns (breathes with Reduce Motion) or fills to the progress.
private final class RecordingFinishingRing: NSView {
    private let track = CAShapeLayer(), arc = CAShapeLayer()
    var progress: Double? { didSet { if progress != oldValue { update() } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for (layer, color) in [(track, NSColor(white: 1, alpha: 0.14)), (arc, Theme.hudBrand)] {
            layer.fillColor = nil
            layer.strokeColor = color.cgColor
            layer.lineWidth = 2.5
            layer.lineCap = .round
            layer.actions = RecordingMotion.noActions.merging(["path": NSNull(), "strokeEnd": NSNull()]) { $1 }
            self.layer?.addSublayer(layer)
        }
        update()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // From twelve o'clock, clockwise.
        let path = CGMutablePath()
        let radius = min(bounds.width, bounds.height) / 2 - 1.5
        path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: radius, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for layer in [track, arc] {
            layer.frame = bounds
            layer.path = path
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        track.contentsScale = scale
        arc.contentsScale = scale
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        update()
    }

    var isSpinning: Bool { arc.animation(forKey: "rec.spin") != nil }
    var isBreathing: Bool { arc.animation(forKey: "rec.breathe") != nil }
    var fill: CGFloat { arc.strokeEnd }

    private func update() {
        if let progress {
            arc.removeAnimation(forKey: "rec.spin")
            arc.removeAnimation(forKey: "rec.breathe")
            arc.strokeEnd = CGFloat(max(0.02, min(1, progress)))
            return
        }
        arc.strokeEnd = 0.28
        guard window != nil else { return }
        if RecordingMotion.reduceMotion {
            arc.removeAnimation(forKey: "rec.spin")
            guard !isBreathing else { return }
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 1
            breathe.toValue = 0.35
            breathe.duration = 0.9
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breathe.isRemovedOnCompletion = false
            arc.add(breathe, forKey: "rec.breathe")
        } else {
            arc.removeAnimation(forKey: "rec.breathe")
            guard !isSpinning else { return }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * CGFloat.pi
            spin.duration = 0.9
            spin.repeatCount = .infinity
            spin.isRemovedOnCompletion = false
            arc.add(spin, forKey: "rec.spin")
        }
    }
}
