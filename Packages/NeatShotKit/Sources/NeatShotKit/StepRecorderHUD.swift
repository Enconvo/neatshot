import Cocoa

enum RecUI {
    /// Gives a control a stable identifier for UI tests and accessibility.
    static func identify(_ view: NSView, _ identifier: String) {
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
        view.setAccessibilityIdentifier(identifier)
    }
}

/// The recording bar's surface colors for the other screenshot-time HUDs; opaque with Reduce Transparency.
enum RecSurfaceStyle {
    static let fill = NSColor(name: nil) { _ in RecordingBarStyle.fill.withAlphaComponent(Theme.reducesTransparency ? 1 : RecordingBarStyle.fill.alphaComponent) }
    static let popoverFill = NSColor(name: nil) { _ in
        RecordingBarStyle.popoverFill.withAlphaComponent(Theme.reducesTransparency ? 1 : RecordingBarStyle.popoverFill.alphaComponent)
    }
}

/// Scales a layer-backed control to 0.96 while pressed and springs it back, like the recording bar's buttons.
/// Reduce Motion: no scale.
func animatePressScale(_ view: NSView, pressed: Bool) {
    guard let layer = view.layer else { return }
    let target = pressed && !RecordingMotion.reduceMotion ? RecordingMotion.scale(0.96, of: view) : CATransform3DIdentity
    let animation: CABasicAnimation
    if pressed {
        animation = CABasicAnimation(keyPath: "transform")
        animation.duration = 0.09
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    } else {
        let spring = CASpringAnimation(keyPath: "transform")
        spring.stiffness = 520
        spring.damping = 22
        spring.duration = spring.settlingDuration
        animation = spring
    }
    animation.fromValue = NSValue(caTransform3D: layer.presentation()?.transform ?? layer.transform)
    animation.toValue = NSValue(caTransform3D: target)
    layer.add(animation, forKey: "rec.press")
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.transform = target
    CATransaction.commit()
}

/// The always-dark rounded HUD surface, drawn in `draw(_:)` so snapshots include it.
class RecHUDSurface: NSView {
    var cornerRadius: CGFloat
    var fill: NSColor
    var border: NSColor? = Theme.hudBorder

    init(cornerRadius: CGFloat = Theme.hudRadius, fill: NSColor = Theme.hudBackground) {
        self.cornerRadius = cornerRadius; self.fill = fill
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The recording bar's fill and hairline border. Opt-in: the countdown and keystroke HUDs keep their look.
    func adoptRecordingBarLook(fill: NSColor = RecSurfaceStyle.fill) {
        self.fill = fill
        border = RecordingBarStyle.border
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = min(cornerRadius, bounds.height / 2)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        fill.setFill(); path.fill()
        if let border { border.setStroke(); path.lineWidth = 1; path.stroke() }
    }
}

/// The divider between the HUD's groups.
private final class RecDivider: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Theme.hudDivider.setFill()
        bounds.fill()
    }
}

/// The step card's surface: tells the HUD when the pointer arrives or clicks, so the card can make way.
private final class RecStepCardSurface: RecHUDSurface {
    var onPointer: (() -> Void)?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { onPointer?() }
    override func mouseDown(with event: NSEvent) { onPointer?() }
}

/// Capsule-shaped HUD button from the recorder and scroll designs.
final class RecPillButton: NSButton {
    enum Kind { case plain, primary, outline, warningOutline }
    var kind: Kind { didSet { needsDisplay = true } }
    var symbolName: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var pill = true
    private let height: CGFloat
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(_ title: String, kind: Kind = .plain, symbol: String? = nil, height: CGFloat = 32, target: AnyObject? = nil, action: Selector? = nil) {
        self.kind = kind; self.symbolName = symbol; self.height = height
        super.init(frame: .zero)
        self.title = title
        self.target = target; self.action = action
        isBordered = false; bezelStyle = .regularSquare; setButtonType(.momentaryPushIn)
        translatesAutoresizingMaskIntoConstraints = false
        focusRingType = .default
        // Its own layer, so hover cross-fades and the press scales without touching the HUD around it.
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    override var isHighlighted: Bool { didSet { if isHighlighted != oldValue { needsDisplay = true } } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    /// Hover redraws only this button, cross-faded: quick in, a little slower out.
    private func setHovering(_ value: Bool) {
        guard value != hovering else { return }
        hovering = value
        RecordingMotion.crossFade(self, duration: value ? 0.12 : 0.18)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return super.mouseDown(with: event) }
        animatePressScale(self, pressed: true)
        // Tracks the press until the mouse goes up, and sends the action.
        super.mouseDown(with: event)
        animatePressScale(self, pressed: false)
    }

    /// A button hidden or removed while hovered gets no mouse-exited event.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { hovering = false }
    }

