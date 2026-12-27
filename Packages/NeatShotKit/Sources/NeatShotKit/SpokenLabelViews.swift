import Cocoa

// What spoken labels show over a canvas: the listening capsule (✕, the level, ✓), the finishing pill, the words heard
// so far where they'll land, one-line notes, and the tip offering the microphone; and the editor toolbar's switch.

/// Over a canvas, above its scroll view, so the capsule keeps its size at any zoom. Only the capsule and the tip take
/// clicks; everything else goes through to the canvas.
final class SpokenLabelOverlayView: NSView {
    struct Capsule {
        let session: SpokenLabelSession
        /// The listening capsule, where it would be; the finishing pill draws in around its middle.
        var frame: CGRect
    }
    struct Pill: Equatable {
        var text: String
        var frame: CGRect
    }
    struct Tip: Equatable {
        var frame: CGRect
        var detail: String
    }
    struct Content {
        /// Document points to this view's.
        var transform: CGAffineTransform
        /// The words heard so far, as the labels they'll become: see-through until they land.
        var previews: [AnnotationItem] = []
        var capsules: [Capsule] = []
        var pills: [Pill] = []
        var tip: Tip?
    }

    var onCancel: ((SpokenLabelSession) -> Void)?
    var onStop: ((SpokenLabelSession) -> Void)?
    var onTurnOn: (() -> Void)?
    var onDismissTip: (() -> Void)?
    private var transform = CGAffineTransform.identity
    private(set) var previews: [AnnotationItem] = []
    private var capsuleViews: [ObjectIdentifier: SpokenLabelCapsuleView] = [:]
    private var pillViews: [SpokenLabelPillView] = []
    private(set) var tipView: SpokenLabelTipView?

    var capsules: [SpokenLabelCapsuleView] { Array(capsuleViews.values) }
    var pills: [Pill] { pillViews.map(\.pill) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    /// Whether a click at `point`, in window coordinates, lands on the capsule or the tip.
    func takesClick(at point: NSPoint) -> Bool {
        guard let superview, !isHidden else { return false }
        return hitTest(superview.convert(point, from: nil)) != nil
    }

    func show(_ content: Content) {
        transform = content.transform
        previews = content.previews
        needsDisplay = true

        var kept: [ObjectIdentifier: SpokenLabelCapsuleView] = [:]
        for capsule in content.capsules {
            let id = ObjectIdentifier(capsule.session)
            let view = capsuleViews[id] ?? makeCapsule(for: capsule.session)
            view.place(capsule.frame, transcribing: capsule.session.phase == .transcribing)
            view.level = SpokenLabelControls.displayLevel(capsule.session.level)
            kept[id] = view
        }
        for (id, view) in capsuleViews where kept[id] == nil { view.removeFromSuperview() }
        capsuleViews = kept

        if pillViews.map(\.pill) != content.pills {
            pillViews.forEach(fadeOut)
            pillViews = content.pills.map { pill in
                let view = SpokenLabelPillView(pill)
                addSubview(view)
                return view
            }
        }

        if let tip = content.tip {
            if let existing = tipView, existing.detailText != tip.detail {
                existing.removeFromSuperview()
                tipView = nil
            }
            let view = tipView ?? makeTip(detail: tip.detail)
            view.frame = tip.frame
        } else if let tipView {
            fadeOut(tipView)
            self.tipView = nil
        }
    }

    func setLevel(_ level: Double, for session: SpokenLabelSession) {
        capsuleViews[ObjectIdentifier(session)]?.level = SpokenLabelControls.displayLevel(level)
    }

    private func makeCapsule(for session: SpokenLabelSession) -> SpokenLabelCapsuleView {
        let view = SpokenLabelCapsuleView()
        view.onCancel = { [weak self, weak session] in
            if let session { self?.onCancel?(session) }
        }
        view.onStop = { [weak self, weak session] in
            if let session { self?.onStop?(session) }
        }
        addSubview(view)
        return view
    }

    private func makeTip(detail: String) -> SpokenLabelTipView {
        let tip = SpokenLabelTipView(detail: detail)
        tip.onTurnOn = { [weak self] in self?.onTurnOn?() }
        tip.onDismiss = { [weak self] in self?.onDismissTip?() }
        addSubview(tip)
        tipView = tip
        return tip
    }

    private func fadeOut(_ view: NSView) {
        guard !Motion.isReduced, window != nil else { return view.removeFromSuperview() }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            view.animator().alphaValue = 0
        }, completionHandler: { view.removeFromSuperview() })
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !previews.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.concatenate(transform)
        context.setAlpha(0.75)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        let bounds = self.bounds.applying(transform.inverted())
        for item in previews { AnnotationRenderer.draw(item, in: bounds, assets: RenderAssets(mosaic: nil, blur: nil), shadowScale: transform.a) }
        context.endTransparencyLayer()
        context.restoreGState()
    }
}

