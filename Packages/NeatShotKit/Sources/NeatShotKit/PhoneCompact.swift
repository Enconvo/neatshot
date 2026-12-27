import Cocoa

// The phone window's compact look: a borderless window the shape of the phone, floating above other windows, with
// controls that fade in while the pointer is over it.

extension AppSettings {
    /// The phone window shows just the phone.
    var phoneCompact: Bool {
        get { defaults.bool(forKey: "ENShot.Phone.Compact") }
        set { defaults.set(newValue, forKey: "ENShot.Phone.Compact") }
    }
    /// The compact window floats above other windows.
    var phoneKeepOnTop: Bool {
        get { defaults.object(forKey: "ENShot.Phone.KeepOnTop") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "ENShot.Phone.KeepOnTop") }
    }
    /// Where each look of the window was last, in screen coordinates.
    var phoneFullFrame: NSRect? {
        get { defaults.string(forKey: "ENShot.Phone.FullFrame").map(NSRectFromString).flatMap { $0.width > 0 ? $0 : nil } }
        set { defaults.set(newValue.map(NSStringFromRect), forKey: "ENShot.Phone.FullFrame") }
    }
    var phoneCompactFrame: NSRect? {
        get { defaults.string(forKey: "ENShot.Phone.CompactFrame").map(NSRectFromString).flatMap { $0.width > 0 ? $0 : nil } }
        set { defaults.set(newValue.map(NSStringFromRect), forKey: "ENShot.Phone.CompactFrame") }
    }
}

/// Sizes and positions of the compact window: it keeps the phone's shape, stays on screen and snaps to its edges.
enum PhoneCompactGeometry {
    /// Room for the hover controls on the phone's shorter side.
    static let minimumShortSide: CGFloat = 220
    static let snapDistance: CGFloat = 12
    /// How far in from a corner a drag resizes instead of moving.
    static let cornerZone: CGFloat = 30

    enum Corner { case topLeft, topRight, bottomLeft, bottomRight }

    /// The phone with its frame when it's drawn: 12/306 of the screen's shorter side on each edge.
    static func outerSize(_ screen: CGSize, framed: Bool) -> CGSize {
        let bezel = framed ? min(screen.width, screen.height) * 12 / 306 : 0
        return CGSize(width: screen.width + 2 * bezel, height: screen.height + 2 * bezel)
    }

    /// A size with the shape `aspect` (width / height), no smaller than the minimum and no larger than `visible`.
    static func clamped(_ size: CGSize, aspect: CGFloat, in visible: NSRect) -> CGSize {
        var size = size
        let short = min(size.width, size.height)
        if short < minimumShortSide { size = CGSize(width: size.width * minimumShortSide / short, height: size.height * minimumShortSide / short) }
        let fit = min(1, visible.width / size.width, visible.height / size.height)
        size = CGSize(width: size.width * fit, height: size.height * fit)
        return CGSize(width: round(size.height * aspect), height: round(size.height))
    }

    /// `frame` given the shape `aspect`, keeping its area and center, moved onto `visible`.
    static func fitted(_ frame: NSRect, aspect: CGFloat, in visible: NSRect) -> NSRect {
        let height = (frame.width * frame.height / aspect).squareRoot()
        let size = clamped(CGSize(width: height * aspect, height: height), aspect: aspect, in: visible)
        return onScreen(NSRect(x: round(frame.midX - size.width / 2), y: round(frame.midY - size.height / 2), width: size.width, height: size.height), in: visible)
    }

    /// `frame` moved the least to lie inside `visible`.
    static func onScreen(_ frame: NSRect, in visible: NSRect) -> NSRect {
        var frame = frame
        frame.origin.x = min(max(frame.minX, visible.minX), max(visible.minX, visible.maxX - frame.width))
        frame.origin.y = min(max(frame.minY, visible.minY), max(visible.minY, visible.maxY - frame.height))
        return frame
    }

