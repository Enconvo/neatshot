import Cocoa

// MARK: - Layout helpers

extension NSView {
    /// Pins the view to its superview's edges.
    func pinEdges(to other: NSView, insets: NSEdgeInsets = NSEdgeInsets()) {
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: other.leadingAnchor, constant: insets.left),
            trailingAnchor.constraint(equalTo: other.trailingAnchor, constant: -insets.right),
            topAnchor.constraint(equalTo: other.topAnchor, constant: insets.top),
            bottomAnchor.constraint(equalTo: other.bottomAnchor, constant: -insets.bottom)
        ])
    }

    func size(width: CGFloat? = nil, height: CGFloat? = nil) {
        translatesAutoresizingMaskIntoConstraints = false
        if let width { widthAnchor.constraint(equalToConstant: width).isActive = true }
        if let height { heightAnchor.constraint(equalToConstant: height).isActive = true }
    }

    /// All descendants, depth first.
    var allSubviews: [NSView] { subviews.flatMap { [$0] + $0.allSubviews } }

    /// Finds a descendant by its accessibility / UI identifier.
    func descendant<T: NSView>(_ identifier: String, as type: T.Type = T.self) -> T? {
        allSubviews.first { $0.identifier?.rawValue == identifier } as? T
    }
}

extension NSStackView {
    static func vertical(_ views: [NSView], spacing: CGFloat = 8, alignment: NSLayoutConstraint.Attribute = .leading) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.spacing = spacing; stack.alignment = alignment
        return stack
    }

    static func horizontal(_ views: [NSView], spacing: CGFloat = 8, alignment: NSLayoutConstraint.Attribute = .centerY) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal; stack.spacing = spacing; stack.alignment = alignment
        return stack
    }
}

extension NSLayoutConstraint {
    /// The constraint at this priority, e.g. 999 for a cell's inner edges: a cell laid out by frame starts at zero size,
    /// where required edges can't all hold and AppKit would break constraints (or loop) until it gets its real frame.
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}

/// A flexible gap for stack views.
final class Spacer: NSView {
    init(minWidth: CGFloat = 0, minHeight: CGFloat = 0) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.init(1), for: .horizontal)
        setContentHuggingPriority(.init(1), for: .vertical)
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
        setContentCompressionResistancePriority(.init(1), for: .vertical)
        if minWidth > 0 { widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth).isActive = true }
        if minHeight > 0 { heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight).isActive = true }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

