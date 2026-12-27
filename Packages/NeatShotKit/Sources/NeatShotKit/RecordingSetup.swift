import Cocoa

// The recording overlay's chrome: the setup bar at the bottom (target, camera, microphone, system audio, format,
// options and Record), its options popover, the Start Recording pill on the selection and the dimmed selection frame.

// MARK: - Style and motion

enum RecordingBarStyle {
    static let fill = NSColor(srgbRed: 24 / 255, green: 26 / 255, blue: 31 / 255, alpha: 0.92)
    static let popoverFill = NSColor(srgbRed: 28 / 255, green: 30 / 255, blue: 36 / 255, alpha: 0.94)
    static let border = NSColor(white: 1, alpha: 0.10)
    static let well = NSColor(white: 1, alpha: 0.06)
    static let hover = NSColor(white: 1, alpha: 0.10)
    static let pressed = NSColor(white: 1, alpha: 0.16)
    static let selected = NSColor(white: 1, alpha: 0.14)
    static let segmentOn = NSColor(white: 1, alpha: 0.16)
    static let text = NSColor(hex: 0xE6E8EC)
    static let secondary = NSColor(hex: 0xA6ADBA)
    static let muted = NSColor(hex: 0x8E95A3)
    static let cancelGlyph = NSColor(hex: 0xC9CDD6)
    static let audioOn = NSColor(srgbRed: 31 / 255, green: 91 / 255, blue: 1, alpha: 0.22)
    static let audioOnHover = NSColor(srgbRed: 31 / 255, green: 91 / 255, blue: 1, alpha: 0.30)
    static let audioOnGlyph = NSColor(hex: 0x9BBAFF)
    static let meter = NSColor(hex: 0x4CC27A)
    static let record = NSColor(hex: 0xE5484D)
    static let ring = NSColor(hex: 0xFF4D55)
    static let switchOn = NSColor(hex: 0x1F5BFF)
    static let chip = NSColor(srgbRed: 12 / 255, green: 14 / 255, blue: 18 / 255, alpha: 0.72)
    static let barRadius: CGFloat = 20
    static let barHeight: CGFloat = 72
}

/// Short Core Animation transitions for the recording chrome. Reduce Motion keeps only the fades.
enum RecordingMotion {
    #if DEBUG
    static var reduceMotionForTesting: Bool?
    #endif
    static var reduceMotion: Bool {
        #if DEBUG
        if let reduceMotionForTesting { return reduceMotionForTesting }
        #endif
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Fades a view in; unless Reduce Motion is on, it also rises `rise` points and grows from `scale` around
    /// `anchor` (in its bounds) with a short spring. The model values don't change, so nothing is laid out.
    static func appear(_ view: NSView, rise: CGFloat = 0, scale: CGFloat = 1, anchor: NSPoint? = nil, duration: CFTimeInterval) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = duration * 0.8
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "rec.appear.opacity")
        layer.removeAnimation(forKey: "rec.appear.transform")
        guard !reduceMotion, rise != 0 || scale != 1 else { return }
        // Transforms apply around the layer's anchor point; scale around `anchor` instead.
        let pivot = anchor ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        let offset = NSPoint(x: pivot.x - layer.anchorPoint.x * view.bounds.width, y: pivot.y - layer.anchorPoint.y * view.bounds.height)
        var from = CATransform3DMakeTranslation(0, -rise, 0)
        from = CATransform3DTranslate(from, offset.x, offset.y, 0)
        from = CATransform3DScale(from, scale, scale, 1)
        from = CATransform3DTranslate(from, -offset.x, -offset.y, 0)
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: from)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        // Nearly critically damped: settled within `duration`, with the slightest overshoot.
        spring.mass = 1
        spring.stiffness = 900
        spring.damping = 56
        spring.duration = duration
        layer.add(spring, forKey: "rec.appear.transform")
    }

    static let noActions: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "contents": NSNull(),
                                                "transform": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]

    /// A scale around the view's center, whatever its layer's anchor point.
    static func scale(_ factor: CGFloat, of view: NSView) -> CATransform3D {
        guard let layer = view.layer else { return CATransform3DIdentity }
        let offset = NSPoint(x: view.bounds.midX - layer.anchorPoint.x * view.bounds.width, y: view.bounds.midY - layer.anchorPoint.y * view.bounds.height)
        var transform = CATransform3DMakeTranslation(offset.x, offset.y, 0)
        transform = CATransform3DScale(transform, factor, factor, 1)
        return CATransform3DTranslate(transform, -offset.x, -offset.y, 0)
    }

    /// Animates `key` from where it is on screen to `value`; the caller sets the model value.
    static func animate(_ layer: CALayer, _ key: String, to value: Any, duration: CFTimeInterval) {
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = (layer.presentation() ?? layer).value(forKeyPath: key)
        animation.toValue = value
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "rec." + key)
    }

    /// Cross-fades the next change of a view's drawing.
    static func crossFade(_ view: NSView, duration: CFTimeInterval = 0.12) {
        guard view.window != nil, let layer = view.layer else { return }
        let transition = CATransition()
        transition.type = .fade
        transition.duration = duration
        layer.add(transition, forKey: "rec.crossFade")
    }
}

// MARK: - Controls

/// A control of the setup bar, its popover and the Start Recording pill, drawn as in the recording board.
/// Its fill is the layer's background, so hover and press animate on the layer without redrawing anything.
final class RecordingBarButton: OverlayHUDButton {
    enum Style { case cancel, tile, pill, toggle, options, segment, record, start, row, small }

    let style: Style
    var tileWidth: CGFloat = 68 { didSet { invalidateIntrinsicContentSize() } }
    /// Width kept for a pill's text, so the bar keeps its width whatever is chosen.
    var textSlot: CGFloat = 0 { didSet { invalidateIntrinsicContentSize() } }
    /// Room for the microphone meter, a separate view in `meterRect`.
    var reservesMeter = false { didSet { invalidateIntrinsicContentSize() } }
    var rowWidth: CGFloat = 232 { didSet { invalidateIntrinsicContentSize() } }
    /// A warning dot on the options button, a warning sign on a popover row.
    var badge = false { didSet { if badge != oldValue { needsDisplay = true } } }
    /// A tile's icon: a layer of its own, so it can lift on hover.
    let iconLayer = CALayer()
    private(set) var isPressed = false
    #if DEBUG
    private(set) var drawsForTesting = 0
    #endif

    init(style: Style, symbol: String? = nil, text: String = "", label: String, identifier: String, target: AnyObject? = nil, action: Selector? = nil) {
        self.style = style
        super.init(kind: .iconText, symbol: symbol, text: text, label: label, identifier: identifier, target: target, action: action)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        // One of a group (target tiles, MP4 / GIF, frame rates, countdowns) or an on / off switch, as VoiceOver reads them.
        switch style {
        case .row, .toggle: setAccessibilityRole(.checkBox)
        case .tile, .segment: setAccessibilityRole(.radioButton)
        default: break
        }
        if [.row, .toggle, .tile, .segment].contains(style) { setAccessibilityValue(false) }
        if style == .tile {
            iconLayer.actions = RecordingMotion.noActions
            layer?.addSublayer(iconLayer)
        }
        frame.size = intrinsicContentSize
        updateLayers()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { false }
    override var isOn: Bool {
        didSet {
            // A checked state, not the base's "Selected", even when set to what it was.
            if [.row, .toggle, .tile, .segment].contains(style) { setAccessibilityValue(isOn) }
            guard isOn != oldValue else { return }
            if style == .tile || style == .segment { RecordingMotion.crossFade(self) }
            if style == .tile { updateIcon() }
            applySurface(animated: window != nil)
        }
    }
    override var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            if style == .toggle { alphaValue = isEnabled ? 1 : 0.35 }
            applySurface(animated: false)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateLayers()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateIcon()
    }