    /// The corner a press at `point` (in the window's flipped content) grabs, if any.
    static func corner(at point: NSPoint, in bounds: NSRect) -> Corner? {
        let left = point.x < bounds.minX + cornerZone, right = point.x > bounds.maxX - cornerZone
        let top = point.y < bounds.minY + cornerZone, bottom = point.y > bounds.maxY - cornerZone
        switch (left, right, top, bottom) {
        case (true, _, true, _): return .topLeft
        case (_, true, true, _): return .topRight
        case (true, _, _, true): return .bottomLeft
        case (_, true, _, true): return .bottomRight
        default: return nil
        }
    }

    /// `start` resized by dragging `corner` by `delta` (screen coordinates, y up): the opposite corner stays put and the
    /// shape is kept.
    static func resized(_ start: NSRect, corner: Corner, by delta: CGVector, in visible: NSRect) -> NSRect {
        let aspect = start.width / start.height
        let right = corner == .topRight || corner == .bottomRight, top = corner == .topLeft || corner == .topRight
        let width = start.width + (right ? delta.dx : -delta.dx), height = start.height + (top ? delta.dy : -delta.dy)
        let scale = max(width / start.width, height / start.height, 0.01)
        let size = clamped(CGSize(width: start.width * scale, height: start.height * scale), aspect: aspect, in: visible)
        return NSRect(x: right ? start.minX : start.maxX - size.width, y: top ? start.minY : start.maxY - size.height, width: size.width, height: size.height)
    }

    /// `frame` with any edge that's close to an edge of `visible` moved onto it.
    static func snapped(_ frame: NSRect, to visible: NSRect) -> NSRect {
        var frame = frame
        if abs(frame.minX - visible.minX) < snapDistance { frame.origin.x = visible.minX }
        else if abs(frame.maxX - visible.maxX) < snapDistance { frame.origin.x = visible.maxX - frame.width }
        if abs(frame.minY - visible.minY) < snapDistance { frame.origin.y = visible.minY }
        else if abs(frame.maxY - visible.maxY) < snapDistance { frame.origin.y = visible.maxY - frame.height }
        return frame
    }
}

