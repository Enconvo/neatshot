import Cocoa

/// The board's colors for what a host app shows (design: Quick, RecordDone, Recording boards).
enum EmbeddedBoardStyle {
    static let panel = NSColor(srgbRed: 20 / 255, green: 26 / 255, blue: 34 / 255, alpha: 0.94)
    static let bar = NSColor(srgbRed: 20 / 255, green: 26 / 255, blue: 34 / 255, alpha: 0.96)
    static let panelBorder = NSColor(white: 1, alpha: 0.14)
    static let barBorder = NSColor(white: 1, alpha: 0.16)
    static let previewFill = NSColor(srgbRed: 244 / 255, green: 245 / 255, blue: 247 / 255, alpha: 1)
    static let text = NSColor(srgbRed: 244 / 255, green: 247 / 255, blue: 251 / 255, alpha: 1)
    static let mutedText = NSColor(srgbRed: 213 / 255, green: 219 / 255, blue: 227 / 255, alpha: 1)
    static let primaryFill = NSColor(srgbRed: 248 / 255, green: 250 / 255, blue: 252 / 255, alpha: 1)
    static let primaryText = NSColor(srgbRed: 11 / 255, green: 15 / 255, blue: 20 / 255, alpha: 1)
    static let penFill = NSColor(srgbRed: 1, green: 200 / 255, blue: 87 / 255, alpha: 0.22)
    static let penText = NSColor(srgbRed: 1, green: 200 / 255, blue: 87 / 255, alpha: 1)
    static let level = NSColor(srgbRed: 89 / 255, green: 212 / 255, blue: 153 / 255, alpha: 1)
    static let levelOff = NSColor(white: 1, alpha: 0.25)
    static let badge = NSColor(white: 0, alpha: 0.6)
    static let closeFill = NSColor(white: 0, alpha: 0.55)
}

/// A text button as the boards draw them: a rounded fill with its title centered.
final class EmbeddedBoardButton: NSButton {
    enum Look { case well, raised, primary, clear, pen }
    var look: Look { didSet { needsDisplay = true } }
    var isOn = false { didSet { needsDisplay = true } }
    var radius: CGFloat
    var fontSize: CGFloat
    private var hovering = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    init(title: String, look: Look, radius: CGFloat, fontSize: CGFloat = 12, identifier: String, target: AnyObject?, action: Selector?) {
        self.look = look
        self.radius = radius
        self.fontSize = fontSize
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        setButtonType(.momentaryChange)
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityLabel(title)
        focusRingType = .none
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var font12: NSFont { Theme.font(fontSize, look == .primary ? .semibold : .regular) }
    /// The width its title takes with the board's padding (10, or 12 for the primary).
    var naturalWidth: CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: font12]).width) + (look == .primary ? 24 : 20)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let fill: NSColor, color: NSColor
        switch look {
        case .well: fill = NSColor(white: 1, alpha: hovering ? 0.12 : 0.06); color = EmbeddedBoardStyle.text
        case .raised: fill = NSColor(white: 1, alpha: hovering ? 0.16 : 0.10); color = EmbeddedBoardStyle.text
        case .primary: fill = EmbeddedBoardStyle.primaryFill.withAlphaComponent(hovering ? 0.9 : 1); color = EmbeddedBoardStyle.primaryText
        case .clear: fill = NSColor(white: 1, alpha: hovering ? 0.08 : 0); color = EmbeddedBoardStyle.mutedText
        case .pen:
            fill = isOn ? EmbeddedBoardStyle.penFill : NSColor(white: 1, alpha: hovering ? 0.08 : 0)
            color = isOn ? EmbeddedBoardStyle.penText : EmbeddedBoardStyle.mutedText
        }
        let pressed = isHighlighted
        fill.withAlphaComponent(fill.alphaComponent * (pressed ? 0.8 : 1)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: min(radius, bounds.height / 2), yRadius: min(radius, bounds.height / 2)).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: font12, .foregroundColor: isEnabled ? color : color.withAlphaComponent(0.4)]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: round((bounds.width - size.width) / 2), y: round((bounds.height - size.height) / 2)),
                                 withAttributes: attributes)
    }
}

/// The corner card a host app shows after Done (Quick board) or a finished recording (RecordDone board): a preview to
/// drag anywhere, close, the board's actions and the host's primary button. The panel keeps stacking, the countdown and
/// what each action does.
final class EmbeddedQuickCard: NSView {
    enum Action: String { case close, save, edit, pin, recognize, ask, gif, recordings }

    static let imageWidth: CGFloat = 320, videoWidth: CGFloat = 340
    static let imagePreview: CGFloat = 180, videoPreview: CGFloat = 190
    static let pad: CGFloat = 8, gap: CGFloat = 8, rowGap: CGFloat = 4
    static let toolHeight: CGFloat = 32, primaryHeight: CGFloat = 34