    static let tileFont = Theme.font(11.5, .medium), tileOnFont = Theme.font(11.5, .semibold)
    static let pillFont = Theme.font(13, .medium)
    static let segmentFont = Theme.font(12.5, .semibold)
    static let recordFont = Theme.font(13.5, .semibold)
    static let startFont = Theme.font(16, .semibold)
    static let rowFont = Theme.font(13)
    static let smallFont = Theme.font(12, .semibold)
    static func width(_ text: String, _ font: NSFont) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }

    override var intrinsicContentSize: NSSize {
        switch style {
        case .cancel: return NSSize(width: 32, height: 32)
        case .tile: return NSSize(width: tileWidth, height: 56)
        case .pill: return NSSize(width: 35 + textSlot + (reservesMeter ? 8 + RecordingBarMeter.size.width : 0) + 8 + 10 + 11, height: 40)
        case .toggle, .options: return NSSize(width: 40, height: 40)
        case .segment: return NSSize(width: Self.width(text, Self.segmentFont) + 22, height: 34)
        case .record: return NSSize(width: 13 + 10 + 8 + Self.width(text, Self.recordFont) + 16, height: 40)
        case .start: return NSSize(width: 22 + 12 + 10 + Self.width(text, Self.startFont) + 12 + 28 + 14, height: 52)
        case .row: return NSSize(width: rowWidth, height: 34)
        case .small: return NSSize(width: Self.width(text, Self.smallFont) + 20, height: 26)
        }
    }

    /// Where the microphone pill's meter goes.
    var meterRect: NSRect {
        let size = RecordingBarMeter.size
        return NSRect(x: 35 + textSlot + 8, y: round(bounds.midY - size.height / 2), width: size.width, height: size.height)
    }

    // MARK: Layer states

    /// Also the keyboard focus ring's, which is drawn just inside it.
    var cornerRadius: CGFloat {
        switch style {
        case .cancel: return bounds.height / 2
        case .start: return bounds.height / 2
        case .tile, .record: return 12
        case .pill, .toggle, .options: return 11
        case .segment: return min(8, bounds.height / 2 - 2)
        case .row: return 8
        case .small: return 7
        }
    }

    private var glows: Bool { style == .record || style == .start }

    /// The fill for the current state. Tiles and segments get their selection from a highlight that slides.
    private var surfaceColor: NSColor {
        let hot = hovering && isEnabled
        switch style {
        case .cancel: return NSColor(white: 1, alpha: hot ? 0.14 : 0.08)
        case .tile, .segment, .row: return hot && !isOn ? RecordingBarStyle.well : .clear
        case .pill: return hot ? RecordingBarStyle.hover : RecordingBarStyle.well
        case .toggle: return isOn ? (hot ? RecordingBarStyle.audioOnHover : RecordingBarStyle.audioOn) : (hot ? RecordingBarStyle.hover : RecordingBarStyle.well)
        case .options: return isOn ? RecordingBarStyle.selected : hot ? RecordingBarStyle.hover : RecordingBarStyle.well
        case .record, .start:
            let base = RecordingBarStyle.record
            return !isEnabled ? base.withAlphaComponent(0.35) : hot ? (base.blended(withFraction: 0.12, of: .white) ?? base) : base
        case .small: return hot ? Theme.brandHover : Theme.brand
        }
    }

    private func updateLayers() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.cornerRadius = cornerRadius
        layer.masksToBounds = false
        if glows {
            layer.shadowColor = RecordingBarStyle.record.cgColor
            layer.shadowRadius = 12
            layer.shadowOffset = CGSize(width: 0, height: -3)
            layer.shadowPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        }
        CATransaction.commit()
        applySurface(animated: false)
        updateIcon()
    }

    /// Fades the fill (and the Record glow) to the current state: quicker in than out.
    private func applySurface(animated: Bool) {
        guard let layer else { return }
        let color = surfaceColor.cgColor
        let glow: Float = glows && hovering && isEnabled ? 0.5 : 0
        let duration: CFTimeInterval = hovering ? 0.12 : 0.18
        if animated, layer.backgroundColor.map({ $0 != color }) ?? true {
            let fade = CABasicAnimation(keyPath: "backgroundColor")
            fade.fromValue = layer.presentation()?.backgroundColor ?? layer.backgroundColor
            fade.toValue = color
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: "rec.surface")
        }
        if animated, glows, layer.shadowOpacity != glow {
            let fade = CABasicAnimation(keyPath: "shadowOpacity")
            fade.fromValue = layer.presentation()?.shadowOpacity ?? layer.shadowOpacity
            fade.toValue = glow
            fade.duration = duration
            layer.add(fade, forKey: "rec.glow")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = color
        if glows { layer.shadowOpacity = glow }
        CATransaction.commit()
    }

    private func updateIcon() {
        guard style == .tile, let symbol,
              let image = NSImage.symbol(symbol, size: 19, weight: .regular)?.tinted(isOn ? .white : RecordingBarStyle.secondary) else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        iconLayer.contentsScale = scale
        iconLayer.contents = image.layerContents(forContentsScale: scale)
        iconLayer.bounds = CGRect(origin: .zero, size: image.size)
        iconLayer.position = CGPoint(x: round(bounds.midX), y: round(bounds.maxY - 21))
        CATransaction.commit()
    }

    override func hoverDidChange() {
        applySurface(animated: true)
        guard style == .tile else { return }
        // The tile's icon lifts a point.
        let lift = hovering && isEnabled && !RecordingMotion.reduceMotion ? CATransform3DMakeTranslation(0, 1, 0) : CATransform3DIdentity
        RecordingMotion.animate(iconLayer, "transform", to: NSValue(caTransform3D: lift), duration: hovering ? 0.12 : 0.18)
        iconLayer.transform = lift
    }

    /// The press shows on the layer; NSButton's own highlight would redraw.
    override func highlightDidChange() {}

    override func mouseDown(with event: NSEvent) {
        showPressed(true)
        // Tracks the press until the mouse goes up, and sends the action.
        super.mouseDown(with: event)
        showPressed(false)
    }

    /// Scales to 0.96 quickly, and springs back.
    func showPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        guard let layer, style != .row else { return }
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
        layer.add(animation, forKey: "rec.press")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = target
        CATransaction.commit()
    }

    // MARK: Drawing

    /// The content only: text, glyphs and switches. Hover and press never come here.
    override func draw(_ dirtyRect: NSRect) {
        #if DEBUG
        drawsForTesting += 1
        #endif
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        switch style {
        case .cancel:
            drawSymbol("xmark", size: 11, weight: .bold, color: RecordingBarStyle.cancelGlyph, center: center)
        case .tile:
            drawText(text, font: isOn ? Self.tileOnFont : Self.tileFont, color: isOn ? .white : RecordingBarStyle.secondary,
                     in: NSRect(x: 3, y: 7, width: bounds.width - 6, height: 16))
        case .pill:
            var color = isOn ? RecordingBarStyle.text : RecordingBarStyle.muted
            if !isEnabled { color = color.withAlphaComponent(0.45) }
            drawSymbol(symbol, size: 14, weight: .medium, color: isOn && isEnabled ? .white : color, center: NSPoint(x: 20, y: bounds.midY))
            drawText(text, font: Self.pillFont, color: color, in: NSRect(x: 35, y: 0, width: textSlot, height: bounds.height), alignment: .left)
            drawSymbol("chevron.down", size: 9, weight: .bold, color: RecordingBarStyle.secondary.withAlphaComponent(isEnabled ? 1 : 0.45),
                       center: NSPoint(x: bounds.maxX - 11 - 5, y: bounds.midY))
        case .toggle:
            drawSymbol(symbol, size: 15, weight: .medium, color: isOn ? RecordingBarStyle.audioOnGlyph : RecordingBarStyle.secondary, center: center)
        case .options:
            drawSymbol("slider.horizontal.3", size: 15, weight: .medium, color: isOn ? .white : RecordingBarStyle.secondary, center: center)
            if badge {
                let dot = NSRect(x: bounds.maxX - 12, y: bounds.maxY - 12, width: 8, height: 8)
                RecordingBarStyle.fill.setFill()
                NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
                Theme.hudWarningText.setFill()
                NSBezierPath(ovalIn: dot).fill()
            }
        case .segment:
            drawText(text, font: Self.segmentFont, color: isOn ? .white : RecordingBarStyle.secondary, in: bounds)
        case .record, .start:
            let foreground = isEnabled ? NSColor.white : NSColor(white: 1, alpha: 0.6)
            foreground.setFill()
            if style == .record {
                NSBezierPath(ovalIn: NSRect(x: 13, y: bounds.midY - 5, width: 10, height: 10)).fill()
                drawText(text, font: Self.recordFont, color: foreground, in: NSRect(x: 31, y: 0, width: bounds.width - 31 - 14, height: bounds.height), alignment: .left)
            } else {
                NSBezierPath(ovalIn: NSRect(x: 22, y: bounds.midY - 6, width: 12, height: 12)).fill()
                let cap = NSRect(x: bounds.maxX - 14 - 28, y: bounds.midY - 11, width: 28, height: 22)
                drawText(text, font: Self.startFont, color: foreground, in: NSRect(x: 44, y: 0, width: cap.minX - 12 - 44, height: bounds.height), alignment: .left)
                NSColor(white: 1, alpha: 0.22).setFill()
                NSBezierPath(roundedRect: cap, xRadius: 6, yRadius: 6).fill()
                drawText("↵", font: Theme.font(13, .semibold), color: foreground, in: cap)
            }
        case .row:
            NSGraphicsContext.saveGraphicsState()
            if !isEnabled { NSGraphicsContext.current?.cgContext.setAlpha(0.4) }
            let track = NSRect(x: bounds.maxX - 10 - 30, y: round(bounds.midY - 9), width: 30, height: 18)
            let labelEnd = track.minX - 10 - (badge ? 20 : 0)
            drawText(text, font: Self.rowFont, color: RecordingBarStyle.text, in: NSRect(x: 10, y: 0, width: labelEnd - 10, height: bounds.height), alignment: .left)
            if badge {
                drawSymbol("exclamationmark.triangle.fill", size: 12, weight: .medium, color: Theme.hudWarningText, center: NSPoint(x: track.minX - 18, y: bounds.midY))
            }
            (isOn ? RecordingBarStyle.switchOn : NSColor(white: 1, alpha: 0.18)).setFill()
            NSBezierPath(roundedRect: track, xRadius: 9, yRadius: 9).fill()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: NSRect(x: isOn ? track.maxX - 16 : track.minX + 2, y: track.minY + 2, width: 14, height: 14)).fill()
            NSGraphicsContext.restoreGraphicsState()
        case .small:
            drawText(text, font: Self.smallFont, color: Theme.onBrand, in: bounds)
        }
    }

    private func drawSymbol(_ name: String?, size: CGFloat, weight: NSFont.Weight, color: NSColor, center: NSPoint) {
        guard let name, let image = NSImage.symbol(name, size: size, weight: weight)?.tinted(color) else { return }
        let side = image.size
        image.draw(in: NSRect(x: round(center.x - side.width / 2), y: round(center.y - side.height / 2), width: side.width, height: side.height))
    }

    /// One line, vertically centered in `rect` and truncated at its end.
    private func drawText(_ text: String, font: NSFont, color: NSColor, in rect: NSRect, alignment: NSTextAlignment = .center) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        let height = ceil(font.ascender - font.descender)
        (text as NSString).draw(in: NSRect(x: rect.minX, y: round(rect.midY - height / 2), width: rect.width, height: height + 1),
                                withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }
}