func makeLabel(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = Theme.text,
               lines: Int = 1, selectable: Bool = false) -> NSTextField {
    let label = lines == 1 ? NSTextField(labelWithString: text) : NSTextField(wrappingLabelWithString: text)
    label.font = Theme.font(size, weight)
    label.textColor = color
    label.maximumNumberOfLines = lines
    label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    label.isSelectable = selectable
    if lines == 1 { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
    return label
}

func makeSeparator() -> NSBox {
    let box = NSBox(); box.boxType = .separator
    return box
}

// MARK: - Buttons

/// Text button in the NeatShot styles. Drawn in code so the primary fill is the brand blue
/// whatever the system accent color, which the system bezel cannot do.
final class ENButton: NSButton {
    /// `info`: a blue fill with white text, for actions on detected content such as opening a QR code's link.
    /// `record`: the red fill of recording actions. `outline`: a border on the main window's surfaces, no fill.
    /// `tinted`: brand text on the brand tint, for a card's main action; `dangerText`: danger text alone, for a card's Close.
    enum Style { case primary, secondary, danger, dangerFilled, info, record, outline, tinted, dangerText, hud, hudPrimary, hudOutline, link }
    enum Size { case small, regular, large }

    var style: Style { didSet { needsDisplay = true } }
    var buttonSize: Size { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var symbolName: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// Shown dimmed after the title, e.g. "Enter".
    var shortcutHint: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(_ title: String, style: Style = .secondary, size: Size = .regular, symbol: String? = nil,
         target: AnyObject? = nil, action: Selector? = nil) {
        self.style = style; self.buttonSize = size; self.symbolName = symbol
        super.init(frame: .zero)
        self.title = title
        self.target = target; self.action = action
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryPushIn)
        focusRingType = .default
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var height: CGFloat { switch buttonSize { case .small: 26; case .regular: 30; case .large: 36 } }
    private var fontSize: CGFloat { switch buttonSize { case .small: 12; case .regular: 13; case .large: 14 } }
    private var horizontalPadding: CGFloat { style == .link ? 2 : (buttonSize == .small ? 10 : 14) }
    private var titleFont: NSFont {
        Theme.font(fontSize, [.primary, .hudPrimary, .dangerFilled, .info, .record, .tinted].contains(style) ? .semibold : .regular)
    }

    // A danger border in the tint color hardly shows on a white card; the blue keeps white text at 4.5:1 or more.
    private static let dangerBorder = NSColor.dynamic(light: NSColor(hex: 0xA61F1F, alpha: 0.45), dark: NSColor(hex: 0xF28B8B, alpha: 0.45))
    private static let infoFill = NSColor.dynamic(light: NSColor(hex: 0x1D4E9E), dark: NSColor(hex: 0x2B62C4))
    private static let infoHover = NSColor.dynamic(light: NSColor(hex: 0x245CB5), dark: NSColor(hex: 0x3570D6))
    private static let infoPressed = NSColor.dynamic(light: NSColor(hex: 0x173F80), dark: NSColor(hex: 0x2354AB))

    /// The title is drawn centered, so .firstBaseline stacks line it up with neighbouring labels.
    override var firstBaselineOffsetFromTop: CGFloat {
        let lineHeight = ((title.isEmpty ? " " : title) as NSString).size(withAttributes: [.font: titleFont]).height
        return (height - lineHeight) / 2 + titleFont.ascender
    }
    override var lastBaselineOffsetFromBottom: CGFloat { height - firstBaselineOffsetFromTop }

    private var symbolImage: NSImage? {
        guard let symbolName else { return nil }
        return NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: fontSize - 1, weight: .semibold))
    }

    override var intrinsicContentSize: NSSize {
        var width = (title as NSString).size(withAttributes: [.font: titleFont]).width
        if let symbol = symbolImage { width += symbol.size.width + (title.isEmpty ? 0 : 6) }
        if let shortcutHint { width += 6 + (shortcutHint as NSString).size(withAttributes: [.font: Theme.font(fontSize - 1)]).width }
        return NSSize(width: ceil(width + horizontalPadding * 2), height: height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    private var colors: (fill: NSColor?, border: NSColor?, text: NSColor) {
        let pressed = isHighlighted, hover = hovering && isEnabled
        switch style {
        case .primary, .hudPrimary:
            return (pressed ? Theme.brandPressed : (hover ? Theme.brandHover : Theme.brand), nil, Theme.onBrand)
        case .secondary:
            return (pressed ? Theme.fill : (hover ? Theme.cardHover : Theme.card), Theme.strongLine, Theme.text)
        case .danger:
            return (pressed ? Theme.dangerTint : (hover ? Theme.dangerTint.withAlphaComponent(0.6) : Theme.card), Self.dangerBorder, Theme.dangerText)
        case .dangerFilled:
            return (pressed ? NSColor(hex: 0xA52020) : Theme.dangerFill, nil, .white)
        case .info:
            return (pressed ? Self.infoPressed : (hover ? Self.infoHover : Self.infoFill), nil, .white)
        case .record:
            return (pressed ? NSColor(hex: 0xB3262B) : (hover ? NSColor(hex: 0xC92B31) : Theme.recordFill), nil, .white)
        case .outline:
            return (pressed ? Theme.keyFill : (hover ? Theme.surfaceHover : nil), Theme.surfaceLine, Theme.text)
        case .tinted:
            return (pressed || hover ? Theme.brandTint.blended(withFraction: pressed ? 0.12 : 0.06, of: Theme.brandText) ?? Theme.brandTint : Theme.brandTint,
                    nil, Theme.brandText)
        case .dangerText:
            return (pressed ? Theme.dangerTint : (hover ? Theme.dangerTint.withAlphaComponent(0.6) : nil), nil, Theme.dangerText)
        case .hud:
            return (pressed ? Theme.hudSelected : (hover ? Theme.hudSelected : Theme.hudHover), nil, Theme.hudText)
        case .hudOutline:
            return (pressed || hover ? Theme.hudHover : nil, NSColor(white: 1, alpha: 0.22), Theme.hudText)
        case .link:
            return (nil, nil, pressed ? Theme.brandText.withAlphaComponent(0.7) : Theme.brandText)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let colors = colors
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = min(Theme.radius, rect.height / 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        if let fill = colors.fill { fill.setFill(); path.fill() }
        if let border = colors.border { border.setStroke(); path.lineWidth = 1; path.stroke() }
        let alpha: CGFloat = isEnabled ? 1 : 0.4
        let textColor = colors.text.withAlphaComponent(colors.text.alphaComponent * alpha)
        let attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: textColor]
        let titleSize = (title as NSString).size(withAttributes: attributes)
        let hintAttributes: [NSAttributedString.Key: Any] = [.font: Theme.font(fontSize - 1), .foregroundColor: textColor.withAlphaComponent(textColor.alphaComponent * 0.65)]
        let hintSize = shortcutHint.map { ($0 as NSString).size(withAttributes: hintAttributes) } ?? .zero
        let symbol = symbolImage
        var contentWidth = titleSize.width + (shortcutHint == nil ? 0 : hintSize.width + 6)
        if let symbol { contentWidth += symbol.size.width + (title.isEmpty ? 0 : 6) }
        var x = style == .link ? horizontalPadding : (bounds.width - contentWidth) / 2
        if let symbol {
            let tinted = symbol.tinted(textColor)
            tinted.draw(in: NSRect(x: x, y: (bounds.height - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height))
            x += symbol.size.width + 6
        }
        (title as NSString).draw(at: NSPoint(x: x, y: (bounds.height - titleSize.height) / 2), withAttributes: attributes)
        if let shortcutHint {
            (shortcutHint as NSString).draw(at: NSPoint(x: x + titleSize.width + 6, y: (bounds.height - hintSize.height) / 2), withAttributes: hintAttributes)
        }
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        let radius = min(Theme.radius, bounds.height / 2)
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

/// Icon-only button. Always has a tooltip and an accessibility label.
final class SymbolButton: NSButton {
    enum Style { case hud, toolbar, plain }
    var style: Style { didSet { needsDisplay = true } }
    var isSelectedState = false {
        didSet {
            guard isSelectedState != oldValue else { return }
            if animatesStates { RecordingMotion.crossFade(self, duration: 0.16) }
            needsDisplay = true
            setAccessibilityValue(isSelectedState ? L("Selected") : nil)
        }
    }
    var tint: NSColor? { didSet { needsDisplay = true } }
    var symbolName: String { didSet { needsDisplay = true } }
    var pointSize: CGFloat = 14 { didSet { needsDisplay = true } }
    /// Opt-in motion like the recording bar's buttons: hover and selection cross-fade on this button's own layer,
    /// and a press scales it to 0.96 (not with Reduce Motion).
    var animatesStates = false {
        didSet {
            guard animatesStates else { return }
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
        }
    }
    private var hovering = false
    private var tracking: NSTrackingArea?
    private let side: CGFloat

    init(symbol: String, label: String, style: Style = .toolbar, side: CGFloat = 30, target: AnyObject? = nil, action: Selector? = nil) {
        self.symbolName = symbol; self.style = style; self.side = side
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        self.target = target; self.action = action
        title = ""; isBordered = false; bezelStyle = .regularSquare
        toolTip = label; setAccessibilityLabel(label)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool { didSet { if isEnabled != oldValue { needsDisplay = true } } }
    override var isHighlighted: Bool { didSet { if isHighlighted != oldValue { needsDisplay = true } } }
    override var intrinsicContentSize: NSSize { NSSize(width: side, height: side) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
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
        if animatesStates { RecordingMotion.crossFade(self, duration: value ? 0.12 : 0.18) }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard animatesStates, isEnabled else { return super.mouseDown(with: event) }
        animatePressScale(self, pressed: true)
        // Tracks the press until the mouse goes up, and sends the action.
        super.mouseDown(with: event)
        animatePressScale(self, pressed: false)
    }

    #if DEBUG
    var isHoveringForTesting: Bool { hovering }
    func setHoveringForTesting(_ value: Bool) { setHovering(value) }
    #endif

    override func draw(_ dirtyRect: NSRect) {
        let hud = style == .hud
        var fill: NSColor?
        if isSelectedState { fill = hud ? Theme.hudSelected : Theme.brandTint }
        else if isHighlighted { fill = hud ? Theme.hudSelected : Theme.fill }
        else if hovering && isEnabled { fill = hud ? Theme.hudHover : Theme.cardHover }
        if let fill {
            fill.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: Theme.radiusSmall, yRadius: Theme.radiusSmall).fill()
        }
        var color = tint ?? (hud ? Theme.hudText : Theme.secondaryText)
        if isSelectedState { color = hud ? Theme.hudBrand : Theme.brandText }
        if !isEnabled { color = color.withAlphaComponent(0.35) }
        guard let image = NSImage.systemSymbol(symbolName)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .medium)) else { return }
        let size = image.size
        image.tinted(color).draw(in: NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: Theme.radiusSmall, yRadius: Theme.radiusSmall).fill()
    }
}

extension NSImage {
    /// A copy of a template-like image filled with one color.
    func tinted(_ color: NSColor) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = false
        return image
    }

    static func symbol(_ name: String, size: CGFloat = 14, weight: NSFont.Weight = .medium, label: String? = nil) -> NSImage? {
        systemSymbol(name, label: label)?.withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    /// An SF Symbol by name. macOS draws `textformat` as a word in some languages (格式 in Chinese); it stays "Aa" here.
    static func systemSymbol(_ name: String, label: String? = nil) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: label)
        return name == "textformat" ? image?.withLocale(Locale(identifier: "en")) : image
    }

    var cgImageValue: CGImage? {
        var rect = NSRect(origin: .zero, size: size)
        return cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}

// MARK: - Surfaces

/// A rounded surface whose fill and border follow the current appearance.
class CardView: NSView {
    var fillColor: NSColor? = Theme.card { didSet { needsDisplay = true } }
    var borderColor: NSColor? = Theme.line { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = Theme.radiusLarge { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = 1 { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
    }
    convenience init(fill: NSColor? = Theme.card, border: NSColor? = Theme.line, radius: CGFloat = Theme.radiusLarge) {
        self.init(frame: .zero)
        fillColor = fill; borderColor = border; cornerRadius = radius
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = cornerRadius
        layer?.backgroundColor = fillColor?.cgColor
        layer?.borderColor = borderColor?.cgColor
        layer?.borderWidth = borderColor == nil ? 0 : borderWidth
    }
}

/// The always-dark rounded surface of HUD panels.
final class HUDView: NSView {
    var cornerRadius: CGFloat = Theme.hudRadius { didSet { layer?.cornerRadius = cornerRadius } }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        layer?.backgroundColor = Theme.hudBackground.cgColor
        layer?.cornerRadius = cornerRadius
        layer?.borderColor = Theme.hudBorder.cgColor
        layer?.borderWidth = 1
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Borderless floating panel for HUDs. It does not activate NeatShot, so the
/// user's current app keeps focus.
class HUDPanel: NSPanel {
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    init(size: NSSize = NSSize(width: 320, height: 120), level: NSWindow.Level = .floating) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        isOpaque = false; backgroundColor = .clear; hasShadow = true
        hidesOnDeactivate = false; isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovableByWindowBackground = false
        appearance = NSAppearance(named: .darkAqua)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // The system's fade as the panel comes and goes is non-essential motion.
    override func orderFrontRegardless() {
        animationBehavior = Motion.isReduced ? .none : .utilityWindow
        super.orderFrontRegardless()
    }
}

// MARK: - Small views

/// Rounded status label: 现有 · 新增 · 已复制 …
final class Chip: NSTextField {
    enum Kind { case neutral, info, warning, success, danger, hud, hudSuccess, hudWarning }
    init(_ text: String, kind: Kind = .neutral, size: CGFloat = 11) {
        super.init(frame: .zero)
        stringValue = text
        isEditable = false; isSelectable = false; isBordered = false; drawsBackground = false
        font = Theme.font(size, .semibold)
        alignment = .center
        cell = ChipCell(textCell: text)
        (cell as? ChipCell)?.kind = kind
        font = Theme.font(size, .semibold)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    var kind: Kind {
        get { (cell as? ChipCell)?.kind ?? .neutral }
        set { (cell as? ChipCell)?.kind = newValue; needsDisplay = true }
    }
    // A text field's alignment rect is inset from its frame, but the pill fills the whole frame: without this,
    // stack spacing between chips shrank to 2 pt and a trailing chip stuck out past the views it lines up with.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override var intrinsicContentSize: NSSize {
        let size = (stringValue as NSString).size(withAttributes: [.font: font ?? Theme.font(11)])
        return NSSize(width: ceil(size.width) + 18, height: ceil(size.height) + 6)
    }
}

private final class ChipCell: NSTextFieldCell {
    var kind: Chip.Kind = .neutral
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let (fill, text): (NSColor, NSColor) = {
            switch kind {
            case .neutral: return (Theme.fill, Theme.secondaryText)
            case .info: return (Theme.infoTint, Theme.infoText)
            case .warning: return (Theme.warningTint, Theme.warningText)
            case .success: return (Theme.successTint, Theme.successText)
            case .danger: return (Theme.dangerTint, Theme.dangerText)
            case .hud: return (Theme.hudHover, Theme.hudSecondaryText)
            case .hudSuccess: return (NSColor(hex: 0x23382B), Theme.hudSuccessText)
            case .hudWarning: return (Theme.hudWarningTint, Theme.hudWarningText)
            }
        }()
        fill.setFill()
        NSBezierPath(roundedRect: cellFrame, xRadius: 5, yRadius: 5).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? Theme.font(11, .semibold), .foregroundColor: text]
        let size = (stringValue as NSString).size(withAttributes: attributes)
        (stringValue as NSString).draw(at: NSPoint(x: cellFrame.midX - size.width / 2, y: cellFrame.midY - size.height / 2), withAttributes: attributes)
    }
}

/// Shows a shortcut such as ⌥Z in a key-cap.
final class KeyCapView: NSView {
    /// `window`: on window surfaces; `hud`: on dark HUDs; `onBrand`: on a brand-filled card.
    enum Style { case window, hud, onBrand }
    var text: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true; setAccessibilityLabel(text) } }
    var style: Style { didSet { needsDisplay = true } }
    /// `large`: the 12 pt semibold key of the Home capture cards; otherwise 11.5 pt.
    var large: Bool { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var onHUD: Bool { style == .hud }
    init(_ text: String, style: Style = .window, large: Bool = false) {
        self.text = text; self.style = style; self.large = large
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(true); setAccessibilityRole(.staticText); setAccessibilityLabel(text)
    }
    convenience init(_ text: String, onHUD: Bool) { self.init(text, style: onHUD ? .hud : .window) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private var attributes: [NSAttributedString.Key: Any] {
        let color: NSColor
        switch style {
        case .window: color = Theme.mutedText
        case .hud: color = Theme.hudSecondaryText
        case .onBrand: color = Theme.onBrand
        }
        return [.font: large ? Theme.font(12, .semibold) : Theme.font(11.5, .medium), .foregroundColor: color]
    }
    override var intrinsicContentSize: NSSize {
        let size = (text as NSString).size(withAttributes: attributes)
        return NSSize(width: max(22, ceil(size.width) + (large ? 16 : 14)), height: large ? 22 : 20)
    }
    override func draw(_ dirtyRect: NSRect) {
        switch style {
        case .window: Theme.keyFill.setFill()
        case .hud: Theme.hudHover.setFill()
        // The design's 20 % white pill leaves white text at 3.7:1; the pressed blue keeps it at 7.4:1.
        case .onBrand: Theme.brandPressed.setFill()
        }
        let radius: CGFloat = large ? 6 : 5
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}

/// An SF Symbol on a rounded tile: the icon of a list row, a card or an empty state.
final class IconTile: NSView {
    var fill: NSColor { didSet { needsDisplay = true } }
    var tint: NSColor { didSet { icon.contentTintColor = tint } }
    var radius: CGFloat { didSet { needsDisplay = true } }
    var symbol: String { didSet { icon.image = NSImage.symbol(symbol, size: symbolSize) } }
    private let symbolSize: CGFloat
    private let icon = NSImageView()

    init(symbol: String, side: CGFloat = 32, radius: CGFloat = 9, symbolSize: CGFloat = 16,
         fill: NSColor = Theme.tileFill, tint: NSColor = Theme.mutedText) {
        self.symbol = symbol; self.symbolSize = symbolSize; self.fill = fill; self.tint = tint; self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        size(width: side, height: side)
        icon.image = NSImage.symbol(symbol, size: symbolSize)
        icon.contentTintColor = tint
        addSubview(icon)
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([icon.centerXAnchor.constraint(equalTo: centerXAnchor), icon.centerYAnchor.constraint(equalTo: centerYAnchor)])
        // Decoration: the row or card it sits in carries the words.
        setAccessibilityElement(false)
        icon.setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = radius
        layer?.backgroundColor = fill.cgColor
    }
}

/// A search field on a rounded surface, as in the main window design: a magnifier, the field, and a blue
/// ring while it has focus (the field's own ring would sit inside the box).
final class SearchBox: NSView {
    let field = FocusReportingSearchField()
    private var focused = false { didSet { needsDisplay = true } }
    private let radius: CGFloat
    /// Wide enough to show the whole placeholder (magnifier, text, the clear button's room and the key).
    private(set) var preferredWidth: CGFloat = 0

    /// `height` 36 for page headers, 42 for History's full-width search. `shortcut` ("⌘F") shows at the end,
    /// for fields that Edit ▸ Find… moves to.
    init(placeholder: String, height: CGFloat = 36, fontSize: CGFloat = 13, shortcut: String? = nil) {
        radius = height >= 40 ? 11 : 9
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: height).isActive = true
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Theme.font(fontSize)
        field.placeholderString = placeholder
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: Theme.font(fontSize), .foregroundColor: Theme.mutedText])
        field.translatesAutoresizingMaskIntoConstraints = false
        field.setAccessibilityLabel(placeholder)
        // The whole text, should a narrow box shorten the placeholder.
        field.toolTip = placeholder
        field.onFocus = { [weak self] in self?.focused = $0 }
        // Without its bezel the field would draw its magnifier over the text; the box draws its own.
        (field.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        let magnifier = NSImageView(image: NSImage.symbol("magnifyingglass", size: fontSize + 1) ?? NSImage())
        magnifier.contentTintColor = Theme.mutedText
        magnifier.setAccessibilityElement(false)
        magnifier.translatesAutoresizingMaskIntoConstraints = false
        addSubview(magnifier)
        addSubview(field)
        NSLayoutConstraint.activate([
            magnifier.leadingAnchor.constraint(equalTo: leadingAnchor, constant: height >= 40 ? 14 : 10),
            magnifier.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.leadingAnchor.constraint(equalTo: magnifier.trailingAnchor, constant: 6),
            field.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        if let shortcut {
            let key = KeyCapView(shortcut)
            // The field's label already says what it is; the key is a hint for sighted users.
            key.setAccessibilityElement(false)
            addSubview(key)
            NSLayoutConstraint.activate([
                key.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 6),
                key.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                key.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        } else {
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6).isActive = true
        }
        let keyWidth = subviews.compactMap { $0 as? KeyCapView }.first.map { $0.intrinsicContentSize.width + 6 + 10 } ?? 6
        preferredWidth = ceil((height >= 40 ? 14 : 10) + magnifier.intrinsicContentSize.width + 6
                              + (placeholder as NSString).size(withAttributes: [.font: Theme.font(fontSize)]).width + 28 + keyWidth)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = radius
        layer?.backgroundColor = Theme.surface.cgColor
        layer?.borderColor = (focused ? Theme.brandMark : Theme.surfaceLine).cgColor
        layer?.borderWidth = focused ? 2 : 1
    }
    /// A click anywhere in the box starts typing.
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }
}

/// A search field that says when it gains and loses keyboard focus.
final class FocusReportingSearchField: NSSearchField {
    var onFocus: ((Bool) -> Void)?
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?(true) }
        return accepted
    }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocus?(false)
    }
}

/// Image drawn aspect-fill inside rounded corners (grid thumbnails).
final class ThumbnailView: NSView {
    var image: NSImage? { didSet { layer?.contents = image; setAccessibilityLabel(accessibilityText) } }
    var accessibilityText: String? { didSet { setAccessibilityLabel(accessibilityText) } }
    var fitsInside = false { didSet { layer?.contentsGravity = fitsInside ? .resizeAspect : .resizeAspectFill } }
    var showsBorder = true { didSet { needsDisplay = true } }
    init(radius: CGFloat = Theme.radius) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.masksToBounds = true
        layer?.contentsGravity = .resizeAspectFill
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true); setAccessibilityRole(.image)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.fill.cgColor
        layer?.borderColor = Theme.line.cgColor
        layer?.borderWidth = showsBorder ? 1 : 0
    }
}