/// Over the phone's screen in the compact window: the recording timer, and the controls shown while hovering.
final class PhoneCompactControls: NSView {
    var onScreenshot: (() -> Void)?
    var onRecord: (() -> Void)?
    var onPause: (() -> Void)?
    var onKeepOnTop: (() -> Void)?
    var onFullWindow: (() -> Void)?
    /// The screen's corner radius, which the scrim follows.
    var radius: CGFloat = 40 { didSet { if radius != oldValue { hoverGroup.radius = radius } } }
    /// With VoiceOver the controls stay shown: there's no pointer to bring them.
    var alwaysShown = false { didSet { if alwaysShown { setShown(true, animated: false) } } }
    private(set) var isShown = false
    private let hoverGroup = PhoneCompactScrim()
    private let namePill = PhoneNamePill()
    private let pinButton = PhoneCompactButton(style: .round, symbol: "pin.fill", label: L("Keep on top"))
    private let fullButton = PhoneCompactButton(style: .round, symbol: "arrow.up.left.and.arrow.down.right", label: L("Full window"))
    private let capsule = PhoneCompactCapsule()
    private let screenshotButton = PhoneCompactButton(style: .well, symbol: "camera.viewfinder", label: L("Screenshot"))
    private let recordButton = PhoneCompactButton(style: .record, title: L("Record"))
    private let pauseButton = PhoneCompactButton(style: .well, symbol: "pause.fill", label: L("Pause"))
    let timer = PhoneTimerChip(compact: true)
    private var hide: DispatchWorkItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        identifier = NSUserInterfaceItemIdentifier("phone.compact.controls")
        hoverGroup.wantsLayer = true
        hoverGroup.isHidden = true
        hoverGroup.alphaValue = 0
        addSubview(hoverGroup)
        hoverGroup.addSubview(namePill)
        hoverGroup.addSubview(capsule)
        for (button, id, shortcut) in [(pinButton, "phone.compact.keepOnTop", ""), (fullButton, "phone.compact.full", "  ⇧⌘M")] {
            button.identifier = NSUserInterfaceItemIdentifier(id)
            button.toolTip = button.label + shortcut
            hoverGroup.addSubview(button)
        }
        for (button, id, shortcut) in [(screenshotButton, "phone.compact.screenshot", "  ⌘S"), (recordButton, "phone.compact.record", "  ⌘R"),
                                       (pauseButton, "phone.compact.pause", "")] {
            button.identifier = NSUserInterfaceItemIdentifier(id)
            button.toolTip = button.label + shortcut
            capsule.addSubview(button)
        }
        ClosureTarget.shared.register(pinButton) { [weak self] in self?.onKeepOnTop?() }
        ClosureTarget.shared.register(fullButton) { [weak self] in self?.onFullWindow?() }
        ClosureTarget.shared.register(screenshotButton) { [weak self] in self?.onScreenshot?() }
        ClosureTarget.shared.register(recordButton) { [weak self] in self?.onRecord?() }
        ClosureTarget.shared.register(pauseButton) { [weak self] in self?.onPause?() }
        timer.isHidden = true
        addSubview(timer)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    /// Only the buttons take clicks; a press anywhere else moves the window.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var view: NSView? = hit
        while let candidate = view, candidate !== self {
            if candidate is NSButton { return candidate }
            view = candidate.superview
        }
        return nil
    }

    func update(name: String, connected: Bool, keepOnTop: Bool, enabled: Bool, recording: Bool, paused: Bool, canPause: Bool) {
        namePill.name = name
        namePill.connected = connected
        pinButton.isOn = keepOnTop
        screenshotButton.isEnabled = enabled
        recordButton.isEnabled = enabled || recording
        recordButton.style = recording ? .stop : .record
        recordButton.title = recording ? L("Stop") : L("Record")
        recordButton.toolTip = recordButton.title + "  ⌘R"
        pauseButton.isHidden = !(recording && canPause)
        pauseButton.symbolName = paused ? "play.fill" : "pause.fill"
        pauseButton.label = paused ? L("Resume") : L("Pause")
        pauseButton.toolTip = pauseButton.label
        timer.isHidden = !recording
        timer.paused = paused
        needsLayout = true
    }

    /// The pointer came in: the controls fade in at once. It left: they fade out a moment later.
    func setHovering(_ hovering: Bool) {
        hide?.cancel()
        hide = nil
        if hovering { setShown(true, animated: true); return }
        guard !alwaysShown else { return }
        let work = DispatchWorkItem { [weak self] in self?.setShown(false, animated: true) }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func setShown(_ shown: Bool, animated: Bool) {
        let shown = shown || alwaysShown
        guard shown != isShown || (!shown && !hoverGroup.isHidden) else { return }
        isShown = shown
        let layer = hoverGroup.layer
        let from = layer?.presentation()?.opacity ?? (shown ? 0 : 1)
        hoverGroup.isHidden = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverGroup.alphaValue = shown ? 1 : 0
        CATransaction.commit()
        layer?.removeAnimation(forKey: "phone.compact.fade")
        let duration: CFTimeInterval = shown ? 0.14 : 0.2
        guard animated, !RecordingMotion.reduceMotion else {
            if !shown { hoverGroup.isHidden = true }
            return
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, !self.isShown else { return }
            self.hoverGroup.isHidden = true
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = shown ? 1 : 0
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: shown ? .easeOut : .easeIn)
        layer?.add(fade, forKey: "phone.compact.fade")
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        hoverGroup.frame = bounds
        let inset: CGFloat = 14, side: CGFloat = 28
        fullButton.frame = NSRect(x: bounds.width - inset - side, y: 12, width: side, height: side)
        pinButton.frame = NSRect(x: fullButton.frame.minX - 6 - side, y: 12, width: side, height: side)
        let pillWidth = min(namePill.intrinsicContentSize.width, max(0, pinButton.frame.minX - 6 - inset))
        namePill.frame = NSRect(x: inset, y: 13, width: pillWidth, height: 26)
        // The capsule: Screenshot, Record or Stop, and Pause while recording.
        let buttons = [screenshotButton, recordButton, pauseButton].filter { !$0.isHidden }
        let widths = buttons.map { $0.intrinsicContentSize.width }
        let width = widths.reduce(0, +) + CGFloat(max(0, buttons.count - 1)) * 4 + 10
        capsule.frame = NSRect(x: round((bounds.width - width) / 2), y: bounds.height - 22 - 44, width: width, height: 44)
        var x: CGFloat = 5
        for (button, buttonWidth) in zip(buttons, widths) {
            button.frame = NSRect(x: x, y: 5, width: buttonWidth, height: 34)
            x += buttonWidth + 4
        }
        let chip = timer.intrinsicContentSize
        timer.frame = NSRect(x: round((bounds.width - chip.width) / 2), y: 50, width: chip.width, height: chip.height)
    }

    #if DEBUG
    var hoverGroupForTesting: NSView { hoverGroup }
    var buttonsForTesting: (keepOnTop: PhoneCompactButton, full: PhoneCompactButton, screenshot: PhoneCompactButton, record: PhoneCompactButton,
                            pause: PhoneCompactButton) { (pinButton, fullButton, screenshotButton, recordButton, pauseButton) }
    var nameForTesting: String { namePill.name }
    #endif
}