    let drag = CaptureDragView()
    var onAction: ((Action) -> Void)?
    private(set) var isVideo = false
    private(set) var hasAsk = true
    private(set) var hasRecordings = false
    private let closeButton = EmbeddedCircleButton()
    private let badge = NSTextField(labelWithString: "")
    private let playIcon = NSImageView()
    private var tools: [EmbeddedBoardButton] = []
    private var bottom: [EmbeddedBoardButton] = []
    private var copied = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        identifier = NSUserInterfaceItemIdentifier("quick.host.card")
        shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.5)
            shadow.shadowBlurRadius = 20
            shadow.shadowOffset = NSSize(width: 0, height: -8)
            return shadow
        }()
        drag.wantsLayer = true
        drag.layer?.cornerRadius = 12
        drag.layer?.masksToBounds = true
        drag.layer?.backgroundColor = EmbeddedBoardStyle.previewFill.cgColor
        drag.identifier = NSUserInterfaceItemIdentifier("quick.host.preview")
        drag.onHoverChanged = { [weak self] hovered in self?.previewHovered(hovered) }
        addSubview(drag)
        playIcon.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: L("Play"))
        playIcon.contentTintColor = .white
        playIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        let play = EmbeddedRoundBackdrop(diameter: 44)
        play.identifier = NSUserInterfaceItemIdentifier("quick.host.play")
        play.addSubview(playIcon)
        playIcon.frame = play.bounds.insetBy(dx: 11, dy: 11)
        drag.addSubview(play)
        badge.font = Theme.digits(11)
        badge.textColor = .white
        badge.alignment = .center
        badge.wantsLayer = true
        badge.drawsBackground = false
        badge.identifier = NSUserInterfaceItemIdentifier("quick.host.badge")
        let badgeBack = EmbeddedRoundBackdrop(diameter: 0)
        badgeBack.identifier = NSUserInterfaceItemIdentifier("quick.host.badgeBack")
        badgeBack.addSubview(badge)
        drag.addSubview(badgeBack)
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.setAccessibilityLabel(L("Close"))
        closeButton.identifier = NSUserInterfaceItemIdentifier("quick.host.close")
        drag.addSubview(closeButton)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { false }

    /// Shows `item`: the Quick board for a screenshot, the RecordDone board for a recording.
    func update(_ item: QuickCaptureItem, askTitle: String?, savesToRecordings: Bool) {
        let rebuild = tools.isEmpty || isVideo != item.isRecording || hasAsk != (askTitle != nil) || hasRecordings != savesToRecordings
            || bottom.contains { $0.look == .primary && $0.title != askTitle }
        isVideo = item.isRecording
        hasAsk = askTitle != nil
        hasRecordings = item.isRecording && savesToRecordings
        copied = item.copied
        drag.image = item.image
        drag.isLong = item.isLong
        if rebuild { rebuildButtons(askTitle: askTitle) }
        playView?.isHidden = !isVideo
        badgeText = isVideo ? Format.duration(item.duration ?? 0) + " · " + item.mediaBadge : (copied ? L("Copied") : nil)
        setAccessibilityLabel(item.title)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private var playView: NSView? { drag.subviews.first { $0.identifier?.rawValue == "quick.host.play" } }
    private var badgeBack: NSView? { drag.subviews.first { $0.identifier?.rawValue == "quick.host.badgeBack" } }
    private var badgeText: String? {
        didSet {
            badge.stringValue = badgeText ?? ""
            badgeBack?.isHidden = badgeText == nil
            needsLayout = true
        }
    }
    private var hintShown = false

    /// Over the picture, the badge says where it can be dragged.
    private func previewHovered(_ hovered: Bool) {
        guard !isVideo else { return }
        hintShown = hovered
        badgeText = hovered ? L("Drag to any app, Finder or the desktop") : (copied ? L("Copied") : nil)
    }

    private func rebuildButtons(askTitle: String?) {
        (tools + bottom).forEach { $0.removeFromSuperview() }
        func button(_ title: String, _ look: EmbeddedBoardButton.Look, _ radius: CGFloat, _ size: CGFloat, _ action: Action) -> EmbeddedBoardButton {
            let button = EmbeddedBoardButton(title: title, look: look, radius: radius, fontSize: size, identifier: "quick.host." + action.rawValue,
                                             target: self, action: #selector(buttonClicked(_:)))
            addSubview(button)
            return button
        }
        if isVideo {
            tools = [button(L("Save"), .well, 9, 12, .save)]
                + (RecordingActions.canEdit ? [button(L("Edit Video"), .well, 9, 12, .edit)] : [])
                + [button(L("Export GIF"), .well, 9, 12, .gif)]
            bottom = (hasRecordings ? [button(L("Save to Recordings"), .raised, 10, 12, .recordings)] : [])
                + (askTitle.map { [button($0, .primary, 10, 13, .ask)] } ?? [])
        } else {
            tools = [button(L("Save"), .well, 9, 12, .save), button(L("Edit"), .well, 9, 12, .edit),
                     button(L("Pin"), .well, 9, 12, .pin), button(L("Recognize Text"), .well, 9, 12, .recognize)]
            bottom = askTitle.map { [button($0, .primary, 10, 13, .ask)] } ?? []
        }
    }

    /// The card's height for its content.
    static func height(video: Bool, hasBottomRow: Bool) -> CGFloat {
        pad + (video ? videoPreview : imagePreview) + gap + toolHeight + (hasBottomRow ? gap + primaryHeight : 0) + pad
    }
    var contentHeight: CGFloat { Self.height(video: isVideo, hasBottomRow: !bottom.isEmpty) }

    override func layout() {
        super.layout()
        let width = bounds.width, pad = Self.pad
        var y = pad
        if !bottom.isEmpty {
            let w = (width - pad * 2 - Self.rowGap * CGFloat(bottom.count - 1)) / CGFloat(bottom.count)
            for (i, button) in bottom.enumerated() {
                button.frame = NSRect(x: pad + CGFloat(i) * (w + Self.rowGap), y: y, width: w, height: Self.primaryHeight).integral
            }
            y += Self.primaryHeight + Self.gap
        }
        let w = (width - pad * 2 - Self.rowGap * CGFloat(tools.count - 1)) / CGFloat(max(1, tools.count))
        for (i, button) in tools.enumerated() {
            button.frame = NSRect(x: pad + CGFloat(i) * (w + Self.rowGap), y: y, width: w, height: Self.toolHeight).integral
        }
        y += Self.toolHeight + Self.gap
        let previewHeight = isVideo ? Self.videoPreview : Self.imagePreview
        drag.frame = NSRect(x: pad, y: y, width: width - pad * 2, height: previewHeight)
        let preview = drag.bounds
        drag.overlay.frame = preview
        closeButton.frame = NSRect(x: preview.maxX - 8 - 22, y: preview.maxY - 8 - 22, width: 22, height: 22)
        playView?.frame = NSRect(x: round(preview.midX - 22), y: round(preview.midY - 22), width: 44, height: 44)
        if let badgeBack, !badgeBack.isHidden {
            let textWidth = min(preview.width - 16, ceil(badge.attributedStringValue.size().width) + 2)
            let size = NSSize(width: textWidth + 16, height: 18)
            // A screenshot's "Copied" sits at the bottom left; a recording's length at the bottom right.
            let x = isVideo ? preview.maxX - 8 - size.width : 8
            badgeBack.frame = NSRect(x: x, y: 8, width: size.width, height: size.height)
            badge.frame = NSRect(x: 8, y: 1, width: textWidth, height: 16)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 18, yRadius: 18)
        EmbeddedBoardStyle.panel.setFill()
        path.fill()
        EmbeddedBoardStyle.panelBorder.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    @objc private func closeClicked() { onAction?(.close) }
    @objc private func buttonClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue.replacingOccurrences(of: "quick.host.", with: ""), let action = Action(rawValue: raw) else { return }
        onAction?(action)
    }

    #if DEBUG
    var buttonTitlesForTesting: [[String]] { [tools.map(\.title), bottom.map(\.title)] }
    var badgeForTesting: String? { badgeText }
    var isPlayShownForTesting: Bool { playView?.isHidden == false }
    func press(_ action: Action) {
        if action == .close { closeClicked(); return }
        (tools + bottom).first { $0.identifier?.rawValue == "quick.host." + action.rawValue }?.performClick(nil)
    }
    #endif
}

/// The 22-point round close button on a board's preview.
final class EmbeddedCircleButton: NSButton {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        focusRingType = .none
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        EmbeddedBoardStyle.closeFill.withAlphaComponent(isHighlighted ? 0.75 : 0.55).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(11), .foregroundColor: NSColor.white]
        let mark = "\u{2715}" as NSString, size = mark.size(withAttributes: attributes)
        mark.draw(at: NSPoint(x: round((bounds.width - size.width) / 2), y: round((bounds.height - size.height) / 2)), withAttributes: attributes)
    }
}

/// A dark translucent round backdrop: the play button's circle, a badge's capsule.
final class EmbeddedRoundBackdrop: NSView {
    init(diameter: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        EmbeddedBoardStyle.badge.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}