/// Icon, title, message and an optional action, for empty lists and blank states.
/// `framed`: the main window design's empty page, a dashed rounded frame filling the view with a brand-tinted
/// 64 pt icon, an 18 pt title and a 36 pt button; otherwise the plain, smaller look.
final class EmptyStateView: NSView {
    let framed: Bool
    /// The action button, when there is one.
    private(set) var actionButton: ENButton?
    private var messageLabel: NSTextField?
    private var messageWidth: CGFloat = 320

    init(symbol: String, title: String, message: String, actionTitle: String? = nil, target: AnyObject? = nil, action: Selector? = nil,
         framed: Bool = false) {
        self.framed = framed
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let icon = framed ? IconTile(symbol: symbol, side: 64, radius: 18, symbolSize: 28, fill: Theme.brandTint, tint: Theme.brandText)
            : IconTile(symbol: symbol, side: 48, radius: 12, symbolSize: 22, fill: Theme.fill, tint: Theme.secondaryText)
        let titleLabel = makeLabel(title, size: framed ? 18 : 14, weight: framed ? .semibold : .bold)
        let messageLabel = makeLabel(message, size: framed ? 13.5 : 12, color: framed ? Theme.mutedText : Theme.secondaryText, lines: 4)
        messageLabel.alignment = .center
        messageWidth = framed ? 390 : 320
        messageLabel.preferredMaxLayoutWidth = messageWidth
        self.messageLabel = messageLabel
        var views: [NSView] = [icon, titleLabel, messageLabel]
        if let actionTitle {
            let button = ENButton(actionTitle, style: .primary, size: framed ? .large : .regular, target: target, action: action)
            actionButton = button
            views.append(button)
        }
        let stack = NSStackView.vertical(views, spacing: framed ? 14 : 10, alignment: .centerX)
        if framed { stack.setCustomSpacing(8, after: titleLabel) }
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 16)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// In a narrow page the message wraps to the width it really has, so its height covers every line.
    override func layout() {
        let width = max(1, min(messageWidth, bounds.width - 32))
        if let messageLabel, abs(messageLabel.preferredMaxLayoutWidth - width) > 0.5 {
            messageLabel.preferredMaxLayoutWidth = width
            messageLabel.invalidateIntrinsicContentSize()
        }
        super.layout()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard framed else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 16, yRadius: 16)
        path.lineWidth = 1.5
        path.setLineDash([6, 4], count: 2, phase: 0)
        Theme.surfaceLine.setStroke()
        path.stroke()
    }
}

