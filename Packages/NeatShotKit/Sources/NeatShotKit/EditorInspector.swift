import Cocoa
import UniformTypeIdentifiers

/// Small helpers shared by the inspector panes.
private func sectionTitle(_ text: String) -> NSTextField { makeLabel(text, size: 13, weight: .bold) }
private func fieldLabel(_ text: String) -> NSTextField { makeLabel(text, size: 12, color: Theme.secondaryText) }

private func segmented(_ labels: [String], target: AnyObject, action: Selector, identifier: String, label: String) -> NSSegmentedControl {
    let control = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: target, action: action)
    control.font = Theme.font(12)
    control.segmentDistribution = .fillEqually
    control.translatesAutoresizingMaskIntoConstraints = false
    control.setAccessibilityLabel(label)
    editorTag(control, identifier)
    return control
}

/// A control whose segments are glyphs; each glyph's description names it for VoiceOver and its tooltip.
private func imageSegments(_ images: [NSImage], target: AnyObject, action: Selector, identifier: String, label: String) -> NSSegmentedControl {
    let control = NSSegmentedControl(images: images, trackingMode: .selectOne, target: target, action: action)
    control.segmentDistribution = .fillEqually
    control.translatesAutoresizingMaskIntoConstraints = false
    control.setAccessibilityLabel(label)
    for (index, image) in images.enumerated() { control.setToolTip(image.accessibilityDescription, forSegment: index) }
    editorTag(control, identifier)
    return control
}

/// A segment glyph, drawn in black as a template: the control tints it.
private func styleGlyph(_ name: String, draw: @escaping (NSRect) -> Void) -> NSImage {
    let image = NSImage(size: NSSize(width: 22, height: 16), flipped: false) { rect in draw(rect); return true }
    image.isTemplate = true
    image.accessibilityDescription = name
    return image
}

/// The shared color panel sends to whichever pane opened it last. Its target isn't retained,
/// so a pane must detach before its editor goes away.
private enum EditorColorPanel {
    private static weak var client: AnyObject?

    static func open(for target: AnyObject, action: Selector, color: NSColor) {
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.isContinuous = false
        panel.color = color
        panel.setTarget(target)
        panel.setAction(action)
        client = target
        panel.orderFront(nil)
    }

    static func release(_ target: AnyObject) {
        guard client === target, NSColorPanel.sharedColorPanelExists else { return }
        NSColorPanel.shared.setTarget(nil)
        NSColorPanel.shared.setAction(nil)
        client = nil
    }
}

/// A label on the left and a control on the right.
private func row(_ label: String, _ control: NSView) -> NSStackView {
    let stack = NSStackView.horizontal([fieldLabel(label), Spacer(), control], spacing: 12)
    stack.translatesAutoresizingMaskIntoConstraints = false
    return stack
}

/// A vertical stack with standard inspector padding that fills the pane's width.
private func paddedStack(_ views: [NSView], spacing: CGFloat, insets: NSEdgeInsets) -> NSStackView {
    let stack = NSStackView.vertical(views, spacing: spacing, alignment: .leading)
    stack.edgeInsets = insets
    stack.translatesAutoresizingMaskIntoConstraints = false
    for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -(insets.left + insets.right)).isActive = true }
    return stack
}

// MARK: - Annotate