/// The dark gradient at the top and bottom of the screen behind the controls.
private final class PhoneCompactScrim: NSView {
    var radius: CGFloat = 40 { didSet { needsDisplay = true } }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).addClip()
        let gradient = NSGradient(colorsAndLocations: (NSColor(white: 0, alpha: 0.28), 0), (NSColor(white: 0, alpha: 0), 0.22),
                                  (NSColor(white: 0, alpha: 0), 0.72), (NSColor(white: 0, alpha: 0.34), 1))
        // Flipped: 90° runs from the top down.
        gradient?.draw(in: bounds, angle: 90)
    }
}

/// The bottom capsule's background.
private final class PhoneCompactCapsule: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        setLayerShadow(self, radius: bounds.height / 2, blur: 15, offset: 10, opacity: 0.4)
    }
    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        Theme.hudSurface(0x181A1F, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        RecordingBarStyle.border.setStroke()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        edge.lineWidth = 1
        edge.stroke()
    }
}

/// The phone's name with a connected dot, at the top left of the compact window.
private final class PhoneNamePill: NSView {
    var name = "" { didSet { if name != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true; setAccessibilityLabel(name) } } }
    var connected = true { didSet { if connected != oldValue { needsDisplay = true } } }
    private static let font = Theme.font(11.5, .semibold)
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var intrinsicContentSize: NSSize { NSSize(width: 9 + 6 + 6 + RecordingBarButton.width(name, Self.font) + 9, height: 26) }
    override func draw(_ dirtyRect: NSRect) {
        Theme.hudSurface(0x181A1F, alpha: 0.86).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        (connected ? PhoneStyle.connected : PhoneStyle.waiting).setFill()
        NSBezierPath(ovalIn: NSRect(x: 9, y: (bounds.height - 6) / 2, width: 6, height: 6)).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: RecordingBarStyle.text]
        let height = (name as NSString).size(withAttributes: attributes).height
        (name as NSString).draw(with: NSRect(x: 21, y: (bounds.height - height) / 2, width: max(0, bounds.width - 21 - 9), height: height),
                                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }
}