/// A thin determinate bar (auto-hide countdowns, size limits).
final class ProgressLine: NSView {
    /// While draining (`drain`), only the value: the bar on screen is animated by Core Animation.
    var fraction: CGFloat = 0 { didSet { if drainBar == nil { needsDisplay = true } } }
    var trackColor: NSColor = Theme.hudSelected
    var barColor: NSColor = Theme.brandMark
    /// The bar while draining: drawn once, then shrunk by the render server, so the app isn't woken each frame.
    private var drainBar: Bar?
    /// For work that can't say how far it has got: a part of the bar sweeps from end to end, or with Reduce Motion
    /// the whole bar pulses. Animated by the render server, like draining; `fraction` shows again once it's off.
    var isIndeterminate = false { didSet { if isIndeterminate != oldValue { placeSweep() } } }
    private var sweepBar: Bar?
    /// The width the sweep was made for.
    private var sweptWidth: CGFloat = 0

    private final class Bar: NSView {
        let color: NSColor
        init(frame: NSRect, color: NSColor) { self.color = color; super.init(frame: frame) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func draw(_ dirtyRect: NSRect) {
            color.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }
    }

    /// Empties the bar from `fraction` over `duration` seconds. Ends with `stopDraining`.
    func drain(over duration: TimeInterval) {
        stopDraining()
        let width = bounds.width * max(0, min(1, fraction))
        guard duration > 0, width > 0 else { return }
        let bar = Bar(frame: NSRect(x: 0, y: 0, width: max(width, bounds.height), height: bounds.height), color: barColor)
        bar.wantsLayer = true
        addSubview(bar)
        // A layer-backed view's layer is anchored at its left edge: scaling it to nothing drains the bar to the left.
        let animation = CABasicAnimation(keyPath: "transform.scale.x")
        animation.fromValue = 1
        animation.toValue = 0
        animation.duration = duration
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        bar.layer?.add(animation, forKey: "drain")
        drainBar = bar
        needsDisplay = true
    }

