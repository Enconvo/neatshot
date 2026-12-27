import Cocoa

/// The embedded overlay's annotation toolbar, as the Annotate board draws it: Doodle's tools, the color dot, Speak After
/// Each Shape, Copy, Save, Pin, Done ⇧↩, the host's send button and, when the host offers one, its new-chat button. Drag it anywhere; near a screen edge it docks there,
/// standing upright at the left and right edges.
final class EmbeddedToolbarView: NSView {
    enum Dock: Equatable { case floating, left, right, top, bottom }

    /// Doodle's tool order, then the extras the board leaves room for.
    static let tools: [(tool: AnnotationTool, key: String)] = [
        (.arrow, "A"), (.line, "L"), (.brush, "P"), (.highlighter, "H"), (.rectangle, "R"), (.ellipse, "O"), (.step, "N"),
        (.text, "T"), (.mosaic, "M"), (.blur, "U"), (.spotlight, "F"),
    ]

    static let background = NSColor(srgbRed: 20 / 255.0, green: 26 / 255.0, blue: 34 / 255.0, alpha: 0.96)
    static let selectedFill = NSColor(srgbRed: 0x25 / 255.0, green: 0x63 / 255.0, blue: 0xEB / 255.0, alpha: 1)
    static let text = NSColor(srgbRed: 0xD5 / 255.0, green: 0xDB / 255.0, blue: 0xE3 / 255.0, alpha: 1)
    static let warning = NSColor(srgbRed: 1, green: 0xC8 / 255.0, blue: 0x57 / 255.0, alpha: 1)

    private weak var profile: EmbeddedCanvasProfile?
    private var toolButtons: [(AnnotationTool?, EmbeddedBarButton)] = []
    private var eraserButton: EmbeddedBarButton!
    private var imageButton: EmbeddedBarButton!
    private var colorButton: EmbeddedColorDot!
    private var speakButton: EmbeddedBarButton!
    private var textButtons: [EmbeddedBarButton] = []
    private var doneButton: EmbeddedBarButton!
    private var sendButton: EmbeddedBarButton!
    /// Beside the send button, when the host takes captures into a new chat (`newChatTitle`): ⌘↩.
    private var newChatButton: EmbeddedBarButton!
    private var dividers: [NSView] = []
    private(set) var dock: Dock = .floating
    /// Where the user dragged it; nil follows the selection.
    private var userOrigin: NSPoint?
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    private(set) var popover: EmbeddedColorPopover?

