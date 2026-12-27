import Cocoa

protocol OverlayToolbarDelegate: AnyObject {
    func toolbarDidSelectTool(_ tool: AnnotationTool?)
    func toolbarDidSelectSize(_ size: StrokeSize)
    func toolbarDidSelectColor(_ color: NSColor)
    func toolbarDidChangeOption(_ option: OverlayToolbarView.Option)
    func toolbarDidClickUndo()
    func toolbarDidClickRedo()
    func toolbarDidClickOCR()
    func toolbarDidClickPin()
    func toolbarDidClickBeautify()
    func toolbarDidClickSave()
    func toolbarDidClickCancel()
    func toolbarDidClickDone()
    /// A button was hovered (rect in toolbar coordinates) or the pointer left it (nil).
    func toolbarDidHover(_ rect: NSRect?, title: String, shortcut: String?)
    /// The mic: Speak After Each Shape turned on or off (`SpokenLabelController.toggle()`).
    func toolbarDidClickSpokenLabels()
}

extension OverlayToolbarDelegate {
    func toolbarDidClickSpokenLabels() {}
}

/// The annotation toolbar under the selection, with the style bar for the active tool.
final class OverlayToolbarView: NSView {
    enum Layout { case annotate, scrolling }
    var insertsImage = false { didSet { rebuildLayout() } }
    /// A style the style bar offers after the sizes and colors.
    enum Option: Hashable {
        case fill(FillStyle), arrow(ArrowStyle), text(TextStyle), step(StepStyle), mosaic(MosaicShape), spotlight(SpotlightShape)
        /// The highlighter's switch for snapping to text (`SmartHighlighter`).
        case snapToText
        /// How strongly a blur or a mosaic hides what's under it.
        case strength(RedactionStrength)
    }

    weak var delegate: OverlayToolbarDelegate?

    var layout: Layout = .annotate { didSet { if layout != oldValue { rebuildLayout() } } }
    /// The active drawing tool; nil means select / move.
    private(set) var selectedTool: AnnotationTool?
    /// Tool whose style options are shown (the active tool or the selected annotation's tool).
    var styleTool: AnnotationTool? { didSet { if styleTool != oldValue { rebuildLayout() } } }
    var selectedSize: StrokeSize = .medium { didSet { syncStyle() } }
    var selectedColor: NSColor = Theme.palette[0].color { didSet { syncStyle() } }
    /// Colors pinned in the editor, offered after the palette.
    private(set) var favoriteColors: [NSColor] = [] { didSet { buildFavoriteButtons(); rebuildLayout() } }
    /// Where the eyedropper's colors are remembered.
    private var colorSettings = AppSettings.shared
    var fill: FillStyle = .none { didSet { syncStyle() } }
    var arrowStyle: ArrowStyle = .tapered { didSet { syncStyle() } }
    var textStyle: TextStyle = .plain { didSet { syncStyle() } }
    var stepStyle: StepStyle = .numbers { didSet { syncStyle() } }
    var spotlightShape: SpotlightShape = .rectangle { didSet { syncStyle() } }
    /// How strongly the blur or mosaic drawn next, or the selected one, hides.
    var strength: RedactionStrength = .medium { didSet { syncStyle() } }
    /// Whether highlighter strokes drawn along text snap to it.
    var snapsToText = true { didSet { syncStyle() } }
    /// What the mosaic tool draws. Only the tool offers it: a drawn mosaic keeps its shape.
    var mosaicShape: MosaicShape = .rectangle { didSet { if mosaicShape != oldValue { rebuildLayout() } } }
    /// The shape of the selected mosaic, while one is: a rectangle has no size to choose.
    var selectedMosaicShape: MosaicShape = .brush { didSet { if selectedMosaicShape != oldValue { rebuildLayout() } } }
    var canUndo = false { didSet { undoButton.isEnabled = canUndo } }
    var canRedo = false { didSet { redoButton.isEnabled = canRedo } }
    /// Places the style bar above the main bar when there is no room below.
    var styleBarAbove = false { didSet { if styleBarAbove != oldValue { rebuildLayout() } } }