final class EditorAnnotatePane: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var onCaptureImage: (() -> Void)?
    /// The rows only some tools or crop mode show, in their order below the size. Each is made the first time it's
    /// shown: made and laid out with the rest while hidden, they were most of the time an editor took to open.
    private enum Part: Int, CaseIterable { case fontSize, fill, arrow, textStyle, step, mosaic, strength, spotlight, snap, actions, crop }

    private let canvas: ProjectCanvasView
    private let titleLabel = sectionTitle("")
    private let statusLabel = fieldLabel("")
    private var swatches: [SwatchButton] = []
    private let customColor = SymbolButton(symbol: "plus", label: L("Custom Color…"), style: .toolbar, side: 24)
    private let sampleColor = SymbolButton(symbol: "eyedropper", label: L("Pick a Color from the Screen"), style: .toolbar, side: 24)
    private let favoriteToggle = SymbolButton(symbol: "star", label: L("Add to Favorites"), style: .toolbar, side: 24)
    private let favoriteRow = NSStackView()
    private let favoriteLabel = fieldLabel(L("Favorites"))
    private let recentRow = NSStackView()
    private let recentLabel = fieldLabel(L("Recent"))
    private var colorBlock: NSStackView!
    private var sizeRow: NSStackView!
    private var sizeLabel: NSTextField!
    private var sizeControl: NSSegmentedControl!
    private var styleSection: NSStackView!
    private static let insets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
    private var parts: [Part: NSView] = [:]
    // Made with their parts.
    private var fontSizeField: NSTextField!
    private var fontSizeStepper: NSStepper!
    private var fillControl: NSSegmentedControl!
    private var arrowControl: NSSegmentedControl!
    private var textStyleControl: NSSegmentedControl!
    private var stepControl: NSSegmentedControl!
    private var mosaicControl: NSSegmentedControl!
    private var strengthControl: NSSegmentedControl!
    private var spotlightControl: NSSegmentedControl!
    private var snapCheckbox: NSButton!
    private var cropRatioPopup: NSPopUpButton!
    private var outputPopup: NSPopUpButton!
    private var outputValue: NSTextField!
    /// Image Size's choices: shares of the original.
    private static let outputScales: [CGFloat] = [1, 0.75, 0.5, 0.25]
    private let table = EditorLayersTable()
    private let emptyLayers = fieldLabel(L("No annotations yet. Choose a tool above and drag on the screenshot."))
    private var rows: [AnnotationItem] = []
    private var updatingSelection = false
    private static let layerType = NSPasteboard.PasteboardType("com.lionheart.enshort.layer")

    init(canvas: ProjectCanvasView) {
        self.canvas = canvas
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        let header = NSStackView.horizontal([titleLabel, Spacer(), statusLabel], spacing: 8)

        swatches = Theme.palette.enumerated().map { index, entry in
            let swatch = SwatchButton(color: entry.color, name: entry.name, side: 24, target: self, action: #selector(paletteChosen(_:)))
            swatch.tag = index
            // Its key, as the tools show theirs.
            swatch.toolTip = "\(entry.name) \(index + 1)"
            editorTag(swatch, "editor.style.color.\(index)")
            return swatch
        }
        customColor.target = self; customColor.action = #selector(openColorPanel)
        editorTag(customColor, "editor.style.color.custom")
        let paletteRow = NSStackView.horizontal(swatches + [customColor], spacing: 8)
        // The eyedropper and the star that pins the current color sit by the block's title.
        sampleColor.target = self; sampleColor.action = #selector(sampleScreenColor)
        editorTag(sampleColor, "editor.style.color.sample")
        favoriteToggle.target = self; favoriteToggle.action = #selector(favoriteToggled)
        editorTag(favoriteToggle, "editor.style.color.favorite")
        let colorTitle = NSStackView.horizontal([fieldLabel(L("Color")), Spacer(), favoriteToggle, sampleColor], spacing: 4)
        favoriteRow.orientation = .horizontal; favoriteRow.spacing = 6
        let favoriteLine = NSStackView.horizontal([favoriteLabel, favoriteRow], spacing: 8)
        recentRow.orientation = .horizontal; recentRow.spacing = 6
        let recentLine = NSStackView.horizontal([recentLabel, recentRow], spacing: 8)
        colorBlock = NSStackView.vertical([colorTitle, paletteRow, favoriteLine, recentLine], spacing: 8)
        colorTitle.widthAnchor.constraint(equalTo: colorBlock.widthAnchor).isActive = true

        sizeControl = segmented(StrokeSize.allCases.map(\.title), target: self, action: #selector(sizeChosen), identifier: "editor.style.size", label: L("Size"))
        // At least 156 wide. English labels need more: a fixed width let them run past the inspector edge, and
        // equal segments as wide as "Medium" squeezed the "Font Size" label.
        sizeControl.segmentDistribution = .fillProportionally
        sizeControl.widthAnchor.constraint(greaterThanOrEqualToConstant: 156).isActive = true
        sizeControl.toolTip = L("[ and ] change the size")
        sizeLabel = fieldLabel(L("Stroke"))
        sizeRow = NSStackView.horizontal([sizeLabel, Spacer(), sizeControl], spacing: 12)

        // The rest of the style's rows are added by `show(_:_:)`, after these.
        styleSection = paddedStack([header, colorBlock, sizeRow], spacing: 14, insets: Self.insets)
        let line = editorFill(Theme.line)

        let addImage = SymbolButton(symbol: "photo.badge.plus", label: L("Add Image…"), side: 24, target: self, action: #selector(showAddImageMenu(_:)))
        editorTag(addImage, "editor.layers.addImage")
        let layersHeader = NSStackView.horizontal([sectionTitle(L("Layers")), Spacer(), fieldLabel(L("Drag to reorder")), addImage], spacing: 8)
        let column = NSTableColumn(identifier: .init("layer"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.rowHeight = 30
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.backgroundColor = .clear
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([Self.layerType])
        table.draggingDestinationFeedbackStyle = .gap
        table.onDelete = { [weak self] in self?.canvas.deleteSelection() }
        table.setAccessibilityLabel(L("Layers"))
        editorTag(table, "editor.layers")
        let tableScroll = NSScrollView()
        tableScroll.documentView = table
        tableScroll.drawsBackground = false
        tableScroll.hasVerticalScroller = true
        tableScroll.autohidesScrollers = true
        tableScroll.translatesAutoresizingMaskIntoConstraints = false
        emptyLayers.maximumNumberOfLines = 3
        emptyLayers.lineBreakMode = .byWordWrapping
        emptyLayers.preferredMaxLayoutWidth = 260

        for view in [styleSection!, line, layersHeader, tableScroll, emptyLayers] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            styleSection.topAnchor.constraint(equalTo: topAnchor),
            styleSection.leadingAnchor.constraint(equalTo: leadingAnchor),
            styleSection.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.topAnchor.constraint(equalTo: styleSection.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
            layersHeader.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 14),
            layersHeader.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            layersHeader.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            tableScroll.topAnchor.constraint(equalTo: layersHeader.bottomAnchor, constant: 6),
            tableScroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            tableScroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            tableScroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            emptyLayers.topAnchor.constraint(equalTo: layersHeader.bottomAnchor, constant: 10),
            emptyLayers.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            emptyLayers.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        ])
        // Only the rows for what's shown: all of them at once are taller than the window, which the first layout would grow.
        refresh()
    }

    /// Shows or hides `part`, making it and putting it in its place the first time it's shown. True when it's shown.
    @discardableResult
    private func show(_ part: Part, _ shown: Bool) -> Bool {
        if parts[part] == nil {
            guard shown else { return false }
            let view = make(part)
            view.translatesAutoresizingMaskIntoConstraints = false
            // After the title, the color and the size, and the parts before it that were made.
            styleSection.insertArrangedSubview(view, at: 3 + parts.keys.filter { $0.rawValue < part.rawValue }.count)
            view.widthAnchor.constraint(equalTo: styleSection.widthAnchor, constant: -(Self.insets.left + Self.insets.right)).isActive = true
            parts[part] = view
        }
        parts[part]?.isHidden = !shown
        return shown
    }

    private func make(_ part: Part) -> NSView {
        // These labels sit above their controls: some languages' segment labels need the inspector's whole width.
        func stacked(_ label: String, _ control: NSSegmentedControl) -> NSStackView {
            let stack = NSStackView.vertical([fieldLabel(label), control], spacing: 8)
            control.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            return stack
        }
        switch part {
        case .fontSize:
            // Text takes any size in points; the sizes above are its quick picks.
            let range = AnnotationItem.fontSizes
            fontSizeStepper = NSStepper()
            fontSizeStepper.minValue = Double(range.lowerBound); fontSizeStepper.maxValue = Double(range.upperBound)
            fontSizeStepper.increment = 1; fontSizeStepper.valueWraps = false
            fontSizeStepper.target = self; fontSizeStepper.action = #selector(fontSizeStepped)
            fontSizeStepper.setAccessibilityLabel(L("Font Size"))
            editorTag(fontSizeStepper, "editor.style.fontSizeStepper")
            fontSizeField = NSTextField()
            fontSizeField.font = Theme.mono(12)
            fontSizeField.alignment = .right
            fontSizeField.target = self; fontSizeField.action = #selector(fontSizeTyped)
            fontSizeField.cell?.sendsActionOnEndEditing = true
            fontSizeField.setAccessibilityLabel(L("Font Size"))
            fontSizeField.widthAnchor.constraint(equalToConstant: 48).isActive = true
            editorTag(fontSizeField, "editor.style.fontSize")
            return NSStackView.horizontal([Spacer(), fontSizeField, fieldLabel("pt"), fontSizeStepper], spacing: 6)
        case .fill:
            fillControl = segmented([L("Outline"), L("Translucent"), L("Solid")], target: self, action: #selector(fillChosen),
                                    identifier: "editor.style.fill", label: L("Fill"))
            for style in FillStyle.allCases { fillControl.setToolTip(style.title, forSegment: style.rawValue) }
            return stacked(L("Fill"), fillControl)
        case .arrow:
            arrowControl = imageSegments(ArrowStyle.allCases.map { style in
                styleGlyph(style.title) { rect in
                    var arrow = AnnotationItem(tool: .arrow, color: .black, size: .small, startPoint: NSPoint(x: 4, y: 6), endPoint: NSPoint(x: 40, y: 26),
                                               arrowStyle: style)
                    if style == .curved { arrow.curve = -0.3 }
                    // Drawn at twice the size and scaled down: the head keeps its proportions.
                    NSGraphicsContext.saveGraphicsState()
                    let transform = NSAffineTransform()
                    transform.scale(by: 0.5)
                    transform.concat()
                    AnnotationRenderer.draw(arrow, in: NSRect(x: 0, y: 0, width: rect.width * 2, height: rect.height * 2), assets: RenderAssets())
                    NSGraphicsContext.restoreGraphicsState()
                }
            }, target: self, action: #selector(arrowChosen), identifier: "editor.style.arrow", label: L("Arrow Style"))
            return stacked(L("Arrow Style"), arrowControl)
        case .textStyle:
            textStyleControl = imageSegments(TextStyle.allCases.map { style in styleGlyph(style.title) { Self.drawTextStyle(style, in: $0) } },
                                             target: self, action: #selector(textStyleChosen), identifier: "editor.style.textStyle", label: L("Text Style"))
            return stacked(L("Text Style"), textStyleControl)
        case .step:
            stepControl = segmented(["123", "ABC", "abc"], target: self, action: #selector(stepStyleChosen), identifier: "editor.style.step", label: L("Counter"))
            for style in StepStyle.allCases { stepControl.setToolTip(style.title, forSegment: style.rawValue) }
            return stacked(L("Counter"), stepControl)
        case .mosaic:
            mosaicControl = segmented([L("Brush"), L("Rectangle")], target: self, action: #selector(mosaicShapeChosen),
                                      identifier: "editor.style.mosaic", label: L("Shape"))
            for shape in MosaicShape.allCases { mosaicControl.setToolTip(shape.title, forSegment: shape.rawValue) }
            return stacked(L("Shape"), mosaicControl)
        case .strength:
            strengthControl = segmented(RedactionStrength.allCases.map(\.title), target: self, action: #selector(strengthChosen),
                                        identifier: "editor.style.strength", label: L("Strength"))
            strengthControl.toolTip = L("[ and ] change the strength")
            return stacked(L("Strength"), strengthControl)
        case .spotlight:
            spotlightControl = segmented(SpotlightShape.allCases.map(\.title), target: self, action: #selector(spotlightShapeChosen),
                                         identifier: "editor.style.spotlight", label: L("Shape"))
            return stacked(L("Shape"), spotlightControl)
        case .snap:
            snapCheckbox = NSButton(checkboxWithTitle: L("Snap to text lines"), target: self, action: #selector(snapChosen))
            snapCheckbox.font = Theme.font(12)
            snapCheckbox.toolTip = L("A highlighter stroke drawn along a line of text becomes a band over its words.")
            editorTag(snapCheckbox, "editor.style.snapToText")
            return snapCheckbox
        case .actions:
            let front = ENButton(L("Bring to Front"), style: .secondary, size: .small, target: self, action: #selector(bringToFront))
            let duplicate = ENButton(L("Duplicate"), style: .secondary, size: .small, target: self, action: #selector(duplicateSelection))
            duplicate.toolTip = "⌘D"
            let delete = ENButton(L("Delete"), style: .danger, size: .small, target: self, action: #selector(deleteSelection))
            editorTag(front, "editor.bringToFront"); editorTag(duplicate, "editor.duplicate"); editorTag(delete, "editor.delete")
            let actionsRow = NSStackView.horizontal([front, duplicate, delete], spacing: 8)
            // As wide as their titles: "Bring to Front" needs more than a third of the inspector.
            actionsRow.distribution = .fillProportionally
            return actionsRow
        case .crop:
            // Crop mode: the crop's shape, turning the image, and the export's size.
            cropRatioPopup = NSPopUpButton(frame: .zero, pullsDown: false)
            cropRatioPopup.addItems(withTitles: CropRatio.allCases.map(\.title))
            cropRatioPopup.target = self; cropRatioPopup.action = #selector(cropRatioChosen)
            cropRatioPopup.font = Theme.font(12)
            cropRatioPopup.setAccessibilityLabel(L("Aspect Ratio"))
            editorTag(cropRatioPopup, "editor.crop.ratio")
            let ratioRow = NSStackView.horizontal([fieldLabel(L("Aspect Ratio")), Spacer(), cropRatioPopup], spacing: 12)
            let turns: [(ImageTurn, String, String, String)] = [
                (.left, "rotate.left", L("Rotate Left %@", "⌘L"), "editor.crop.rotateLeft"),
                (.right, "rotate.right", L("Rotate Right %@", "⌘R"), "editor.crop.rotateRight"),
                (.horizontal, "arrow.left.and.right.righttriangle.left.righttriangle.right", L("Flip Horizontal"), "editor.crop.flipHorizontal"),
                (.vertical, "arrow.up.and.down.righttriangle.up.righttriangle.down", L("Flip Vertical"), "editor.crop.flipVertical")
            ]
            let turnButtons = turns.enumerated().map { index, entry -> SymbolButton in
                let button = SymbolButton(symbol: entry.1, label: entry.2, side: 30, target: self, action: #selector(turnChosen(_:)))
                button.tag = index
                editorTag(button, entry.3)
                return button
            }
            let turnRow = NSStackView.horizontal([fieldLabel(L("Rotate & Flip")), Spacer()] + turnButtons, spacing: 4)
            let resize = ENButton(L("Resize…"), style: .secondary, size: .small, target: self, action: #selector(resizeChosen))
            resize.toolTip = L("Resamples the image to a new size in pixels. The annotations and the crop follow.")
            editorTag(resize, "editor.crop.resize")
            let turnBlock = NSStackView.vertical([turnRow, resize], spacing: 8, alignment: .trailing)
            turnRow.widthAnchor.constraint(equalTo: turnBlock.widthAnchor).isActive = true
            outputPopup = NSPopUpButton(frame: .zero, pullsDown: false)
            outputPopup.target = self; outputPopup.action = #selector(outputChosen)
            outputPopup.font = Theme.font(12)
            outputPopup.setAccessibilityLabel(L("Image Size"))
            editorTag(outputPopup, "editor.crop.size")
            outputValue = makeLabel("", size: 12)
            outputValue.font = Theme.mono(12)
            editorTag(outputValue, "editor.crop.sizeValue")
            let sizeTitle = NSStackView.horizontal([fieldLabel(L("Image Size")), Spacer(), outputValue], spacing: 8)
            let outputRow = NSStackView.vertical([sizeTitle, outputPopup], spacing: 8)
            sizeTitle.widthAnchor.constraint(equalTo: outputRow.widthAnchor).isActive = true
            outputPopup.widthAnchor.constraint(equalTo: outputRow.widthAnchor).isActive = true
            let cropBlock = NSStackView.vertical([ratioRow, turnBlock, outputRow], spacing: 14)
            for row in [ratioRow, turnBlock, outputRow] { row.widthAnchor.constraint(equalTo: cropBlock.widthAnchor).isActive = true }
            return cropBlock
        }
    }

    /// The annotation whose style the controls show: the selection, else the tool's defaults.
    private var styledItem: AnnotationItem? { canvas.selectedItem }

    func refresh() {
        let item = styledItem
        let tool = item?.tool ?? canvas.tool
        titleLabel.stringValue = item?.tool.title ?? tool?.title ?? (canvas.isCropping ? L("Crop") : L("Style"))
        statusLabel.stringValue = item != nil ? L("%d selected", 1) : (tool != nil ? L("New annotations") : L("Nothing selected"))

        let color = item?.color ?? canvas.color
        let hex = color.hexString
        for swatch in swatches { swatch.isChosen = swatch.color.hexString == hex }
        let palette = Set(Theme.palette.map { $0.color.hexString })
        let favorites = AppSettings.shared.favoriteColors.filter { !palette.contains($0) }
        let recents = AppSettings.shared.recentColors.filter { !palette.contains($0) && !favorites.contains($0) }.prefix(8)
        for (row, label, values, name, menuTitle) in [(favoriteRow, favoriteLabel, favorites, "favorite", L("Remove from Favorites")),
                                                      (recentRow, recentLabel, Array(recents), "recent", L("Add to Favorites"))] {
            row.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for (index, value) in values.enumerated() {
                guard let swatchColor = NSColor(hexString: value) else { continue }
                let swatch = SwatchButton(color: swatchColor, name: value, side: 20, target: self, action: #selector(recentChosen(_:)))
                swatch.isChosen = value == hex
                swatch.menu = favoriteMenu(menuTitle, hex: value, enabled: name == "favorite" || favorites.count < AppSettings.maxFavoriteColors)
                editorTag(swatch, "editor.style.\(name).\(index)")
                row.addArrangedSubview(swatch)
            }
            label.superview?.isHidden = values.isEmpty
        }
        // The star pins the color shown, unless the palette has it or eight are pinned already.
        let pinned = favorites.contains(hex)
        favoriteToggle.symbolName = pinned ? "star.fill" : "star"
        favoriteToggle.isEnabled = pinned || (!palette.contains(hex) && favorites.count < AppSettings.maxFavoriteColors)
        favoriteToggle.setAccessibilityLabel(pinned ? L("Remove from Favorites") : L("Add to Favorites"))
        favoriteToggle.toolTip = pinned ? L("Remove from Favorites")
            : palette.contains(hex) ? L("Palette colors are always here. Pin a color of your own.")
            : favorites.count >= AppSettings.maxFavoriteColors ? L("Up to %d favorite colors. Remove one to add another.", AppSettings.maxFavoriteColors)
            : L("Add to Favorites")

        // A mosaic rectangle has no size.
        let mosaicRegion = tool == .mosaic && (item.map(\.isRegion) ?? (canvas.mosaicShape == .rectangle))
        colorBlock.isHidden = !(tool?.supportsColorSelection ?? true) || canvas.isCropping
        sizeRow.isHidden = tool == .blur || tool == .spotlight || tool == .image || mosaicRegion || canvas.isCropping
        let size = item?.size ?? canvas.strokeSize
        sizeControl.selectedSegment = size.rawValue
        if tool == .text {
            // A size in points of its own is none of the quick picks.
            let points = item?.textFontSize ?? canvas.fontSize ?? size.fontSize
            sizeControl.selectedSegment = StrokeSize.allCases.first { $0.fontSize == points }?.rawValue ?? -1
            if show(.fontSize, !canvas.isCropping) {
                if fontSizeField.currentEditor() == nil { fontSizeField.stringValue = "\(Int(points))" }
                fontSizeStepper.doubleValue = Double(points)
            }
        } else {
            show(.fontSize, false)
        }
        let isTextual = tool == .text || tool == .step
        sizeLabel.stringValue = isTextual ? L("Font Size") : L("Stroke")
        let labels = isTextual ? [L("Small"), L("Medium"), L("Large")] : StrokeSize.allCases.map(\.title)
        for (index, label) in labels.enumerated() { sizeControl.setLabel(label, forSegment: index) }
        if show(.fill, tool?.supportsFill ?? false) { fillControl.selectedSegment = (item?.fill ?? canvas.fill).rawValue }
        if show(.arrow, tool == .arrow) { arrowControl.selectedSegment = (item?.arrowStyle ?? canvas.arrowStyle).rawValue }
        if show(.textStyle, tool == .text) { textStyleControl.selectedSegment = (item?.textStyle ?? canvas.textStyle).rawValue }
        if show(.step, tool == .step) { stepControl.selectedSegment = (item?.stepStyle ?? canvas.stepStyle).rawValue }
        // Only new mosaics take a shape.
        if show(.mosaic, tool == .mosaic && item == nil) { mosaicControl.selectedSegment = canvas.mosaicShape.rawValue }
        if show(.strength, tool == .mosaic || tool == .blur) { strengthControl.selectedSegment = (item?.strength ?? canvas.strength).rawValue }
        if show(.spotlight, tool == .spotlight) { spotlightControl.selectedSegment = (item?.spotlightShape ?? canvas.spotlightShape).rawValue }
        if show(.snap, tool == .highlighter && item == nil) { snapCheckbox.state = canvas.snapsHighlighterToText ? .on : .off }
        show(.actions, item != nil)
        if show(.crop, canvas.isCropping) { refreshCrop() }

        rows = canvas.document.annotations.reversed()
        updatingSelection = true
        table.reloadData()
        if let id = canvas.selectedItem?.id, let index = rows.firstIndex(where: { $0.id == id }) {
            table.selectRowIndexes([index], byExtendingSelection: false)
            table.scrollRowToVisible(index)
        } else {
            table.deselectAll(nil)
        }
        updatingSelection = false
        emptyLayers.isHidden = !rows.isEmpty
    }

    // MARK: Style actions

    private func apply(color: NSColor) {
        canvas.changeStyle(color: color)
        refresh()
    }

    @objc private func paletteChosen(_ sender: SwatchButton) { apply(color: sender.color) }
    @objc private func recentChosen(_ sender: SwatchButton) { apply(color: sender.color) }

    /// The eyedropper: a color picked anywhere on screen becomes the annotation color and a recent one.
    @objc private func sampleScreenColor() {
        ScreenColorSampler.show { [weak self] color in
            guard let self, let color else { return }
            AppSettings.shared.rememberColor(color.hexString)
            self.apply(color: color)
        }
    }

    @objc private func favoriteToggled() {
        AppSettings.shared.toggleFavoriteColor((canvas.selectedItem?.color ?? canvas.color).hexString)
        refresh()
    }

    /// A swatch's right-click menu: pins a recent color, or unpins a favorite.
    private func favoriteMenu(_ title: String, hex: String, enabled: Bool) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let item = menu.addItem(withTitle: title, action: #selector(favoriteMenuChosen(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = hex
        item.isEnabled = enabled
        return menu
    }

    @objc private func favoriteMenuChosen(_ sender: NSMenuItem) {
        guard let hex = sender.representedObject as? String else { return }
        AppSettings.shared.toggleFavoriteColor(hex)
        refresh()
    }

    @objc private func openColorPanel() {
        EditorColorPanel.open(for: self, action: #selector(customColorChosen(_:)), color: canvas.selectedItem?.color ?? canvas.color)
    }

    func releaseColorPanel() { EditorColorPanel.release(self) }

    @objc private func customColorChosen(_ sender: NSColorPanel) {
        let color = sender.color.usingColorSpace(.sRGB) ?? sender.color
        AppSettings.shared.rememberColor(color.hexString)
        apply(color: color)
    }

    @objc private func sizeChosen() {
        canvas.changeStyle(size: StrokeSize(rawValue: sizeControl.selectedSegment) ?? .medium)
        refresh()
    }
    @objc private func fontSizeStepped() {
        canvas.changeFontSize(CGFloat(fontSizeStepper.doubleValue))
        refresh()
    }

    @objc private func fontSizeTyped() {
        if let points = Double(fontSizeField.stringValue.trimmingCharacters(in: .whitespaces)), points.isFinite { canvas.changeFontSize(CGFloat(points)) }
        refresh()
        // What was typed, kept within the sizes text may have, or the size again when it wasn't a number.
        fontSizeField.stringValue = "\(Int(fontSizeStepper.doubleValue))"
    }

    @objc private func fillChosen() { canvas.changeStyle(fill: FillStyle(rawValue: fillControl.selectedSegment) ?? FillStyle.none); refresh() }
    @objc private func arrowChosen() { canvas.changeStyle(arrowStyle: ArrowStyle(rawValue: arrowControl.selectedSegment) ?? .tapered); refresh() }
    @objc private func textStyleChosen() { canvas.changeStyle(textStyle: TextStyle(rawValue: textStyleControl.selectedSegment) ?? .plain); refresh() }
    @objc private func stepStyleChosen() { canvas.changeStyle(stepStyle: StepStyle(rawValue: stepControl.selectedSegment) ?? .numbers); refresh() }
    @objc private func spotlightShapeChosen() {
        canvas.changeStyle(spotlightShape: SpotlightShape(rawValue: spotlightControl.selectedSegment) ?? .rectangle)
        refresh()
    }
    /// Combining images: the chosen pictures become layers over the capture.
    @objc private func showAddImageMenu(_ sender: NSView) {
        let menu = NSMenu()
        let file = NSMenuItem(title: L("Add Image…"), action: #selector(addImageChosen), keyEquivalent: "i")
        file.target = self
        menu.addItem(file)
        file.keyEquivalent = "i"; file.keyEquivalentModifierMask = .command
        let capture = NSMenuItem(title: L("Insert Screenshot"), action: #selector(captureImageChosen), keyEquivalent: "i")
        capture.target = self
        menu.addItem(capture)
        capture.keyEquivalent = "i"; capture.keyEquivalentModifierMask = [.command, .shift]
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    @objc private func captureImageChosen() { onCaptureImage?() }

    @objc func addImageChosen() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.message = L("Choose images to add over the capture.")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self else { return }
            if !self.canvas.addImages(panel.urls.prefix(8).compactMap(ImageLayer.layer(contentsOf:))) {
                Toast.show(L("The image couldn't be added"), symbol: "exclamationmark.triangle")
            }
        }
    }

    @objc private func snapChosen() {
        canvas.snapsHighlighterToText = snapCheckbox.state == .on
        AppSettings.shared.highlighterSnapsToText = canvas.snapsHighlighterToText
    }
    @objc private func mosaicShapeChosen() { canvas.changeStyle(mosaicShape: MosaicShape(rawValue: mosaicControl.selectedSegment) ?? .brush); refresh() }
    @objc private func strengthChosen() { canvas.changeStyle(strength: RedactionStrength(rawValue: strengthControl.selectedSegment) ?? .medium); refresh() }

    // MARK: Crop, rotate and size

    private func refreshCrop() {
        cropRatioPopup.selectItem(at: CropRatio.allCases.firstIndex(of: canvas.cropRatio) ?? 0)
        let document = canvas.document
        let current = document.outputScale ?? 1
        // The usual shares, the current one if it's another, then a size of one's own.
        var scales = Self.outputScales
        if !scales.contains(where: { abs($0 - current) < 0.0005 }) { scales.insert(current, at: 0) }
        outputPopup.removeAllItems()
        for scale in scales {
            outputPopup.addItem(withTitle: "\(Int((scale * 100).rounded()))%")
            outputPopup.lastItem?.representedObject = NSNumber(value: Double(scale))
        }
        outputPopup.menu?.addItem(.separator())
        outputPopup.addItem(withTitle: L("Custom Width…"))
        outputPopup.selectItem(at: scales.firstIndex { abs($0 - current) < 0.0005 } ?? 0)
        outputValue.stringValue = Format.pixels(document.exportPixelSize) + " px"
    }

    @objc private func cropRatioChosen() {
        canvas.setCropRatio(CropRatio.allCases[max(0, cropRatioPopup.indexOfSelectedItem)])
        refresh()
    }

    @objc private func turnChosen(_ sender: NSButton) {
        canvas.turn(ImageTurn.allCases[sender.tag])
        refresh()
    }

    @objc private func outputChosen() {
        if let scale = (outputPopup.selectedItem?.representedObject as? NSNumber)?.doubleValue {
            canvas.setOutputScale(CGFloat(scale))
            refresh()
        } else {
            refresh()
            askOutputWidth()
        }
    }

    /// Custom Width…: the export's width in pixels; its height follows.
    private func askOutputWidth() {
        let document = canvas.document
        let full = document.exportPixelSize.width / (document.outputScale ?? 1)
        let alert = NSAlert()
        alert.messageText = L("Image Size")
        alert.informativeText = L("The exported image's width in pixels. Its height keeps the proportions.")
        let field = NSTextField(string: "\(Int(document.exportPixelSize.width))")
        field.frame = NSRect(x: 0, y: 0, width: 120, height: 24)
        field.setAccessibilityLabel(L("Width"))
        alert.accessoryView = field
        alert.addButton(withTitle: L("Resize"))
        alert.addButton(withTitle: L("Cancel"))
        alert.window.initialFirstResponder = field
        let resize: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn, let width = Double(field.stringValue.trimmingCharacters(in: .whitespaces)), width >= 1 else { return }
            self?.setOutputWidth(CGFloat(width), of: full)
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: resize) } else { resize(alert.runModal()) }
    }

    /// Resize…: the image's new size in pixels, as a percentage or a width and a height.
    @objc private func resizeChosen() {
        let fields = ResizeFields(original: canvas.pixelSize, pixelsPerPoint: canvas.document.scale)
        let alert = NSAlert()
        alert.messageText = L("Resize")
        alert.informativeText = L("The image is resampled to this size. The annotations and the crop follow.")
        alert.accessoryView = fields.view
        alert.addButton(withTitle: L("Resize"))
        alert.addButton(withTitle: L("Cancel"))
        let take = alert.buttons[0]
        fields.onChange = { [weak fields] in take.isEnabled = fields?.choice.isValid == true }
        fields.onChange?()
        alert.window.initialFirstResponder = fields.percentField
        let resize: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn, fields.choice.isValid else { return }
            self?.canvas.resize(to: fields.choice.size)
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: resize) } else { resize(alert.runModal()) }
    }

    /// Resizes the export to `width` pixels, of `full` at the original size.
    private func setOutputWidth(_ width: CGFloat, of full: CGFloat) {
        canvas.setOutputScale(width / max(1, full))
        refresh()
    }

    /// An "A" in a text style, as a template glyph: labels are boxes, the marker a band at half strength.
    private static func drawTextStyle(_ style: TextStyle, in rect: NSRect) {
        let text = "A" as NSString
        var attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(12, .bold), .foregroundColor: NSColor.black]
        let size = text.size(withAttributes: attributes)
        let origin = NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2)
        let box = NSBezierPath(roundedRect: rect.insetBy(dx: 3, dy: 0.5), xRadius: 3, yRadius: 3)
        switch style {
        case .plain: break
        case .white:
            let outline = NSBezierPath(roundedRect: rect.insetBy(dx: 3.5, dy: 1), xRadius: 2.5, yRadius: 2.5)
            outline.lineWidth = 1; NSColor.black.setStroke(); outline.stroke()
        case .block:
            NSColor.black.setFill(); box.fill()
            // The letter is cut out of the box.
            NSGraphicsContext.current?.compositingOperation = .destinationOut
        case .outline:
            attributes[.strokeColor] = NSColor.black
            attributes[.strokeWidth] = 7
        case .shadow:
            var shadow = attributes
            shadow[.foregroundColor] = NSColor.black.withAlphaComponent(0.35)
            text.draw(at: NSPoint(x: origin.x + 1.2, y: origin.y - 1.2), withAttributes: shadow)
        case .marker:
            NSColor.black.withAlphaComponent(0.35).setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.minX + 3, y: rect.midY - 5, width: rect.width - 6, height: 8), xRadius: 1.5, yRadius: 1.5).fill()
        case .mono:
            // "A_" in monospace, cut out of a box, like code.
            NSColor.black.setFill(); box.fill()
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            let code = "A_" as NSString
            let mono: [NSAttributedString.Key: Any] = [.font: Theme.mono(10, .bold), .foregroundColor: NSColor.black]
            let codeSize = code.size(withAttributes: mono)
            code.draw(at: NSPoint(x: rect.midX - codeSize.width / 2, y: rect.midY - codeSize.height / 2), withAttributes: mono)
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            return
        }
        text.draw(at: origin, withAttributes: attributes)
        NSGraphicsContext.current?.compositingOperation = .sourceOver
    }
    @objc private func bringToFront() { canvas.bringToFront(); refresh() }
    @objc private func duplicateSelection() { canvas.duplicateSelection(); refresh() }
    @objc private func deleteSelection() { canvas.deleteSelection(); refresh() }

    // MARK: Layers

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: EditorLayerCell.identifier, owner: nil) as? EditorLayerCell ?? EditorLayerCell()
        cell.configure(rows[row], selected: rows[row].id == canvas.selectedItem?.id)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { EditorLayerRowView() }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updatingSelection else { return }
        let row = table.selectedRow
        canvas.select(row >= 0 && row < rows.count ? rows[row].id : nil)
        refresh()
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.layerType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === table else { return [] }
        if dropOperation == .on { tableView.setDropRow(row, dropOperation: .above) }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let value = info.draggingPasteboard.pasteboardItems?.first?.string(forType: Self.layerType), let from = Int(value) else { return false }
        moveLayer(fromRow: from, toRow: row)
        return true
    }

    /// Moves the layer shown at `fromRow` so it appears above `toRow` (rows list the top layer first).
    func moveLayer(fromRow: Int, toRow: Int) {
        guard rows.indices.contains(fromRow) else { return }
        let target = toRow > fromRow ? toRow - 1 : toRow
        let count = rows.count
        canvas.moveAnnotation(rows[fromRow].id, to: count - 1 - max(0, min(target, count - 1)))
        refresh()
    }
}

final class EditorLayersTable: NSTableView {
    var onDelete: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { onDelete?() } else { super.keyDown(with: event) }
    }
}

private final class EditorLayerRowView: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override func drawSelection(in dirtyRect: NSRect) {
        Theme.brandTint.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 0), xRadius: 6, yRadius: 6).fill()
    }
}

