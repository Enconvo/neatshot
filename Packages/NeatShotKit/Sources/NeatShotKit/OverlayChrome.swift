import Cocoa

/// Colors and metrics of the capture overlay HUD (always dark).
enum OverlayStyle {
    static let barFill = Theme.hudSurface(0x212121, alpha: 0.94)
    static let panelFill = Theme.hudSurface(0x212121, alpha: 0.96)
    static let tooltipFill = NSColor(hex: 0x111111)
    static let keyFill = NSColor(hex: 0x3D3D3D)
    static let hintText = NSColor(hex: 0xDCDCDC)
    static let dot = NSColor(hex: 0x707070)
    static let disabled = NSColor(hex: 0x707070)
    static let cancel = NSColor(hex: 0xFF8A8A)
    static let shadow = NSColor(white: 0, alpha: 0.4)
    /// Key caps in the hint bar and tooltips, on the recording bar's fill.
    static let keyCap = NSColor(white: 1, alpha: 0.12)

    /// Soft drop shadow under a HUD surface. Drawn by the canvas behind its subviews
    /// so it also appears in cached snapshots.
    static func drawShadow(for rect: NSRect, radius: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = Self.shadow
        shadow.shadowBlurRadius = 24
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        shadow.set()
        panelFill.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// HEX / RGB / HSL text for a sampled pixel.
enum OverlayColorText {
    static let formatCount = 3

    static func string(_ rgb: (r: Int, g: Int, b: Int), format: Int) -> String {
        switch format % formatCount {
        case 1: return "rgb(\(rgb.r), \(rgb.g), \(rgb.b))"
        case 2:
            let r = Double(rgb.r) / 255, g = Double(rgb.g) / 255, b = Double(rgb.b) / 255
            let maxValue = max(r, g, b), minValue = min(r, g, b)
            let lightness = (maxValue + minValue) / 2
            var hue = 0.0, saturation = 0.0
            let delta = maxValue - minValue
            if delta > 0.000_01 {
                saturation = delta / (1 - abs(2 * lightness - 1))
                if maxValue == r { hue = 60 * ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
                else if maxValue == g { hue = 60 * ((b - r) / delta + 2) }
                else { hue = 60 * ((r - g) / delta + 4) }
                if hue < 0 { hue += 360 }
            }
            return "hsl(\(Int(hue.rounded())), \(Int((saturation * 100).rounded()))%, \(Int((lightness * 100).rounded()))%)"
        default: return String(format: "#%02X%02X%02X", rgb.r, rgb.g, rgb.b)
        }
    }

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Reads one pixel (top-left origin) converted to sRGB.
    static func sample(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int)? {
        guard image.width > 0, image.height > 0 else { return nil }
        let px = max(0, min(x, image.width - 1)), py = max(0, min(y, image.height - 1))
        guard let pixelImage = image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        // The context draws into the bytes: they must stay put for its whole life, not only for its init.
        let drawn = pixel.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(pixelImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }
}

// MARK: - Buttons

/// Button drawn for the dark capture HUD: tools, modes and actions.
class OverlayHUDButton: NSButton {
    enum Kind { case icon, iconText, done, primaryText, swatch, dot }

    let kind: Kind
    var symbol: String? { didSet { needsDisplay = true } }
    /// Visible text for `.iconText` and `.primaryText`.
    var text: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// False: an `.iconText` button shows only its icon (a bar short of room); `label` still names it.
    var showsText = true { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    private var shownText: String { showsText ? text : "" }
    /// Name used for tooltips and accessibility.
    var label: String { didSet { setAccessibilityLabel(label) } }
    /// Shortcut shown in the hover tooltip.
    var shortcut: String?
    var isOn = false {
        didSet {
            if animatesStates, isOn != oldValue { RecordingMotion.crossFade(self) }
            needsDisplay = true
            setAccessibilityValue(isOn ? L("Selected") : nil)
        }
    }
    var iconTint: NSColor? { didSet { needsDisplay = true } }
    /// Swatch color, or dot diameter for `.dot`.
    var swatchColor: NSColor = .white { didSet { needsDisplay = true } }
    var dotDiameter: CGFloat = 10
    /// Fully custom glyph: (rect, foreground color).
    var glyph: ((NSRect, NSColor) -> Void)? { didSet { needsDisplay = true } }
    var showsChevron = false
    /// Content starts at the left edge (menu rows) instead of the center.
    var leadingAligned = false
    /// `.primaryText` fill instead of the brand blue (the red Start Recording); its text is then white.
    var primaryFill: NSColor? { didSet { needsDisplay = true } }
    /// Key cap drawn after the text (`.primaryText`), such as "↩".
    var trailingKey: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// A five-bar level meter (0…1) drawn after the text; nil draws none.
    var level: Float? {
        didSet {
            if (level == nil) != (oldValue == nil) { invalidateIntrinsicContentSize() }
            needsDisplay = true
        }
    }
    var onHover: ((OverlayHUDButton, Bool) -> Void)?
    private(set) var hovering = false
    private var tracking: NSTrackingArea?
    /// The capture overlay's look, shared with the recording bar (RecordingBarStyle): its hover, pressed and selected
    /// fills, faded on the layer (120 ms in, 180 ms out), and a press that scales to 0.96.
    var animatesStates = false { didSet { if animatesStates { wantsLayer = true; layerContentsRedrawPolicy = .onSetNeedsDisplay } } }
    /// False when one highlight slides between the selected buttons of a bar instead (the mode bar).
    var drawsSelectedFill = true
    /// Corner radius of the fill; nil keeps the kind's own.
    var fillRadius: CGFloat?
    private var showsPress = false

    init(kind: Kind, symbol: String? = nil, text: String = "", label: String, identifier: String, target: AnyObject? = nil, action: Selector? = nil) {
        self.kind = kind; self.symbol = symbol; self.text = text; self.label = label
        super.init(frame: .zero)
        self.target = target; self.action = action
        title = ""; isBordered = false; bezelStyle = .regularSquare
        refusesFirstResponder = true
        setButtonType(.momentaryChange)
        setAccessibilityLabel(label)
        setOverlayIdentifier(identifier)
        setAccessibilityRole(.button)
        frame.size = intrinsicContentSize
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool { didSet { needsDisplay = true } }
    override var isHighlighted: Bool { didSet { highlightDidChange() } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    private var textFont: NSFont { Theme.font(12, (isOn || kind == .primaryText) ? .semibold : .regular) }

    override var intrinsicContentSize: NSSize {
        switch kind {
        case .icon: return NSSize(width: 32, height: 30)
        case .done: return NSSize(width: 42, height: 30)
        case .swatch: return NSSize(width: 20, height: 20)
        case .dot: return NSSize(width: 24, height: 24)
        case .iconText, .primaryText:
            let text = shownText
            let textWidth = ceil((text as NSString).size(withAttributes: [.font: Theme.font(12, .semibold)]).width)
            let padding: CGFloat = showsChevron ? 10 : 12
            var width = padding * 2 + textWidth
            if symbol != nil { width += 16 + (text.isEmpty ? 0 : 6) }
            if showsChevron { width += 6 + 12 }
            if level != nil { width += 6 + Self.meterWidth }
            if let trailingKey { width += 8 + Self.keyCapWidth(trailingKey) }
            return NSSize(width: width, height: kind == .primaryText ? 30 : 32)
        }
    }

    private static let meterWidth: CGFloat = 19
    private static let keyAttributes: [NSAttributedString.Key: Any] = [.font: Theme.mono(11, .semibold)]
    private static func keyCapWidth(_ key: String) -> CGFloat { max(18, ceil((key as NSString).size(withAttributes: keyAttributes).width) + 8) }

    /// One tracking area for the button's life: `.inVisibleRect` follows its size, so it is never replaced.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; hoverDidChange(); onHover?(self, true) }
    override func mouseExited(with event: NSEvent) { hovering = false; hoverDidChange(); onHover?(self, false) }
    /// Redraws for the hover look; a subclass can show it on its layer instead.
    func hoverDidChange() {
        if animatesStates { RecordingMotion.crossFade(self, duration: hovering ? 0.12 : 0.18) }
        needsDisplay = true
    }
    func highlightDidChange() { needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        guard animatesStates else { super.mouseDown(with: event); return }
        animatePress(true)
        // Tracks the press until the mouse goes up, and sends the action.
        super.mouseDown(with: event)
        animatePress(false)
    }

    /// Scales to 0.96 quickly and springs back, as the recording bar's buttons do. Reduce Motion: no scale.
    private func animatePress(_ pressed: Bool) {
        guard pressed != showsPress, let layer else { return }
        showsPress = pressed
        let target = pressed && isEnabled && !RecordingMotion.reduceMotion ? RecordingMotion.scale(0.96, of: self) : CATransform3DIdentity
        let from = layer.presentation()?.transform ?? layer.transform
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
        animation.fromValue = NSValue(caTransform3D: from)
        animation.toValue = NSValue(caTransform3D: target)
        layer.add(animation, forKey: "overlay.press")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = target
        CATransaction.commit()
    }

    #if DEBUG
    var isPressScaledForTesting: Bool { showsPress && !CATransform3DIsIdentity(layer?.transform ?? CATransform3DIdentity) }
    func animatePressForTesting(_ pressed: Bool) { animatePress(pressed) }
    #endif

    /// A button removed while hovered (the style bar changes with the tool) gets no mouse-exited event.
    override func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        guard newSuperview == nil, hovering else { return }
        hovering = false
        hoverDidChange()
        onHover?(self, false)
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = hovering && isEnabled
        switch kind {
        case .swatch:
            let inner = NSBezierPath(roundedRect: bounds.insetBy(dx: isOn ? 3.5 : 0, dy: isOn ? 3.5 : 0), xRadius: isOn ? 2.5 : 4, yRadius: isOn ? 2.5 : 4)
            swatchColor.setFill(); inner.fill()
            if swatchColor.perceivedBrightness < 0.15 {
                OverlayStyle.disabled.setStroke(); inner.lineWidth = 1; inner.stroke()
            }
            if isOn {
                let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 4.5, yRadius: 4.5)
                ring.lineWidth = 1.5; Theme.hudText.setStroke(); ring.stroke()
            } else if active {
                let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
                ring.lineWidth = 1; NSColor(white: 1, alpha: 0.45).setStroke(); ring.stroke()
            }
            return
        case .dot:
            if isOn || active || isHighlighted {
                (animatesStates ? (isHighlighted ? RecordingBarStyle.pressed : isOn ? RecordingBarStyle.selected : RecordingBarStyle.hover)
                    : (isOn ? Theme.hudSelected : Theme.hudHover)).setFill()
                let radius = fillRadius ?? 5
                NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            }
            let d = dotDiameter
            (isOn ? Theme.hudBrand : Theme.hudSecondaryText).setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2, width: d, height: d)).fill()
            return
        default: break
        }

        let radius: CGFloat = fillRadius ?? (kind == .iconText ? 8 : 6)
        let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        if let primaryFill, kind == .primaryText {
            // Disabled (Start Recording with nothing selected yet): the same red, faded.
            (!isEnabled ? primaryFill.withAlphaComponent(0.4)
             : isHighlighted ? primaryFill.blended(withFraction: 0.2, of: .black) : (active ? primaryFill.blended(withFraction: 0.1, of: .white) : primaryFill))?.setFill()
            path.fill()
        } else if kind == .done || kind == .primaryText {
            (isHighlighted ? Theme.brandPressed : (active ? Theme.brandHover : Theme.brand)).setFill()
            path.fill()
        } else if animatesStates {
            if isHighlighted { RecordingBarStyle.pressed.setFill(); path.fill() }
            else if isOn && drawsSelectedFill { RecordingBarStyle.selected.setFill(); path.fill() }
            else if active && !(isOn && !drawsSelectedFill) { RecordingBarStyle.hover.setFill(); path.fill() }
        } else if isOn || isHighlighted {
            Theme.hudSelected.setFill(); path.fill()
        } else if active {
            Theme.hudHover.setFill(); path.fill()
        }

        var color = iconTint ?? (animatesStates ? RecordingBarStyle.text : Theme.hudText)
        if kind == .done || kind == .primaryText { color = primaryFill == nil ? Theme.onBrand : .white }
        // On the sliding highlight, as in the recording bar's tiles: white. A selected tool keeps the accent.
        else if isOn { color = drawsSelectedFill ? Theme.hudBrand : .white }
        if !isEnabled { color = primaryFill != nil && kind == .primaryText ? NSColor(white: 1, alpha: 0.6) : OverlayStyle.disabled }

        var contentWidth: CGFloat = 0
        let text = shownText
        let symbolImage = symbol.flatMap { NSImage.symbol($0, size: 14.5, weight: .medium) }
        let attributes: [NSAttributedString.Key: Any] = [.font: textFont, .foregroundColor: color]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let iconSide: CGFloat = 16
        if glyph != nil || symbolImage != nil { contentWidth += iconSide }
        if !text.isEmpty { contentWidth += (contentWidth > 0 ? 6 : 0) + textSize.width }
        let chevronWidth: CGFloat = showsChevron ? 12 : 0
        if showsChevron { contentWidth += 6 + chevronWidth }
        if level != nil { contentWidth += 6 + Self.meterWidth }
        if let trailingKey { contentWidth += 8 + Self.keyCapWidth(trailingKey) }
        var x = leadingAligned ? 10 : (bounds.width - contentWidth) / 2
        if kind == .icon || kind == .done { x = (bounds.width - iconSide) / 2 }
        let iconRect = NSRect(x: x, y: (bounds.height - iconSide) / 2, width: iconSide, height: iconSide)
        if let glyph {
            glyph(iconRect, color)
            x += iconSide + 6
        } else if let symbolImage {
            let size = symbolImage.size
            symbolImage.tinted(color).draw(in: NSRect(x: iconRect.midX - size.width / 2, y: iconRect.midY - size.height / 2, width: size.width, height: size.height))
            x += iconSide + 6
        }
        if !text.isEmpty {
            (text as NSString).draw(at: NSPoint(x: x, y: (bounds.height - textSize.height) / 2), withAttributes: attributes)
            x += textSize.width + 6
        }
        if let level {
            OverlayLevelMeter.draw(level: level, in: NSRect(x: x, y: bounds.midY - 6, width: Self.meterWidth, height: 12), enabled: isEnabled)
            x += Self.meterWidth + 6
        }
        if let trailingKey {
            let width = Self.keyCapWidth(trailingKey)
            let cap = NSRect(x: x + 2, y: bounds.midY - 9, width: width, height: 18)
            NSColor(white: 1, alpha: primaryFill == nil ? 0.2 : 0.24).setFill()
            NSBezierPath(roundedRect: cap, xRadius: 4, yRadius: 4).fill()
            var keyAttributes = Self.keyAttributes
            keyAttributes[.foregroundColor] = color
            let keySize = (trailingKey as NSString).size(withAttributes: keyAttributes)
            (trailingKey as NSString).draw(at: NSPoint(x: cap.midX - keySize.width / 2, y: cap.midY - keySize.height / 2), withAttributes: keyAttributes)
            x += width + 8
        }
        if showsChevron, let chevron = NSImage.symbol("chevron.down", size: 9, weight: .bold) {
            let size = chevron.size
            chevron.tinted(Theme.hudSecondaryText).draw(in: NSRect(x: x + (chevronWidth - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
        }
    }
}

/// Rounded HUD surface that hosts buttons laid out by frame.
class OverlayHUDBar: NSView {
    var cornerRadius: CGFloat = 10 { didSet { updateShadow() } }
    var fillColor = OverlayStyle.panelFill
    var borderColor = NSColor(white: 1, alpha: 0.06)
    var dividerColor = OverlayStyle.keyFill
    var dividerHeight: CGFloat = 18
    /// x positions of 1 px dividers.
    var dividers: [CGFloat] = [] { didSet { needsDisplay = true } }
    private var castsShadow = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        appearance = NSAppearance(named: .darkAqua)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    /// The recording bar's look (RecordingBarStyle): its fill, border and dividers, and a soft shadow on the layer,
    /// so the bar can move, fade or scale without anything behind it redrawing.
    func adoptRecordingBarLook(radius: CGFloat, fill: NSColor = RecSurfaceStyle.fill) {
        fillColor = fill
        borderColor = RecordingBarStyle.border
        dividerColor = RecordingBarStyle.border
        dividerHeight = 20
        wantsLayer = true
        castsShadow = true
        cornerRadius = radius
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { updateShadow() }
    }

    private func updateShadow() {
        guard castsShadow else { return }
        // On the layer, from a path: the bar can fade, rise and move without anything behind it redrawing.
        setLayerShadow(self, radius: cornerRadius, blur: 18, offset: 10, opacity: 0.4)
    }

    #if DEBUG
    private(set) var barDrawsForTesting = 0
    #endif

    override func draw(_ dirtyRect: NSRect) {
        #if DEBUG
        barDrawsForTesting += 1
        #endif
        fillColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        borderColor.setStroke()
        let inner = max(0, cornerRadius - 0.5)
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: inner, yRadius: inner)
        border.lineWidth = 1; border.stroke()
        dividerColor.setFill()
        for x in dividers { NSRect(x: x, y: round(bounds.midY - dividerHeight / 2), width: 1, height: dividerHeight).fill() }
    }

    /// Consumes clicks on the bar background so they don't reach the canvas.
    override func mouseDown(with event: NSEvent) {}
}

/// Five bars that light up with a sound level, for the microphone in the recording HUD.
enum OverlayLevelMeter {
    static func draw(level: Float, in rect: NSRect, enabled: Bool = true) {
        let bars = 5, gap: CGFloat = 1.5
        let width = (rect.width - gap * CGFloat(bars - 1)) / CGFloat(bars)
        let lit = enabled ? Int((max(0, min(1, level)) * Float(bars)).rounded(.up)) : 0
        for index in 0..<bars {
            let height = rect.height * (0.4 + 0.6 * CGFloat(index) / CGFloat(bars - 1))
            let bar = NSRect(x: rect.minX + CGFloat(index) * (width + gap), y: rect.midY - height / 2, width: width, height: height)
            // A sound level, like the system meters: green, not the accent.
            (index < lit ? Theme.success : NSColor(white: 1, alpha: 0.22)).setFill()
            NSBezierPath(roundedRect: bar, xRadius: width / 2, yRadius: width / 2).fill()
        }
    }
}

// MARK: - Mode bar

/// Top-center bar: capture modes, delay, cursor and exit.
final class OverlayModeBar: OverlayHUDBar {
    static let modes: [CaptureMode] = [.area, .window, .fullscreen, .scrolling, .text]

    var onSelectMode: ((CaptureMode) -> Void)?
    var onRecord: (() -> Void)?
    var onRecordScreen: (() -> Void)?
    /// Opens the Phone window; the Phone button shows only when this is set (the screenshot overlay).
    var onPhone: (() -> Void)? { didSet { phoneButton.isHidden = onPhone == nil; layoutButtons() } }
    var onDelay: ((OverlayHUDButton) -> Void)?
    /// Opens the size list (SelectionPreset); Size shows only when this is set, in area mode.
    var onSize: ((OverlayHUDButton) -> Void)? { didSet { refresh() } }
    /// The selection shape the Size button stands for: on while it isn't free.
    var sizePreset: SelectionPreset = .free {
        didSet {
            sizeButton.isOn = !sizePreset.isFree
            sizeButton.label = sizePreset.isFree ? L("Selection Size") : L("Selection Size: %@", sizePreset.title)
        }
    }
    /// Selects the area captured last; Last Area shows only when this is set (an area on this display).
    var onLastArea: (() -> Void)? { didSet { refresh() } }
    var onToggleCursor: (() -> Void)?
    var onExit: (() -> Void)?

    var mode: CaptureMode = .area { didSet { refresh() } }
    /// The widest the bar may be on its display: past it, Last Area, Cursor and then Delay show only their icons.
    var maximumWidth: CGFloat = .greatestFiniteMagnitude { didSet { if maximumWidth != oldValue { layoutButtons() } } }
    /// Screen recording's selection: Record Screen is on and the screenshot options (delay, cursor) are hidden.
    var isRecordingScreen = false { didSet { refresh() } }
    var showsCursor = false { didSet { cursorButton.isOn = showsCursor } }
    /// Inside a host app (`EmbeddedCapture`): the modes in the host's order (Area, Window, Full Screen, Scrolling,
    /// Record, Recognize Text), then Delay; no step recording, phone, size, last area, cursor or exit.
    var embeddedLayout = false { didSet { if embeddedLayout { recordScreenButton.shortcut = nil }; refresh() } }
    private var modeButtons: [CaptureMode: OverlayHUDButton] = [:]
    private var recordButton: OverlayHUDButton!
    private var recordScreenButton: OverlayHUDButton!
    private(set) var phoneButton: OverlayHUDButton!
    private(set) var delayButton: OverlayHUDButton!
    private(set) var sizeButton: OverlayHUDButton!
    private(set) var lastAreaButton: OverlayHUDButton!
    private var cursorButton: OverlayHUDButton!
    private var exitButton: OverlayHUDButton!
    let highlight = OverlaySlidingHighlight(color: RecordingBarStyle.selected, radius: OverlayModeBar.buttonRadius)

    static let height: CGFloat = 44
    static let inset: CGFloat = 5
    /// Concentric with the bar's corners.
    static let buttonRadius = RecordingBarStyle.barRadius - inset

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        adoptRecordingBarLook(radius: RecordingBarStyle.barRadius)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(L("Capture Mode"))
        setOverlayIdentifier("overlay.modeBar")
        // Under the buttons: one highlight that slides to the selected mode.
        addSubview(highlight)
        for mode in Self.modes {
            let button = OverlayHUDButton(kind: .iconText, symbol: mode.action.symbolName, text: Self.title(for: mode), label: mode.action.title,
                                          identifier: "overlay.mode." + mode.rawValue, target: self, action: #selector(modeClicked(_:)))
            button.tag = Self.modes.firstIndex(of: mode)!
            modeButtons[mode] = button
            addSubview(button)
        }
        recordButton = OverlayHUDButton(kind: .iconText, symbol: AppAction.recordSteps.symbolName, text: L("Record Steps"), label: AppAction.recordSteps.title,
                                        identifier: "overlay.mode.record", target: self, action: #selector(recordClicked))
        recordScreenButton = OverlayHUDButton(kind: .iconText, symbol: AppAction.recordScreen.symbolName, text: L("Record Screen"),
                                              label: AppAction.recordScreen.title, identifier: "overlay.mode.recordScreen",
                                              target: self, action: #selector(recordScreenClicked))
        recordScreenButton.shortcut = HotKeyManager.shared.shortcut(for: .recordScreen)?.displayString
        phoneButton = OverlayHUDButton(kind: .iconText, symbol: AppAction.phone.symbolName, text: L("Phone"), label: AppAction.phone.title,
                                       identifier: "overlay.mode.phone", target: self, action: #selector(phoneClicked))
        phoneButton.shortcut = HotKeyManager.shared.shortcut(for: .phone)?.displayString
        phoneButton.isHidden = true
        delayButton = OverlayHUDButton(kind: .iconText, symbol: "timer", text: L("Delay Off"), label: L("Capture After Delay"),
                                       identifier: "overlay.delay", target: self, action: #selector(delayClicked(_:)))
        delayButton.showsChevron = true
        // An icon, so the bar keeps its width whatever the shape; the name is in its label.
        sizeButton = OverlayHUDButton(kind: .iconText, symbol: "aspectratio", label: L("Selection Size"), identifier: "overlay.size",
                                      target: self, action: #selector(sizeClicked(_:)))
        sizeButton.showsChevron = true
        sizeButton.isHidden = true
        lastAreaButton = OverlayHUDButton(kind: .iconText, symbol: AppAction.capturePreviousArea.symbolName, text: L("Last Area"),
                                          label: L("Select the area you captured last"), identifier: "overlay.lastArea", target: self,
                                          action: #selector(lastAreaClicked))
        lastAreaButton.isHidden = true
        cursorButton = OverlayHUDButton(kind: .iconText, symbol: "cursorarrow", text: L("Cursor"), label: L("Show Cursor"),
                                        identifier: "overlay.cursor", target: self, action: #selector(cursorClicked))
        exitButton = OverlayHUDButton(kind: .icon, symbol: "xmark", label: L("Exit (ESC)"), identifier: "overlay.exit", target: self, action: #selector(exitClicked))
        for button in [recordButton!, recordScreenButton!, phoneButton!, lastAreaButton!, sizeButton!, delayButton!, cursorButton!, exitButton!] { addSubview(button) }
        for button in [recordButton!, recordScreenButton!, phoneButton!, lastAreaButton!, sizeButton!, delayButton!, cursorButton!, exitButton!] + Array(modeButtons.values) {
            button.animatesStates = true
            button.fillRadius = Self.buttonRadius
        }
        for button in [recordScreenButton!] + Array(modeButtons.values) { button.drawsSelectedFill = false }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Short labels shown on the bar.
    static func title(for mode: CaptureMode) -> String {
        switch mode {
        case .area: return L("Area")
        case .window: return L("Window")
        case .fullscreen: return L("Full Screen")
        case .scrolling: return L("Scrolling")
        case .text: return L("Recognize Text")
        case .colorPicker: return L("Color")
        }
    }

    func setDelayTitle(_ seconds: Int) {
        delayButton.text = seconds == 0 ? L("Delay Off") : L("Delay %d s", seconds)
        layoutButtons()
    }

    private func refresh() {
        for (mode, button) in modeButtons { button.isOn = !isRecordingScreen && mode == self.mode }
        recordScreenButton.isOn = isRecordingScreen
        delayButton.isHidden = isRecordingScreen
        lastAreaButton.isHidden = isRecordingScreen || onLastArea == nil
        sizeButton.isHidden = isRecordingScreen || onSize == nil || mode != .area
        cursorButton.isHidden = isRecordingScreen
        exitButton.label = isRecordingScreen ? L("Exit Screen Recording (ESC)") : L("Exit (ESC)")
        layoutButtons()
    }

    /// The selected mode's button, which the highlight sits under.
    private var selectedButton: OverlayHUDButton? { isRecordingScreen ? recordScreenButton : modeButtons[mode] }

    private func layoutButtons() {
        let collapsible: [OverlayHUDButton] = [lastAreaButton, cursorButton, delayButton]
        for button in collapsible { button.showsText = true }
        for button in collapsible where !button.isHidden {
            guard placeButtons() > maximumWidth else { break }
            button.showsText = false
        }
        placeButtons()
        highlight.move(to: selectedButton?.frame, animated: window != nil)
    }

    /// Lays the buttons out as they are; returns the bar's width.
    @discardableResult
    private func placeButtons() -> CGFloat {
        let inset = Self.inset, side = Self.height - inset * 2
        var x = inset
        var dividerXs: [CGFloat] = []
        func place(_ button: OverlayHUDButton) {
            button.frame.size = NSSize(width: button.kind == .icon ? side : button.intrinsicContentSize.width, height: side)
            button.frame.origin = NSPoint(x: x, y: inset)
            x += button.frame.width + 2
        }
        if embeddedLayout {
            for button in [recordButton!, phoneButton!, lastAreaButton!, sizeButton!, cursorButton!, exitButton!] { button.isHidden = true }
            for mode in Self.modes where mode != .text { place(modeButtons[mode]!) }
            place(recordScreenButton)
            place(modeButtons[.text]!)
            x += 6; dividerXs.append(x); x += 1 + 6
            delayButton.isHidden = false
            place(delayButton)
            dividers = dividerXs
            setFrameSize(NSSize(width: x - 2 + inset, height: Self.height))
            return frame.width
        }
        for mode in Self.modes { place(modeButtons[mode]!) }
        place(recordButton)
        place(recordScreenButton)
        if !phoneButton.isHidden { place(phoneButton) }
        x += 6; dividerXs.append(x); x += 1 + 6
        if !isRecordingScreen {
            if !lastAreaButton.isHidden { place(lastAreaButton) }
            if !sizeButton.isHidden { place(sizeButton) }
            place(delayButton)
            place(cursorButton)
            x += 6; dividerXs.append(x); x += 1 + 6
        }
        place(exitButton)
        dividers = dividerXs
        setFrameSize(NSSize(width: x - 2 + inset, height: Self.height))
        return frame.width
    }

    @objc private func modeClicked(_ sender: OverlayHUDButton) { onSelectMode?(Self.modes[sender.tag]) }
    @objc private func recordClicked() { onRecord?() }
    @objc private func recordScreenClicked() { onRecordScreen?() }
    @objc private func phoneClicked() { onPhone?() }
    @objc private func delayClicked(_ sender: OverlayHUDButton) { onDelay?(sender) }
    @objc private func sizeClicked(_ sender: OverlayHUDButton) { onSize?(sender) }
    @objc private func lastAreaClicked() { onLastArea?() }
    @objc private func cursorClicked() { onToggleCursor?() }
    @objc private func exitClicked() { onExit?() }
}

/// One fill that slides between the selected items of a bar (the mode bar's modes), like the recording bar's
/// RecordingSlidingHighlight. Live, the fill is the layer's background, sprung over in about 220 ms; `draw(_:)`
/// paints the same fill for cached snapshots of the view.
final class OverlaySlidingHighlight: NSView {
    let color: NSColor
    let radius: CGFloat

    init(color: NSColor, radius: CGFloat) {
        self.color = color
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = color.cgColor
        layer?.cornerRadius = radius
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Springs over; jumps when it first shows, with Reduce Motion, or when not animated.
    func move(to rect: NSRect?, animated: Bool) {
        guard let rect else { isHidden = true; return }
        guard frame != rect || isHidden else { return }
        let slides = animated && !isHidden && !RecordingMotion.reduceMotion
        let from = layer.map { $0.presentation() ?? $0 }
        let fromPosition = from?.position, fromBounds = from?.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = rect
        isHidden = false
        CATransaction.commit()
        guard slides, let layer, let fromPosition, let fromBounds else {
            for key in ["position", "bounds"] { layer?.removeAnimation(forKey: "overlay.slide." + key) }
            return
        }
        for (key, start, end) in [("position", NSValue(point: fromPosition), NSValue(point: layer.position)),
                                  ("bounds", NSValue(rect: fromBounds), NSValue(rect: layer.bounds))] {
            let spring = CASpringAnimation(keyPath: key)
            spring.fromValue = start
            spring.toValue = end
            spring.stiffness = 600
            spring.damping = 45
            spring.duration = 0.22
            layer.add(spring, forKey: "overlay.slide." + key)
        }
    }

    var isSliding: Bool { layer?.animation(forKey: "overlay.slide.position") != nil }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

/// Small list under the delay button: Off, 3, 5, 10 seconds.
final class OverlayDelayMenu: OverlayHUDBar {
    static let options = [0, 3, 5, 10]
    var onSelect: ((Int) -> Void)?

    init(current: Int) {
        super.init(frame: .zero)
        adoptRecordingBarLook(radius: 14, fill: RecSurfaceStyle.popoverFill)
        setOverlayIdentifier("overlay.delayMenu")
        var y: CGFloat = 4
        for seconds in Self.options.reversed() {
            let button = OverlayHUDButton(kind: .iconText, symbol: seconds == current ? "checkmark" : nil,
                                          text: seconds == 0 ? L("No Delay") : L("%d Seconds", seconds), label: seconds == 0 ? L("No Delay") : L("%d Seconds", seconds),
                                          identifier: "overlay.delay.\(seconds)", target: self, action: #selector(choose(_:)))
            button.tag = seconds
            button.animatesStates = true
            button.fillRadius = 10
            button.frame = NSRect(x: 4, y: y, width: 132, height: 30)
            addSubview(button)
            y += 32
        }
        setFrameSize(NSSize(width: 140, height: y + 2))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func choose(_ sender: OverlayHUDButton) { onSelect?(sender.tag) }
}

// MARK: - Hint bar

/// Bottom-center keyboard hints.
final class OverlayHintBar: NSView {
    enum Item { case text(String), key(String, String), separator }
    var items: [Item] = [] {
        didSet {
            setFrameSize(NSSize(width: ceil(measure()), height: 36))
            closeButton.frame = NSRect(x: bounds.width - 32, y: 4, width: 28, height: 28)
            needsDisplay = true
            updateAccessibility()
        }
    }
    var onClose: (() -> Void)?
    private let closeButton = OverlayHUDButton(kind: .icon, symbol: "xmark", label: L("Hide capture hints"), identifier: "overlay.hintBar.close")

    private let textAttributes: [NSAttributedString.Key: Any] = [.font: Theme.font(12), .foregroundColor: OverlayStyle.hintText]
    private let keyAttributes: [NSAttributedString.Key: Any] = [.font: Theme.mono(11, .medium), .foregroundColor: Theme.hudText]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setOverlayIdentifier("overlay.hintBar")
        closeButton.target = self
        closeButton.action = #selector(closeHints)
        closeButton.toolTip = L("Hide capture hints")
        closeButton.animatesStates = true
        closeButton.fillRadius = 14
        addSubview(closeButton)
        wantsLayer = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        setLayerShadow(self, radius: Self.radius, blur: 18, offset: 10, opacity: 0.4)
    }

    static let radius: CGFloat = 18
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === closeButton ? hit : nil
    }

    @objc private func closeHints() { onClose?() }

    private func width(of item: Item) -> CGFloat {
        switch item {
        case .text(let text): return (text as NSString).size(withAttributes: textAttributes).width
        case .key(let key, let text):
            return (key as NSString).size(withAttributes: keyAttributes).width + 10 + 5 + (text as NSString).size(withAttributes: textAttributes).width
        case .separator: return 3
        }
    }

    private func measure() -> CGFloat {
        guard !items.isEmpty else { return 0 }
        return 66 + items.map(width(of:)).reduce(0, +) + CGFloat(items.count - 1) * 14
    }

    private func updateAccessibility() {
        setAccessibilityLabel(items.compactMap { item -> String? in
            switch item {
            case .text(let text): return text
            case .key(let key, let text): return key + " " + text
            case .separator: return nil
            }
        }.joined(separator: ", "))
    }

    override func draw(_ dirtyRect: NSRect) {
        RecordingBarStyle.fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius).fill()
        RecordingBarStyle.border.setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius - 0.5, yRadius: Self.radius - 0.5)
        border.lineWidth = 1
        border.stroke()
        var x: CGFloat = 18
        for item in items {
            switch item {
            case .text(let text):
                let size = (text as NSString).size(withAttributes: textAttributes)
                (text as NSString).draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: textAttributes)
            case .key(let key, let text):
                let keySize = (key as NSString).size(withAttributes: keyAttributes)
                let capRect = NSRect(x: x, y: (bounds.height - 18) / 2, width: keySize.width + 10, height: 18)
                OverlayStyle.keyCap.setFill()
                NSBezierPath(roundedRect: capRect, xRadius: 5, yRadius: 5).fill()
                (key as NSString).draw(at: NSPoint(x: capRect.minX + 5, y: capRect.midY - keySize.height / 2), withAttributes: keyAttributes)
                let size = (text as NSString).size(withAttributes: textAttributes)
                (text as NSString).draw(at: NSPoint(x: capRect.maxX + 5, y: (bounds.height - size.height) / 2), withAttributes: textAttributes)
            case .separator:
                OverlayStyle.dot.setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: bounds.midY - 1.5, width: 3, height: 3)).fill()
            }
            x += width(of: item) + 14
        }
    }
}

// MARK: - Tooltip

/// "Highlighter  H" label shown above a hovered toolbar button.
final class OverlayTooltipView: NSView {
    private var text = ""
    private var key: String?
    private let textAttributes: [NSAttributedString.Key: Any] = [.font: Theme.font(12), .foregroundColor: Theme.hudText]
    private let keyAttributes: [NSAttributedString.Key: Any] = [.font: Theme.mono(11, .medium), .foregroundColor: Theme.hudText]

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String, key: String?) {
        self.text = text; self.key = key
        var width = 16 + (text as NSString).size(withAttributes: textAttributes).width
        if let key { width += 8 + (key as NSString).size(withAttributes: keyAttributes).width + 10 }
        setFrameSize(NSSize(width: ceil(width), height: 26))
        // A quick fade as it first shows; moving to the next button only redraws it.
        if isHidden, window != nil {
            wantsLayer = true
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.12
            layer?.add(fade, forKey: "overlay.tooltip.fade")
        }
        isHidden = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        OverlayStyle.tooltipFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        let size = (text as NSString).size(withAttributes: textAttributes)
        (text as NSString).draw(at: NSPoint(x: 8, y: (bounds.height - size.height) / 2), withAttributes: textAttributes)
        if let key {
            let keySize = (key as NSString).size(withAttributes: keyAttributes)
            let cap = NSRect(x: 8 + size.width + 8, y: (bounds.height - 18) / 2, width: keySize.width + 10, height: 18)
            OverlayStyle.keyCap.setFill()
            NSBezierPath(roundedRect: cap, xRadius: 4, yRadius: 4).fill()
            (key as NSString).draw(at: NSPoint(x: cap.minX + 5, y: cap.midY - keySize.height / 2), withAttributes: keyAttributes)
        }
    }
}

// MARK: - Inline text

/// Multi-line text typed directly onto the capture. Return adds a line;
/// Escape or Command-Return finishes. Dragging the right edge sets the width the text wraps at.
final class OverlayTextEditor: NSTextView {
    var onFinish: (() -> Void)?
    var onResize: (() -> Void)?
    var annotationColor: NSColor { didSet { applyStyle() } }
    var size: StrokeSize { didSet { applyStyle() } }
    var textStyle: TextStyle { didSet { applyStyle() } }
    /// The width of the box the text wraps in; nil grows with the text.
    var wrapWidth: CGFloat? { didSet { applyStyle() } }
    /// Top-left corner stays put while lines are added.
    var anchorTop: CGFloat = 0
    private var finishing = false
    private var fill: NSColor?
    /// The strip along the right edge that resizes the box.
    private static let edge: CGFloat = 4

    init(origin: NSPoint, top: CGFloat, color: NSColor, size: StrokeSize, textStyle: TextStyle, wrapWidth: CGFloat? = nil) {
        self.annotationColor = color; self.size = size; self.textStyle = textStyle; self.wrapWidth = wrapWidth
        self.anchorTop = top
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(containerSize: NSSize(width: 100_000, height: 100_000))
        container.widthTracksTextView = false
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        super.init(frame: NSRect(origin: origin, size: NSSize(width: 40, height: 24)), textContainer: container)
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isHorizontallyResizable = false
        isVerticallyResizable = false
        focusRingType = .none
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isContinuousSpellCheckingEnabled = false
        setOverlayIdentifier("overlay.textEditor")
        setAccessibilityLabel(L("Text Annotation"))
        applyStyle()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The item drawn by the renderer for the current text.
    func annotation(id: UUID = UUID()) -> AnnotationItem {
        var item = AnnotationItem(tool: .text, color: annotationColor, size: size, text: string, textStyle: textStyle, textWidth: wrapWidth)
        item.id = id
        let height = item.textSize.height
        item.startPoint = NSPoint(x: frame.minX, y: anchorTop - height)
        return item
    }

    private func applyStyle() {
        let item = AnnotationItem(tool: .text, color: annotationColor, size: size, text: "", textStyle: textStyle)
        font = item.textFont
        let (textColor, label) = AnnotationRenderer.textColors(item)
        drawsBackground = false
        fill = textStyle.hasLabel ? label : nil
        var attributes: [NSAttributedString.Key: Any] = [.font: item.textFont, .foregroundColor: textColor]
        if textStyle == .shadow {
            // As AnnotationRenderer draws it; the overlay is drawn at one point per point.
            let shadow = NSShadow()
            shadow.shadowColor = AnnotationRenderer.textContrast(item).withAlphaComponent(0.85)
            shadow.shadowBlurRadius = item.textFont.pointSize * 0.3
            shadow.shadowOffset = NSSize(width: 0, height: -item.textFont.pointSize * 0.08)
            attributes[.shadow] = shadow
        }
        self.textColor = textColor
        insertionPointColor = textColor
        typingAttributes = attributes
        textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: textStorage?.length ?? 0))
        textContainerInset = item.textInset
        textContainer?.containerSize = NSSize(width: wrapWidth.map { max(1, $0 - item.textInset.width * 2) } ?? 100_000, height: 100_000)
        fitToText()
    }

    func fitToText() {
        guard let layoutManager, let textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        let lineHeight = layoutManager.defaultLineHeight(for: font ?? Theme.font(size.fontSize))
        let inset = textContainerInset
        var width = max(ceil(used.width) + 2, 24) + inset.width * 2
        if string.isEmpty {
            // Room for the placeholder.
            width = max(width, ceil((L("Type text…") as NSString).size(withAttributes: [.font: font ?? Theme.font(14)]).width) + 2 + inset.width * 2)
        }
        if let wrapWidth { width = wrapWidth }
        let height = max(ceil(used.height), ceil(lineHeight)) + inset.height * 2
        setFrameSize(NSSize(width: width, height: height))
        setFrameOrigin(NSPoint(x: frame.minX, y: anchorTop - height))
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        onResize?()
    }

    override func didChangeText() {
        super.didChangeText()
        fitToText()
    }

    override func doCommand(by selector: Selector) {
        guard selector == #selector(cancelOperation(_:)) || selector == #selector(insertNewlineIgnoringFieldEditor(_:)) else {
            super.doCommand(by: selector)
            return
        }
        // While an input method composes (pinyin, kana…), Escape and Return belong to the composition.
        if !hasMarkedText() { finish() }
    }

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() { super.keyDown(with: event); return }
        if event.keyCode == 53 { finish(); return }
        if (event.keyCode == 36 || event.keyCode == 76) && event.modifierFlags.contains(.command) { finish(); return }
        super.keyDown(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(NSRect(x: bounds.maxX - Self.edge, y: 0, width: Self.edge, height: bounds.height), cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        guard convert(event.locationInWindow, from: nil).x >= bounds.maxX - Self.edge, let window else { super.mouseDown(with: event); return }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            wrapWidth = max(AnnotationItem.minimumTextWidth, convert(next.locationInWindow, from: nil).x)
            if next.type == .leftMouseUp { break }
        }
    }

    private func finish() {
        guard !finishing else { return }
        finishing = true
        onFinish?()
        finishing = false
    }

    override func draw(_ dirtyRect: NSRect) {
        if let fill {
            fill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        drawUnderLetters()
        super.draw(dirtyRect)
        if string.isEmpty {
            let placeholder = L("Type text…") as NSString
            placeholder.draw(at: NSPoint(x: textContainerInset.width, y: textContainerInset.height),
                             withAttributes: [.font: font ?? Theme.font(14), .foregroundColor: (textColor ?? .white).withAlphaComponent(0.45)])
        }
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        border.setLineDash([4, 3], count: 2, phase: 0)
        border.lineWidth = 1
        Theme.brand.setStroke()
        border.stroke()
    }

    /// What AnnotationRenderer draws under outlined and marker letters, which the text view doesn't.
    private func drawUnderLetters() {
        guard textStyle == .outline || textStyle == .marker, !string.isEmpty, let layoutManager, let textContainer else { return }
        let item = annotation()
        let origin = textContainerOrigin
        if textStyle == .marker {
            AnnotationRenderer.textColors(item).label?.setFill()
            layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: textContainer)) { _, used, _, _, _ in
                guard used.width > 0 else { return }
                let band = NSRect(x: origin.x + used.minX - 3, y: origin.y + used.minY + 1, width: used.width + 6, height: used.height - 2)
                NSBezierPath(roundedRect: band, xRadius: 2, yRadius: 2).fill()
            }
            return
        }
        // String drawing lays the text out as this flipped view does, from the top.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.setLineJoin(.round)
        let outline: [NSAttributedString.Key: Any] = [.font: item.textFont, .strokeColor: AnnotationRenderer.textContrast(item),
                                                      .strokeWidth: AnnotationRenderer.outlineWidth]
        (string as NSString).draw(with: NSRect(origin: origin, size: NSSize(width: textContainer.size.width, height: bounds.height)),
                                  options: [.usesLineFragmentOrigin], attributes: outline)
        NSGraphicsContext.restoreGraphicsState()
    }
}

extension NSView {
    /// Sets the view identifier (for lookups) and the accessibility identifier (for UI automation).
    func setOverlayIdentifier(_ id: String) {
        identifier = NSUserInterfaceItemIdentifier(id)
        setAccessibilityIdentifier(id)
    }
}

// MARK: - Selection frame

/// The dimmed screen around the selection (or the highlighted window), its border and its handles, as Core
/// Animation shape layers like the recording overlay's RecordingSelectionFrame: hovering from window to window
/// morphs the frame, and dragging a selection only changes paths, so the frozen 5K/6K screen under it never
/// redraws. `draw(_:)` paints the same frame for cached snapshots of the view.
final class OverlaySelectionFrame: NSView {
    struct Shape: Equatable {
        var rect: NSRect
        /// Rounded and drawn inside the rect: a window or screen under the pointer, not a drawn selection.
        var isHighlight: Bool
        var radius: CGFloat
        var handles: Bool
    }

    private(set) var shape: Shape?
    /// False in the color picker, which shows the screen as it is.
    private(set) var dims = true
    static let duration: CFTimeInterval = 0.18
    static let handleSide: CGFloat = 8
    let dim = CAShapeLayer(), border = CAShapeLayer(), handleSquares = CAShapeLayer()
    #if DEBUG
    private(set) var pathUpdatesForTesting = 0
    #endif

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        dim.fillRule = .evenOdd
        dim.fillColor = Theme.mask.cgColor
        border.fillColor = nil
        border.strokeColor = Theme.brand.cgColor
        border.lineWidth = 2
        handleSquares.fillColor = NSColor.white.cgColor
        handleSquares.strokeColor = Theme.brand.cgColor
        handleSquares.lineWidth = 1.5
        let none: [String: CAAction] = ["path": NSNull(), "opacity": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(),
                                        "hidden": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull()]
        for sublayer in [dim, border, handleSquares] {
            sublayer.actions = none
            layer?.addSublayer(sublayer)
        }
        apply(animated: false, from: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // The brand color follows the appearance.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            border.strokeColor = Theme.brand.cgColor
            handleSquares.strokeColor = Theme.brand.cgColor
            dim.fillColor = Theme.mask.cgColor
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        apply(animated: false, from: shape)
    }

    /// Shape layers rasterize at their own scale, 1 unless set: sharp on a Retina display.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sublayer in [dim, border, handleSquares] { sublayer.contentsScale = scale }
        CATransaction.commit()
    }

    /// `animated`: the hole and border morph from where they are (a new window under the pointer).
    func set(_ next: Shape?, dims: Bool, animated: Bool) {
        guard next != shape || dims != self.dims else { return }
        let previous = shape
        shape = next
        self.dims = dims
        apply(animated: animated, from: previous)
    }

    private struct Paths { var dim: CGPath; var border: CGPath?; var handles: CGPath? }

    private func paths(for shape: Shape?, hole: NSRect?) -> Paths {
        let dim = CGMutablePath()
        dim.addRect(bounds)
        if let hole { Self.addRounded(hole, radius: shape?.radius ?? 0, to: dim) }
        guard let shape else { return Paths(dim: dim) }
        let border = CGMutablePath()
        if shape.isHighlight {
            Self.addRounded(shape.rect.insetBy(dx: 1, dy: 1), radius: max(0, shape.radius - 1), to: border)
        } else {
            Self.addRounded(shape.rect.insetBy(dx: -1, dy: -1), radius: 0, to: border)
        }
        var handles: CGMutablePath?
        if shape.handles {
            let squares = CGMutablePath()
            for handle in ResizeHandle.allCases {
                squares.addRoundedRect(in: handle.handleRect(in: shape.rect, size: Self.handleSide), cornerWidth: 2, cornerHeight: 2)
            }
            handles = squares
        }
        return Paths(dim: dim, border: border, handles: handles)
    }

    /// A rounded rectangle with the same elements for any radius, including none, so paths can morph into each other.
    private static func addRounded(_ rect: NSRect, radius: CGFloat, to path: CGMutablePath) {
        let r = max(0, min(radius, rect.width / 2, rect.height / 2)), k = r * 0.5523
        path.move(to: NSPoint(x: rect.minX + r, y: rect.minY))
        path.addLine(to: NSPoint(x: rect.maxX - r, y: rect.minY))
        path.addCurve(to: NSPoint(x: rect.maxX, y: rect.minY + r), control1: NSPoint(x: rect.maxX - r + k, y: rect.minY), control2: NSPoint(x: rect.maxX, y: rect.minY + r - k))
        path.addLine(to: NSPoint(x: rect.maxX, y: rect.maxY - r))
        path.addCurve(to: NSPoint(x: rect.maxX - r, y: rect.maxY), control1: NSPoint(x: rect.maxX, y: rect.maxY - r + k), control2: NSPoint(x: rect.maxX - r + k, y: rect.maxY))
        path.addLine(to: NSPoint(x: rect.minX + r, y: rect.maxY))
        path.addCurve(to: NSPoint(x: rect.minX, y: rect.maxY - r), control1: NSPoint(x: rect.minX + r - k, y: rect.maxY), control2: NSPoint(x: rect.minX, y: rect.maxY - r + k))
        path.addLine(to: NSPoint(x: rect.minX, y: rect.minY + r))
        path.addCurve(to: NSPoint(x: rect.minX + r, y: rect.minY), control1: NSPoint(x: rect.minX, y: rect.minY + r - k), control2: NSPoint(x: rect.minX + r - k, y: rect.minY))
        path.closeSubpath()
    }

    private func apply(animated: Bool, from previous: Shape?) {
        #if DEBUG
        pathUpdatesForTesting += 1
        #endif
        let next = paths(for: shape, hole: shape?.rect)
        // Morphs only between two frames: a frame that appears or goes away fades instead.
        let morph = animated && !RecordingMotion.reduceMotion && previous != nil && shape != nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sublayer in [dim, border, handleSquares] { sublayer.frame = bounds }
        dim.isHidden = !dims
        let steps: [(CAShapeLayer, CGPath?, Bool)] = [
            (dim, next.dim, true),
            (border, next.border, true),
            (handleSquares, next.handles, previous?.handles == true && shape?.handles == true),
        ]
        for (sublayer, path, canMorph) in steps {
            if morph, canMorph, let path, let from = sublayer.presentation()?.path ?? sublayer.path {
                let animation = CABasicAnimation(keyPath: "path")
                animation.fromValue = from
                animation.toValue = path
                animation.duration = Self.duration
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                sublayer.add(animation, forKey: "overlay.morph")
            } else {
                sublayer.removeAnimation(forKey: "overlay.morph")
            }
            sublayer.path = path
        }
        CATransaction.commit()
        if animated && (!morph || previous == nil) && previous != shape { RecordingMotion.crossFade(self, duration: 0.12) }
    }

    var isMorphing: Bool { dim.animation(forKey: "overlay.morph") != nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let current = paths(for: shape, hole: shape?.rect)
        if dims {
            context.addPath(current.dim)
            context.setFillColor(Theme.mask.cgColor)
            context.fillPath(using: .evenOdd)
        }
        if let path = current.border {
            context.addPath(path)
            context.setStrokeColor(Theme.brand.cgColor)
            context.setLineWidth(2)
            context.strokePath()
        }
        if let handles = current.handles {
            context.addPath(handles)
            context.setFillColor(NSColor.white.cgColor)
            context.setStrokeColor(Theme.brand.cgColor)
            context.setLineWidth(1.5)
            context.drawPath(using: .fillStroke)
        }
    }
}

/// A small dark label on the frozen screen: the selection's size, or the window under the pointer.
/// Its own little layer, so changing it never redraws the screen under it.
final class OverlayChip: NSView {
    struct Content: Equatable {
        var symbol: String?
        var title: String?
        var detail: String
        var hint: String?
    }
    var content = Content(detail: "") { didSet { if content != oldValue { needsDisplay = true } } }

    static let height: CGFloat = 26
    static let titleAttributes: [NSAttributedString.Key: Any] = [.font: Theme.font(12, .semibold), .foregroundColor: Theme.hudText]
    static let detailAttributes: [NSAttributedString.Key: Any] = [.font: Theme.mono(12), .foregroundColor: Theme.hudText]
    static let secondaryDetailAttributes: [NSAttributedString.Key: Any] = [.font: Theme.mono(12), .foregroundColor: Theme.hudSecondaryText]
    static let hintAttributes: [NSAttributedString.Key: Any] = [.font: Theme.font(12), .foregroundColor: Theme.hudSecondaryText]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var detailAttributes: [NSAttributedString.Key: Any] { content.title == nil ? Self.detailAttributes : Self.secondaryDetailAttributes }

    /// The width for `content`, with `trailing` points kept free at the end (the size chip's lock button).
    static func width(of content: Content, trailing: CGFloat = 8) -> CGFloat {
        var width: CGFloat = content.symbol == nil ? 8 : 10 + 14 + 8
        if let title = content.title { width += (title as NSString).size(withAttributes: titleAttributes).width + 8 }
        width += (content.detail as NSString).size(withAttributes: content.title == nil ? detailAttributes : secondaryDetailAttributes).width
        if let hint = content.hint { width += 8 + (("· " + hint) as NSString).size(withAttributes: hintAttributes).width + 2 }
        return ceil(width + trailing)
    }

    override func draw(_ dirtyRect: NSRect) {
        RecordingBarStyle.fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        var x: CGFloat = 8
        if let symbol = content.symbol, let icon = NSImage.symbol(symbol, size: 11, weight: .semibold) {
            x = 10
            icon.tinted(Theme.hudBrand).draw(in: NSRect(x: x + (14 - icon.size.width) / 2, y: bounds.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
            x += 14 + 8
        }
        func put(_ text: String, _ attributes: [NSAttributedString.Key: Any]) {
            let size = (text as NSString).size(withAttributes: attributes)
            (text as NSString).draw(at: NSPoint(x: x, y: bounds.midY - size.height / 2), withAttributes: attributes)
            x += size.width + 8
        }
        if let title = content.title { put(title, Self.titleAttributes) }
        put(content.detail, detailAttributes)
        if let hint = content.hint { put("· " + hint, Self.hintAttributes) }
    }
}

/// The magnifier beside the pointer: nine by nine pixels, the coordinates and the color under the pointer.
/// A view of its own, so following the pointer moves it and redraws only its 172 × 274 points.
final class OverlayLoupeView: NSView {
    static let width: CGFloat = 172
    static let height: CGFloat = 274
    static let radius: CGFloat = 12

    struct Sample: Equatable {
        /// Point in the canvas (bottom-left origin) and its pixel (top-left origin) in the frozen screen.
        var point: NSPoint
        var pixel: (x: Int, y: Int)
        var canvasHeight: CGFloat
        var format: Int
        var copied: String?
        static func == (a: Sample, b: Sample) -> Bool {
            a.point == b.point && a.pixel == b.pixel && a.canvasHeight == b.canvasHeight && a.format == b.format && a.copied == b.copied
        }
    }
    var image: CGImage? { didSet { if image !== oldValue { needsDisplay = true } } }
    var sample: Sample? { didSet { if sample != oldValue { needsDisplay = true } } }
    #if DEBUG
    private(set) var drawsForTesting = 0
    #endif

    // Made once, not on each mouse move. A font looked up under memory pressure once came back empty, and drawing
    // with it crashed (10-27).
    private static let monoText: [NSAttributedString.Key: Any] = [.font: Theme.mono(12), .foregroundColor: Theme.hudText]
    private static let boldText: [NSAttributedString.Key: Any] = [.font: Theme.mono(12, .bold), .foregroundColor: Theme.hudText]
    private static let secondaryText: [NSAttributedString.Key: Any] = [.font: Theme.mono(12), .foregroundColor: Theme.hudSecondaryText]
    private static let hintText: [NSAttributedString.Key: Any] = [.font: Theme.font(11), .foregroundColor: Theme.hudSecondaryText]
    private static let copiedText: [NSAttributedString.Key: Any] = [.font: Theme.font(11), .foregroundColor: Theme.hudSuccessText]

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        isHidden = true
        setLayerShadow(self, radius: Self.radius, blur: 18, offset: 8, opacity: 0.4)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        #if DEBUG
        drawsForTesting += 1
        #endif
        guard let cg = image, let sample else { return }
        let rect = bounds
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: Self.radius, yRadius: Self.radius).addClip()
        RecordingBarStyle.popoverFill.withAlphaComponent(1).setFill()
        rect.fill()

        let grid = NSRect(x: rect.minX, y: rect.maxY - Self.width, width: Self.width, height: Self.width)
        let cell = Self.width / 9
        let pixel = sample.pixel
        let source = CGRect(x: pixel.x - 4, y: pixel.y - 4, width: 9, height: 9)
        let clipped = source.intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        NSColor.black.setFill(); grid.fill()
        if !clipped.isNull, clipped.width > 0, let crop = cg.cropping(to: clipped), let context = NSGraphicsContext.current?.cgContext {
            let destination = NSRect(x: grid.minX + (clipped.minX - source.minX) * cell, y: grid.maxY - (clipped.maxY - source.minY) * cell,
                                     width: clipped.width * cell, height: clipped.height * cell)
            context.interpolationQuality = .none
            context.draw(crop, in: destination)
        }
        let lines = NSBezierPath()
        for i in 1..<9 {
            let offset = CGFloat(i) * cell
            lines.move(to: NSPoint(x: grid.minX + offset, y: grid.minY)); lines.line(to: NSPoint(x: grid.minX + offset, y: grid.maxY))
            lines.move(to: NSPoint(x: grid.minX, y: grid.minY + offset)); lines.line(to: NSPoint(x: grid.maxX, y: grid.minY + offset))
        }
        lines.lineWidth = 0.5
        NSColor(white: 0, alpha: 0.12).setStroke(); lines.stroke()
        let center = NSRect(x: grid.minX + 4 * cell, y: grid.minY + 4 * cell, width: cell, height: cell)
        let outer = NSBezierPath(rect: center.insetBy(dx: 1, dy: 1)); outer.lineWidth = 2
        Theme.ink.setStroke(); outer.stroke()
        let inner = NSBezierPath(rect: center.insetBy(dx: 3, dy: 3)); inner.lineWidth = 2
        NSColor.white.setStroke(); inner.stroke()

        let mono = Self.monoText, bold = Self.boldText, secondary = Self.secondaryText
        let hint = sample.copied == nil ? Self.hintText : Self.copiedText
        let left = rect.minX + 12, right = rect.maxX - 12
        var top = grid.minY - 10
        func row(_ height: CGFloat) -> CGFloat { defer { top -= height + 6 }; return top - height }

        let coordinatesY = row(16)
        ("X \(Int(sample.point.x))" as NSString).draw(at: NSPoint(x: left, y: coordinatesY), withAttributes: mono)
        let yText = "Y \(Int(sample.canvasHeight - sample.point.y))" as NSString
        yText.draw(at: NSPoint(x: right - yText.size(withAttributes: mono).width, y: coordinatesY), withAttributes: mono)

        let rgb = OverlayColorText.sample(cg, x: pixel.x, y: pixel.y) ?? (0, 0, 0)
        let swatchY = row(16)
        let swatch = NSRect(x: left, y: swatchY + 1, width: 14, height: 14)
        NSColor(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1).setFill()
        let swatchPath = NSBezierPath(roundedRect: swatch, xRadius: 4, yRadius: 4)
        swatchPath.fill()
        NSColor(white: 1, alpha: 0.4).setStroke(); swatchPath.lineWidth = 1; swatchPath.stroke()
        (OverlayColorText.string(rgb, format: sample.format) as NSString).draw(at: NSPoint(x: left + 22, y: swatchY), withAttributes: bold)
        (OverlayColorText.string(rgb, format: sample.format + 1) as NSString).draw(at: NSPoint(x: left, y: row(16)), withAttributes: secondary)
        let hintText = sample.copied.map { L("Copied %@", $0) } ?? L("C Copy · ⇧ Format")
        (hintText as NSString).draw(with: NSRect(x: left, y: row(14), width: rect.width - 24, height: 16),
                                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: hint)
        RecordingBarStyle.border.setStroke()
        let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius - 0.5, yRadius: Self.radius - 0.5)
        border.lineWidth = 1
        border.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
}