    #if DEBUG
    var isHoveringForTesting: Bool { hovering }
    func setHoveringForTesting(_ value: Bool) { setHovering(value) }
    #endif

    /// 13 pt in the 34 pt scroll capture and 32 pt recorder buttons, 12 pt in outlined and smaller ones (the
    /// design's 32 pt "Auto" and "Add" buttons).
    var labelFont: NSFont {
        Theme.font(height >= 32 && kind != .outline && kind != .warningOutline ? 13 : 12, kind == .primary ? .bold : .regular)
    }
    private var symbol: NSImage? {
        symbolName.flatMap { NSImage.symbol($0, size: height >= 32 ? 12 : 11, weight: .bold) }
    }
    override var intrinsicContentSize: NSSize {
        var width = (title as NSString).size(withAttributes: [.font: labelFont]).width
        if let symbol { width += symbol.size.width + (title.isEmpty ? 0 : 6) }
        return NSSize(width: ceil(width) + (title.isEmpty ? 16 : 28), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = isHighlighted || (hovering && isEnabled)
        let (fill, stroke, text): (NSColor?, NSColor?, NSColor) = {
            switch kind {
            case .plain:
                return (isHighlighted ? RecordingBarStyle.pressed : (hovering && isEnabled ? RecordingBarStyle.hover : RecordingBarStyle.well), nil,
                        RecordingBarStyle.text)
            case .primary: return (isHighlighted ? Theme.brandPressed : (hovering ? Theme.brandHover : Theme.brand), nil, Theme.onBrand)
            case .outline:
                return (isHighlighted ? RecordingBarStyle.hover : (active ? RecordingBarStyle.well : nil), NSColor(white: 1, alpha: 0.16), RecordingBarStyle.text)
            case .warningOutline: return (active ? NSColor(hex: 0x4A3820) : nil, NSColor(hex: 0x6B5131), NSColor(hex: 0xFFE1BA))
            }
        }()
        let radius = pill ? bounds.height / 2 : Self.squareRadius
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        if let fill { fill.setFill(); path.fill() }
        if let stroke { stroke.setStroke(); path.lineWidth = 1; path.stroke() }
        let color = isEnabled ? text : text.withAlphaComponent(0.4)
        let attributes: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: color]
        let titleSize = (title as NSString).size(withAttributes: attributes)
        var width = titleSize.width
        if let symbol { width += symbol.size.width + (title.isEmpty ? 0 : 6) }
        var x = (bounds.width - width) / 2
        if let symbol {
            symbol.tinted(color).draw(in: NSRect(x: x, y: (bounds.height - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height))
            x += symbol.size.width + 6
        }
        (title as NSString).draw(at: NSPoint(x: x, y: (bounds.height - titleSize.height) / 2), withAttributes: attributes)
    }

    /// The recording bar's 10–11 pt corners for the squared buttons.
    static let squareRadius: CGFloat = 10

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        let radius = pill ? bounds.height / 2 : Self.squareRadius
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

/// A small status dot that pulses while recording.
final class RecPulseDot: NSView {
    var color: NSColor = Theme.recording { didSet { needsDisplay = true } }
    var pulsing = false { didSet { updateAnimation() } }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 18).isActive = true
        heightAnchor.constraint(equalToConstant: 18).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) {
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        color.withAlphaComponent(0.25).setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 9, y: center.y - 9, width: 18, height: 18)).fill()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)).fill()
    }
    private func updateAnimation() {
        layer?.removeAnimation(forKey: "pulse")
        guard pulsing, !Motion.isReduced else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1; animation.toValue = 0.45
        animation.duration = 0.8; animation.autoreverses = true; animation.repeatCount = .infinity
        layer?.add(animation, forKey: "pulse")
    }
}

/// Top-center recording controls and the per-step confirmation card.
final class StepRecorderHUD {
    let capsule: HUDPanel
    let card: HUDPanel
    var onPause: (() -> Void)?
    var onFinish: (() -> Void)?
    var onDiscard: (() -> Void)?