    #if DEBUG
    /// How much of the draining bar the screen shows now, 1…0; nil when not draining.
    var drainScaleForTesting: CGFloat? {
        guard let layer = drainBar?.layer else { return nil }
        return ((layer.presentation() ?? layer).value(forKeyPath: "transform.scale.x") as? NSNumber).map { CGFloat($0.doubleValue) }
    }
    #endif

    func stopDraining() {
        guard let drainBar else { return }
        drainBar.removeFromSuperview()
        self.drainBar = nil
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if isIndeterminate, sweptWidth != bounds.width { placeSweep() }
    }

    private func placeSweep() {
        sweepBar?.removeFromSuperview()
        sweepBar = nil
        sweptWidth = 0
        needsDisplay = true
        guard isIndeterminate, bounds.width > 0 else { return }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let width = still ? bounds.width : max(bounds.height, (bounds.width * 0.3).rounded())
        let bar = Bar(frame: NSRect(x: 0, y: 0, width: width, height: bounds.height), color: barColor)
        bar.wantsLayer = true
        addSubview(bar)
        let animation = CABasicAnimation(keyPath: still ? "opacity" : "transform.translation.x")
        animation.fromValue = still ? 1 : 0
        animation.toValue = still ? 0.35 : bounds.width - width
        animation.duration = 0.9
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.autoreverses = true
        animation.repeatCount = .infinity
        bar.layer?.add(animation, forKey: "sweep")
        sweepBar = bar
        sweptWidth = bounds.width
    }