/// Near-opaque dark glass with a hairline edge and a soft shadow, so it stays crisp on a light page instead of going
/// gray.
class SpokenLabelGlassView: NSView {
    private let surface = CAGradientLayer()
    private let radius: CGFloat

    init(cornerRadius: CGFloat) {
        radius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        let layer = self.layer!
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = 0.32
        layer.shadowRadius = 5
        layer.shadowOffset = CGSize(width: 0, height: -3)
        surface.colors = [NSColor(srgbRed: 0.106, green: 0.125, blue: 0.157, alpha: 0.95).cgColor,
                          NSColor(srgbRed: 0.047, green: 0.059, blue: 0.078, alpha: 0.95).cgColor]
        surface.startPoint = CGPoint(x: 0.5, y: 1)
        surface.endPoint = CGPoint(x: 0.5, y: 0)
        surface.cornerRadius = cornerRadius
        surface.borderWidth = 1
        surface.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        layer.insertSublayer(surface, at: 0)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var frame: NSRect {
        didSet { if frame.size != oldValue.size { needsLayout = true } }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.frame = bounds
        surface.cornerRadius = min(radius, bounds.height / 2)
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: surface.cornerRadius, cornerHeight: surface.cornerRadius, transform: nil)
        CATransaction.commit()
    }
}

/// The listening capsule: ✕, the level and ✓ on the glass. Once the pause is heard it draws in to a narrower pill,
/// its bars still, with a light running through them until the words land.
final class SpokenLabelCapsuleView: SpokenLabelGlassView {
    var onCancel: (() -> Void)?
    var onStop: (() -> Void)?
    /// 0…1, as the bars show it.
    var level: Double = 0 {
        didSet { if level != oldValue, !isTranscribing { layoutBars(animated: true) } }
    }
    private(set) var isTranscribing = false
    private var bars: [CALayer] = []
    let cancelButton = SpokenLabelCapsuleButton(symbol: "xmark.circle.fill", label: L("Cancel"))
    let stopButton = SpokenLabelCapsuleButton(symbol: "checkmark.circle.fill", label: L("Done"))
    /// The resting white of a finishing bar, and the brand blue the light lifts it to.
    private static let barRest = NSColor(white: 1, alpha: 0.28)
    private static let barLit = Theme.hudBrand

    init() {
        super.init(cornerRadius: SpokenLabelControls.size.height / 2)
        bars = (0..<SpokenLabelControls.barCount).map { _ in
            let bar = CALayer()
            bar.backgroundColor = NSColor.white.cgColor
            bar.cornerRadius = SpokenLabelControls.barWidth / 2
            layer?.addSublayer(bar)
            return bar
        }
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        stopButton.target = self
        stopButton.action = #selector(stop)
        addSubview(cancelButton)
        addSubview(stopButton)
        identifier = NSUserInterfaceItemIdentifier("spokenLabels.capsule")
        cancelButton.identifier = NSUserInterfaceItemIdentifier("spokenLabels.cancel")
        stopButton.identifier = NSUserInterfaceItemIdentifier("spokenLabels.done")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Listening for a label"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// The capsule between the buttons takes the click, so no shape starts under it.
    override func mouseDown(with event: NSEvent) {}

    @objc private func cancel() { onCancel?() }
    @objc private func stop() { onStop?() }

    /// At `capsule` while listening; the finishing pill around its middle while the words come.
    func place(_ capsule: CGRect, transcribing: Bool) {
        let changed = transcribing != isTranscribing
        if changed, !Motion.isReduced { RecordingMotion.crossFade(self, duration: 0.16) }
        isTranscribing = transcribing
        frame = transcribing ? SpokenLabelControls.finishingFrame(around: capsule) : capsule
        cancelButton.isHidden = transcribing
        stopButton.isHidden = transcribing
        setAccessibilityLabel(transcribing ? L("Adding the label") : L("Listening for a label"))
        needsLayout = true
        if changed { transcribing ? runLight() : bars.forEach { $0.removeAllAnimations() } }
    }

    /// The capsule in this view's coordinates: the bars and buttons sit where they would in the full capsule.
    private var capsule: CGRect {
        CGRect(x: bounds.midX - SpokenLabelControls.size.width / 2, y: bounds.midY - SpokenLabelControls.size.height / 2,
               width: SpokenLabelControls.size.width, height: SpokenLabelControls.size.height)
    }

    override func layout() {
        super.layout()
        cancelButton.frame = SpokenLabelControls.cancelRect(in: capsule)
        stopButton.frame = SpokenLabelControls.stopRect(in: capsule)
        layoutBars(animated: false)
    }

    private func layoutBars(animated: Bool) {
        let capsule = self.capsule, reduceMotion = Motion.isReduced
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.08)
        for (index, x) in SpokenLabelControls.barXs(in: capsule).enumerated() {
            let height: CGFloat
            if isTranscribing {
                let bar = SpokenLabelControls.finishingBar(index: index, time: 0, reduceMotion: reduceMotion)
                height = bar.height
                bars[index].backgroundColor = (Self.barRest.blended(withFraction: bar.glow, of: Self.barLit) ?? Self.barRest).cgColor
            } else {
                height = SpokenLabelControls.barHeight(index: index, level: level, in: capsule)
                bars[index].backgroundColor = NSColor.white.cgColor
            }
            bars[index].bounds = CGRect(x: 0, y: 0, width: SpokenLabelControls.barWidth, height: height)
            bars[index].position = CGPoint(x: x + SpokenLabelControls.barWidth / 2, y: capsule.midY)
        }
        CATransaction.commit()
    }