    static let mainBarHeight: CGFloat = 40
    static let styleBarHeight: CGFloat = 36
    static let gap: CGFloat = 6

    let mainBar = OverlayHUDBar()
    let styleBar = OverlayHUDBar()
    private var toolButtons: [AnnotationTool: OverlayHUDButton] = [:]
    private var undoButton: OverlayHUDButton!
    private var redoButton: OverlayHUDButton!
    private var actionButtons: [OverlayHUDButton] = []
    private var cancelButton: OverlayHUDButton!
    private var doneButton: OverlayHUDButton!
    private var startScrollButton: OverlayHUDButton!
    private var sizeButtons: [StrokeSize: OverlayHUDButton] = [:]
    private var colorButtons: [OverlayHUDButton] = []
    private var favoriteButtons: [OverlayHUDButton] = []
    private var sampleButton: OverlayHUDButton!
    /// Speak After Each Shape, after the tools; shown once `showSpokenLabels(_:)` says how it stands.
    private var spokenLabelsButton: OverlayHUDButton!
    private let spokenLabelsDot = AttentionDot()
    private(set) var spokenLabels: SpokenLabelAvailability?

    /// The mark on the mic while the microphone is off for NeatShot in System Settings.
    private final class AttentionDot: NSView {
        override func draw(_ dirtyRect: NSRect) {
            Theme.attentionMark.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
    }
    private var optionButtons: [Option: OverlayHUDButton] = [:]