    private let dot = RecPulseDot()
    private let status = makeLabel("", size: 13, weight: .semibold, color: Theme.hudText)
    private let timer = makeLabel("00:00", size: 13, color: Theme.hudSecondaryText)
    private let count = makeLabel("", size: 13, weight: .semibold, color: Theme.hudText)
    private let pauseButton = RecPillButton(L("Pause"), kind: .plain, symbol: "pause.fill")
    private let finishButton = RecPillButton(L("Stop & Edit"), kind: .primary, symbol: "stop.fill")
    private let discardButton = SymbolButton(symbol: "trash", label: L("Discard Recording"), style: .hud, side: 30)
    private let thumbnail = TutorialThumbView()
    private let cardTitle = makeLabel("", size: 13, weight: .semibold, color: Theme.hudText)
    private let cardDetail = makeLabel("", size: 12, color: Theme.hudSecondaryText)
    private var hideCard: DispatchWorkItem?
    /// 8 pt beside the thumbnail; the text-only hint gets the same 14 pt as its right side.
    private var cardRowLeading: NSLayoutConstraint?
    /// Identifies the card being shown, so an earlier card's fade-out never hides a newer one.
    private var cardGeneration = 0
    private let actionTarget = ClosureTarget.shared

    init() {
        capsule = HUDPanel(size: NSSize(width: 460, height: 44), level: .statusBar)
        capsule.hasShadow = true
        // The card takes clicks, so a click on it reaches NeatShot and is never recorded as a click on the app
        // below. It gets out of the way as soon as the pointer comes near.
        card = HUDPanel(size: NSSize(width: 360, height: 68), level: .statusBar)
        buildCapsule()
        buildCard()
        update(elapsed: 0, steps: 0, paused: false, saving: 0)
    }

    private func divider() -> NSView {
        // A plain fill: a 1 pt surface inset by its half-pixel stroke drew nothing.
        let view = RecDivider()
        view.size(width: 1, height: 18)
        return view
    }