    /// The light running through the still bars: one pass of `finishingPeriod`, repeated, sampled from
    /// `SpokenLabelControls.finishingBar`. Under Reduce Motion the bars hold still.
    private func runLight() {
        guard !Motion.isReduced else { return }
        let steps = 24, period = SpokenLabelControls.finishingPeriod
        for (index, bar) in bars.enumerated() {
            let samples = (0...steps).map { SpokenLabelControls.finishingBar(index: index, time: period * Double($0) / Double(steps), reduceMotion: false) }
            let height = CAKeyframeAnimation(keyPath: "bounds.size.height")
            height.values = samples.map { $0.height }
            let color = CAKeyframeAnimation(keyPath: "backgroundColor")
            color.values = samples.map { (Self.barRest.blended(withFraction: $0.glow, of: Self.barLit) ?? Self.barRest).cgColor }
            let group = CAAnimationGroup()
            group.animations = [height, color]
            group.duration = period
            group.repeatCount = .infinity
            bar.add(group, forKey: "light")
        }
    }
}

/// ✕ or ✓ in the capsule: a white symbol on a faint disc that brightens under the pointer.
final class SpokenLabelCapsuleButton: NSButton {
    private let symbol: String
    private var tracking: NSTrackingArea?
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    init(symbol: String, label: String) {
        self.symbol = symbol
        super.init(frame: .zero)
        title = ""
        isBordered = false
        bezelStyle = .regularSquare
        refusesFirstResponder = true
        toolTip = label
        setAccessibilityLabel(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isHighlighted: Bool { didSet { if isHighlighted != oldValue { needsDisplay = true } } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let disc = NSColor.white.withAlphaComponent(hovering || isHighlighted ? 0.4 : 0.2)
        let configuration = NSImage.SymbolConfiguration(pointSize: bounds.height, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white, disc]))
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration),
              image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height))
    }
}

/// A one-line note on the glass: the guide beside the capsule, or why a label wasn't added.
final class SpokenLabelPillView: SpokenLabelGlassView {
    static let font = Theme.font(13, .medium)

    static func size(for text: String) -> CGSize {
        let size = (text as NSString).size(withAttributes: [.font: font])
        return CGSize(width: ceil(size.width) + 24, height: ceil(size.height) + 14)
    }

    let pill: SpokenLabelOverlayView.Pill

    init(_ pill: SpokenLabelOverlayView.Pill) {
        self.pill = pill
        super.init(cornerRadius: 9)
        frame = pill.frame
        let label = NSTextField(labelWithString: pill.text)
        label.font = Self.font
        label.textColor = .white
        label.lineBreakMode = .byClipping
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                                     label.centerYAnchor.constraint(equalTo: centerYAnchor)])
        identifier = NSUserInterfaceItemIdentifier("spokenLabels.note")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(pill.text)
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: pill.text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Notes are read, never clicked.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The tip a first shape shows before macOS has asked about the microphone: what spoken labels do, and the button
/// that turns them on, which is what asks.
final class SpokenLabelTipView: SpokenLabelGlassView {
    static let width: CGFloat = 300

    static func detail(usesCloud: Bool) -> String {
        if usesCloud {
            return L("After you draw a shape, NeatShot listens and adds what you say beside it. Your voice goes to Soniox using your API key.")
        }
        return L("After you draw a shape, NeatShot listens on this Mac and adds what you say beside it.")
    }

    static func size(for detail: String) -> CGSize {
        let tip = SpokenLabelTipView(detail: detail)
        tip.translatesAutoresizingMaskIntoConstraints = false
        tip.widthAnchor.constraint(equalToConstant: width).isActive = true
        tip.layoutSubtreeIfNeeded()
        return CGSize(width: width, height: ceil(tip.fittingSize.height))
    }