/// The compact window's buttons, and the Compact button of the title bar.
final class PhoneCompactButton: NSButton {
    enum Style {
        /// A 28 pt circle over the screen; blue while on.
        case round
        /// An icon in the capsule.
        case well
        case record, stop
        /// The title bar's Compact button: an accent-tinted pill with an icon.
        case accent
    }
    var style: Style { didSet { if style != oldValue { RecordingMotion.crossFade(self, duration: 0.16); invalidateIntrinsicContentSize(); needsDisplay = true } } }
    override var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true; if !title.isEmpty { label = title } } }
    var symbolName: String? { didSet { if symbolName != oldValue { needsDisplay = true } } }
    var label: String { didSet { setAccessibilityLabel(label) } }
    var isOn = false { didSet { if isOn != oldValue { RecordingMotion.crossFade(self, duration: 0.16); needsDisplay = true; setAccessibilityValue(isOn) } } }
    private var hovering = false
    private var tracking: NSTrackingArea?
    private var titleFont: NSFont { style == .accent ? Theme.font(12, .semibold) : Theme.font(13, .semibold) }

    init(style: Style, symbol: String? = nil, title: String = "", label: String? = nil) {
        self.style = style
        self.symbolName = symbol
        self.label = label ?? title
        super.init(frame: .zero)
        self.title = title
        // A label of its own (the Compact button's) outlives the title.
        if let label { self.label = label }
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryPushIn)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityLabel(self.label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool { didSet { if isEnabled != oldValue { needsDisplay = true } } }
    override var isHighlighted: Bool { didSet { if isHighlighted != oldValue { needsDisplay = true } } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var intrinsicContentSize: NSSize {
        switch style {
        case .round: return NSSize(width: 28, height: 28)
        case .well: return NSSize(width: symbolName == "camera.viewfinder" ? 44 : 38, height: 34)
        case .record, .stop: return NSSize(width: 13 + 9 + 7 + RecordingBarButton.width(title, titleFont) + 13, height: 34)
        case .accent: return NSSize(width: 10 + 16 + 7 + RecordingBarButton.width(title, titleFont) + 10, height: 32)
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }
    private func setHovering(_ value: Bool) {
        guard value != hovering else { return }
        hovering = value
        RecordingMotion.crossFade(self, duration: value ? 0.12 : 0.18)
        needsDisplay = true
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { hovering = false }
    }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return super.mouseDown(with: event) }
        animatePressScale(self, pressed: true)
        super.mouseDown(with: event)
        animatePressScale(self, pressed: false)
    }

    private var fill: NSColor {
        let hot = isEnabled && hovering
        func adjusted(_ color: NSColor) -> NSColor {
            isHighlighted ? color.blended(withFraction: 0.2, of: .black)! : hot ? color.blended(withFraction: 0.12, of: .white)! : color
        }
        switch style {
        case .round: return adjusted(isOn ? Theme.hudSurface(0x1F5BFF, alpha: 0.85) : Theme.hudSurface(0x181A1F, alpha: 0.86))
        case .well: return isHighlighted ? RecordingBarStyle.pressed : hot ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 1, alpha: 0.08)
        case .record: return adjusted(RecordingBarStyle.record)
        case .stop: return adjusted(PhoneStyle.stopFill)
        case .accent:
            return NSColor(srgbRed: 31 / 255, green: 91 / 255, blue: 1, alpha: isHighlighted ? 0.3 : hot ? 0.24 : 0.16)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = isEnabled ? 1 : 0.4
        let radius = style == .accent ? 9 : bounds.height / 2
        let fill = self.fill
        fill.withAlphaComponent(fill.alphaComponent * alpha).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let ink: NSColor
        switch style {
        case .round: ink = isOn ? .white : RecordingBarStyle.text
        case .well: ink = RecordingBarStyle.text
        case .record, .stop: ink = .white
        case .accent:
            ink = NSColor(hex: 0xB9CCFF)
            NSColor(srgbRed: 143 / 255, green: 176 / 255, blue: 1, alpha: 0.45 * alpha).setStroke()
            let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
            edge.lineWidth = 1
            edge.stroke()
        }
        let color = ink.withAlphaComponent(alpha)
        switch style {
        case .round, .well:
            let size: CGFloat = style == .round ? 12 : (symbolName == "camera.viewfinder" ? 16 : 13)
            if let name = symbolName, let icon = NSImage.symbol(name, size: size, weight: .semibold) {
                icon.tinted(color).draw(in: NSRect(x: round((bounds.width - icon.size.width) / 2), y: round((bounds.height - icon.size.height) / 2),
                                                   width: icon.size.width, height: icon.size.height))
            }
        case .record, .stop:
            color.setFill()
            let mark = NSRect(x: 13, y: (bounds.height - 9) / 2, width: 9, height: 9)
            (style == .record ? NSBezierPath(ovalIn: mark) : NSBezierPath(roundedRect: mark, xRadius: 2, yRadius: 2)).fill()
            drawTitle(at: 13 + 9 + 7, color: color)
        case .accent:
            if let name = symbolName, let icon = NSImage.symbol(name, size: 13, weight: .semibold) {
                icon.tinted(color).draw(in: NSRect(x: 10 + (16 - icon.size.width) / 2, y: (bounds.height - icon.size.height) / 2,
                                                   width: icon.size.width, height: icon.size.height))
            }
            drawTitle(at: 10 + 16 + 7, color: color)
        }
    }

    private func drawTitle(at x: CGFloat, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: color]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}