    private func buildCapsule() {
        let background = RecHUDSurface(cornerRadius: 22)
        background.adoptRecordingBarLook()
        background.setAccessibilityElement(true)
        background.setAccessibilityRole(.toolbar)
        background.setAccessibilityLabel(L("Recording controls"))
        capsule.contentView = background
        timer.font = Theme.mono(13)
        count.font = Theme.digits(13, .semibold)
        RecUI.identify(pauseButton, "recorder.pause")
        RecUI.identify(finishButton, "recorder.finish")
        RecUI.identify(discardButton, "recorder.discard")
        discardButton.pointSize = 12
        actionTarget.register(pauseButton) { [weak self] in self?.onPause?() }
        actionTarget.register(finishButton) { [weak self] in self?.onFinish?() }
        actionTarget.register(discardButton) { [weak self] in self?.onDiscard?() }
        let row = NSStackView.horizontal([dot, status, timer, divider(), count, divider(), pauseButton, finishButton, discardButton], spacing: 10)
        row.setCustomSpacing(6, after: dot)
        row.setCustomSpacing(6, after: pauseButton)
        row.setCustomSpacing(4, after: finishButton)
        background.addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -6),
            row.centerYAnchor.constraint(equalTo: background.centerYAnchor)
        ])
    }

    private func buildCard() {
        let background = RecStepCardSurface(cornerRadius: 14)
        background.adoptRecordingBarLook(fill: RecSurfaceStyle.popoverFill)
        background.onPointer = { [weak self] in self?.dismissCard() }
        background.setAccessibilityElement(true)
        background.setAccessibilityRole(.group)
        card.contentView = background
        thumbnail.size(width: 84, height: 52)
        thumbnail.radius = 6
        thumbnail.setAccessibilityElement(true)
        thumbnail.setAccessibilityRole(.image)
        let text = NSStackView.vertical([cardTitle, cardDetail], spacing: 3)
        let row = NSStackView.horizontal([thumbnail, text], spacing: 12)
        background.addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        let leading = row.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 8)
        cardRowLeading = leading
        NSLayoutConstraint.activate([
            leading,
            row.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: background.centerYAnchor)
        ])
    }

    /// Refreshes the capsule. `saving` is the number of screenshots still being written; a `full` guide
    /// takes no more steps, so only Stop & Edit (or discarding) is left.
    func update(elapsed: TimeInterval, steps: Int, paused: Bool, saving: Int, finishing: Bool = false, full: Bool = false) {
        dot.color = paused || full ? Theme.hudWarningText : Theme.recording
        dot.pulsing = !paused && !finishing && !full
        status.stringValue = finishing ? L("Saving…") : (full ? L("Guide full") : (paused ? L("Paused") : L("Recording")))
        status.textColor = full && !finishing ? Theme.hudWarningText : Theme.hudText
        timer.stringValue = Format.duration(elapsed)
        // The number stands out, like the design: "5 steps" with a bold monospaced 5.
        let number = saving > 0 && finishing ? saving : steps
        let text = saving > 0 && finishing ? L("%d left", saving) : (steps == 1 ? L("1 step") : L("%d steps", steps))
        let attributed = NSMutableAttributedString(string: text, attributes: [.font: Theme.font(13), .foregroundColor: Theme.hudText])
        if let range = text.range(of: "\(number)") { attributed.addAttribute(.font, value: Theme.mono(13, .bold), range: NSRange(range, in: text)) }
        count.attributedStringValue = attributed
        pauseButton.title = paused ? L("Resume") : L("Pause")
        pauseButton.symbolName = paused ? "play.fill" : "pause.fill"
        pauseButton.isEnabled = !finishing && !full
        finishButton.isEnabled = !finishing
        discardButton.isEnabled = !finishing
        capsule.contentView?.setAccessibilityValue(status.stringValue + ", " + timer.stringValue + ", " + text)
        // The timer ticks every second in a monospaced font: the capsule is measured again only when its width can change.
        let layoutKey = [status.stringValue, text, pauseButton.title, String(timer.stringValue.count)].joined(separator: "\u{1F}")
        guard layoutKey != capsuleLayoutKey else { return }
        capsuleLayoutKey = layoutKey
        resize(capsule, height: 44)
    }

    /// What the capsule was last measured for; see `update`.
    private var capsuleLayoutKey = ""
    #if DEBUG
    private(set) var capsuleResizesForTesting = 0
    #endif

    /// Confirms a recorded step with its thumbnail.
    func showStep(number: Int, title: String, source: String?, thumbnail image: NSImage?) {
        thumbnail.isHidden = false
        cardRowLeading?.constant = 8
        thumbnail.image = image
        thumbnail.setAccessibilityLabel(L("Step %d screenshot", number))
        cardTitle.stringValue = L("Step %d · %@", number, title)
        cardDetail.stringValue = source.map { L("%@ · Only clicks are recorded, never keystrokes", $0) } ?? L("Only clicks are recorded, never keystrokes")
        presentCard(for: 2.6)
        NSAccessibility.post(element: card.contentView as Any, notification: .announcementRequested,
                             userInfo: [.announcement: cardTitle.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// Explains what is recorded, shown when recording starts.
    func showHint(appending: Bool) {
        thumbnail.isHidden = true
        cardRowLeading?.constant = 14
        cardTitle.stringValue = appending ? L("Continue clicking to add steps") : L("Click anywhere to record a step")
        cardDetail.stringValue = L("Only clicks are recorded, never keystrokes")
        presentCard(for: 4)
    }

    /// Fades the card out at once: the pointer is on its way to what is underneath.
    private func dismissCard() {
        guard card.isVisible else { return }
        hideCard?.cancel()
        cardGeneration += 1
        let generation = cardGeneration
        guard !Motion.isReduced else { card.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            card.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.cardGeneration == generation else { return }
            self.card.orderOut(nil)
        })
    }

    private func presentCard(for duration: TimeInterval) {
        resize(card, height: 68)
        place()
        // Never under the pointer: the next click there would land on the card instead of the app.
        if NSMouseInRect(NSEvent.mouseLocation, card.frame.insetBy(dx: -8, dy: -8), false) {
            hideCard?.cancel()
            cardGeneration += 1
            card.orderOut(nil)
            return
        }
        cardGeneration += 1
        let generation = cardGeneration
        let wasShown = card.isVisible && card.alphaValue > 0.5
        // Replaces a fade-out that may still be running.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            card.animator().alphaValue = 1
        }
        card.alphaValue = 1
        card.orderFrontRegardless()
        // Drops in below the capsule; the next step's card just takes its place. Reduce Motion: a fade.
        if !wasShown, let content = card.contentView { RecordingMotion.appear(content, rise: -6, scale: 0.97, duration: 0.3) }
        hideCard?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let card = self?.card else { return }
            // Reduce Motion: the card goes at once instead of fading.
            guard !Motion.isReduced else { card.orderOut(nil); return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                card.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                if self?.cardGeneration == generation { card.orderOut(nil) }
            })
        }
        hideCard = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private func resize(_ panel: HUDPanel, height: CGFloat) {
        guard let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let width = min(640, max(200, ceil(content.fittingSize.width)))
        let frame = panel.frame
        guard frame.width != width || frame.height != height else { return }
        #if DEBUG
        if panel === capsule { capsuleResizesForTesting += 1 }
        #endif
        panel.setFrame(NSRect(x: frame.midX - width / 2, y: frame.maxY - height, width: width, height: height), display: true)
    }

    private var screen: NSScreen?

    /// Centers the HUD at the top of the screen with the pointer.
    func show() {
        screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        place()
        let wasShown = capsule.isVisible
        capsule.alphaValue = 1
        capsule.orderFrontRegardless()
        // Comes down from the top edge with a short spring, like the recording bar. Reduce Motion: a fade.
        if !wasShown, let content = capsule.contentView { RecordingMotion.appear(content, rise: -8, scale: 0.97, duration: 0.34) }
    }

    private func place() {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let capsuleSize = capsule.frame.size
        let top = visible.maxY - 14
        capsule.setFrameOrigin(NSPoint(x: visible.midX - capsuleSize.width / 2, y: top - capsuleSize.height))
        let cardSize = card.frame.size
        card.setFrameOrigin(NSPoint(x: visible.midX - cardSize.width / 2, y: top - capsuleSize.height - 10 - cardSize.height))
    }

    func hide() {
        hideCard?.cancel()
        cardGeneration += 1
        dot.pulsing = false
        capsule.orderOut(nil)
        card.orderOut(nil)
    }
}