    #if DEBUG
    /// Whether the indeterminate bar is moving (or pulsing) now.
    var isSweepingForTesting: Bool { sweepBar?.layer?.animation(forKey: "sweep") != nil }
    #endif

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        trackColor.setFill(); NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        guard drainBar == nil, !isIndeterminate else { return }
        let width = bounds.width * max(0, min(1, fraction))
        guard width > 0 else { return }
        barColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: max(width, bounds.height), height: bounds.height), xRadius: radius, yRadius: radius).fill()
    }
}

/// Round color swatch used by palettes and background pickers.
final class SwatchButton: NSButton {
    var color: NSColor { didSet { needsDisplay = true } }
    var gradientEnd: NSColor? { didSet { needsDisplay = true } }
    var isChosen = false { didSet { needsDisplay = true; setAccessibilityValue(isChosen ? L("Selected") : nil) } }
    var onHUD = false
    var squared = false
    private let side: CGFloat

    init(color: NSColor, name: String, side: CGFloat = 22, target: AnyObject? = nil, action: Selector? = nil) {
        self.color = color; self.side = side
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        self.target = target; self.action = action
        title = ""; isBordered = false; toolTip = name; setAccessibilityLabel(name)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let inner = bounds.insetBy(dx: isChosen ? 3.5 : 2, dy: isChosen ? 3.5 : 2)
        let path = squared ? NSBezierPath(roundedRect: inner, xRadius: 5, yRadius: 5) : NSBezierPath(ovalIn: inner)
        if let gradientEnd, let gradient = NSGradient(starting: color, ending: gradientEnd) {
            gradient.draw(in: path, angle: -45)
        } else { color.setFill(); path.fill() }
        (onHUD ? NSColor(white: 1, alpha: 0.25) : Theme.strongLine).setStroke()
        path.lineWidth = 1; path.stroke()
        if isChosen {
            let ring = squared ? NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7) : NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2
            (onHUD ? NSColor.white : Theme.text).setStroke(); ring.stroke()
        }
    }

    // A title-less custom-drawn button has no focus ring shape of its own; keyboard users need one.
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        (squared ? NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7) : NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))).fill()
    }
}