    let detailText: String
    var onTurnOn: (() -> Void)?
    var onDismiss: (() -> Void)?
    let turnOnButton = ENButton(L("Turn On"), style: .hudPrimary, size: .small)
    let notNowButton = ENButton(L("Not Now"), style: .hud, size: .small)

    init(detail detailText: String = SpokenLabelTipView.detail(usesCloud: false)) {
        self.detailText = detailText
        super.init(cornerRadius: 12)
        let icon = NSImageView(image: NSImage.symbol("mic.fill", size: 13, weight: .semibold) ?? NSImage())
        icon.contentTintColor = Theme.hudBrand
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let title = makeLabel(L("Label shapes by speaking"), size: 13, weight: .semibold, color: Theme.hudText)
        let detail = makeLabel(detailText, size: 12, color: Theme.hudSecondaryText, lines: 3)
        detail.preferredMaxLayoutWidth = Self.width - 28
        turnOnButton.target = self
        turnOnButton.action = #selector(turnOn)
        notNowButton.target = self
        notNowButton.action = #selector(dismiss)
        let stack = NSStackView.vertical([NSStackView.horizontal([icon, title], spacing: 6), detail,
                                          NSStackView.horizontal([Spacer(), notNowButton, turnOnButton], spacing: 8)], spacing: 8)
        for row in stack.arrangedSubviews { row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        addSubview(stack)
        stack.pinEdges(to: self, insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
        identifier = NSUserInterfaceItemIdentifier("spokenLabels.tip")
        turnOnButton.identifier = NSUserInterfaceItemIdentifier("spokenLabels.tip.turnOn")
        notNowButton.identifier = NSUserInterfaceItemIdentifier("spokenLabels.tip.notNow")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Label shapes by speaking"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}

    @objc private func turnOn() { onTurnOn?() }
    @objc private func dismiss() { onDismiss?() }
}

/// The editor toolbar's "Speak After Each Shape" switch: the mic, filled in the brand color while shapes listen. A dot
/// marks a microphone that's off for NeatShot in System Settings.
final class SpokenLabelToggle: NSView {
    let button: SymbolButton
    private let dot = Dot()

    private final class Dot: NSView {
        override func draw(_ dirtyRect: NSRect) {
            Theme.attentionMark.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
    }

    init(target: AnyObject, action: Selector) {
        button = SymbolButton(symbol: "mic", label: L("Speak After Each Shape"), side: 30, target: target, action: action)
        button.animatesStates = true
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        dot.frame = NSRect(x: 20, y: 20, width: 6, height: 6)
        addSubview(dot)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 30), heightAnchor.constraint(equalToConstant: 30),
            button.leadingAnchor.constraint(equalTo: leadingAnchor), button.topAnchor.constraint(equalTo: topAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private(set) var availability: SpokenLabelAvailability?

    func show(_ availability: SpokenLabelAvailability, warning: String? = nil) {
        self.availability = availability
        switch availability {
        case .on: button.symbolName = "mic.fill"
        case .off: button.symbolName = "mic.slash"
        case .needsMicrophone, .microphoneDenied: button.symbolName = "mic"
        }
        button.tint = availability == .on ? Theme.brandText : nil
        dot.isHidden = availability != .microphoneDenied && !(availability == .on && warning != nil)
        switch availability {
        case .on: button.toolTip = warning ?? L("Speak After Each Shape: On")
        case .off, .needsMicrophone: button.toolTip = L("Speak After Each Shape: Off")
        case .microphoneDenied: button.toolTip = L("Microphone access is off. Turn it on in System Settings › Privacy & Security › Microphone.")
        }
        button.setAccessibilityValue(availability == .on ? L("On") : L("Off"))
    }
}

/// Settings › Annotation's "Speak After Each Shape" switch. Turning it on asks macOS for the microphone if it hasn't
/// asked yet; it follows the editor's mic.
final class SpokenLabelSettingsSwitch: NSSwitch {
    private let settings: AppSettings
    private var observer: NSObjectProtocol?

    init(settings: AppSettings) {
        self.settings = settings
        super.init(frame: .zero)
        controlSize = .regular
        identifier = NSUserInterfaceItemIdentifier("settings.speakAfterEachShape")
        setAccessibilityLabel(L("Speak After Each Shape"))
        state = settings.speaksAfterEachShape ? .on : .off
        target = self
        action = #selector(switched)
        observer = NotificationCenter.default.addObserver(forName: .settingsChanged, object: settings, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.state = self.settings.speaksAfterEachShape ? .on : .off
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { observer.map(NotificationCenter.default.removeObserver) }

    @objc private func switched() {
        settings.speaksAfterEachShape = state == .on
        if state == .on { SpokenLabelController.askForMicrophone(settings) }
    }
}