/// Expanding rings at a recorded click, with the step's number like the design (a dashed ring for a
/// right click, like its marker). Ignores the mouse and is never captured.
enum ClickRipple {
    static func show(at point: NSPoint, color: NSColor = Theme.annotationRed, number: Int? = nil, rightClick: Bool = false) {
        let reduceMotion = Motion.isReduced
        let window = makeWindow(at: point, color: color, number: number, rightClick: rightClick, animated: !reduceMotion)
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.5 : 0.7)) { window.orderOut(nil) }
    }

    /// The ripple's window, centered on `point`; its content is drawn by layers.
    static func makeWindow(at point: NSPoint, color: NSColor, number: Int?, rightClick: Bool, animated: Bool) -> NSWindow {
        let side: CGFloat = 120
        let window = NSWindow(contentRect: NSRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false
        window.ignoresMouseEvents = true; window.level = .statusBar
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        let view = NSView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        view.wantsLayer = true
        window.contentView = view
        for (diameter, width, alpha) in [(CGFloat(64), CGFloat(3), CGFloat(0.85)), (92, 2, 0.35)] {
            let ring = CAShapeLayer()
            ring.frame = view.bounds
            ring.path = CGPath(ellipseIn: CGRect(x: (side - diameter) / 2, y: (side - diameter) / 2, width: diameter, height: diameter), transform: nil)
            ring.fillColor = nil
            ring.strokeColor = color.withAlphaComponent(alpha).cgColor
            ring.lineWidth = width
            if rightClick && diameter == 64 { ring.lineDashPattern = [7, 5] }
            view.layer?.addSublayer(ring)
            guard animated else { continue }
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.55; scale.toValue = 1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1; fade.toValue = 0
            fade.beginTime = 0.25
            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 0.65
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            group.fillMode = .forwards; group.isRemovedOnCompletion = false
            ring.add(group, forKey: "ripple")
        }
        if let number, let image = badgeImage(number: number, color: color,
                                              scale: NSScreen.screens.first { $0.frame.contains(point) }?.backingScaleFactor ?? 2) {
            // The step's number at the ring's upper right, like the design and the step's marker.
            let badge = CALayer()
            badge.contents = image.image
            badge.contentsScale = image.scale
            badge.frame = CGRect(x: side / 2 + 37 - image.size.width / 2, y: side / 2 + 38 - image.size.height / 2,
                                 width: image.size.width, height: image.size.height)
            view.layer?.addSublayer(badge)
            if animated {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1; fade.toValue = 0
                fade.beginTime = CACurrentMediaTime() + 0.4; fade.duration = 0.3
                fade.fillMode = .forwards; fade.isRemovedOnCompletion = false
                badge.add(fade, forKey: "fade")
            }
        }
        return window
    }

    private static func badgeImage(number: Int, color: NSColor, scale: CGFloat) -> (image: CGImage, size: NSSize, scale: CGFloat)? {
        let size = NSSize(width: 44, height: 30)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        TutorialStyle.drawMarker(at: NSPoint(x: size.width / 2, y: size.height / 2), number: number, color: color,
                                 showRing: false, showNumber: true, rightClick: false)
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage.map { ($0, size, scale) }
    }
}