/// One highlight that slides between the choices of a group: the selected target tile, a segment's knob.
final class RecordingSlidingHighlight {
    let layer = CALayer()

    init(color: NSColor, radius: CGFloat) {
        layer.backgroundColor = color.cgColor
        layer.cornerRadius = radius
        layer.actions = RecordingMotion.noActions
        layer.isHidden = true
    }

    /// Springs over in about 200 ms; jumps when it first shows, with Reduce Motion, or when not animated.
    func move(to rect: NSRect?, animated: Bool) {
        guard let rect else { layer.isHidden = true; return }
        guard layer.frame != rect || layer.isHidden else { return }
        if animated, !layer.isHidden, !RecordingMotion.reduceMotion {
            let current = layer.presentation() ?? layer
            for (key, from, to) in [("position", NSValue(point: current.position), NSValue(point: NSPoint(x: rect.midX, y: rect.midY))),
                                    ("bounds", NSValue(rect: current.bounds), NSValue(rect: NSRect(origin: .zero, size: rect.size)))] {
                let spring = CASpringAnimation(keyPath: key)
                spring.fromValue = from
                spring.toValue = to
                spring.stiffness = 600
                spring.damping = 45
                spring.duration = 0.22
                layer.add(spring, forKey: "rec.slide." + key)
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = rect
        layer.isHidden = false
        CATransaction.commit()
    }

    var isSliding: Bool { layer.animation(forKey: "rec.slide.position") != nil }
}

/// The microphone pill's four-bar meter: its own small layer, redrawn only when the number of lit bars changes.
final class RecordingBarMeter: NSView {
    static let size = NSSize(width: 18, height: 14)
    static let bars = 4
    var level: Float = 0 {
        didSet {
            let lit = Self.litBars(level)
            guard lit != litBars else { return }
            litBars = lit
            needsDisplay = true
            #if DEBUG
            redrawsForTesting += 1
            #endif
        }
    }
    private(set) var litBars = 0
    #if DEBUG
    private(set) var redrawsForTesting = 0
    #endif

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func litBars(_ level: Float) -> Int { level.isFinite ? Int((max(0, min(1, level)) * Float(bars)).rounded(.up)) : 0 }

    override func draw(_ dirtyRect: NSRect) {
        for index in 0..<Self.bars {
            let height = 5 + CGFloat(index) * 3
            let bar = NSRect(x: CGFloat(index) * 5, y: round((bounds.height - height) / 2), width: 3, height: height)
            (index < litBars ? RecordingBarStyle.meter : NSColor(white: 1, alpha: 0.2)).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

/// The bar's rounded fill, border, wells and dividers, over a blur of what's behind the overlay.
private final class RecordingBarSurface: NSView {
    var dividers: [CGFloat] = []
    /// y positions of full-width horizontal rules.
    var rules: [CGFloat] = []
    var wells: [NSRect] = []
    var radius = RecordingBarStyle.barRadius
    /// Opaque with Reduce Transparency.
    var fillColor = RecSurfaceStyle.fill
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

    /// Over the wells, under the controls (sibling views above the surface).
    func add(_ highlight: RecordingSlidingHighlight) { layer?.addSublayer(highlight.layer) }

    override func draw(_ dirtyRect: NSRect) {
        #if DEBUG
        drawsForTesting += 1
        #endif
        fillColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        RecordingBarStyle.border.setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        border.lineWidth = 1
        border.stroke()
        RecordingBarStyle.well.setFill()
        for well in wells { NSBezierPath(roundedRect: well, xRadius: min(11, well.height / 2 - 4), yRadius: min(11, well.height / 2 - 4)).fill() }
        RecordingBarStyle.border.setFill()
        for x in dividers { NSRect(x: x, y: round(bounds.midY - 20), width: 1, height: 40).fill() }
        for y in rules { NSRect(x: 10, y: y, width: bounds.width - 20, height: 1).fill() }
    }
}

/// A blur behind a rounded HUD surface; the overlay window is transparent, so it blurs the desktop.
func makeBlur(radius: CGFloat) -> NSVisualEffectView {
    let blur = RecordingBlurView()
    blur.material = .hudWindow
    blur.blendingMode = .behindWindow
    blur.state = .active
    let side = radius * 2 + 1
    let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
        NSColor.black.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        return true
    }
    mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    mask.resizingMode = .stretch
    blur.maskImage = mask
    return blur
}

private final class RecordingBlurView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A soft shadow on a layer-backed view, from a path so Core Animation doesn't compute it from the content.
func setLayerShadow(_ view: NSView, radius: CGFloat, blur: CGFloat, offset: CGFloat, color: NSColor = .black, opacity: Float = 0.45) {
    guard let layer = view.layer else { return }
    layer.masksToBounds = false
    layer.shadowColor = color.cgColor
    layer.shadowOpacity = opacity
    layer.shadowRadius = blur
    layer.shadowOffset = CGSize(width: 0, height: -offset)
    layer.shadowPath = CGPath(roundedRect: view.bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

// MARK: - Options popover

/// Frame rate, countdown, clicks and keystrokes, speaker notes and the editor, above the bar's options button.
final class RecordingOptionsPopover: NSView {
    var onFrameRate: ((Int) -> Void)?
    var onCountdown: ((Int) -> Void)?
    var onToggleClicks: (() -> Void)?
    var onToggleKeys: (() -> Void)?
    var onToggleEditor: (() -> Void)?
    var onToggleNotes: (() -> Void)?
    var onAllowKeystrokes: (() -> Void)?

    private let frameRateButtons: [(Int, RecordingBarButton)]
    private let countdownButtons: [(Int, RecordingBarButton)]
    private let clicksRow: RecordingBarButton
    private let keysRow: RecordingBarButton
    /// Settings › Recording's "open the video editor right away", at hand while setting up.
    private let editorRow: RecordingBarButton
    /// Speaker notes beside what is recorded, left out of it (RecordingNotesWindow).
    private let notesRow: RecordingBarButton
    private let frameRateLabel = makeLabel(L("Frame rate"), size: 13, color: RecordingBarStyle.text)
    /// Under the frame rates while what is selected is too large to encode at 120 fps.
    private let frameRateNote = makeLabel(L("120 fps needs a smaller area"), size: 11.5, color: RecordingBarStyle.secondary)
    private(set) var showsFrameRateNote = false
    private let countdownLabel = makeLabel(L("Countdown"), size: 13, color: RecordingBarStyle.text)
    private let warning = makeLabel(L("Keystrokes need Input Monitoring permission, so they won't be shown."), size: 11.5, color: Theme.hudWarningText, lines: 3)
    private var allowButton: RecordingBarButton!
    private let surface = RecordingBarSurface()
    private let frameRateKnob = RecordingSlidingHighlight(color: RecordingBarStyle.segmentOn, radius: 7)
    private let countdownKnob = RecordingSlidingHighlight(color: RecordingBarStyle.segmentOn, radius: 7)
    private var dividerY: CGFloat = 0
    private(set) var showsWarning = false
    private static let padding: CGFloat = 8, rowHeight: CGFloat = 34
    #if DEBUG
    var surfaceFillForTesting: NSColor { surface.fillColor }
    #endif

    init() {
        frameRateButtons = RecordingOptions.offeredFrameRates().map { fps in
            (fps, RecordingBarButton(style: .segment, text: "\(fps)", label: L("%d fps", fps), identifier: "rec.menu.fps.\(fps)"))
        }
        countdownButtons = RecordingOptions.countdowns.map { seconds in
            (seconds, RecordingBarButton(style: .segment, text: seconds == 0 ? L("Off [countdown]") : L("%d s", seconds),
                                         label: seconds == 0 ? L("No Countdown") : L("%d Seconds", seconds), identifier: "rec.menu.countdown.\(seconds)"))
        }
        clicksRow = RecordingBarButton(style: .row, text: L("Highlight clicks"), label: L("Show Mouse Clicks"), identifier: "rec.setup.clicks")
        keysRow = RecordingBarButton(style: .row, text: L("Show keystrokes"), label: L("Show Keystrokes"), identifier: "rec.setup.keys")
        editorRow = RecordingBarButton(style: .row, text: L("Open in editor when done"), label: L("Open in Editor When Done"), identifier: "rec.setup.editor")
        notesRow = RecordingBarButton(style: .row, text: L("Speaker notes"), label: L("Show Speaker Notes"), identifier: "rec.setup.notes")
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        setOverlayIdentifier("rec.setup.optionsPanel")
        setAccessibilityElement(true)
        setAccessibilityRole(.popover)
        setAccessibilityLabel(L("Recording Options"))
        surface.radius = 14
        surface.fillColor = RecSurfaceStyle.popoverFill
        addSubview(surface)
        surface.add(frameRateKnob)
        surface.add(countdownKnob)
        for (_, button) in frameRateButtons { button.target = self; button.action = #selector(chooseFrameRate(_:)); addSubview(button) }
        for (_, button) in countdownButtons { button.target = self; button.action = #selector(chooseCountdown(_:)); addSubview(button) }
        clicksRow.target = self; clicksRow.action = #selector(toggleClicks)
        keysRow.target = self; keysRow.action = #selector(toggleKeys)
        editorRow.target = self; editorRow.action = #selector(toggleEditor)
        notesRow.target = self; notesRow.action = #selector(toggleNotes)
        addSubview(clicksRow); addSubview(keysRow); addSubview(notesRow); addSubview(editorRow)
        addSubview(frameRateLabel); addSubview(countdownLabel)
        frameRateNote.setOverlayIdentifier("rec.setup.fpsNote")
        addSubview(frameRateNote)
        warning.setOverlayIdentifier("rec.setup.keysWarning")
        addSubview(warning)
        allowButton = RecordingBarButton(style: .small, text: L("Allow…"), label: L("Allow Input Monitoring"), identifier: "rec.setup.allowKeys",
                                         target: self, action: #selector(allowKeystrokes))
        addSubview(allowButton)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    /// Clicks between the controls stay in the popover.
    override func mouseDown(with event: NSEvent) {}

    private func wellWidth(_ buttons: [(Int, RecordingBarButton)]) -> CGFloat { buttons.reduce(6) { $0 + $1.1.intrinsicContentSize.width } }

    /// `fits`: the rates what is selected can be recorded at (`RecordingSetupBar.selectionPixelSize`); a faster one offered
    /// is dimmed, with a note.
    func update(options: RecordingOptions, keystrokesAllowed: Bool, opensEditor: Bool, showsNotes: Bool = false, fits: (Int) -> Bool = { _ in true }) {
        let usable = frameRateButtons.map(\.0).filter(fits)
        let framesPerSecond = RecordingOptions.shownFrameRate(options.framesPerSecond, offered: usable)
        for (fps, button) in frameRateButtons {
            button.isOn = fps == framesPerSecond
            button.isEnabled = usable.contains(fps)
        }
        showsFrameRateNote = usable.count < frameRateButtons.count
        frameRateNote.isHidden = !showsFrameRateNote
        for (seconds, button) in countdownButtons { button.isOn = seconds == options.countdown }
        clicksRow.isOn = options.showsClicks
        keysRow.isOn = options.showsKeystrokes && keystrokesAllowed
        editorRow.isOn = opensEditor
        notesRow.isOn = showsNotes
        showsWarning = options.showsKeystrokes && !keystrokesAllowed
        keysRow.badge = showsWarning
        warning.isHidden = !showsWarning
        allowButton.isHidden = !showsWarning
        layoutContent()
        frameRateKnob.move(to: frameRateButtons.first { $0.0 == framesPerSecond }?.1.frame, animated: window != nil)
        countdownKnob.move(to: countdownButtons.first { $0.0 == options.countdown }?.1.frame, animated: window != nil)
    }

    private func layoutContent() {
        let padding = Self.padding, row = Self.rowHeight
        let labelWidth = max(textWidth(frameRateLabel), textWidth(countdownLabel))
        let wells = max(wellWidth(frameRateButtons), wellWidth(countdownButtons))
        // The editor row goes with the video editor (`RecordingActions.canEdit`).
        editorRow.isHidden = !RecordingActions.canEdit
        let switchRows = [clicksRow, keysRow, notesRow] + (editorRow.isHidden ? [] : [editorRow])
        let rowLabels = switchRows.map { RecordingBarButton.width($0.text, RecordingBarButton.rowFont) }.max() ?? 0
        let width = max(248, padding + 10 + labelWidth + 16 + wells + padding, padding + 10 + rowLabels + 20 + 60 + padding)
        let warningWidth = width - padding * 2 - 20
        warning.preferredMaxLayoutWidth = warningWidth
        let warningHeight = showsWarning ? ceil(warning.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: warningWidth, height: 200)).height ?? 32) : 0
        let noteHeight: CGFloat = showsFrameRateNote ? 18 : 0
        var height = padding + row * CGFloat(2 + switchRows.count) + 9 + padding + noteHeight
        if showsWarning { height += 4 + warningHeight + 8 + 26 + 4 }
        setFrameSize(NSSize(width: width, height: height))
        surface.frame = bounds

        var y = height - padding - row
        var wellRects: [NSRect] = []
        func segmentRow(_ label: NSTextField, _ buttons: [(Int, RecordingBarButton)]) {
            label.frame = NSRect(x: padding + 10, y: y + (row - 17) / 2, width: textWidth(label), height: 17)
            let total = wellWidth(buttons)
            let well = NSRect(x: width - padding - 2 - total, y: y + 2, width: total, height: row - 4)
            wellRects.append(well)
            var x = well.minX + 3
            for (_, button) in buttons {
                let size = button.intrinsicContentSize
                button.frame = NSRect(x: x, y: well.minY + 3, width: size.width, height: well.height - 6)
                x += size.width
            }
            y -= row
        }
        segmentRow(frameRateLabel, frameRateButtons)
        if showsFrameRateNote {
            frameRateNote.frame = NSRect(x: width - padding - 2 - textWidth(frameRateNote), y: y + row - 16, width: textWidth(frameRateNote), height: 15)
            y -= noteHeight
        }
        segmentRow(countdownLabel, countdownButtons)
        dividerY = y + row - 4
        y -= 9
        y += row
        for button in switchRows {
            y -= row
            button.rowWidth = width - padding * 2
            button.frame = NSRect(x: padding, y: y, width: width - padding * 2, height: row)
            // The warning sits under the keystrokes row it is about.
            guard button === keysRow, showsWarning else { continue }
            y -= 4 + warningHeight
            warning.frame = NSRect(x: padding + 10, y: y, width: warningWidth, height: warningHeight)
            let size = allowButton.intrinsicContentSize
            y -= 8 + size.height
            allowButton.frame = NSRect(x: padding + 10, y: y, width: size.width, height: size.height)
            y -= 4
        }
        surface.wells = wellRects
        surface.rules = [dividerY]
        surface.needsDisplay = true
        setLayerShadow(self, radius: 14, blur: 22, offset: 12, opacity: 0.4)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {}

    /// Tab order: frame rate and countdown (arrows choose within each), then the switches, with Allow… under its own.
    var keyboardStops: [[RecordingBarButton]] {
        [frameRateButtons.map(\.1), countdownButtons.map(\.1), [clicksRow], [keysRow], [allowButton], [notesRow], [editorRow]]
            .map { $0.filter { $0.isEnabled && !$0.isHidden } }.filter { !$0.isEmpty }
    }

    @objc private func chooseFrameRate(_ sender: RecordingBarButton) {
        if let fps = frameRateButtons.first(where: { $0.1 === sender })?.0 { onFrameRate?(fps) }
    }
    @objc private func chooseCountdown(_ sender: RecordingBarButton) {
        if let seconds = countdownButtons.first(where: { $0.1 === sender })?.0 { onCountdown?(seconds) }
    }
    @objc private func toggleClicks() { onToggleClicks?() }
    @objc private func toggleKeys() { onToggleKeys?() }
    @objc private func toggleEditor() { onToggleEditor?() }
    @objc private func toggleNotes() { onToggleNotes?() }
    @objc private func allowKeystrokes() { onAllowKeystrokes?() }

}

// MARK: - Setup bar

/// The floating bar at the bottom of the recording overlay: cancel, what to record (display, window or area),
/// camera, microphone, system audio, MP4 or GIF, more options, and Record.
final class RecordingSetupBar: OverlayHUDBar {
    /// The menus and the popover the bar opens; Resize Window opens from the label under Start Recording.
    enum MenuKind: String { case options, camera, microphone, windowSize }
    /// What is recorded: the whole display (F), a window (hover and click; a drag picks an area), or an area.
    enum Target: Equatable { case fullScreen, window, area }

    var target: Target = .window { didSet { if target != oldValue { refresh() } } }
    /// Something is selected, so Record can start.
    var canStart = false { didSet { if canStart != oldValue { startButton.isEnabled = canStart } } }
    var onChooseTarget: ((Target) -> Void)?

    var options: RecordingOptions { didSet { refresh() } }
    /// Input Monitoring is granted, so keystrokes can be shown.
    var keystrokesAllowed: Bool { didSet { refresh() } }
    /// Whether the recording opens in the video editor when it is done (an app setting, not one of the options).
    var opensEditor = false { didSet { if opensEditor != oldValue { refresh() } } }
    /// Whether the speaker notes are shown (an app setting, like `opensEditor`).
    var showsNotes = false { didSet { if showsNotes != oldValue { refresh() } } }
    /// The size of the video what is selected makes, in pixels; nil while nothing is. Too large for 120 fps
    /// (`RecordingGeometry.encodes`), the options dim it.
    var selectionPixelSize: CGSize? {
        didSet { if fitsFast(selectionPixelSize) != fitsFast(oldValue) { refresh() } }
    }
    private func fitsFast(_ size: CGSize?) -> Bool { size.map { RecordingGeometry.encodes($0, at: 120) } ?? true }
    /// Whether what is selected can be recorded at `fps`.
    func fitsFrameRate(_ fps: Int) -> Bool { fps <= 60 || fitsFast(selectionPixelSize) }
    var onChange: ((RecordingOptions) -> Void)?
    var onToggleEditor: ((Bool) -> Void)?
    var onToggleNotes: ((Bool) -> Void)?
    var onStart: (() -> Void)?
    var onCancel: (() -> Void)?
    var onAllowKeystrokes: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    private(set) var openMenu: RecordingChoiceMenu?
    private(set) var optionsPopover: RecordingOptionsPopover?
    private(set) var openMenuKind: MenuKind?
    /// The open menu or popover, which closes on a click elsewhere or Esc.
    var openPanel: NSView? { openMenu ?? optionsPopover }
    private var levelMonitor: MicrophoneLevelMonitor?
    private var levelTimer: Timer?
    private let microphones: [RecordingDevices.Device]
    private var cameras: [RecordingDevices.Device]

    private let blur = makeBlur(radius: RecordingBarStyle.barRadius)
    private let surface = RecordingBarSurface()
    /// The selected target's fill, sliding from tile to tile.
    let tileHighlight = RecordingSlidingHighlight(color: RecordingBarStyle.selected, radius: 12)
    /// MP4 / GIF's knob.
    let formatKnob = RecordingSlidingHighlight(color: RecordingBarStyle.segmentOn, radius: 8)
    #if DEBUG
    private(set) var drawsForTesting = 0, layoutsForTesting = 0
    var surfaceDrawsForTesting: Int { surface.drawsForTesting }
    var surfaceFillForTesting: NSColor { surface.fillColor }
    #endif
    private var cancelButton: RecordingBarButton!
    private var fullScreenTile: RecordingBarButton!
    private var windowTile: RecordingBarButton!
    private var areaTile: RecordingBarButton!
    private var cameraPill: RecordingBarButton!
    private var microphonePill: RecordingBarButton!
    let meter = RecordingBarMeter()
    /// The control the keyboard is on (Tab, arrows, Space, Return), and the ring that shows it.
    private(set) var focusedButton: RecordingBarButton?
    private let focusRing = RecordingFocusRing()
    private var soundToggle: RecordingBarButton!
    private var videoSegment: RecordingBarButton!
    private var gifSegment: RecordingBarButton!
    private var optionsButton: RecordingBarButton!
    private(set) var startButton: RecordingBarButton!

    /// The microphones are listed as the bar opens; the cameras come from the list loaded at launch.
    init(options: RecordingOptions, keystrokesAllowed: Bool, devices: [RecordingDevices.Device] = RecordingDevices.microphones(),
         cameras: [RecordingDevices.Device] = RecordingDevices.cachedForSettings?.cameras ?? []) {
        self.options = options
        self.keystrokesAllowed = keystrokesAllowed
        self.microphones = devices
        self.cameras = cameras
        super.init(frame: .zero)
        wantsLayer = true
        cornerRadius = RecordingBarStyle.barRadius
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(L("Recording Settings"))
        setOverlayIdentifier("rec.setup")
        blur.autoresizingMask = [.width, .height]
        addSubview(blur)
        surface.autoresizingMask = [.width, .height]
        addSubview(surface)
        surface.add(tileHighlight)
        surface.add(formatKnob)

        func make(_ style: RecordingBarButton.Style, _ symbol: String?, _ text: String, _ label: String, _ id: String, _ action: Selector) -> RecordingBarButton {
            let button = RecordingBarButton(style: style, symbol: symbol, text: text, label: label, identifier: "rec.setup." + id, target: self, action: action)
            addSubview(button)
            return button
        }
        cancelButton = make(.cancel, nil, "", L("Cancel"), "cancel", #selector(cancel))
        cancelButton.toolTip = L("Cancel") + "  Esc"
        fullScreenTile = make(.tile, "display", L("Display"), L("Record the Full Screen"), "target.fullScreen", #selector(chooseFullScreen))
        fullScreenTile.toolTip = L("Record the Full Screen") + "  F"
        windowTile = make(.tile, "macwindow", L("Window"), L("Record a Window"), "target.window", #selector(chooseWindow))
        windowTile.toolTip = L("Record a Window")
        areaTile = make(.tile, "rectangle.dashed", L("Area"), L("Record an Area"), "target.area", #selector(chooseArea))
        areaTile.toolTip = L("Record an Area")
        let tileWidth = max(68, [fullScreenTile, windowTile, areaTile].map { RecordingBarButton.width($0!.text, RecordingBarButton.tileOnFont) + 14 }.max() ?? 0)
        for tile in [fullScreenTile!, windowTile!, areaTile!] { tile.tileWidth = tileWidth }

        cameraPill = make(.pill, "web.camera", "", L("Camera"), "camera", #selector(showCameras(_:)))
        microphonePill = make(.pill, "mic", "", L("Microphone"), "microphone", #selector(showMicrophones(_:)))
        microphonePill.reservesMeter = true
        microphonePill.addSubview(meter)
        soundToggle = make(.toggle, "speaker.wave.2.fill", "", L("Record System Sound"), "sound", #selector(toggleSound))
        soundToggle.toolTip = L("Record System Sound")
        videoSegment = make(.segment, nil, L("MP4"), L("Record Video"), "format.video", #selector(chooseVideo))
        gifSegment = make(.segment, nil, L("GIF"), L("Record GIF"), "format.gif", #selector(chooseGIF))
        optionsButton = make(.options, nil, "", L("Recording Options"), "options", #selector(showOptions(_:)))
        optionsButton.toolTip = L("Recording Options")
        startButton = make(.record, nil, L("Record"), L("Start Recording"), "start", #selector(start))
        startButton.toolTip = L("Start Recording") + "  ↵"
        startButton.isEnabled = canStart
        layoutControls()
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { levelTimer?.invalidate(); levelMonitor?.stop() }

    /// Keystrokes are chosen but can't be shown.
    var showsKeystrokeWarning: Bool { options.showsKeystrokes && !keystrokesAllowed }

    private var cameraName: String {
        guard options.showsCamera else { return L("No Camera") }
        guard let id = options.cameraID else { return L("Default Camera") }
        return cameras.first { $0.id == id }?.name ?? L("Unavailable device")
    }

    /// Laid out once: the pills keep room for their longest choice, so the bar doesn't change width as choices change.
    private func layoutControls() {
        let micNames = [L("No Microphone"), L("Microphone Not Connected")] + microphones.map(\.name)
        microphonePill.textSlot = min(150, micNames.map { RecordingBarButton.width($0, RecordingBarButton.pillFont) }.max() ?? 0)
        let cameraNames = [L("No Camera"), L("Default Camera")] + cameras.map(\.name)
        cameraPill.textSlot = min(130, cameraNames.map { RecordingBarButton.width($0, RecordingBarButton.pillFont) }.max() ?? 0)

        let height = RecordingBarStyle.barHeight
        var x: CGFloat = 8
        var dividers: [CGFloat] = []
        var wells: [NSRect] = []
        func place(_ button: RecordingBarButton, gap: CGFloat = 6) {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: x, y: round((height - size.height) / 2), width: size.width, height: size.height)
            x += size.width + gap
        }
        func divider() { x += 4; dividers.append(x); x += 1 + 4 + 6 }
        place(cancelButton)
        divider()
        place(fullScreenTile, gap: 4); place(windowTile, gap: 4); place(areaTile)
        divider()
        place(cameraPill); place(microphonePill); place(soundToggle)
        divider()
        let wellStart = x
        x += 3
        place(videoSegment, gap: 0); place(gifSegment, gap: 0)
        x += 3
        wells.append(NSRect(x: wellStart, y: (height - 40) / 2, width: x - wellStart, height: 40))
        x += 6
        place(optionsButton)
        place(startButton, gap: 0)
        meter.frame = microphonePill.meterRect
        surface.dividers = dividers
        surface.wells = wells
        setFrameSize(NSSize(width: x + 8, height: height))
        blur.frame = bounds
        surface.frame = bounds
        setLayerShadow(self, radius: RecordingBarStyle.barRadius, blur: 25, offset: 20)
    }

    private func refresh() {
        fullScreenTile.isOn = target == .fullScreen
        windowTile.isOn = target == .window
        areaTile.isOn = target == .area
        let tiles: [Target: RecordingBarButton] = [.fullScreen: fullScreenTile, .window: windowTile, .area: areaTile]
        tileHighlight.move(to: tiles[target]?.frame, animated: window != nil)
        let video = options.format == .video
        cameraPill.text = cameraName
        cameraPill.isOn = options.showsCamera
        cameraPill.label = L("Camera: %@", cameraName)
        let micName = RecordingAccess.microphoneName(options.microphoneID, in: microphones)
        microphonePill.text = micName
        microphonePill.symbol = options.microphoneID == nil ? "mic.slash" : "mic"
        microphonePill.label = L("Microphone: %@", micName)
        microphonePill.isOn = options.microphoneID != nil
        // A GIF has no sound.
        microphonePill.isEnabled = video
        meter.isHidden = !video || options.microphoneID == nil
        soundToggle.isEnabled = video
        soundToggle.isOn = video && options.recordsSystemAudio
        soundToggle.symbol = soundToggle.isOn ? "speaker.wave.2.fill" : "speaker.slash"
        videoSegment.isOn = options.format == .video
        gifSegment.isOn = options.format == .gif
        formatKnob.move(to: (options.format == .video ? videoSegment : gifSegment).frame, animated: window != nil)
        optionsButton.badge = showsKeystrokeWarning
        optionsButton.isOn = optionsPopover != nil
        if let optionsPopover {
            optionsPopover.update(options: options, keystrokesAllowed: keystrokesAllowed, opensEditor: opensEditor, showsNotes: showsNotes, fits: fitsFrameRate)
            positionPopover(optionsPopover)
        }
        updateMonitor()
        updateFocusRing()
    }

    // MARK: Keyboard

    /// Tab stops, in order: the open popover's, or the bar's. A group (targets, MP4 / GIF) is one stop; arrows choose in it.
    var keyboardStops: [[RecordingBarButton]] {
        if let optionsPopover { return optionsPopover.keyboardStops }
        let stops: [[RecordingBarButton]] = [[cancelButton], [fullScreenTile, windowTile, areaTile], [cameraPill], [microphonePill], [soundToggle],
                                             [videoSegment, gifSegment], [optionsButton], [startButton]]
        return stops.map { $0.filter { $0.isEnabled && !$0.isHidden } }.filter { !$0.isEmpty }
    }

    private var focusedStop: Int? {
        guard let focusedButton else { return nil }
        return keyboardStops.firstIndex { $0.contains { $0 === focusedButton } }
    }

    /// Tab and Shift-Tab: the next or previous stop, wrapping around.
    func moveFocus(backwards: Bool) {
        let stops = keyboardStops
        guard !stops.isEmpty else { return }
        let next = focusedStop.map { ($0 + (backwards ? stops.count - 1 : 1)) % stops.count } ?? (backwards ? stops.count - 1 : 0)
        focus(stops[next])
    }

    /// A group's chosen item, or the stop's only control.
    private func focus(_ stop: [RecordingBarButton]) {
        focusedButton = stop.count > 1 ? stop.first { $0.isOn } ?? stop.first : stop.first
        updateFocusRing()
    }

    /// Arrows choose the previous or next item of the focused group. False when the focus isn't on a group.
    func moveChoice(by step: Int) -> Bool {
        guard let index = focusedStop else { return false }
        let stop = keyboardStops[index]
        guard stop.count > 1, let current = stop.firstIndex(where: { $0 === focusedButton }) else { return false }
        let next = stop[max(0, min(stop.count - 1, current + step))]
        if next !== focusedButton {
            focusedButton = next
            next.performClick(nil)
        }
        updateFocusRing()
        return true
    }

    /// Space or Return presses the focused control. False when nothing, or a group, has the focus.
    func pressFocused() -> Bool {
        guard let button = focusedButton, let index = focusedStop, keyboardStops[index].count == 1 else { return false }
        let opensPopover = button === optionsButton && optionsPopover == nil
        button.performClick(nil)
        if opensPopover, let first = optionsPopover?.keyboardStops.first { focus(first) } else { updateFocusRing() }
        return true
    }

    func clearFocus() {
        focusedButton = nil
        updateFocusRing()
    }

    /// Puts the ring on the focused control, over the bar and the popover; none when it is hidden or gone.
    func updateFocusRing() {
        guard let host = superview, let button = focusedButton, button.window != nil, !button.isHiddenOrHasHiddenAncestor,
              keyboardStops.contains(where: { $0.contains { $0 === button } }) else {
            focusRing.removeFromSuperview()
            return
        }
        focusRing.radius = button.cornerRadius
        focusRing.frame = host.convert(button.bounds, from: button)
        if focusRing.superview !== host || host.subviews.last !== focusRing { host.addSubview(focusRing) }
    }

    override func draw(_ dirtyRect: NSRect) {
        #if DEBUG
        drawsForTesting += 1
        #endif
    }

    override func layout() {
        super.layout()
        #if DEBUG
        layoutsForTesting += 1
        #endif
    }

    /// Fades in and rises as the overlay opens.
    func animateIn() { RecordingMotion.appear(self, rise: 12, duration: 0.22) }

    // MARK: Live microphone level

    /// The meter's refresh rate: enough to look live, without redrawing at the display's rate.
    static let meterInterval: TimeInterval = 1.0 / 15

    private func updateMonitor() {
        let wanted = options.format == .video ? options.microphoneID : nil
        if levelMonitor?.deviceID != wanted {
            levelMonitor?.stop()
            levelMonitor = wanted.flatMap { MicrophoneLevelMonitor(deviceID: $0) }
        }
        if levelMonitor != nil, levelTimer == nil {
            let timer = Timer(timeInterval: Self.meterInterval, repeats: true) { [weak self] _ in
                guard let self, let monitor = self.levelMonitor else { return }
                self.showLevel(monitor.level)
            }
            timer.tolerance = Self.meterInterval / 4
            RunLoop.main.add(timer, forMode: .common)
            levelTimer = timer
        } else if levelMonitor == nil {
            levelTimer?.invalidate()
            levelTimer = nil
            meter.level = 0
        }
    }

    /// Only the meter (and the open microphone menu's) redraws; nothing is laid out.
    func showLevel(_ level: Float) {
        meter.level = level
        if openMenuKind == .microphone { openMenu?.level = level }
    }

    var meterTimerInterval: TimeInterval? { levelTimer?.timeInterval }

    /// Stops the meter; the bar is going away.
    func tearDown() {
        closeMenu()
        focusRing.removeFromSuperview()
        levelTimer?.invalidate(); levelTimer = nil
        levelMonitor?.stop(); levelMonitor = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { tearDown() }
    }

    // MARK: Actions

    private func change(_ body: (inout RecordingOptions) -> Void) {
        var next = options
        body(&next)
        options = next.validated()
        onChange?(options)
    }

    @objc private func cancel() { closeMenu(); onCancel?() }
    @objc private func chooseFullScreen() { closeMenu(); onChooseTarget?(.fullScreen) }
    @objc private func chooseWindow() { closeMenu(); onChooseTarget?(.window) }
    @objc private func chooseArea() { closeMenu(); onChooseTarget?(.area) }
    @objc private func chooseVideo() { closeMenu(); change { $0.format = .video } }
    @objc private func chooseGIF() { closeMenu(); change { $0.format = .gif } }
    @objc private func toggleSound() { closeMenu(); change { $0.recordsSystemAudio.toggle() } }
    @objc private func start() { closeMenu(); onStart?() }

    private func toggleKeys() {
        if !keystrokesAllowed {
            // Turning keystrokes on asks for the permission they need.
            if !options.showsKeystrokes { change { $0.showsKeystrokes = true } }
            closeMenu()
            onAllowKeystrokes?()
            return
        }
        change { $0.showsKeystrokes.toggle() }
    }

    @objc private func showOptions(_ sender: RecordingBarButton) {
        let wasOpen = openMenuKind == .options
        closeMenu()
        guard !wasOpen, let host = superview else { return }
        let popover = RecordingOptionsPopover()
        popover.onFrameRate = { [weak self] fps in self?.change { $0.framesPerSecond = fps } }
        popover.onCountdown = { [weak self] seconds in self?.change { $0.countdown = seconds } }
        popover.onToggleClicks = { [weak self] in self?.change { $0.showsClicks.toggle() } }
        popover.onToggleKeys = { [weak self] in self?.toggleKeys() }
        popover.onToggleEditor = { [weak self] in
            guard let self else { return }
            self.opensEditor.toggle()
            self.onToggleEditor?(self.opensEditor)
        }
        popover.onToggleNotes = { [weak self] in
            guard let self else { return }
            self.showsNotes.toggle()
            self.onToggleNotes?(self.showsNotes)
        }
        popover.onAllowKeystrokes = { [weak self] in self?.closeMenu(); self?.onAllowKeystrokes?() }
        popover.update(options: options, keystrokesAllowed: keystrokesAllowed, opensEditor: opensEditor, showsNotes: showsNotes, fits: fitsFrameRate)
        positionPopover(popover)
        host.addSubview(popover)
        optionsPopover = popover
        openMenuKind = .options
        optionsButton.isOn = true
        // Grows out of the options button.
        let button = popover.convert(NSPoint(x: sender.bounds.midX, y: sender.bounds.midY), from: sender)
        RecordingMotion.appear(popover, rise: 0, scale: 0.9, anchor: NSPoint(x: button.x, y: 0), duration: 0.16)
    }

    private func positionPopover(_ popover: RecordingOptionsPopover) {
        guard let host = superview else { return }
        let anchor = host.convert(optionsButton.frame, from: self)
        let size = popover.frame.size
        var origin = NSPoint(x: round(anchor.midX - size.width / 2), y: frame.maxY + 8)
        if origin.y + size.height > host.bounds.maxY - 8 { origin.y = frame.minY - 8 - size.height }
        origin.x = max(host.bounds.minX + 8, min(origin.x, host.bounds.maxX - size.width - 8))
        popover.setFrameOrigin(origin)
    }

    @objc private func showCameras(_ sender: RecordingBarButton) {
        toggleMenu(.camera, from: sender) { [weak self] in self?.makeCameraMenu() }
    }

    @objc private func showMicrophones(_ sender: RecordingBarButton) {
        toggleMenu(.microphone, from: sender) { [weak self] in self?.makeMicrophoneMenu() }
    }

    func makeCameraMenu() -> RecordingChoiceMenu {
        // A camera plugged in since launch shows up when the menu opens.
        if let listed = RecordingDevices.cachedForSettings?.cameras, !listed.isEmpty { cameras = listed } else if cameras.isEmpty { cameras = RecordingDevices.cameras() }
        let showing = options.showsCamera, current = options.cameraID
        var rows: [RecordingChoiceMenu.Row] = [
            .init(title: L("No Camera"), isChecked: !showing, identifier: "rec.menu.camera.none") { [weak self] in
                self?.closeMenu(); self?.change { $0.showsCamera = false }
            }
        ]
        let choices: [RecordingDevices.Device?] = cameras.isEmpty ? [nil] : cameras
        for device in choices {
            let isChecked = showing && (device?.id == current || (current == nil && device?.id == cameras.first?.id))
            rows.append(.init(title: device?.name ?? L("Default Camera"), isChecked: isChecked, identifier: "rec.menu.camera." + (device?.id ?? "default")) { [weak self] in
                self?.closeMenu(); self?.change { $0.showsCamera = true; $0.cameraID = device?.id }
            })
        }
        rows.append(.init(title: L("Recording Settings…"), identifier: "rec.menu.camera.settings", isFooter: true) { [weak self] in
            self?.closeMenu(); self?.onOpenSettings?()
        })
        return RecordingChoiceMenu(header: L("Camera"), rows: rows, identifier: "rec.menu.camera", minWidth: 220)
    }

    func makeMicrophoneMenu() -> RecordingChoiceMenu {
        let current = options.microphoneID
        var rows: [RecordingChoiceMenu.Row] = [
            .init(title: L("No Microphone"), isChecked: current == nil, identifier: "rec.menu.mic.none") { [weak self] in
                self?.closeMenu(); self?.change { $0.microphoneID = nil }
            }
        ]
        for device in microphones {
            rows.append(.init(title: device.name, isChecked: device.id == current, identifier: "rec.menu.mic." + device.id,
                              showsLevel: device.id == current) { [weak self] in
                self?.closeMenu(); self?.change { $0.microphoneID = device.id }
            })
        }
        rows.append(.init(title: L("Recording Settings…"), identifier: "rec.menu.mic.settings", isFooter: true) { [weak self] in
            self?.closeMenu(); self?.onOpenSettings?()
        })
        return RecordingChoiceMenu(header: L("Microphone"), rows: rows, identifier: "rec.menu.microphone", minWidth: 220)
    }

    private func toggleMenu(_ kind: MenuKind, from button: RecordingBarButton, make: () -> RecordingChoiceMenu?) {
        let wasOpen = openMenuKind == kind
        closeMenu()
        guard !wasOpen, let host = superview, let menu = make() else { return }
        // Above the button: the bar is at the bottom of the screen. Under it when there's no room above.
        let anchor = host.convert(button.frame, from: self)
        var origin = NSPoint(x: anchor.minX, y: frame.maxY + 8)
        if origin.y + menu.frame.height > host.bounds.maxY - 8 { origin.y = frame.minY - 8 - menu.frame.height }
        origin.x = max(host.bounds.minX + 8, min(origin.x, host.bounds.maxX - menu.frame.width - 8))
        menu.setFrameOrigin(origin)
        host.addSubview(menu)
        openMenu = menu
        openMenuKind = kind
        RecordingMotion.appear(menu, scale: 0.94, anchor: NSPoint(x: anchor.midX - origin.x, y: 0), duration: 0.14)
    }

    /// Opens `menu` under `anchor` (a rect in the overlay), or over it where the screen ends; closes it when it's the
    /// one open. It closes like the bar's own menus: on a click elsewhere or Esc.
    func toggle(_ kind: MenuKind, _ menu: @autoclosure () -> RecordingChoiceMenu?, under anchor: NSRect) {
        let wasOpen = openMenuKind == kind
        closeMenu()
        guard !wasOpen, let host = superview, let menu = menu() else { return }
        var origin = NSPoint(x: round(anchor.midX - menu.frame.width / 2), y: anchor.minY - 6 - menu.frame.height)
        if origin.y < host.bounds.minY + 8 { origin.y = anchor.maxY + 6 }
        origin.x = max(host.bounds.minX + 8, min(origin.x, host.bounds.maxX - menu.frame.width - 8))
        menu.setFrameOrigin(origin)
        host.addSubview(menu)
        openMenu = menu
        openMenuKind = kind
        RecordingMotion.appear(menu, scale: 0.94, anchor: NSPoint(x: anchor.midX - origin.x, y: menu.frame.height), duration: 0.14)
    }

    /// `returningFocus`: the keyboard goes back to the options button (Esc). It does whenever it was in the popover.
    func closeMenu(returningFocus: Bool = false) {
        let focusWasInPopover = optionsPopover.map { popover in popover.keyboardStops.contains { $0.contains { $0 === focusedButton } } } ?? false
        let wasPopover = optionsPopover != nil
        openMenu?.removeFromSuperview()
        openMenu = nil
        optionsPopover?.removeFromSuperview()
        optionsPopover = nil
        openMenuKind = nil
        optionsButton?.isOn = false
        if focusWasInPopover || (returningFocus && wasPopover) { focusedButton = optionsButton }
        updateFocusRing()
    }

    #if DEBUG
    func openMenuForTesting(_ kind: MenuKind) {
        switch kind {
        case .options: showOptions(optionsButton)
        case .windowSize: break
        case .camera: showCameras(cameraPill)
        case .microphone: showMicrophones(microphonePill)
        }
    }
    func pressForTesting(_ identifier: String) {
        (descendant(identifier, as: OverlayHUDButton.self) ?? openMenu?.button(identifier)
         ?? optionsPopover?.descendant(identifier, as: OverlayHUDButton.self))?.performClick(nil)
    }
    var microphoneTextForTesting: String { microphonePill.text }
    var cameraTextForTesting: String { cameraPill.text }
    #endif
}

/// The keyboard focus, drawn in the bar's style: 2 pt of white at 35 % just inside the control's corners.
final class RecordingFocusRing: NSView {
    var radius: CGFloat = 8 { didSet { if radius != oldValue { needsDisplay = true } } }
    static let color = NSColor(white: 1, alpha: 0.35)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setOverlayIdentifier("rec.focusRing")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let inner = max(0, min(radius, bounds.height / 2) - 1)
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: inner, yRadius: inner)
        ring.lineWidth = 2
        Self.color.setStroke()
        ring.stroke()
    }
}

// MARK: - Start Recording on the selection

/// The big Start Recording pill in the middle of the selection, with what is recorded and its size under it.
final class RecordingStartBadge: NSView {
    let button = RecordingBarButton(style: .start, text: L("Start Recording"), label: L("Start Recording"), identifier: "rec.overlay.start")
    /// The label, as a button that opens Resize Window when a window is picked (`offersSizes`).
    let sizeButton = RecordingSizeButton()
    private(set) var detail = ""
    private(set) var offersSizes = false
    private static let detailFont = Theme.digits(12, .medium)
    /// Room around the pill and its label for the pill's glow.
    static let margin: CGFloat = 24

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setOverlayIdentifier("rec.overlay.startBadge")
        addSubview(button)
        sizeButton.isHidden = true
        sizeButton.onHover = { [weak self] in self?.needsDisplay = true }
        addSubview(sizeButton)
        update(detail: "")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Clicks outside the pill reach the selection under it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    /// The pill and its label without the margin.
    var contentSize: NSSize { NSSize(width: bounds.width - Self.margin * 2, height: bounds.height - Self.margin * 2) }
    var detailRect: NSRect {
        let width = Self.detailWidth(detail, offersSizes)
        return NSRect(x: round(bounds.midX - width / 2), y: Self.margin, width: width, height: 24)
    }

    /// The label's chip: its text, and a chevron when it opens a menu.
    private static func detailWidth(_ detail: String, _ offersSizes: Bool) -> CGFloat {
        RecordingBarButton.width(detail, detailFont) + 20 + (offersSizes ? 14 : 0)
    }

    func update(detail: String, offersSizes: Bool = false) {
        guard detail != self.detail || offersSizes != self.offersSizes || frame.isEmpty else { return }
        self.detail = detail
        self.offersSizes = offersSizes
        let pill = button.intrinsicContentSize
        let width = max(pill.width, Self.detailWidth(detail, offersSizes)) + Self.margin * 2
        setFrameSize(NSSize(width: width, height: pill.height + 10 + 24 + Self.margin * 2))
        button.frame = NSRect(x: round((width - pill.width) / 2), y: Self.margin + 24 + 10, width: pill.width, height: pill.height)
        sizeButton.frame = detailRect
        sizeButton.isHidden = !offersSizes || detail.isEmpty
        sizeButton.setAccessibilityValue(detail)
        needsDisplay = true
    }

    func animateIn() {
        RecordingMotion.appear(self, scale: 0.92, anchor: NSPoint(x: button.frame.midX, y: button.frame.midY), duration: 0.18)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        let glow = NSShadow()
        glow.shadowColor = RecordingBarStyle.record.withAlphaComponent(0.45)
        glow.shadowBlurRadius = 22
        glow.shadowOffset = NSSize(width: 0, height: -8)
        glow.set()
        RecordingBarStyle.record.setFill()
        NSBezierPath(roundedRect: button.frame.insetBy(dx: 2, dy: 2), xRadius: button.frame.height / 2 - 2, yRadius: button.frame.height / 2 - 2).fill()
        NSGraphicsContext.restoreGraphicsState()
        guard !detail.isEmpty else { return }
        let chip = detailRect
        RecordingBarStyle.chip.setFill()
        let shape = NSBezierPath(roundedRect: chip, xRadius: 12, yRadius: 12)
        shape.fill()
        if offersSizes && sizeButton.hovering {
            RecordingBarStyle.hover.setFill()
            shape.fill()
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.detailFont, .foregroundColor: NSColor(white: 1, alpha: 0.92)]
        let size = (detail as NSString).size(withAttributes: attributes)
        let textX = round(chip.midX - size.width / 2 - (offersSizes ? 7 : 0))
        (detail as NSString).draw(at: NSPoint(x: textX, y: round(chip.midY - size.height / 2)), withAttributes: attributes)
        guard offersSizes, let chevron = NSImage.symbol("chevron.down", size: 8, weight: .bold)?.tinted(NSColor(white: 1, alpha: 0.7)) else { return }
        chevron.draw(in: NSRect(x: round(textX + size.width + 5), y: round(chip.midY - chevron.size.height / 2),
                                width: chevron.size.width, height: chevron.size.height))
    }
}

/// The label under Start Recording as a button: it draws nothing itself (the badge draws the chip, lighter while
/// the pointer is on it) and opens Resize Window.
final class RecordingSizeButton: NSButton {
    var onHover: (() -> Void)?
    private(set) var hovering = false { didSet { if hovering != oldValue { onHover?() } } }

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        isTransparent = true
        setButtonType(.momentaryPushIn)
        setOverlayIdentifier("rec.overlay.windowSize")
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(L("Resize Window"))
        toolTip = L("Resize Window")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewDidHide() { super.viewDidHide(); hovering = false }
}

/// The size of the area being dragged, at its corner.
final class RecordingSizeChip: NSView {
    var text = "" { didSet { if text != oldValue { resize(); needsDisplay = true } } }
    private static let attributes: [NSAttributedString.Key: Any] = [.font: Theme.digits(12, .medium), .foregroundColor: Theme.hudText]

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 16, height: 24))
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func resize() { setFrameSize(NSSize(width: ceil((text as NSString).size(withAttributes: Self.attributes).width) + 16, height: 24)) }

    override func draw(_ dirtyRect: NSRect) {
        RecordingBarStyle.chip.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        let size = (text as NSString).size(withAttributes: Self.attributes)
        (text as NSString).draw(at: NSPoint(x: 8, y: round((bounds.height - size.height) / 2)), withAttributes: Self.attributes)
    }
}

// MARK: - Selection frame

/// The dimmed screen around the selection (or the window under the pointer), its red ring and its handles, and a
/// lighter outline on a window a click would pick instead. Core Animation shape layers: a new target morphs into
/// place, and hover or drag updates redraw nothing.
final class RecordingSelectionFrame: NSView {
    struct Shape: Equatable {
        var rect: NSRect
        var radius: CGFloat
        var handles: Bool
    }

    private(set) var shape: Shape?
    /// A window a click picks while something else is chosen (the last recording's area or display): outlined, with
    /// the dimming left as it is.
    var hover: NSRect? { didSet { if hover != oldValue { applyHover() } } }
    static let duration: CFTimeInterval = 0.18
    static let dimColor = NSColor(white: 0, alpha: 0.42)
    static let hoverColor = RecordingBarStyle.ring.withAlphaComponent(0.7)
    let dim = CAShapeLayer(), halo = CAShapeLayer(), ring = CAShapeLayer(), handleDots = CAShapeLayer(), hoverRing = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        dim.fillRule = .evenOdd
        dim.fillColor = Self.dimColor.cgColor
        halo.fillColor = nil
        halo.strokeColor = RecordingBarStyle.ring.withAlphaComponent(0.25).cgColor
        halo.lineWidth = 4
        ring.fillColor = nil
        ring.strokeColor = RecordingBarStyle.ring.cgColor
        ring.lineWidth = 2
        handleDots.fillColor = NSColor.white.cgColor
        handleDots.strokeColor = RecordingBarStyle.ring.cgColor
        handleDots.lineWidth = 1.5
        hoverRing.fillColor = nil
        hoverRing.strokeColor = Self.hoverColor.cgColor
        hoverRing.lineWidth = 2
        hoverRing.lineDashPattern = [6, 4]
        let none: [String: CAAction] = ["path": NSNull(), "opacity": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        for sublayer in [dim, hoverRing, halo, ring, handleDots] {
            sublayer.actions = none
            layer?.addSublayer(sublayer)
        }
        applyShape(animated: false, from: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // The live frame is the shape layers; `draw(_:)` paints the same frame for snapshots of the view.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyShape(animated: false, from: shape)
        applyHover()
    }

    /// Shape layers rasterize at their own scale, 1 unless set: sharp on a Retina display, and on the next one.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sublayer in [dim, hoverRing, halo, ring, handleDots] { sublayer.contentsScale = scale }
        CATransaction.commit()
    }

    func set(_ next: Shape?, animated: Bool) {
        guard next != shape else { return }
        let previous = shape
        shape = next
        applyShape(animated: animated, from: previous)
    }

    private struct Paths { var dim: CGPath; var halo: CGPath?; var ring: CGPath?; var handles: CGPath? }

    private func paths(for shape: Shape?, hole: NSRect) -> Paths {
        let dim = CGMutablePath()
        dim.move(to: bounds.origin)
        dim.addLine(to: NSPoint(x: bounds.maxX, y: bounds.minY))
        dim.addLine(to: NSPoint(x: bounds.maxX, y: bounds.maxY))
        dim.addLine(to: NSPoint(x: bounds.minX, y: bounds.maxY))
        dim.closeSubpath()
        Self.addRounded(hole, radius: shape?.radius ?? 0, to: dim)
        guard let shape else { return Paths(dim: dim) }
        let ring = CGMutablePath(), halo = CGMutablePath()
        Self.addRounded(shape.rect.insetBy(dx: 1, dy: 1), radius: max(0, shape.radius - 1), to: ring)
        Self.addRounded(shape.rect.insetBy(dx: -2, dy: -2), radius: shape.radius > 0 ? shape.radius + 2 : 0, to: halo)
        var handles: CGMutablePath?
        if shape.handles {
            let dots = CGMutablePath()
            for point in Self.handlePoints(shape.rect) { dots.addEllipse(in: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)) }
            handles = dots
        }
        return Paths(dim: dim, halo: halo, ring: ring, handles: handles)
    }

    /// Bottom left, bottom, bottom right, right, top right, top, top left, left.
    static func handlePoints(_ rect: NSRect) -> [NSPoint] {
        [NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: rect.midX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.midY),
         NSPoint(x: rect.maxX, y: rect.maxY), NSPoint(x: rect.midX, y: rect.maxY), NSPoint(x: rect.minX, y: rect.maxY), NSPoint(x: rect.minX, y: rect.midY)]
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

    private func collapsed(_ rect: NSRect?) -> NSRect {
        let center = rect.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSPoint(x: bounds.midX, y: bounds.midY)
        return NSRect(origin: center, size: .zero)
    }

    private func applyShape(animated: Bool, from previous: Shape?) {
        // Without a target the hole closes to a point where the last one was, or opens from the new one's center.
        let next = paths(for: shape, hole: shape?.rect ?? collapsed(previous?.rect))
        let morph = animated && !RecordingMotion.reduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sublayer in [dim, halo, ring, handleDots] { sublayer.frame = bounds }
        let opening = previous == nil ? paths(for: shape, hole: collapsed(shape?.rect)).dim : nil
        let steps: [(CAShapeLayer, CGPath?, Bool, CGPath?)] = [
            (dim, next.dim, true, opening),
            (halo, next.halo, previous != nil, nil),
            (ring, next.ring, previous != nil, nil),
            (handleDots, next.handles, previous?.handles == true && shape?.handles == true, nil),
        ]
        for (sublayer, path, canMorph, start) in steps {
            if morph, canMorph, let path, let from = start ?? sublayer.presentation()?.path ?? sublayer.path {
                let animation = CABasicAnimation(keyPath: "path")
                animation.fromValue = from
                animation.toValue = path
                animation.duration = Self.duration
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                sublayer.add(animation, forKey: "rec.morph")
            } else {
                sublayer.removeAnimation(forKey: "rec.morph")
            }
            sublayer.path = path
        }
        CATransaction.commit()
        if animated && previous == nil && shape != nil {
            for sublayer in [halo, ring] {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = 0.12
                sublayer.add(fade, forKey: "rec.fade")
            }
        } else if animated && RecordingMotion.reduceMotion {
            RecordingMotion.crossFade(self)
        }
    }

    var isMorphing: Bool { dim.animation(forKey: "rec.morph") != nil }

    private var hoverPath: CGPath? {
        guard let hover else { return nil }
        let path = CGMutablePath()
        Self.addRounded(hover.insetBy(dx: 1, dy: 1), radius: 11, to: path)
        return path
    }

    /// At once: it follows the pointer.
    private func applyHover() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverRing.frame = bounds
        hoverRing.path = hoverPath
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let current = paths(for: shape, hole: shape?.rect ?? collapsed(nil))
        context.addPath(current.dim)
        context.setFillColor(Self.dimColor.cgColor)
        context.fillPath(using: .evenOdd)
        if let hoverPath {
            context.saveGState()
            context.addPath(hoverPath)
            context.setStrokeColor(Self.hoverColor.cgColor)
            context.setLineWidth(hoverRing.lineWidth)
            context.setLineDash(phase: 0, lengths: [6, 4])
            context.strokePath()
            context.restoreGState()
        }
        for (path, layer) in [(current.halo, halo), (current.ring, ring)] {
            guard let path, let color = layer.strokeColor else { continue }
            context.addPath(path)
            context.setStrokeColor(color)
            context.setLineWidth(layer.lineWidth)
            context.strokePath()
        }
        if let handles = current.handles {
            context.addPath(handles)
            context.setFillColor(NSColor.white.cgColor)
            context.setStrokeColor(RecordingBarStyle.ring.cgColor)
            context.setLineWidth(1.5)
            context.drawPath(using: .fillStroke)
        }
    }
}