private final class EditorLayerCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("editor.layerCell")
    private let glyph = makeLabel("", size: 12, weight: .bold, color: Theme.secondaryText)
    private let icon = NSImageView()
    private let name = makeLabel("", size: 12)
    private let dot = CardView(fill: .clear, border: nil, radius: 5)

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        glyph.alignment = .center
        icon.imageScaling = .scaleProportionallyDown
        let glyphHolder = NSView()
        glyphHolder.translatesAutoresizingMaskIntoConstraints = false
        for view in [glyph, icon] {
            view.translatesAutoresizingMaskIntoConstraints = false
            glyphHolder.addSubview(view)
            NSLayoutConstraint.activate([view.centerXAnchor.constraint(equalTo: glyphHolder.centerXAnchor), view.centerYAnchor.constraint(equalTo: glyphHolder.centerYAnchor)])
        }
        glyphHolder.size(width: 18, height: 18)
        dot.size(width: 10, height: 10)
        let stack = NSStackView.horizontal([glyphHolder, name, Spacer(), dot], spacing: 10)
        addSubview(stack)
        stack.pinEdges(to: self, insets: NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 10))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ item: AnnotationItem, selected: Bool) {
        name.stringValue = item.displayName
        name.font = Theme.font(12, selected ? .semibold : .regular)
        name.textColor = selected ? Theme.brandText : Theme.text
        let glyphColor = selected ? Theme.brandText : Theme.secondaryText
        switch item.tool {
        case .text: glyph.stringValue = "T"; glyph.isHidden = false; icon.isHidden = true
        case .step: glyph.stringValue = item.stepLabel; glyph.isHidden = false; icon.isHidden = true
        default:
            glyph.isHidden = true; icon.isHidden = false
            icon.image = NSImage.symbol(item.tool.symbolName, size: 12, weight: .medium)?.tinted(glyphColor)
        }
        glyph.textColor = glyphColor
        dot.fillColor = item.tool.supportsColorSelection ? item.color : Theme.strongLine
        setAccessibilityLabel(item.displayName)
    }
}