// MARK: - Formatting

enum Format {
    static func pixels(_ width: Int, _ height: Int) -> String { "\(width) × \(height)" }
    static func pixels(_ size: NSSize) -> String { pixels(Int(size.width.rounded()), Int(size.height.rounded())) }

    static func bytes(_ count: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        // "0 bytes", never "Zero KB".
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: Int64(count))
    }

    /// "Just now", "2 min. ago" or a time for older dates. `midSentence`: the form for inside a sentence ("just now").
    static func relative(_ date: Date, now: Date = Date(), midSentence: Bool = false) -> String {
        if now.timeIntervalSince(date) < 45 { return midSentence ? L("just now") : L("Just now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        formatter.formattingContext = midSentence ? .middleOfSentence : .standalone
        formatter.locale = Locale(identifier: L10n.currentCode)
        return formatter.localizedString(for: date, relativeTo: now)
    }

    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: L10n.currentCode)
        formatter.dateStyle = .none; formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func dateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: L10n.currentCode)
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium; formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// Section headers for history: Today, Yesterday, or a date. `midSentence`: "today" and "yesterday" inside a sentence.
    static func day(_ date: Date, midSentence: Bool = false) -> String {
        let formatter = DateFormatter()
        if midSentence { formatter.formattingContext = .middleOfSentence }
        formatter.locale = Locale(identifier: L10n.currentCode)
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium; formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60) : String(format: "%02d:%02d", total / 60, total % 60)
    }
}