    init(profile: EmbeddedCanvasProfile) {
        self.profile = profile
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Self.background.cgColor
        layer?.cornerRadius = 14
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.5)
            shadow.shadowBlurRadius = 15
            shadow.shadowOffset = NSSize(width: 0, height: -6)
            return shadow
        }()
        identifier = NSUserInterfaceItemIdentifier("embedded.toolbar")
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(L("Annotation Tools"))
        build()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        func tool(_ symbol: String, _ label: String, _ key: String, _ action: Selector, tag: Int = -1) -> EmbeddedBarButton {
            let button = EmbeddedBarButton(symbol: symbol, title: nil, label: label, key: key, target: self, action: action)
            button.tag = tag
            addSubview(button)
            return button
        }
        for (annotationTool, key) in Self.tools {
            toolButtons.append((annotationTool, tool(annotationTool.symbolName, annotationTool.title, key, #selector(toolClicked(_:)), tag: annotationTool.rawValue)))
        }
        toolButtons.append((nil, tool("cursorarrow", L("Select"), "V", #selector(selectClicked))))
        eraserButton = tool("eraser", L("Eraser"), "E", #selector(eraserClicked))
        imageButton = tool("photo", L("Image"), "I", #selector(imageClicked))
        // The Annotate board shows the eleven drawing tools only: Select, Eraser and Image stay on V, E and I.
        for button in [toolButtons.last?.1, eraserButton, imageButton] { button?.isHidden = true }
        colorButton = EmbeddedColorDot(target: self, action: #selector(colorClicked))
        colorButton.toolTip = L("Color and Width") + "  C"
        addSubview(colorButton)
        speakButton = EmbeddedBarButton(symbol: "mic", title: L("Speak After Each Shape"), label: L("Speak After Each Shape"), key: "⌥",
                                        target: self, action: #selector(speakClicked))
        addSubview(speakButton)
        for (title, action) in [(L("Copy"), #selector(copyClicked)), (L("Save"), #selector(saveClicked)), (L("Pin"), #selector(pinClicked))] {
            let button = EmbeddedBarButton(symbol: nil, title: title, label: title, key: nil, target: self, action: action)
            addSubview(button)
            textButtons.append(button)
        }
        textButtons[0].compactSymbol = "doc.on.doc"
        textButtons[1].compactSymbol = "square.and.arrow.down"
        textButtons[2].compactSymbol = "pin"
        doneButton = EmbeddedBarButton(symbol: nil, title: "", label: L("Done"), key: nil, target: self, action: #selector(doneClicked))
        doneButton.fill = NSColor(white: 1, alpha: 0.08)
        doneButton.compactSymbol = "checkmark"
        addSubview(doneButton)
        sendButton = EmbeddedBarButton(symbol: nil, title: "", label: "", key: nil, target: self, action: #selector(sendClicked))
        sendButton.compactSymbol = "paperplane.fill"
        sendButton.isPrimary = true
        addSubview(sendButton)
        newChatButton = EmbeddedBarButton(symbol: "plus.bubble", title: nil, label: "", key: "⌘↩", target: self, action: #selector(newChatClicked))
        newChatButton.fill = NSColor(white: 1, alpha: 0.08)
        newChatButton.isHidden = true
        addSubview(newChatButton)
        for _ in 0..<3 {
            let divider = NSView()
            divider.wantsLayer = true
            divider.layer?.backgroundColor = NSColor(white: 1, alpha: 0.14).cgColor
            addSubview(divider)
            dividers.append(divider)
        }
    }

    // MARK: State

    func update() {
        guard let profile, let session = profile.session else { return }
        let state = profile.state
        let swaps = session.options.swapsReturn
        for (tool, button) in toolButtons {
            button.isOn = !profile.isErasing && profile.selectedTool == tool
        }
        eraserButton.isOn = profile.isErasing
        colorButton.color = state.color
        let availability = profile.canvas?.spokenLabels?.availability
        speakButton.isOn = availability == .on
        speakButton.symbol = availability == .on ? "mic.fill" : "mic.slash"
        speakButton.showsWarning = session.options.microphoneDenied
        speakButton.toolTip = session.options.microphoneDenied
            ? L("Allow the microphone in System Settings to speak labels.")
            : L("Speak After Each Shape") + " · " + L("Hold Left Option to speak a label")
        // NeatShot's own speech service stands in when the host has none.
        speakButton.isHidden = false
        doneButton.title = L("Done") + (swaps ? " ↩" : " ⇧↩")
        doneButton.label = L("Done")
        sendButton.title = session.options.sendTitle + (swaps ? " ⇧↩" : " ↩")
        sendButton.label = session.options.sendTitle
        newChatButton.isHidden = session.options.newChatTitle == nil
        newChatButton.label = session.options.newChatTitle ?? ""
        popover?.update()
        layoutButtons()
    }

    // MARK: Layout

    private var isVertical: Bool { dock == .left || dock == .right }

    private func layoutButtons() {
        let inset: CGFloat = 5, gap: CGFloat = 2, side: CGFloat = 32
        let vertical = isVertical
        var cursor = inset
        var dividerIndex = 0
        func place(_ view: NSView, length: CGFloat) {
            guard !view.isHidden else { return }
            view.frame = vertical ? NSRect(x: inset, y: cursor, width: side, height: length) : NSRect(x: cursor, y: inset, width: length, height: side)
            cursor += length + gap
        }
        func divider() {
            let view = dividers[dividerIndex]
            dividerIndex += 1
            cursor += 4
            view.frame = vertical ? NSRect(x: inset + 6, y: cursor, width: side - 12, height: 1) : NSRect(x: cursor, y: inset + 6, width: 1, height: side - 12)
            cursor += 1 + 4 + gap
        }
        let buttons: [NSView] = toolButtons.compactMap { $0.0 == nil ? nil : $0.1 }
        for button in buttons { place(button, length: side) }
        divider()
        place(colorButton, length: side)
        speakButton!.compact = vertical
        place(speakButton!, length: vertical ? side : speakButton!.naturalWidth)
        divider()
        for button in textButtons + [doneButton!, sendButton!] {
            button.compact = vertical
            place(button, length: vertical ? side : button.naturalWidth)
        }
        place(newChatButton!, length: side)
        let length = cursor - gap + inset
        setFrameSize(vertical ? NSSize(width: side + inset * 2, height: length) : NSSize(width: length, height: side + inset * 2))
        if vertical {
            // Top to bottom, as read.
            for view in subviews where view.frame.height > 0 { view.frame.origin.y = length - view.frame.maxY }
        }
    }

    /// Centered below the selection; above it when there's no room; inside its bottom edge when it fills the screen.
    static func origin(size: NSSize, selection: NSRect, bounds: NSRect, gap: CGFloat = 10) -> NSPoint {
        let margin: CGFloat = 8
        let x = min(max(selection.midX - size.width / 2, bounds.minX + margin), max(bounds.minX + margin, bounds.maxX - margin - size.width))
        let below = selection.minY - gap - size.height
        if below >= bounds.minY + margin { return NSPoint(x: x, y: below) }
        let above = selection.maxY + gap
        if above + size.height <= bounds.maxY - margin { return NSPoint(x: x, y: above) }
        return NSPoint(x: x, y: max(bounds.minY + margin, selection.minY + gap))
    }

    /// Which edge a toolbar dropped at `frame` docks to.
    static func dock(for frame: NSRect, in bounds: NSRect, threshold: CGFloat = 40) -> Dock {
        if frame.minX - bounds.minX < threshold { return .left }
        if bounds.maxX - frame.maxX < threshold { return .right }
        if frame.minY - bounds.minY < threshold { return .bottom }
        if bounds.maxY - frame.maxY < threshold { return .top }
        return .floating
    }

    func place(selection: NSRect, in bounds: NSRect) {
        layoutButtons()
        let origin: NSPoint
        switch dock {
        case .floating: origin = userOrigin ?? Self.origin(size: frame.size, selection: selection, bounds: bounds)
        case .left: origin = NSPoint(x: bounds.minX + 8, y: clampY(userOrigin?.y ?? bounds.midY - frame.height / 2, bounds))
        case .right: origin = NSPoint(x: bounds.maxX - 8 - frame.width, y: clampY(userOrigin?.y ?? bounds.midY - frame.height / 2, bounds))
        case .bottom: origin = NSPoint(x: clampX(userOrigin?.x ?? bounds.midX - frame.width / 2, bounds), y: bounds.minY + 8)
        case .top: origin = NSPoint(x: clampX(userOrigin?.x ?? bounds.midX - frame.width / 2, bounds), y: bounds.maxY - 8 - frame.height)
        }
        setFrameOrigin(NSPoint(x: round(origin.x), y: round(origin.y)))
        popover?.place(beside: self, colorDot: colorButton.frame)
    }

    private func clampX(_ x: CGFloat, _ bounds: NSRect) -> CGFloat { min(max(x, bounds.minX + 8), max(bounds.minX + 8, bounds.maxX - 8 - frame.width)) }
    private func clampY(_ y: CGFloat, _ bounds: NSRect) -> CGFloat { min(max(y, bounds.minY + 8), max(bounds.minY + 8, bounds.maxY - 8 - frame.height)) }

    // MARK: Dragging

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let superview else { return }
        dragStart = (superview.convert(event.locationInWindow, from: nil), frame.origin)
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let superview, let start = dragStart else { return }
        let point = superview.convert(event.locationInWindow, from: nil)
        let wasVertical = isVertical
        dock = .floating
        if wasVertical { layoutButtons() }
        var origin = NSPoint(x: start.origin.x + point.x - start.mouse.x, y: start.origin.y + point.y - start.mouse.y)
        origin.x = clampX(origin.x, superview.bounds)
        origin.y = clampY(origin.y, superview.bounds)
        setFrameOrigin(origin)
        popover?.place(beside: self, colorDot: colorButton.frame)
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil; NSCursor.arrow.set() }
        guard let superview, dragStart != nil else { return }
        dock = Self.dock(for: frame, in: superview.bounds)
        userOrigin = frame.origin
        place(selection: profile?.canvas?.selectionRect ?? frame, in: superview.bounds)
        profile?.canvas?.window?.makeFirstResponder(profile?.canvas)
    }

    // MARK: Popover

    func togglePopover() { popover == nil ? openPopover() : closePopover() }

    private func openPopover() {
        guard let profile, let superview else { return }
        let popover = EmbeddedColorPopover(profile: profile)
        superview.addSubview(popover)
        self.popover = popover
        popover.update()
        popover.place(beside: self, colorDot: colorButton.frame)
    }

    func closePopover() {
        popover?.removeFromSuperview()
        popover = nil
    }

    // MARK: Actions

    @objc private func toolClicked(_ sender: NSButton) {
        guard let tool = AnnotationTool(rawValue: sender.tag) else { return }
        profile?.choose(tool)
        refocus()
    }
    @objc private func selectClicked() { profile?.choose(nil); refocus() }
    @objc private func eraserClicked() { profile?.chooseEraser(); refocus() }
    @objc private func imageClicked() { profile?.insertImage() }
    @objc private func colorClicked() { togglePopover(); refocus() }
    @objc private func speakClicked() { profile?.toggleSpeak(); refocus() }
    @objc private func copyClicked() { profile?.session?.perform(.copy) }
    @objc private func saveClicked() { profile?.session?.perform(.save) }
    @objc private func pinClicked() { profile?.session?.perform(.pin) }
    @objc private func doneClicked() {
        guard let session = profile?.session else { return }
        session.perform(session.doneExit)
    }
    @objc private func sendClicked() { profile?.session?.perform(.sendToHost) }
    @objc private func newChatClicked() {
        guard let session = profile?.session else { return }
        session.perform(session.newChatExit)
    }

    private func refocus() {
        update()
        profile?.canvas?.window?.makeFirstResponder(profile?.canvas)
    }
}

/// A toolbar button: an icon, a title, or both; filled blue when on, white when primary.
final class EmbeddedBarButton: NSButton {
    var symbol: String? { didSet { refresh() } }
    /// Shown in place of the title when the toolbar stands upright.
    var compactSymbol: String?
    var compact = false { didSet { if compact != oldValue { refresh() } } }
    var isOn = false { didSet { if isOn != oldValue { refresh() } } }
    var isPrimary = false { didSet { refresh() } }
    var fill: NSColor = .clear { didSet { refresh() } }
    var showsWarning = false { didSet { warningDot.isHidden = !showsWarning } }
    var label: String { didSet { setAccessibilityLabel(label); refreshToolTip() } }
    private let key: String?
    private let warningDot = NSView()

    init(symbol: String?, title: String?, label: String, key: String?, target: AnyObject, action: Selector) {
        self.symbol = symbol
        self.label = label
        self.key = key
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        self.title = title ?? ""
        self.target = target
        self.action = action
        isBordered = false
        bezelStyle = .regularSquare
        focusRingType = .none
        refusesFirstResponder = true
        wantsLayer = true
        layer?.cornerRadius = 9
        warningDot.wantsLayer = true
        warningDot.layer?.backgroundColor = EmbeddedToolbarView.warning.cgColor
        warningDot.layer?.cornerRadius = 3.5
        warningDot.isHidden = true
        addSubview(warningDot)
        setAccessibilityLabel(label)
        refreshToolTip()
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var title: String { didSet { refresh() } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func refreshToolTip() { toolTip = key.map { "\(label)  \($0)" } ?? label }

    var naturalWidth: CGFloat {
        guard !title.isEmpty else { return 32 }
        let font = Theme.font(12, isPrimary ? .semibold : .regular)
        let text = (title as NSString).size(withAttributes: [.font: font]).width
        return ceil(text + (symbol != nil ? 18 : 0) + (isPrimary ? 24 : 20))
    }

    private func refresh() {
        let foreground: NSColor = isPrimary ? NSColor(srgbRed: 0x0B / 255.0, green: 0x0F / 255.0, blue: 0x14 / 255.0, alpha: 1)
            : isOn ? .white : EmbeddedToolbarView.text
        layer?.backgroundColor = (isPrimary ? NSColor(srgbRed: 0xF8 / 255.0, green: 0xFA / 255.0, blue: 0xFC / 255.0, alpha: 1)
                                  : isOn ? (title.isEmpty ? EmbeddedToolbarView.selectedFill : NSColor(srgbRed: 0x25 / 255.0, green: 0x63 / 255.0, blue: 0xEB / 255.0, alpha: 0.3))
                                  : fill).cgColor
        contentTintColor = foreground
        let showsTitle = !title.isEmpty && !compact
        let symbolName = compact && title.isEmpty == false ? (compactSymbol ?? symbol) : symbol
        image = symbolName.flatMap { NSImage.systemSymbol($0, label: label) }?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        imagePosition = showsTitle ? (image == nil ? .noImage : .imageLeading) : .imageOnly
        let font = Theme.font(12, isPrimary ? .semibold : .regular)
        attributedTitle = NSAttributedString(string: showsTitle ? title : "", attributes: [.font: font, .foregroundColor: foreground])
        needsLayout = true
    }

    override func layout() {
        super.layout()
        warningDot.frame = NSRect(x: bounds.maxX - 9, y: bounds.maxY - 9, width: 7, height: 7)
    }
}

/// The color dot: the color in use; a click opens the colors and the width.
final class EmbeddedColorDot: NSButton {
    var color: NSColor = .systemRed { didSet { needsDisplay = true } }

    init(target: AnyObject, action: Selector) {
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        self.target = target
        self.action = action
        title = ""
        isBordered = false
        focusRingType = .none
        refusesFirstResponder = true
        setAccessibilityLabel(L("Color and Width"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let dot = NSBezierPath(ovalIn: NSRect(x: bounds.midX - 10, y: bounds.midY - 10, width: 20, height: 20))
        color.setFill()
        dot.fill()
        NSColor(white: 1, alpha: 0.35).setStroke()
        dot.lineWidth = 1
        dot.stroke()
    }
}

/// Colors, the line width (a slider, also ⌘ + scroll) and Doodle's whiteboard and cursor highlight switches.
final class EmbeddedColorPopover: NSView {
    private weak var profile: EmbeddedCanvasProfile?
    private var swatches: [NSButton] = []
    private let slider = NSSlider(value: Double(EmbeddedToolbarState.defaultLineWidth),
                                  minValue: Double(EmbeddedToolbarState.lineWidths.lowerBound),
                                  maxValue: Double(EmbeddedToolbarState.lineWidths.upperBound), target: nil, action: nil)
    private let widthLabel = NSTextField(labelWithString: "")
    private let whiteboard = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let cursorHighlight = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    init(profile: EmbeddedCanvasProfile) {
        self.profile = profile
        super.init(frame: NSRect(x: 0, y: 0, width: 268, height: 132))
        wantsLayer = true
        layer?.backgroundColor = EmbeddedToolbarView.background.cgColor
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        appearance = NSAppearance(named: .darkAqua)
        identifier = NSUserInterfaceItemIdentifier("embedded.colors")
        for (index, color) in EmbeddedToolbarState.palette.enumerated() {
            let swatch = EmbeddedColorDot(target: self, action: #selector(swatchClicked(_:)))
            swatch.color = color
            swatch.tag = index
            swatch.frame = NSRect(x: 10 + CGFloat(index) * 31, y: 92, width: 30, height: 30)
            addSubview(swatch)
            swatches.append(swatch)
        }
        slider.target = self
        slider.action = #selector(widthChanged)
        slider.frame = NSRect(x: 12, y: 62, width: 196, height: 22)
        slider.setAccessibilityLabel(L("Line Width"))
        slider.refusesFirstResponder = true
        addSubview(slider)
        widthLabel.frame = NSRect(x: 214, y: 64, width: 46, height: 18)
        widthLabel.textColor = EmbeddedToolbarView.text
        widthLabel.font = Theme.digits(11)
        addSubview(widthLabel)
        for (box, title, action, y) in [(whiteboard, L("Whiteboard") + "  B", #selector(whiteboardChanged), CGFloat(34)),
                                        (cursorHighlight, L("Cursor Highlight") + "  K", #selector(cursorChanged), CGFloat(10))] {
            box.title = title
            box.target = self
            box.action = action
            box.refusesFirstResponder = true
            box.frame = NSRect(x: 10, y: y, width: 248, height: 20)
            box.contentTintColor = EmbeddedToolbarView.text
            addSubview(box)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}

    func update() {
        guard let state = profile?.state else { return }
        slider.doubleValue = Double(state.lineWidth)
        widthLabel.stringValue = String(format: "%.1f pt", state.lineWidth)
        whiteboard.state = state.whiteboard ? .on : .off
        cursorHighlight.state = state.cursorHighlight ? .on : .off
        for (index, swatch) in swatches.enumerated() {
            swatch.layer?.borderWidth = 0
            (swatch as? EmbeddedColorDot)?.alphaValue = EmbeddedToolbarState.palette[index].isClose(to: state.color) ? 1 : 0.8
        }
    }

    /// Above the toolbar's color dot, or below when there's no room; beside it when the toolbar stands upright.
    func place(beside toolbar: EmbeddedToolbarView, colorDot: NSRect) {
        guard let bounds = superview?.bounds else { return }
        let dot = colorDot.offsetBy(dx: toolbar.frame.minX, dy: toolbar.frame.minY)
        var origin: NSPoint
        switch toolbar.dock {
        case .left: origin = NSPoint(x: toolbar.frame.maxX + 8, y: dot.midY - frame.height / 2)
        case .right: origin = NSPoint(x: toolbar.frame.minX - 8 - frame.width, y: dot.midY - frame.height / 2)
        default:
            origin = NSPoint(x: dot.midX - frame.width / 2, y: toolbar.frame.maxY + 8)
            if origin.y + frame.height > bounds.maxY - 8 { origin.y = toolbar.frame.minY - 8 - frame.height }
        }
        origin.x = min(max(origin.x, bounds.minX + 8), bounds.maxX - 8 - frame.width)
        origin.y = min(max(origin.y, bounds.minY + 8), bounds.maxY - 8 - frame.height)
        setFrameOrigin(origin)
    }

    @objc private func swatchClicked(_ sender: NSButton) {
        profile?.setColor(EmbeddedToolbarState.palette[sender.tag])
        update()
    }
    @objc private func widthChanged() {
        profile?.setLineWidth(CGFloat(slider.doubleValue))
        update()
    }
    @objc private func whiteboardChanged() { profile?.toggleWhiteboard(); update() }
    @objc private func cursorChanged() { profile?.toggleCursorHighlight(); update() }
}

extension NSColor {
    func isClose(to other: NSColor) -> Bool {
        guard let a = usingColorSpace(.sRGB), let b = other.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) < 0.02 && abs(a.greenComponent - b.greenComponent) < 0.02
            && abs(a.blueComponent - b.blueComponent) < 0.02
    }
}