// MARK: - Beautify

final class EditorBeautifyPane: NSView {
    private let canvas: ProjectCanvasView
    private let enabledSwitch = NSSwitch()
    /// A window capture's own shadow (G30); only window captures have the row.
    private let windowShadowSwitch = NSSwitch()
    private var windowShadowRow: NSView!
    private let windowShadowNote = fieldLabel(L("A background frames the window on its own, without its shadow."))
    private var backgroundSwatches: [SwatchButton] = []
    private let customBackground = SymbolButton(symbol: "plus", label: L("Custom Color…"), style: .toolbar, side: 36)
    private var wallpaperSwatches: [EditorBackgroundSwatch] = []
    private let imageBackground = EditorBackgroundSwatch(name: L("Choose Image…"))
    private let desktopBackground = EditorBackgroundSwatch(name: L("Desktop Picture"))
    /// The background last made from the desktop picture, so it shows as that and not as a picture chosen.
    private var desktopImage: Data?
    private let ratioPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let paddingSlider = NSSlider(value: 64, minValue: 0, maxValue: 200, target: nil, action: nil)
    private let radiusSlider = NSSlider(value: 12, minValue: 0, maxValue: 40, target: nil, action: nil)
    private let shadowSlider = NSSlider(value: 40, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let paddingValue = makeLabel("", size: 12)
    private let radiusValue = makeLabel("", size: 12)
    private let shadowValue = makeLabel("", size: 12)
    private var alignmentButtons: [EditorAlignmentButton] = []
    private var presetButtons: [EditorPillButton] = []
    private let presetRows = NSStackView()
    private var savedPresets: [BeautifyPreset] = []
    private let autoApply = NSButton(checkboxWithTitle: L("Apply to new captures automatically"), target: nil, action: nil)
    /// Under `autoApply`: area, full-screen and scrolling captures stay plain.
    private let autoWindowsOnly = NSButton(checkboxWithTitle: L("Only window captures"), target: nil, action: nil)
    private lazy var saveDefault = EditorPillButton(L("Save as Default"), target: self, action: #selector(saveAsDefault))
    private lazy var savePreset = EditorPillButton(L("Save Preset…"), target: self, action: #selector(askPresetName))
    private lazy var importPreset = EditorPillButton(L("Import Preset…"), target: self, action: #selector(importAppearance))
    private lazy var exportPreset = EditorPillButton(L("Export Preset…"), target: self, action: #selector(exportAppearance))
    private var controls: [NSView] = []

    init(canvas: ProjectCanvasView) {
        self.canvas = canvas
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The style shown: the document's, else the default that switching on would apply.
    private var style: BeautifyStyle { canvas.document.beautify ?? AppSettings.shared.defaultBeautify }
    private var isOn: Bool { canvas.document.beautify?.enabled == true }

    private func build() {
        enabledSwitch.target = self; enabledSwitch.action = #selector(toggleEnabled)
        enabledSwitch.setAccessibilityLabel(L("Add Background"))
        editorTag(enabledSwitch, "editor.beautify.enabled")
        let header = NSStackView.horizontal([sectionTitle(L("Add Background")), Spacer(), enabledSwitch], spacing: 8)
        windowShadowSwitch.target = self; windowShadowSwitch.action = #selector(windowShadowToggled)
        windowShadowSwitch.setAccessibilityLabel(L("Window Shadow"))
        editorTag(windowShadowSwitch, "editor.beautify.windowShadow")
        windowShadowNote.maximumNumberOfLines = 2
        windowShadowNote.lineBreakMode = .byWordWrapping
        // 300 − 32 − 17 = 251 pt with a 17 pt legacy scroll bar.
        windowShadowNote.preferredMaxLayoutWidth = 250
        editorTag(windowShadowNote, "editor.beautify.windowShadowNote")
        let windowShadowLine = NSStackView.horizontal([sectionTitle(L("Window Shadow")), Spacer(), windowShadowSwitch], spacing: 8)
        let windowShadowBlock = NSStackView.vertical([windowShadowLine, windowShadowNote], spacing: 6)
        windowShadowLine.widthAnchor.constraint(equalTo: windowShadowBlock.widthAnchor).isActive = true
        windowShadowRow = windowShadowBlock

        backgroundSwatches = BeautifyStyle.backgrounds.enumerated().map { index, entry in
            let swatch = SwatchButton(color: NSColor(hexString: entry.hex) ?? .white, name: entry.name, side: 36, target: self, action: #selector(backgroundChosen(_:)))
            swatch.gradientEnd = entry.end.flatMap { NSColor(hexString: $0) }
            swatch.squared = true
            swatch.tag = index
            editorTag(swatch, "editor.beautify.background.\(index)")
            return swatch
        }
        customBackground.target = self; customBackground.action = #selector(openBackgroundPanel)
        editorTag(customBackground, "editor.beautify.background.custom")
        let cells: [NSView] = backgroundSwatches + [customBackground]
        let grid = NSGridView(views: stride(from: 0, to: cells.count, by: 6).map { start in
            var rowViews = Array(cells[start..<min(start + 6, cells.count)])
            while rowViews.count < 6 { rowViews.append(NSGridCell.emptyContentView) }
            return rowViews
        })
        // 6 × 36 + 5 × 6 = 246 pt, leaving room inside the 251 pt column when a 17 pt legacy scroll bar shows.
        grid.rowSpacing = 8; grid.columnSpacing = 6
        // Generated wallpapers, then the person's own picture.
        wallpaperSwatches = BeautifyWallpaper.allCases.enumerated().map { index, wallpaper in
            let swatch = EditorBackgroundSwatch(name: wallpaper.title) { rect in wallpaper.draw(in: rect) }
            swatch.target = self; swatch.action = #selector(wallpaperChosen(_:))
            swatch.tag = index
            editorTag(swatch, "editor.beautify.wallpaper.\(index)")
            return swatch
        }
        imageBackground.target = self; imageBackground.action = #selector(chooseBackgroundImage)
        imageBackground.symbol = "photo"
        editorTag(imageBackground, "editor.beautify.image")
        desktopBackground.target = self; desktopBackground.action = #selector(desktopChosen)
        desktopBackground.symbol = "menubar.dock.rectangle"
        editorTag(desktopBackground, "editor.beautify.desktop")
        loadDesktopPreview()
        let wallpaperCells: [NSView] = wallpaperSwatches + [desktopBackground, imageBackground]
        let wallpaperGrid = NSGridView(views: stride(from: 0, to: wallpaperCells.count, by: 6).map { start in
            var rowViews = Array(wallpaperCells[start..<min(start + 6, wallpaperCells.count)])
            while rowViews.count < 6 { rowViews.append(NSGridCell.emptyContentView) }
            return rowViews
        })
        // 6 × 36 + 5 × 6 = 246 pt, leaving room inside the 251 pt column when a 17 pt legacy scroll bar shows.
        wallpaperGrid.rowSpacing = 8; wallpaperGrid.columnSpacing = 6
        // Fixed columns: the stack is wider than six swatches, and a grid without them may stretch one.
        for column in 0..<6 { grid.column(at: column).width = 36; wallpaperGrid.column(at: column).width = 36 }
        let backgroundBlock = NSStackView.vertical([fieldLabel(L("Background")), grid, fieldLabel(L("Wallpaper")), wallpaperGrid], spacing: 8)

        ratioPopup.addItems(withTitles: BeautifyRatio.allCases.map(\.title))
        ratioPopup.target = self; ratioPopup.action = #selector(ratioChosen)
        ratioPopup.font = Theme.font(12)
        ratioPopup.setAccessibilityLabel(L("Aspect Ratio"))
        editorTag(ratioPopup, "editor.beautify.ratio")
        let ratioBlock = NSStackView.horizontal([fieldLabel(L("Aspect Ratio")), Spacer(), ratioPopup], spacing: 12)

        func slider(_ slider: NSSlider, _ value: NSTextField, _ title: String, _ identifier: String) -> NSStackView {
            slider.target = self; slider.action = #selector(sliderMoved(_:))
            slider.isContinuous = true
            slider.trackFillColor = Theme.brandMark
            slider.setAccessibilityLabel(title)
            editorTag(slider, identifier)
            value.font = Theme.mono(12)
            let top = NSStackView.horizontal([fieldLabel(title), Spacer(), value], spacing: 8)
            let block = NSStackView.vertical([top, slider], spacing: 6)
            top.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true
            slider.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true
            return block
        }
        let paddingBlock = slider(paddingSlider, paddingValue, L("Padding"), "editor.beautify.padding")
        let radiusBlock = slider(radiusSlider, radiusValue, L("Corner Radius"), "editor.beautify.radius")
        let shadowBlock = slider(shadowSlider, shadowValue, L("Shadow"), "editor.beautify.shadow")

        let names = [L("Top Left"), L("Top"), L("Top Right"), L("Left"), L("Center"), L("Right"), L("Bottom Left"), L("Bottom"), L("Bottom Right")]
        alignmentButtons = names.enumerated().map { index, name in
            let button = EditorAlignmentButton(target: self, action: #selector(alignmentChosen(_:)))
            button.tag = index
            button.toolTip = name
            button.setAccessibilityLabel(name)
            editorTag(button, "editor.beautify.align.\(index)")
            return button
        }
        let alignmentGrid = NSGridView(views: [Array(alignmentButtons[0..<3]), Array(alignmentButtons[3..<6]), Array(alignmentButtons[6..<9])])
        alignmentGrid.rowSpacing = 4; alignmentGrid.columnSpacing = 4
        let alignmentCard = CardView(fill: Theme.fill, border: nil, radius: 8)
        alignmentCard.addSubview(alignmentGrid)
        alignmentGrid.pinEdges(to: alignmentCard, insets: NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4))
        alignmentCard.setAccessibilityRole(.group)
        alignmentCard.setAccessibilityLabel(L("Alignment"))
        let balance = ENButton(L("Auto Balance"), style: .secondary, size: .small, target: self, action: #selector(autoBalance))
        balance.toolTip = L("Crops to what the screenshot shows, with even margins, and centers it")
        editorTag(balance, "editor.beautify.balance")
        let alignmentRow = NSStackView.horizontal([fieldLabel(L("Alignment")), Spacer(), NSStackView.vertical([alignmentCard, balance], spacing: 8, alignment: .trailing)],
                                                  spacing: 12)
        alignmentRow.alignment = .top

        presetButtons = BeautifyStyle.presets.enumerated().map { index, preset in
            let button = EditorPillButton(preset.name, target: self, action: #selector(presetChosen(_:)))
            button.tag = index
            editorTag(button, "editor.beautify.preset.\(index)")
            return button
        }
        saveDefault.dashed = true
        saveDefault.toolTip = L("New captures use this background when automatic beautify is on")
        editorTag(saveDefault, "editor.beautify.saveDefault")
        savePreset.dashed = true
        savePreset.toolTip = L("Keep this background to use again")
        editorTag(savePreset, "editor.beautify.savePreset")
        editorTag(importPreset, "editor.beautify.importPreset")
        editorTag(exportPreset, "editor.beautify.exportPreset")
        presetRows.orientation = .vertical
        presetRows.alignment = .leading
        presetRows.spacing = 8
        layoutPresets()
        autoApply.target = self; autoApply.action = #selector(autoApplyChanged)
        autoApply.font = Theme.font(12)
        editorTag(autoApply, "editor.beautify.autoApply")
        autoWindowsOnly.target = self; autoWindowsOnly.action = #selector(autoWindowsOnlyChanged)
        autoWindowsOnly.font = Theme.font(12)
        autoWindowsOnly.toolTip = L("Area, full-screen and scrolling captures stay plain.")
        editorTag(autoWindowsOnly, "editor.beautify.autoWindowsOnly")
        // Indented under Apply automatically, which it narrows.
        let windowsOnlyRow = NSStackView(views: [autoWindowsOnly])
        windowsOnlyRow.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        let presetLine = editorFill(Theme.line)
        presetLine.size(height: 1)
        let presetBlock = NSStackView.vertical([presetLine, fieldLabel(L("Presets")), presetRows, autoApply, windowsOnlyRow], spacing: 8)
        presetBlock.setCustomSpacing(4, after: autoApply)
        presetLine.widthAnchor.constraint(equalTo: presetBlock.widthAnchor).isActive = true
        presetBlock.setCustomSpacing(14, after: presetLine)

        controls = [backgroundBlock, ratioBlock, paddingBlock, radiusBlock, shadowBlock, alignmentRow]
        let stack = paddedStack([windowShadowRow, header, backgroundBlock, ratioBlock, paddingBlock, radiusBlock, shadowBlock, alignmentRow, presetBlock],
                                spacing: 18, insets: NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        stack.pinEdges(to: document)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        addSubview(scroll)
        scroll.pinEdges(to: self)
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
    }

    /// At most two pills per row, wrapping long translations and names within the inspector.
    private func layoutPresets() {
        savedPresets = AppSettings.shared.beautifyPresets
        let saved = savedPresets.enumerated().map { index, preset -> EditorPillButton in
            let button = EditorPillButton(preset.name, target: self, action: #selector(savedPresetChosen(_:)))
            button.tag = index
            editorTag(button, "editor.beautify.saved.\(index)")
            let menu = NSMenu()
            let export = NSMenuItem(title: L("Export Preset…"), action: #selector(exportSavedPreset(_:)), keyEquivalent: "")
            export.target = self; export.tag = index
            menu.addItem(export)
            let delete = NSMenuItem(title: L("Delete Preset"), action: #selector(deleteSavedPreset(_:)), keyEquivalent: "")
            delete.target = self
            delete.tag = index
            menu.addItem(delete)
            button.menu = menu
            return button
        }
        let pills = presetButtons + saved + [savePreset, saveDefault, importPreset, exportPreset]
        presetRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let available = max(240, (bounds.width > 0 ? bounds.width : 300) - 32 - 17)
        var row: [NSView] = [], width: CGFloat = 0
        for pill in pills {
            let wanted = pill.intrinsicContentSize.width
            if !row.isEmpty, row.count == 2 || width + 8 + wanted > available {
                presetRows.addArrangedSubview(NSStackView.horizontal(row, spacing: 8))
                row = []; width = 0
            }
            if !row.isEmpty { width += 8 }
            row.append(pill); width += wanted
        }
        if !row.isEmpty { presetRows.addArrangedSubview(NSStackView.horizontal(row, spacing: 8)) }
    }

    func refresh() {
        let style = self.style
        enabledSwitch.state = isOn ? .on : .off
        // Under a background the window is framed alone, and Shadow below sets the shadow.
        let windowShadow = canvas.document.windowShadow
        windowShadowRow.isHidden = windowShadow == nil
        windowShadowSwitch.state = windowShadow?.shown == true && !isOn ? .on : .off
        windowShadowSwitch.isEnabled = !isOn
        windowShadowNote.isHidden = !isOn
        let plain = style.wallpaper == nil && style.image == nil
        for (index, swatch) in backgroundSwatches.enumerated() {
            let entry = BeautifyStyle.backgrounds[index]
            swatch.isChosen = plain && entry.hex.uppercased() == style.background.uppercased() && entry.end?.uppercased() == style.gradientEnd?.uppercased()
        }
        for (index, swatch) in wallpaperSwatches.enumerated() { swatch.isChosen = style.image == nil && style.wallpaper == BeautifyWallpaper.allCases[index] }
        let fromDesktop = style.image != nil && style.image == desktopImage
        desktopBackground.isChosen = fromDesktop
        imageBackground.isChosen = style.image != nil && !fromDesktop
        imageBackground.painter = fromDesktop ? nil : style.image.map { data in { rect in
            var preview = BeautifyStyle()
            preview.image = data
            BeautifyRenderer.drawBackground(preview, in: rect)
        } }
        imageBackground.symbol = imageBackground.painter == nil ? "photo" : nil
        ratioPopup.selectItem(at: BeautifyRatio.allCases.firstIndex(of: style.ratio) ?? 0)
        paddingSlider.doubleValue = Double(style.padding)
        radiusSlider.doubleValue = Double(style.cornerRadius)
        shadowSlider.doubleValue = Double(style.shadow * 100)
        paddingValue.stringValue = L("%d px", Int(style.padding.rounded()))
        radiusValue.stringValue = L("%d px", Int(style.cornerRadius.rounded()))
        shadowValue.stringValue = "\(Int((style.shadow * 100).rounded()))%"
        for button in alignmentButtons { button.isChosen = button.tag == style.alignment }
        for (index, button) in presetButtons.enumerated() {
            var preset = BeautifyStyle.presets[index].style
            preset.enabled = style.enabled
            button.isChosen = isOn && preset == style
        }
        if savedPresets != AppSettings.shared.beautifyPresets { layoutPresets() }
        for case let row as NSStackView in presetRows.arrangedSubviews {
            for case let button as EditorPillButton in row.arrangedSubviews where button.action == #selector(savedPresetChosen(_:)) {
                var preset = savedPresets[button.tag].style
                preset.enabled = style.enabled
                button.isChosen = isOn && preset == style
            }
        }
        autoApply.state = AppSettings.shared.autoApplyBeautify ? .on : .off
        autoWindowsOnly.state = AppSettings.shared.autoBeautifiesWindowsOnly ? .on : .off
        autoWindowsOnly.isEnabled = autoApply.state == .on
        for view in controls { view.alphaValue = isOn ? 1 : 0.45 }
    }

    /// Any change switches the background on.
    private func update(continuous: Bool = false, _ change: (inout BeautifyStyle) -> Void) {
        var next = style
        change(&next)
        next.enabled = true
        canvas.setBeautify(next, continuous: continuous)
        refresh()
    }

    @objc private func windowShadowToggled() {
        canvas.setWindowShadowShown(windowShadowSwitch.state == .on)
        refresh()
    }

    @objc private func toggleEnabled() {
        if enabledSwitch.state == .on { update { _ in } }
        else if var current = canvas.document.beautify {
            current.enabled = false
            canvas.setBeautify(current)
            refresh()
        }
    }

    @objc private func backgroundChosen(_ sender: SwatchButton) {
        let entry = BeautifyStyle.backgrounds[sender.tag]
        update { $0.background = entry.hex; $0.gradientEnd = entry.end; $0.wallpaper = nil; $0.image = nil }
    }

    @objc private func wallpaperChosen(_ sender: NSButton) {
        let wallpaper = BeautifyWallpaper.allCases[sender.tag]
        update { $0 = $0.with(wallpaper) }
    }

    @objc private func chooseBackgroundImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = L("Choose a picture for the background")
        let open: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  self?.applyBackgroundImage(image) == true else {
                Toast.show(L("That picture can't be used as a background"), symbol: "exclamationmark.triangle")
                return
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: open) } else { open(panel.runModal()) }
    }

    /// The desktop picture of the screen the editor is on, as the background. A large one is prepared in the background.
    @objc private func desktopChosen() {
        guard let screen = window?.screen ?? NSScreen.main, let url = DesktopPicture.url(screen), let pixels = DesktopPicture.pixelCount(at: url) else {
            Toast.show(L("The desktop picture can't be used as a background"), symbol: "exclamationmark.triangle")
            return
        }
        CaptureWork.run(pixels: pixels, title: L("Preparing the desktop picture…"), {
            DesktopPicture.image(at: url, side: 2400).flatMap(BeautifyStyle.backgroundImage(from:))
        }) { [weak self] prepared in
            guard let self else { return }
            guard let prepared else {
                Toast.show(L("The desktop picture can't be used as a background"), symbol: "exclamationmark.triangle")
                return
            }
            self.desktopImage = prepared.data
            self.update { $0.image = prepared.data; $0.background = prepared.color; $0.gradientEnd = nil }
        }
    }

    /// The desktop picture's swatch shows it, read off the main thread.
    private func loadDesktopPreview() {
        guard let screen = NSScreen.main, let url = DesktopPicture.url(screen) else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let preview = DesktopPicture.image(at: url, side: 96) else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                let image = NSImage(cgImage: preview, size: .zero)
                self.desktopBackground.symbol = nil
                self.desktopBackground.painter = { rect in
                    // Filled, as the background is.
                    let scale = max(rect.width / CGFloat(preview.width), rect.height / CGFloat(preview.height))
                    let size = NSSize(width: CGFloat(preview.width) * scale, height: CGFloat(preview.height) * scale)
                    image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height),
                               from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
            }
        }
    }

    /// Makes `image` the background; false when it can't be prepared.
    @discardableResult
    func applyBackgroundImage(_ image: CGImage) -> Bool {
        guard let prepared = BeautifyStyle.backgroundImage(from: image) else { return false }
        update { $0.image = prepared.data; $0.background = prepared.color; $0.gradientEnd = nil }
        return true
    }

    @objc private func openBackgroundPanel() {
        EditorColorPanel.open(for: self, action: #selector(customBackgroundChosen(_:)), color: style.backgroundColor)
    }

    func releaseColorPanel() { EditorColorPanel.release(self) }

    @objc private func customBackgroundChosen(_ sender: NSColorPanel) {
        let hex = (sender.color.usingColorSpace(.sRGB) ?? sender.color).hexString
        update { $0.background = hex; $0.gradientEnd = nil; $0.wallpaper = nil; $0.image = nil }
    }

    @objc private func ratioChosen() {
        let ratio = BeautifyRatio.allCases[max(0, ratioPopup.indexOfSelectedItem)]
        update { $0.ratio = ratio }
    }

    @objc private func sliderMoved(_ sender: NSSlider) {
        let value = CGFloat(sender.doubleValue.rounded())
        update(continuous: true) { style in
            if sender === paddingSlider { style.padding = value }
            else if sender === radiusSlider { style.cornerRadius = value }
            else { style.shadow = value / 100 }
        }
        // Releasing the slider ends its undo step, so a quick second drag gets its own.
        if NSApp.currentEvent?.type == .leftMouseUp { canvas.endContinuousChange() }
    }

    @objc private func alignmentChosen(_ sender: NSButton) { update { $0.alignment = sender.tag } }

    @objc private func autoBalance() {
        if !canvas.autoBalance(style) { Toast.show(L("Centered. Its edges aren't one color, so there are no margins to even out.")) }
        refresh()
    }

    @objc private func savedPresetChosen(_ sender: NSButton) {
        guard savedPresets.indices.contains(sender.tag) else { return }
        let preset = savedPresets[sender.tag].style
        update { $0 = preset }
    }

    @objc private func importAppearance() {
        AppearancePreset.choose(in: window, screenshot: true) { [weak self] preset in
            guard let self, let style = preset.screenshot else { return }
            self.update { $0 = style }
            self.refresh()
        }
    }

    @objc private func exportAppearance() {
        AppearancePreset(name: canvas.document.title, screenshot: style).export(in: window)
    }

    @objc private func exportSavedPreset(_ sender: NSMenuItem) {
        guard savedPresets.indices.contains(sender.tag) else { return }
        let preset = savedPresets[sender.tag]
        AppearancePreset(name: preset.name, screenshot: preset.style).export(in: window)
    }

    @objc private func askPresetName() {
        let alert = NSAlert()
        alert.messageText = L("Save Preset")
        alert.informativeText = L("Name this background to use it again in any capture.")
        let field = NSTextField(string: L("Preset %d", savedPresets.count + 1))
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        field.setAccessibilityLabel(L("Preset Name"))
        alert.accessoryView = field
        alert.addButton(withTitle: L("Save"))
        alert.addButton(withTitle: L("Cancel"))
        alert.window.initialFirstResponder = field
        let save: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == .alertFirstButtonReturn { self?.savePreset(named: field.stringValue) }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: save) } else { save(alert.runModal()) }
    }

    /// Saves the shown background as a preset; one of the same name is replaced.
    func savePreset(named name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !trimmed.isEmpty else { return }
        var current = style
        current.enabled = true
        var presets = AppSettings.shared.beautifyPresets.filter { $0.name != trimmed }
        guard presets.count < BeautifyPreset.limit else {
            Toast.show(L("Delete a preset to save another"), symbol: "exclamationmark.triangle")
            return
        }
        presets.append(BeautifyPreset(name: trimmed, style: current))
        AppSettings.shared.beautifyPresets = presets
        refresh()
    }

    @objc private func deleteSavedPreset(_ sender: NSMenuItem) {
        var presets = AppSettings.shared.beautifyPresets
        guard presets.indices.contains(sender.tag) else { return }
        presets.remove(at: sender.tag)
        AppSettings.shared.beautifyPresets = presets
        refresh()
    }

    @objc private func presetChosen(_ sender: NSButton) {
        let preset = BeautifyStyle.presets[sender.tag].style
        update { $0 = preset }
    }

    @objc private func saveAsDefault() {
        var current = style
        current.enabled = true
        AppSettings.shared.defaultBeautify = current
        Toast.show(L("Saved as the default background"))
    }

    @objc private func autoApplyChanged() {
        AppSettings.shared.autoApplyBeautify = autoApply.state == .on
        autoWindowsOnly.isEnabled = autoApply.state == .on
        if autoApply.state == .on {
            var current = style
            current.enabled = true
            AppSettings.shared.defaultBeautify = current
        }
    }

    @objc private func autoWindowsOnlyChanged() { AppSettings.shared.autoBeautifiesWindowsOnly = autoWindowsOnly.state == .on }
}

/// A background choice drawn by `painter` (a wallpaper or the chosen picture), or a symbol, with a ring when chosen.
final class EditorBackgroundSwatch: NSButton {
    var isChosen = false { didSet { needsDisplay = true; setAccessibilityValue(isChosen ? L("Selected") : nil) } }
    var painter: ((NSRect) -> Void)? { didSet { needsDisplay = true } }
    var symbol: String? { didSet { needsDisplay = true } }

    init(name: String, side: CGFloat = 36, painter: ((NSRect) -> Void)? = nil) {
        self.painter = painter
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        title = ""; isBordered = false; toolTip = name; setAccessibilityLabel(name)
        translatesAutoresizingMaskIntoConstraints = false
        size(width: side, height: side)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let inner = bounds.insetBy(dx: isChosen ? 3.5 : 2, dy: isChosen ? 3.5 : 2)
        let path = NSBezierPath(roundedRect: inner, xRadius: 5, yRadius: 5)
        if let painter {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            painter(inner)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            (isHighlighted ? Theme.fill : Theme.card).setFill(); path.fill()
        }
        if let symbol, let image = NSImage.symbol(symbol, size: 15, weight: .medium)?.tinted(Theme.secondaryText) {
            image.draw(in: NSRect(x: bounds.midX - image.size.width / 2, y: bounds.midY - image.size.height / 2, width: image.size.width, height: image.size.height))
        }
        Theme.strongLine.setStroke()
        path.lineWidth = 1; path.stroke()
        if isChosen {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
            ring.lineWidth = 2
            Theme.text.setStroke(); ring.stroke()
        }
    }
}

/// One cell of the 3×3 alignment picker.
final class EditorAlignmentButton: NSButton {
    var isChosen = false { didSet { needsDisplay = true; setAccessibilityValue(isChosen ? L("Selected") : nil) } }
    init(target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        self.target = target; self.action = action
        title = ""; isBordered = false
        size(width: 22, height: 22)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4)
        if isChosen { Theme.brandMark.setFill(); path.fill() }
        else {
            (isHighlighted ? Theme.strongLine : Theme.card.withAlphaComponent(0.001)).setFill(); path.fill()
            Theme.strongLine.setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.midX - 2, y: bounds.midY - 2, width: 4, height: 4)).fill()
        }
    }
}

// MARK: - Info

final class EditorInfoPane: NSView, NSTextFieldDelegate {
    private let canvas: ProjectCanvasView
    var onRename: ((String) -> Void)?
    /// False for a document that isn't in history (a tutorial step's screenshot): it is named elsewhere and its
    /// text is never read, so the title is shown read-only and recognized text is left out.
    var isHistoryCapture = true { didSet { refresh() } }
    private let titleField = NSTextField()
    private let grid = NSGridView()
    private let textView = NSTextView()
    private let textScroll = NSScrollView()
    private let textCard = CardView(fill: Theme.fill, border: nil, radius: 8)
    private let textLine = editorFill(Theme.line)
    private var textHeader: NSStackView!
    private let noText = fieldLabel(L("No text has been recognized yet. NeatShot reads text in the background after each save."))
    private let copyText = ENButton(L("Copy Text"), style: .secondary, size: .small, symbol: "doc.on.doc")
    private let reveal = ENButton(L("Show in Finder"), style: .link, size: .small, symbol: "folder")

    init(canvas: ProjectCanvasView) {
        self.canvas = canvas
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        titleField.bezelStyle = .roundedBezel
        titleField.font = Theme.font(13)
        titleField.delegate = self
        titleField.target = self; titleField.action = #selector(titleCommitted)
        titleField.setAccessibilityLabel(L("Title"))
        editorTag(titleField, "editor.info.title")
        grid.rowSpacing = 8; grid.columnSpacing = 12
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = Theme.font(12)
        textView.textColor = Theme.text
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.setAccessibilityLabel(L("Recognized Text"))
        editorTag(textView, "editor.info.text")
        textScroll.documentView = textView
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.borderType = .noBorder
        textScroll.drawsBackground = false
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        textCard.addSubview(textScroll)
        textScroll.pinEdges(to: textCard)
        textCard.size(height: 180)
        noText.maximumNumberOfLines = 4
        noText.lineBreakMode = .byWordWrapping
        // 300 − 32 − 17 = 251 pt with a 17 pt legacy scroll bar.
        noText.preferredMaxLayoutWidth = 250
        copyText.target = self; copyText.action = #selector(copyRecognizedText)
        reveal.target = self; reveal.action = #selector(revealInFinder)
        editorTag(copyText, "editor.info.copyText"); editorTag(reveal, "editor.info.reveal")
        textHeader = NSStackView.horizontal([sectionTitle(L("Recognized Text")), Spacer(), copyText], spacing: 8)
        textLine.size(height: 1)
        let stack = paddedStack([fieldLabel(L("Title")), titleField, grid, textLine, textHeader, textCard, noText, reveal], spacing: 10,
                                insets: NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
        stack.setCustomSpacing(16, after: titleField)
        stack.setCustomSpacing(16, after: grid)
        stack.setCustomSpacing(16, after: textLine)
        textScroll.setAccessibilityElement(false)
        textCard.identifier = NSUserInterfaceItemIdentifier("editor.info.textCard")
        // Scrolls so the recognized text and Show in Finder stay reachable at the minimum window height.
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        stack.pinEdges(to: document)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        addSubview(scroll)
        scroll.pinEdges(to: self)
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
    }

    func refresh() {
        let document = canvas.document
        if titleField.currentEditor() == nil { titleField.stringValue = document.title }
        while grid.numberOfRows > 0 { grid.removeRow(at: 0) }
        var rows: [(String, String)] = [
            (L("Type"), document.kind?.title ?? L("Screenshot")),
            (L("Source"), document.sourceApp ?? "—"),
            (L("Export Size"), Format.pixels(document.exportPixelSize) + " px"),
            (L("Original"), Format.pixels(NSSize(width: document.logicalSize.width * document.scale, height: document.logicalSize.height * document.scale)) + " px"),
            (L("Created"), Format.dateTime(document.createdAt)),
            (L("Annotations"), "\(document.annotations.count)")
        ]
        if let frames = document.frameCount { rows.append((L("Frames"), "\(frames)")) }
        for (key, value) in rows {
            let valueLabel = makeLabel(value, size: 12, selectable: true)
            valueLabel.lineBreakMode = .byTruncatingMiddle
            grid.addRow(with: [fieldLabel(key), valueLabel])
        }
        grid.column(at: 0).xPlacement = .leading
        titleField.isEditable = isHistoryCapture
        titleField.isBezeled = isHistoryCapture
        titleField.drawsBackground = isHistoryCapture
        let entry = isHistoryCapture ? CaptureStore.shared.entry(document.id) : nil
        let text = entry?.recognizedText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        textView.string = text
        textLine.isHidden = !isHistoryCapture
        textHeader.isHidden = !isHistoryCapture
        textCard.isHidden = text.isEmpty
        noText.isHidden = !text.isEmpty || !isHistoryCapture
        copyText.isEnabled = !text.isEmpty
        reveal.isHidden = entry == nil
    }

    func controlTextDidEndEditing(_ obj: Notification) { titleCommitted() }
    @objc private func titleCommitted() {
        let title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { titleField.stringValue = canvas.document.title; return }
        if title != canvas.document.title { onRename?(title) }
    }

    @objc private func copyRecognizedText() {
        guard !textView.string.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(textView.string, forType: .string)
        Toast.show(L("Text copied"))
    }

    @objc private func revealInFinder() { CaptureActions.revealInFinder(canvas.document.id) }
}