    /// The next overlay's toolbar, built while nothing waits for it: its forty buttons take about 5 ms to build, on
    /// the way from the capture shortcut to the overlay. Main thread.
    /// Its labels' language is checked: checks switch it.
    private static var prepared: (toolbar: OverlayToolbarView, language: Bundle)?
    static func takePrepared() -> OverlayToolbarView {
        defer { prepared = nil }
        guard let prepared, prepared.language === L10n.bundle else { return OverlayToolbarView() }
        return prepared.toolbar
    }
    static func prepareNext() {
        if prepared?.language !== L10n.bundle { prepared = (OverlayToolbarView(), L10n.bundle) }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(L("Annotation Tools"))
        setOverlayIdentifier("overlay.toolbar")
        mainBar.adoptRecordingBarLook(radius: Self.mainBarHeight / 2)
        styleBar.adoptRecordingBarLook(radius: Self.styleBarHeight / 2)
        styleBar.setOverlayIdentifier("overlay.styleBar")
        // Sizes, colors and fill read as the active tool's style, not as more tools.
        styleBar.setAccessibilityElement(true)
        styleBar.setAccessibilityRole(.group)
        styleBar.setAccessibilityLabel(L("Style"))
        addSubview(mainBar)
        addSubview(styleBar)
        buildButtons()
        rebuildLayout()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Clicks between the two bars fall through to the canvas.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    private func button(_ kind: OverlayHUDButton.Kind, symbol: String?, label: String, shortcut: String? = nil, identifier: String, action: Selector) -> OverlayHUDButton {
        let button = OverlayHUDButton(kind: kind, symbol: symbol, label: label, identifier: identifier, target: self, action: action)
        button.shortcut = shortcut
        button.toolTip = nil
        button.animatesStates = true
        button.onHover = { [weak self] button, inside in
            guard let self else { return }
            self.delegate?.toolbarDidHover(inside ? self.convert(button.bounds, from: button) : nil, title: button.label, shortcut: button.shortcut)
        }
        return button
    }

    private func buildButtons() {
        for tool in AnnotationTool.toolbarOrder {
            let toolButton = button(.icon, symbol: tool.symbolName, label: tool.title, shortcut: tool.shortcut,
                                    identifier: "overlay.tool." + String(describing: tool), action: #selector(toolClicked(_:)))
            toolButton.tag = tool.rawValue
            toolButtons[tool] = toolButton
        }
        undoButton = button(.icon, symbol: "arrow.uturn.backward", label: L("Undo"), shortcut: "⌘Z", identifier: "overlay.undo", action: #selector(undoClicked))
        redoButton = button(.icon, symbol: "arrow.uturn.forward", label: L("Redo"), shortcut: "⇧⌘Z", identifier: "overlay.redo", action: #selector(redoClicked))
        undoButton.isEnabled = false; redoButton.isEnabled = false
        actionButtons = [
            button(.icon, symbol: "text.viewfinder", label: L("Recognize Text & QR Codes"), identifier: "overlay.ocr", action: #selector(ocrClicked)),
            button(.icon, symbol: "pin", label: L("Pin to Screen"), identifier: "overlay.pin", action: #selector(pinClicked)),
            button(.icon, symbol: "wand.and.stars", label: L("Beautify"), identifier: "overlay.beautify", action: #selector(beautifyClicked)),
            button(.icon, symbol: "square.and.arrow.down", label: L("Save"), shortcut: "⌘S", identifier: "overlay.save", action: #selector(saveClicked))
        ]
        cancelButton = button(.icon, symbol: "xmark", label: L("Exit"), shortcut: "ESC", identifier: "overlay.cancel", action: #selector(cancelClicked))
        cancelButton.iconTint = OverlayStyle.cancel
        doneButton = button(.done, symbol: "checkmark", label: L("Done and Copy"), shortcut: "Enter", identifier: "overlay.done", action: #selector(doneClicked))
        startScrollButton = OverlayHUDButton(kind: .primaryText, symbol: "arrow.down.to.line.compact", text: L("Start Scrolling Capture"),
                                             label: L("Start Scrolling Capture"), identifier: "overlay.scroll.start", target: self, action: #selector(doneClicked))
        startScrollButton.shortcut = "Enter"
        startScrollButton.animatesStates = true
        startScrollButton.fillRadius = 15

        for size in StrokeSize.allCases {
            let dot = button(.dot, symbol: nil, label: size.title, identifier: "overlay.style.size.\(size.rawValue)", action: #selector(sizeClicked(_:)))
            dot.tag = size.rawValue
            dot.dotDiameter = [6, 10, 14][size.rawValue]
            sizeButtons[size] = dot
        }
        for (index, entry) in Theme.palette.enumerated() {
            let swatch = button(.swatch, symbol: nil, label: entry.name, identifier: "overlay.style.color.\(index)", action: #selector(colorClicked(_:)))
            swatch.tag = index
            swatch.swatchColor = entry.color
            colorButtons.append(swatch)
        }
        sampleButton = button(.icon, symbol: "eyedropper", label: L("Pick a Color from the Screen"), identifier: "overlay.style.color.sample",
                              action: #selector(sampleClicked))
        spokenLabelsButton = button(.icon, symbol: "mic", label: L("Speak After Each Shape"), identifier: "overlay.spokenLabels",
                                    action: #selector(spokenLabelsClicked))
        spokenLabelsDot.isHidden = true
        spokenLabelsButton.addSubview(spokenLabelsDot)
        buildOptionButtons()
    }

    /// Shows the mic as Speak After Each Shape stands; nil hides it.
    func showSpokenLabels(_ availability: SpokenLabelAvailability?) {
        let shown = (spokenLabels == nil) != (availability == nil)
        spokenLabels = availability
        if let availability {
            switch availability {
            case .on: spokenLabelsButton.symbol = "mic.fill"
            case .off: spokenLabelsButton.symbol = "mic.slash"
            case .needsMicrophone, .microphoneDenied: spokenLabelsButton.symbol = "mic"
            }
            spokenLabelsButton.iconTint = availability == .on ? Theme.hudBrand : nil
            spokenLabelsDot.isHidden = availability != .microphoneDenied
            // The label is what the hover tooltip says.
            switch availability {
            case .on: spokenLabelsButton.label = L("Speak After Each Shape: On")
            case .off, .needsMicrophone: spokenLabelsButton.label = L("Speak After Each Shape: Off")
            case .microphoneDenied: spokenLabelsButton.label = L("Microphone access is off. Turn it on in System Settings › Privacy & Security › Microphone.")
            }
            spokenLabelsButton.setAccessibilityValue(availability == .on ? L("On") : L("Off"))
        }
        if shown { rebuildLayout() }
    }

    /// Offers the colors pinned in `settings` after the palette, and remembers the eyedropper's colors there.
    func useColors(from settings: AppSettings) {
        colorSettings = settings
        favoriteColors = settings.favoriteColors.compactMap { NSColor(hexString: $0) }
    }

    private func buildFavoriteButtons() {
        // The palette's own colors are there already.
        let favorites = favoriteColors.filter { color in !Theme.palette.contains { Self.same($0.color, color) } }
        favoriteButtons = favorites.prefix(AppSettings.maxFavoriteColors).enumerated().map { index, color in
            let swatch = button(.swatch, symbol: nil, label: color.hexString, identifier: "overlay.style.favorite.\(index)", action: #selector(favoriteClicked(_:)))
            swatch.tag = index
            swatch.swatchColor = color
            return swatch
        }
    }

    private func option(_ value: Option, label: String, identifier: String, glyph: @escaping (NSRect, NSColor) -> Void) {
        let option = button(.icon, symbol: nil, label: label, identifier: identifier, action: #selector(optionClicked(_:)))
        option.glyph = glyph
        optionButtons[value] = option
    }

    /// The style options' glyphs preview what the renderer draws.
    private func buildOptionButtons() {
        option(.fill(.none), label: FillStyle.none.title, identifier: "overlay.style.stroke") { rect, color in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 2.5, dy: 2.5), xRadius: 2, yRadius: 2)
            path.lineWidth = 1.8; color.setStroke(); path.stroke()
        }
        option(.fill(.translucent), label: FillStyle.translucent.title, identifier: "overlay.style.fill") { rect, color in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 2.5, dy: 2.5), xRadius: 2, yRadius: 2)
            color.withAlphaComponent(0.45).setFill(); path.fill()
            path.lineWidth = 1.8; color.setStroke(); path.stroke()
        }
        option(.fill(.solid), label: FillStyle.solid.title, identifier: "overlay.style.solid") { rect, color in
            color.setFill(); NSBezierPath(roundedRect: rect.insetBy(dx: 1.6, dy: 1.6), xRadius: 2.5, yRadius: 2.5).fill()
        }
        for style in ArrowStyle.allCases {
            option(.arrow(style), label: style.title, identifier: "overlay.style.arrow.\(style.rawValue)") { rect, color in
                // A small arrow drawn by the renderer at twice the size, scaled down: its head keeps its proportions.
                var arrow = AnnotationItem(tool: .arrow, color: color, size: .small, startPoint: NSPoint(x: 3, y: 3), endPoint: NSPoint(x: 29, y: 29),
                                           arrowStyle: style)
                if style == .curved { arrow.curve = -0.35 }
                NSGraphicsContext.saveGraphicsState()
                let transform = NSAffineTransform()
                transform.translateX(by: rect.minX, yBy: rect.minY)
                transform.scale(by: 0.5)
                transform.concat()
                AnnotationRenderer.draw(arrow, in: NSRect(x: 0, y: 0, width: 32, height: 32), assets: RenderAssets())
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        for style in TextStyle.allCases {
            option(.text(style), label: L("Text Style: %@", style.title), identifier: "overlay.style.textStyle.\(style.rawValue)") { [weak self] rect, color in
                Self.drawTextStyleGlyph(style, color: self?.selectedColor ?? color, foreground: color, in: rect)
            }
        }
        for style in StepStyle.allCases {
            option(.step(style), label: L("Counter: %@", style.title), identifier: "overlay.style.step.\(style.rawValue)") { rect, color in
                let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
                circle.lineWidth = 1.5; color.setStroke(); circle.stroke()
                let label = style.label(1) as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(10, .bold), .foregroundColor: color]
                let size = label.size(withAttributes: attributes)
                label.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
            }
        }
        for shape in SpotlightShape.allCases {
            option(.spotlight(shape), label: L("Spotlight: %@", shape.title), identifier: "overlay.style.spotlight.\(shape.rawValue)") { rect, color in
                Self.drawSpotlightGlyph(shape, color: color, in: rect)
            }
        }
        option(.snapToText, label: L("Snap to text lines"), identifier: "overlay.style.snapToText") { rect, color in
            // Lines of text, the middle one under a band.
            color.withAlphaComponent(0.45).setFill()
            NSRect(x: rect.minX + 1, y: rect.midY - 3.5, width: rect.width - 4, height: 7).fill()
            color.setFill()
            for (row, width) in [(0, rect.width - 2), (1, rect.width - 6), (2, rect.width - 9)] {
                NSRect(x: rect.minX + 2, y: rect.maxY - 3.5 - CGFloat(row) * 5.5, width: width - 2, height: 1.6).fill()
            }
        }
        for shape in MosaicShape.allCases {
            option(.mosaic(shape), label: shape.title, identifier: "overlay.style.mosaic.\(shape.rawValue)") { rect, color in
                // Checks, inside a thick stroke or a rectangle.
                NSGraphicsContext.saveGraphicsState()
                if shape == .rectangle {
                    NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 2.5), xRadius: 2, yRadius: 2).addClip()
                } else {
                    let stroke = NSBezierPath()
                    stroke.move(to: NSPoint(x: rect.minX + 3, y: rect.minY + 4))
                    stroke.curve(to: NSPoint(x: rect.maxX - 3, y: rect.maxY - 4), controlPoint1: NSPoint(x: rect.midX + 2, y: rect.minY + 1),
                                 controlPoint2: NSPoint(x: rect.midX - 2, y: rect.maxY - 1))
                    let cgStroke = stroke.cgPath.copy(strokingWithWidth: 6, lineCap: .round, lineJoin: .round, miterLimit: 10)
                    NSBezierPath(cgPath: cgStroke).addClip()
                }
                for row in 0..<4 {
                    for column in 0..<4 {
                        color.withAlphaComponent((row + column) % 2 == 0 ? 1 : 0.35).setFill()
                        NSRect(x: rect.minX + CGFloat(column) * 4, y: rect.minY + CGFloat(row) * 4, width: 4, height: 4).fill()
                    }
                }
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        for strength in RedactionStrength.allCases {
            option(.strength(strength), label: L("Strength: %@", strength.title), identifier: "overlay.style.strength.\(strength.rawValue)") { rect, color in
                // Checks as coarse as the strength: Light's are fine, Strong's large.
                let count = [6, 4, 2][strength.rawValue]
                let side = min(rect.width, rect.height), cell = side / CGFloat(count)
                let square = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: square.insetBy(dx: 1, dy: 1), xRadius: 2.5, yRadius: 2.5).addClip()
                for row in 0..<count {
                    for column in 0..<count {
                        color.withAlphaComponent((row + column) % 2 == 0 ? 1 : 0.35).setFill()
                        NSRect(x: square.minX + CGFloat(column) * cell, y: square.minY + CGFloat(row) * cell, width: cell, height: cell).fill()
                    }
                }
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }

    /// A dimmed square with the bright shape cut out.
    private static func drawSpotlightGlyph(_ shape: SpotlightShape, color: NSColor, in rect: NSRect) {
        let frame = rect.insetBy(dx: 1, dy: 1), hole = rect.insetBy(dx: 4.5, dy: 4.5)
        let dim = NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3)
        dim.append(shape == .ellipse ? NSBezierPath(ovalIn: hole) : NSBezierPath(roundedRect: hole, xRadius: 2, yRadius: 2))
        dim.windingRule = .evenOdd
        color.withAlphaComponent(0.55).setFill(); dim.fill()
        let edge = shape == .ellipse ? NSBezierPath(ovalIn: hole) : NSBezierPath(roundedRect: hole, xRadius: 2, yRadius: 2)
        edge.lineWidth = 1.2; color.setStroke(); edge.stroke()
    }

    /// An "A" in a text style: `color` is the annotation color, `foreground` the button's.
    private static func drawTextStyleGlyph(_ style: TextStyle, color: NSColor, foreground: NSColor, in rect: NSRect) {
        let item = AnnotationItem(tool: .text, color: color, size: .small, text: "A", textStyle: style)
        let text = "A" as NSString
        var attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(11, .bold), .foregroundColor: foreground]
        let size = text.size(withAttributes: attributes)
        let origin = NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2)
        switch style {
        case .plain: break
        case .white, .block:
            let (letters, label) = AnnotationRenderer.textColors(item)
            label?.setFill(); NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1.5), xRadius: 3, yRadius: 3).fill()
            attributes[.foregroundColor] = letters
        case .marker:
            // Stronger than on a screenshot, to show on the dark bar.
            color.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.minX + 1, y: rect.midY - 5, width: rect.width - 2, height: 8), xRadius: 1.5, yRadius: 1.5).fill()
            attributes[.foregroundColor] = AnnotationRenderer.textColors(item).text
        case .outline:
            var outline = attributes
            outline[.strokeColor] = AnnotationRenderer.textContrast(item)
            outline[.strokeWidth] = AnnotationRenderer.outlineWidth
            text.draw(at: origin, withAttributes: outline)
            attributes[.foregroundColor] = color
        case .shadow:
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.9)
            shadow.shadowBlurRadius = 2.5
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            attributes[.shadow] = shadow
        case .mono:
            // "A_" in monospace, in a box outlined on the dark bar: the label itself would vanish there.
            let box = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 2), xRadius: 3, yRadius: 3)
            box.lineWidth = 1; foreground.withAlphaComponent(0.7).setStroke(); box.stroke()
            let code = "A_" as NSString
            let mono: [NSAttributedString.Key: Any] = [.font: Theme.mono(10, .bold), .foregroundColor: AnnotationRenderer.textColors(item).text]
            let codeSize = code.size(withAttributes: mono)
            code.draw(at: NSPoint(x: rect.midX - codeSize.width / 2, y: rect.midY - codeSize.height / 2), withAttributes: mono)
            return
        }
        text.draw(at: origin, withAttributes: attributes)
    }

    // MARK: Layout

    /// Size of the whole toolbar for the current layout and style tool.
    private(set) var mainBarSize: NSSize = .zero
    /// The tool whose options the style bar shows; nil while it is hidden.
    private var shownStyleTool: AnnotationTool?

    private func rebuildLayout() {
        let styleWasShown = !styleBar.isHidden && window != nil
        let previousStyleTool = shownStyleTool
        mainBar.subviews.forEach { $0.removeFromSuperview() }
        styleBar.subviews.forEach { $0.removeFromSuperview() }
        var x: CGFloat = 5
        var dividers: [CGFloat] = []
        func place(_ button: OverlayHUDButton, in bar: NSView, height: CGFloat, marginLeft: CGFloat = 0) {
            x += marginLeft
            let size = button.kind == .icon ? (bar === mainBar ? NSSize(width: 32, height: 30) : NSSize(width: 26, height: 24)) : button.intrinsicContentSize
            // Concentric with the capsule bars' ends.
            if button.kind != .swatch { button.fillRadius = size.height / 2 }
            button.frame = NSRect(x: x, y: (height - size.height) / 2, width: size.width, height: size.height)
            bar.addSubview(button)
            x += size.width + 2
        }
        func divider(margin: CGFloat) { x += margin; dividers.append(x); x += 1 + margin + 2 }

        switch layout {
        case .annotate:
            for tool in AnnotationTool.toolbarOrder { place(toolButtons[tool]!, in: mainBar, height: Self.mainBarHeight) }
            if spokenLabels != nil {
                place(spokenLabelsButton, in: mainBar, height: Self.mainBarHeight)
                let side: CGFloat = 6, bounds = spokenLabelsButton.bounds
                spokenLabelsDot.frame = NSRect(x: bounds.maxX - side - 5, y: spokenLabelsButton.isFlipped ? 4 : bounds.maxY - side - 4, width: side, height: side)
            }
            divider(margin: 5)
            place(undoButton, in: mainBar, height: Self.mainBarHeight)
            place(redoButton, in: mainBar, height: Self.mainBarHeight)
            divider(margin: 5)
            if !insertsImage {
                for action in actionButtons { place(action, in: mainBar, height: Self.mainBarHeight) }
                divider(margin: 5)
            }
            doneButton.label = insertsImage ? L("Insert Screenshot") : L("Done and Copy")
            place(cancelButton, in: mainBar, height: Self.mainBarHeight)
            place(doneButton, in: mainBar, height: Self.mainBarHeight, marginLeft: 2)
        case .scrolling:
            place(cancelButton, in: mainBar, height: Self.mainBarHeight)
            divider(margin: 4)
            place(startScrollButton, in: mainBar, height: Self.mainBarHeight)
        }
        mainBar.dividers = dividers
        mainBarSize = NSSize(width: x - 2 + 5, height: Self.mainBarHeight)

        // Style bar: sizes | colors | the tool's own options (fill, arrow, text, counter or mosaic style) | a blur's or mosaic's strength.
        var styleWidth: CGFloat = 0
        if layout == .annotate, let tool = styleTool {
            x = 10
            var styleDividers: [CGFloat] = []
            func group(_ buttons: [OverlayHUDButton]) {
                guard !buttons.isEmpty else { return }
                if x > 10 { x -= 4; styleDividers.append(x + 2); x += 1 + 8 }
                for button in buttons { place(button, in: styleBar, height: Self.styleBarHeight); x += 4 }
            }
            if offersSizes { group(StrokeSize.allCases.map { sizeButtons[$0]! }) }
            if tool.supportsColorSelection { group(colorButtons + favoriteButtons + [sampleButton]) }
            group(options(for: tool).map { optionButtons[$0]! })
            if offersStrength { group(RedactionStrength.allCases.map { optionButtons[.strength($0)]! }) }
            styleBar.dividers = styleDividers
            styleWidth = x - 6 + 10
        }
        styleBar.isHidden = styleWidth == 0
        shownStyleTool = styleBar.isHidden ? nil : styleTool
        // Another tool's options cross-fade in place; the bar itself fades in when it first shows.
        if !styleBar.isHidden, shownStyleTool != previousStyleTool {
            if styleWasShown { RecordingMotion.crossFade(styleBar) } else if window != nil { RecordingMotion.appear(styleBar, duration: 0.16) }
        }

        let width = max(mainBarSize.width, styleWidth)
        let height = Self.mainBarHeight + (styleBar.isHidden ? 0 : Self.gap + Self.styleBarHeight)
        setFrameSize(NSSize(width: width, height: height))
        if styleBarAbove {
            mainBar.frame = NSRect(x: 0, y: 0, width: mainBarSize.width, height: Self.mainBarHeight)
            styleBar.frame = NSRect(x: 0, y: Self.mainBarHeight + Self.gap, width: styleWidth, height: Self.styleBarHeight)
        } else {
            mainBar.frame = NSRect(x: 0, y: height - Self.mainBarHeight, width: mainBarSize.width, height: Self.mainBarHeight)
            styleBar.frame = NSRect(x: 0, y: 0, width: styleWidth, height: Self.styleBarHeight)
        }
        syncStyle()
        needsDisplay = true
    }

    /// Whether the style tool has sizes: a blur, a spotlight and a mosaic box have none.
    var offersSizes: Bool {
        guard let tool = styleTool, tool != .blur, tool != .spotlight else { return false }
        return tool != .mosaic || (selectedTool == .mosaic ? mosaicShape : selectedMosaicShape) == .brush
    }

    /// Whether the style tool hides at a strength (`strength`): a blur or a mosaic.
    var offersStrength: Bool { styleTool == .blur || styleTool == .mosaic }

    /// The options `tool` offers after its sizes and colors, before its strength.
    private func options(for tool: AnnotationTool) -> [Option] {
        switch tool {
        case .rectangle, .ellipse: return FillStyle.allCases.map { .fill($0) }
        case .arrow: return ArrowStyle.allCases.map { .arrow($0) }
        case .text: return TextStyle.allCases.map { .text($0) }
        case .step: return StepStyle.allCases.map { .step($0) }
        case .mosaic where selectedTool == .mosaic: return MosaicShape.allCases.map { .mosaic($0) }
        case .spotlight: return SpotlightShape.allCases.map { .spotlight($0) }
        case .highlighter where selectedTool == .highlighter: return [.snapToText]
        default: return []
        }
    }

    /// Frames of the visible bars in this view's coordinates (for shadows).
    var barFrames: [NSRect] { [mainBar.frame] + (styleBar.isHidden ? [] : [styleBar.frame]) }

    private func syncStyle() {
        for (tool, button) in toolButtons { button.isOn = tool == selectedTool }
        for (size, button) in sizeButtons { button.isOn = size == selectedSize }
        for (index, swatch) in colorButtons.enumerated() { swatch.isOn = Self.same(Theme.palette[index].color, selectedColor) }
        for swatch in favoriteButtons { swatch.isOn = Self.same(swatch.swatchColor, selectedColor) }
        for (option, button) in optionButtons {
            switch option {
            case .fill(let value): button.isOn = value == fill
            case .arrow(let value): button.isOn = value == arrowStyle
            case .text(let value): button.isOn = value == textStyle
            case .step(let value): button.isOn = value == stepStyle
            case .mosaic(let value): button.isOn = value == mosaicShape
            case .spotlight(let value): button.isOn = value == spotlightShape
            case .snapToText: button.isOn = snapsToText
            case .strength(let value): button.isOn = value == strength
            }
            // Glyphs show the selected color.
            button.needsDisplay = true
        }
    }

    static func same(_ a: NSColor, _ b: NSColor) -> Bool {
        guard let ca = a.usingColorSpace(.sRGB), let cb = b.usingColorSpace(.sRGB) else { return a == b }
        return abs(ca.redComponent - cb.redComponent) < 0.02 && abs(ca.greenComponent - cb.greenComponent) < 0.02
            && abs(ca.blueComponent - cb.blueComponent) < 0.02
    }

    // MARK: Actions

    func selectTool(_ tool: AnnotationTool?) {
        selectedTool = tool
        styleTool = tool
        syncStyle()
        delegate?.toolbarDidSelectTool(tool)
    }

    @objc private func toolClicked(_ sender: OverlayHUDButton) {
        guard let tool = AnnotationTool(rawValue: sender.tag) else { return }
        selectTool(selectedTool == tool ? nil : tool)
    }
    @objc private func undoClicked() { delegate?.toolbarDidClickUndo() }
    @objc private func redoClicked() { delegate?.toolbarDidClickRedo() }
    @objc private func ocrClicked() { delegate?.toolbarDidClickOCR() }
    @objc private func pinClicked() { delegate?.toolbarDidClickPin() }
    @objc private func beautifyClicked() { delegate?.toolbarDidClickBeautify() }
    @objc private func saveClicked() { delegate?.toolbarDidClickSave() }
    @objc private func cancelClicked() { delegate?.toolbarDidClickCancel() }
    @objc private func doneClicked() { delegate?.toolbarDidClickDone() }
    @objc private func spokenLabelsClicked() { delegate?.toolbarDidClickSpokenLabels() }

    @objc private func sizeClicked(_ sender: OverlayHUDButton) {
        guard let size = StrokeSize(rawValue: sender.tag) else { return }
        selectedSize = size
        delegate?.toolbarDidSelectSize(size)
    }

    @objc private func colorClicked(_ sender: OverlayHUDButton) {
        selectedColor = Theme.palette[sender.tag].color
        delegate?.toolbarDidSelectColor(selectedColor)
    }

    @objc private func favoriteClicked(_ sender: OverlayHUDButton) {
        selectedColor = sender.swatchColor
        delegate?.toolbarDidSelectColor(selectedColor)
    }

    /// The eyedropper: a color picked anywhere on screen becomes the annotation color and a recent one.
    @objc private func sampleClicked() {
        ScreenColorSampler.show { [weak self] color in
            guard let self, let color else { return }
            self.colorSettings.rememberColor(color.hexString)
            self.selectedColor = color
            self.delegate?.toolbarDidSelectColor(color)
        }
    }

    @objc private func optionClicked(_ sender: OverlayHUDButton) {
        guard let option = optionButtons.first(where: { $0.value === sender })?.key else { return }
        select(option)
    }

    /// Chooses a style option, as a click on it does.
    func select(_ option: Option) {
        switch option {
        case .fill(let value): fill = value
        case .arrow(let value): arrowStyle = value
        case .text(let value): textStyle = value
        case .step(let value): stepStyle = value
        case .mosaic(let value): mosaicShape = value
        case .spotlight(let value): spotlightShape = value
        case .snapToText: snapsToText.toggle()
        case .strength(let value): strength = value
        }
        delegate?.toolbarDidChangeOption(option)
    }
}
