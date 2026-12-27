import Cocoa
import Vision

extension AppSettings {
    /// Whether "Copy All Text" keeps the original line breaks.
    var ocrKeepsLineBreaks: Bool {
        get { defaults.object(forKey: "ENShot.OCRKeepLineBreaks") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "ENShot.OCRKeepLineBreaks") }
    }
    /// Index into `OCRLanguageChoice.all`; 0 is Automatic, every language Vision reads.
    var ocrLanguageChoice: Int {
        get { defaults.object(forKey: "ENShot.OCRLanguage") as? Int ?? 0 }
        set { defaults.set(newValue, forKey: "ENShot.OCRLanguage") }
    }
}

/// Recognition language sets offered in the OCR window.
struct OCRLanguageChoice {
    let title: String
    let languages: RecognitionLanguages

    /// Automatic is every language Vision reads, detected; the others are read as they're listed.
    static var all: [OCRLanguageChoice] {
        [OCRLanguageChoice(title: L("Automatic"), languages: L10n.recognitionLanguages),
         OCRLanguageChoice(title: L("Simplified Chinese, English"), languages: .fixed(["zh-Hans", "en-US"])),
         OCRLanguageChoice(title: L("Traditional Chinese, English"), languages: .fixed(["zh-Hant", "en-US"])),
         OCRLanguageChoice(title: L("Japanese, English"), languages: .fixed(["ja-JP", "en-US"])),
         OCRLanguageChoice(title: L("English"), languages: .fixed(["en-US"]))]
    }
}

/// The screenshot with recognized blocks outlined. Clicking a block selects it.
/// A long capture is fitted to the width and scrolls, so its text stays readable.
final class OCRImageCanvas: NSView {
    var image: NSImage? { didSet { displayCache = nil; scrollOffset = 0; needsDisplay = true } }
    /// The image at the pixel size it is drawn at; see `displayImage(for:)`.
    private var displayCache: (size: NSSize, image: NSImage)?
    var blocks: [RecognizedBlock] = [] { didSet { hoveredBlock = nil; needsDisplay = true } }
    var codes: [RecognizedCode] = [] { didSet { needsDisplay = true } }
    var selectedBlock: Int? {
        didSet {
            if let selectedBlock, selectedBlock != oldValue, blocks.indices.contains(selectedBlock) { reveal(blocks[selectedBlock].box) }
            needsDisplay = true
        }
    }
    /// How far a long capture is scrolled down, in points.
    private(set) var scrollOffset: CGFloat = 0
    var onSelectBlock: ((Int) -> Void)?
    /// Keyboard: the arrow keys move the selection by one block, Space copies the selected block.
    var onMoveSelection: ((Int) -> Void)?
    var onCopySelection: (() -> Void)?
    private var hoveredBlock: Int?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // A scrolled long capture extends past the view; since macOS 14 views don't clip by default.
        clipsToBounds = true
        identifier = NSUserInterfaceItemIdentifier("ocr.canvas")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Screenshot with recognized text blocks"))
        setAccessibilityHelp(L("Arrow keys choose a block; Space copies it"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { !blocks.isEmpty }
    /// The focus ring follows the visible part of the image.
    private var focusRect: NSRect { imageRect.insetBy(dx: -2, dy: -2).intersection(bounds.insetBy(dx: 3, dy: 3)) }
    override var focusRingMaskBounds: NSRect { focusRect }
    override func drawFocusRingMask() { NSBezierPath(rect: focusRect).fill() }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .downArrow?, .rightArrow?: onMoveSelection?(1)
        case .upArrow?, .leftArrow?: onMoveSelection?(-1)
        default:
            if event.charactersIgnoringModifiers == " " && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                onCopySelection?()
            } else {
                super.keyDown(with: event)
            }
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private var area: NSRect { bounds.insetBy(dx: 24, dy: 28) }

    /// Where the image is drawn: fitted with a margin, never enlarged past 2×. An image that would be
    /// a thin strip that way (a scrolling capture) is fitted to the width and scrolled instead.
    var imageRect: NSRect {
        guard let image, image.size.width > 0, image.size.height > 0 else { return .zero }
        let area = self.area
        let fit = min(area.width / image.size.width, area.height / image.size.height, 2)
        guard isScrollable else {
            let size = NSSize(width: floor(image.size.width * fit), height: floor(image.size.height * fit))
            return NSRect(x: floor(bounds.midX - size.width / 2), y: floor(bounds.midY - size.height / 2), width: size.width, height: size.height)
        }
        let scale = min(area.width / image.size.width, 2)
        let size = NSSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))
        let offset = min(scrollOffset, max(0, size.height - area.height))
        return NSRect(x: floor(bounds.midX - size.width / 2), y: floor(area.maxY - size.height + offset), width: size.width, height: size.height)
    }

    var isScrollable: Bool {
        guard let image, image.size.width > 0, image.size.height > 0, area.width > 0, area.height > 0 else { return false }
        let fit = min(area.width / image.size.width, area.height / image.size.height, 2)
        return image.size.width * fit < area.width * 0.4 && image.size.height * min(area.width / image.size.width, 2) > area.height
    }

    private var maxScrollOffset: CGFloat {
        guard isScrollable else { return 0 }
        return max(0, imageRect.height - area.height)
    }

    private func setScrollOffset(_ offset: CGFloat) {
        let clamped = min(max(offset, 0), maxScrollOffset)
        guard clamped != scrollOffset else { return }
        scrollOffset = clamped
        needsDisplay = true
        noteFocusRingMaskChanged()
    }

    override func scrollWheel(with event: NSEvent) {
        guard isScrollable else { return super.scrollWheel(with: event) }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 16
        setScrollOffset(min(scrollOffset, maxScrollOffset) - delta)
    }

    /// Scrolls a long capture so the box (Vision coordinates), if off screen, is in the middle.
    func reveal(_ box: CGRect) {
        guard isScrollable else { return }
        let target = rect(for: box), visible = area
        guard target.maxY > visible.maxY || target.minY < visible.minY else { return }
        setScrollOffset(min(scrollOffset, maxScrollOffset) + (visible.midY - target.midY))
    }

    /// Converts a Vision box (normalized, bottom-left origin) into view coordinates.
    func rect(for box: CGRect) -> NSRect {
        let frame = imageRect
        return NSRect(x: frame.minX + box.minX * frame.width, y: frame.minY + box.minY * frame.height,
                      width: box.width * frame.width, height: box.height * frame.height)
    }

    func blockIndex(at point: NSPoint) -> Int? {
        blocks.indices.last { rect(for: blocks[$0].box).insetBy(dx: -4, dy: -4).contains(point) }
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.canvas.setFill()
        bounds.fill()
        guard let image else { return }
        let frame = imageRect
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.14); shadow.shadowBlurRadius = 20; shadow.shadowOffset = NSSize(width: 0, height: -6)
        shadow.set()
        NSColor.white.setFill(); frame.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .high
        if let display = displayImage(for: frame, of: image) {
            display.draw(in: frame)
        } else if let cg = image.cgImageValue, let context = NSGraphicsContext.current?.cgContext {
            // Too large to keep a screen-sized copy of a scrolled capture: draw only the part on screen.
            context.saveGState()
            context.clip(to: dirtyRect.intersection(bounds))
            context.interpolationQuality = .high
            context.draw(cg, in: frame)
            context.restoreGState()
        }

        for (index, block) in blocks.enumerated() {
            let box = rect(for: block.box).insetBy(dx: -4, dy: -3)
            guard box.intersects(dirtyRect) else { continue }
            let path = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
            if index == selectedBlock {
                Theme.brand.withAlphaComponent(0.16).setFill(); path.fill()
                Theme.brandPressed.setStroke(); path.lineWidth = 2
            } else if index == hoveredBlock {
                Theme.brand.withAlphaComponent(0.08).setFill(); path.fill()
                Theme.brand.setStroke(); path.lineWidth = 1.5
            } else {
                Theme.brand.withAlphaComponent(0.8).setStroke(); path.lineWidth = 1.5
            }
            path.stroke()
        }
        let qrBlue = NSColor(hex: 0x2F6FDB)
        for code in codes {
            let box = rect(for: code.box).insetBy(dx: -4, dy: -4)
            let path = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
            path.lineWidth = 2
            path.setLineDash([6, 4], count: 2, phase: 0)
            qrBlue.withAlphaComponent(0.12).setFill(); path.fill()
            qrBlue.setStroke(); path.stroke()
            let title = L("QR Code") as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(11, .semibold), .foregroundColor: NSColor.white]
            let size = title.size(withAttributes: attributes)
            let label = NSRect(x: box.minX, y: box.maxY + 4, width: size.width + 12, height: 20)
            qrBlue.setFill()
            NSBezierPath(roundedRect: label, xRadius: 5, yRadius: 5).fill()
            title.draw(at: NSPoint(x: label.minX + 6, y: label.midY - size.height / 2), withAttributes: attributes)
        }
        if isScrollable { drawScrollIndicator(frame) }
    }

    /// A slim bar showing which part of a long capture is on screen.
    private func drawScrollIndicator(_ frame: NSRect) {
        let track = NSRect(x: bounds.maxX - 10, y: area.minY, width: 4, height: area.height)
        let shown = min(1, area.height / max(frame.height, 1))
        let knobHeight = max(28, track.height * shown)
        let progress = maxScrollOffset > 0 ? min(scrollOffset, maxScrollOffset) / maxScrollOffset : 0
        let knob = NSRect(x: track.minX, y: track.maxY - knobHeight - (track.height - knobHeight) * progress, width: track.width, height: knobHeight)
        Theme.secondaryText.withAlphaComponent(0.45).setFill()
        NSBezierPath(roundedRect: knob, xRadius: 2, yRadius: 2).fill()
    }

    /// A large capture is drawn from a copy at its on-screen pixel size, so hovering blocks
    /// doesn't rescale the full image (a long capture can be 60 000 px tall) on every redraw.
    /// nil: a scrolled long capture whose copy would itself be too large; draw the visible part.
    private func displayImage(for frame: NSRect, of image: NSImage) -> NSImage? {
        let scale = window?.backingScaleFactor ?? 2
        let target = NSSize(width: ceil(frame.width * scale), height: ceil(frame.height * scale))
        if isScrollable && target.width * target.height > 4096 * 4096 { return nil }
        if let cache = displayCache, cache.size == target { return cache.image }
        var result = image
        if let cg = image.cgImageValue, target.width >= 1, target.height >= 1,
           CGFloat(cg.width) * CGFloat(cg.height) > target.width * target.height * 4,
           let space = CGColorSpace(name: CGColorSpace.sRGB),
           let context = CGContext(data: nil, width: Int(target.width), height: Int(target.height), bitsPerComponent: 8, bytesPerRow: 0,
                                   space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.interpolationQuality = .high
            context.draw(cg, in: CGRect(origin: .zero, size: target))
            if let small = context.makeImage() { result = NSImage(cgImage: small, size: frame.size) }
        }
        displayCache = (target, result)
        return result
    }

    override func mouseMoved(with event: NSEvent) {
        let index = blockIndex(at: convert(event.locationInWindow, from: nil))
        if index != hoveredBlock {
            setHoveredBlock(index)
            (index != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
        }
    }
    override func mouseExited(with event: NSEvent) {
        setHoveredBlock(nil)
        NSCursor.arrow.set()
    }

    /// Hovering redraws only the two blocks whose outline changes, not the whole screenshot.
    private func setHoveredBlock(_ index: Int?) {
        guard index != hoveredBlock else { return }
        let old = hoveredBlock
        hoveredBlock = index
        for changed in [old, index].compactMap({ $0 }) where blocks.indices.contains(changed) {
            let dirty = rect(for: blocks[changed].box).insetBy(dx: -6, dy: -5).integral
            #if DEBUG
            hoverInvalidationsForTesting.append(dirty)
            #endif
            setNeedsDisplay(dirty)
        }
    }
    #if DEBUG
    var hoverInvalidationsForTesting: [NSRect] = []
    func hoverForTesting(_ index: Int?) { setHoveredBlock(index) }
    #endif
    override func mouseDown(with event: NSEvent) {
        guard let index = blockIndex(at: convert(event.locationInWindow, from: nil)) else { return }
        window?.makeFirstResponder(self)
        onSelectBlock?(index)
    }
}

/// One recognized paragraph in the result list: a table cell, reused as the list scrolls.
private final class OCRBlockRow: NSView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ocr.blockRow")
    /// Insets around the text inside the card, and the gap below each card.
    static let verticalPadding: CGFloat = 16, gap: CGFloat = 6

    private(set) var index = 0
    private let card = CardView(fill: nil, border: Theme.line, radius: 8)
    private let label = makeLabel("", size: 13, lines: 0, selectable: true)
    private let copyButton: SymbolButton
    private let copiedLabel = makeLabel(L("Copied"), size: 12, weight: .semibold, color: Theme.brandText)
    private let labelWidth: NSLayoutConstraint
    private var cardBottom: NSLayoutConstraint!
    private var widths = OCRBlockRow.LabelWidths(normal: 200, copied: 200)

    init(target: AnyObject, action: Selector) {
        copyButton = SymbolButton(symbol: "doc.on.doc", label: L("Copy this block"), style: .toolbar, side: 24, target: target, action: action)
        labelWidth = label.widthAnchor.constraint(equalToConstant: 200)
        super.init(frame: .zero)
        identifier = Self.reuseIdentifier
        copyButton.pointSize = 12
        label.maximumNumberOfLines = 0
        copiedLabel.isHidden = true
        let row = NSStackView.horizontal([label, Spacer(), copiedLabel, copyButton], spacing: 10, alignment: .top)
        row.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 8)
        card.addSubview(row)
        row.pinEdges(to: card)
        addSubview(card)
        cardBottom = card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.gap)
        NSLayoutConstraint.activate([
            labelWidth, cardBottom,
            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: OCRWindowController.sidebarInset),
            card.widthAnchor.constraint(equalToConstant: OCRWindowController.sidebarWidth),
            card.topAnchor.constraint(equalTo: topAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(index: Int, text: String, widths: LabelWidths, selected: Bool, copied: Bool, last: Bool) {
        self.index = index
        self.widths = widths
        copyButton.tag = index
        copyButton.identifier = NSUserInterfaceItemIdentifier("ocr.copyBlock.\(index)")
        label.stringValue = text
        cardBottom.constant = last ? 0 : -Self.gap
        setState(selected: selected, copied: copied)
    }

    /// Selected blocks are bold and tinted; "Copied" replaces the copy button of the block just copied.
    func setState(selected: Bool, copied: Bool) {
        card.fillColor = selected ? Theme.brandTint : nil
        card.borderColor = selected ? Theme.brandMark : Theme.line
        label.font = Self.font(selected: selected)
        let width = copied ? widths.copied : widths.normal
        label.preferredMaxLayoutWidth = width
        labelWidth.constant = width
        copiedLabel.isHidden = !copied
        // A button the keyboard is on stays, so focus isn't lost by pressing it.
        copyButton.isHidden = copied && window?.firstResponder !== copyButton
    }

    static func font(selected: Bool) -> NSFont { Theme.font(13, selected ? .semibold : .regular) }

    /// Room for the text: the card less its insets, spacing and the copy button, or "Copied" once copied.
    struct LabelWidths { var normal: CGFloat, copied: CGFloat }

    static func labelWidths() -> LabelWidths {
        let room = OCRWindowController.sidebarWidth - 10 - 8 - 10 - 10
        let copied = makeLabel(L("Copied"), size: 12, weight: .semibold).intrinsicContentSize.width
        return LabelWidths(normal: floor(room - 24), copied: floor(room - max(24, ceil(copied))))
    }
}

/// A sidebar row that isn't a block (QR codes, headings, the footer), inset like the list.
private final class OCRSidebarCell: NSView {
    let height: CGFloat

    init(_ content: NSView, top: CGFloat, bottom: CGFloat) {
        content.translatesAutoresizingMaskIntoConstraints = false
        height = ceil(content.fittingSize.height) + top + bottom
        super.init(frame: .zero)
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: OCRWindowController.sidebarInset),
            content.topAnchor.constraint(equalTo: topAnchor, constant: top)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Text and QR codes found in a screenshot, recognized on this Mac.
final class OCRWindowController: WorkWindowController, NSWindowDelegate {
    static let shared = OCRWindowController()

    enum State: Equatable { case idle, recognizing, done, empty, failed(String) }

    private let settings: AppSettings
    private(set) var state: State = .idle
    private(set) var result = CaptureRecognitionResult()
    private(set) var selectedBlock: Int?
    /// The selected block, when it was also just copied.
    private var copiedBlock: Int?
    private var image: NSImage?
    private var cgImage: CGImage?
    private var recognitionID = UUID()
    private var cancellation: RecognitionCancellation?
    /// Languages of the recognition shown (or running).
    private var activeLanguages = RecognitionLanguages.fixed([])
    /// One recognition at a time: a large capture is read tile by tile, and a replaced run stops at its next tile.
    private static let recognitionQueue = DispatchQueue(label: "com.lionheart.enshort.ocr-window", qos: .userInitiated)

    private let canvas = OCRImageCanvas()
    private let titleLabel = makeLabel("", size: 13, weight: .semibold)
    private let languagePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let lineBreakSwitch = NSSwitch()
    private var copyAllButton: ENButton!
    /// The result list. A table, so a long capture with thousands of blocks only builds the rows on screen.
    private let sidebarTable = NSTableView()
    private enum SidebarRow: Hashable { case codes, heading, block(Int), footer }
    private var sidebarRows: [SidebarRow] = []
    private var sidebarCells: [SidebarRow: OCRSidebarCell] = [:]
    private var firstBlockRow = 0
    private var blockLabelWidths = OCRBlockRow.LabelWidths(normal: 0, copied: 0)
    private var blockHeights: [Int: CGFloat] = [:]
    private let measuringLabel = makeLabel("", size: 13, lines: 0)
    static let sidebarWidth: CGFloat = 340
    static let sidebarInset: CGFloat = 20
    private let statusView = NSStackView()
    private let spinner = NSProgressIndicator()
    private let statusTitle = makeLabel("", size: 14, weight: .bold)
    private let statusMessage = makeLabel("", size: 12, color: Theme.secondaryText, lines: 4)
    private var retryButton: ENButton!
    private let footer = makeLabel("", size: 12, color: Theme.secondaryText, lines: 3)
    private let resultsScroll = NSScrollView()
    /// The state last shown: the results and the outlines cross-fade when it changes, not on every refresh.
    private var renderedState: State = .idle

    init(settings: AppSettings = .shared) {
        self.settings = settings
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = L("Text & QR Codes")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 780, height: 480)
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = true
        window.center()
        super.init(window: window)
        window.delegate = self
        buildUI(in: window)
        render()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: Layout

    private func buildUI(in window: NSWindow) {
        let content = NSView()
        window.contentView = content

        // Header: title, language, line breaks, copy all. Leaves room for the traffic lights.
        let header = CardView(fill: Theme.sidebar, border: nil, radius: 0)
        content.addSubview(header)
        let headerLine = CardView(fill: Theme.line, border: nil, radius: 0)
        content.addSubview(headerLine)

        languagePopup.controlSize = .regular
        languagePopup.target = self
        languagePopup.action = #selector(languageChanged)
        languagePopup.identifier = NSUserInterfaceItemIdentifier("ocr.language")
        languagePopup.setAccessibilityLabel(L("Recognition language"))
        for choice in OCRLanguageChoice.all { languagePopup.addItem(withTitle: L("Language: %@", choice.title)) }
        languagePopup.selectItem(at: min(max(settings.ocrLanguageChoice, 0), OCRLanguageChoice.all.count - 1))

        lineBreakSwitch.state = settings.ocrKeepsLineBreaks ? .on : .off
        lineBreakSwitch.controlSize = .small
        lineBreakSwitch.target = self
        lineBreakSwitch.action = #selector(lineBreaksChanged)
        lineBreakSwitch.identifier = NSUserInterfaceItemIdentifier("ocr.keepLineBreaks")
        lineBreakSwitch.setAccessibilityLabel(L("Keep line breaks"))
        let switchLabel = makeLabel(L("Keep line breaks"), size: 12)

        copyAllButton = ENButton(L("Copy All Text"), style: .primary, target: self, action: #selector(copyAllText))
        copyAllButton.identifier = NSUserInterfaceItemIdentifier("ocr.copyAll")
        copyAllButton.keyEquivalent = "\r"

        let headerRow = NSStackView.horizontal([titleLabel, Spacer(), languagePopup, lineBreakSwitch, switchLabel, copyAllButton], spacing: 10)
        headerRow.setCustomSpacing(6, after: lineBreakSwitch)
        headerRow.setCustomSpacing(16, after: switchLabel)
        header.addSubview(headerRow)
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        // Left: the screenshot. Right: results.
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.onSelectBlock = { [weak self] index in self?.selectBlock(index, copy: true) }
        canvas.onMoveSelection = { [weak self] step in self?.moveSelection(by: step) }
        canvas.onCopySelection = { [weak self] in
            guard let self, let index = self.selectedBlock else { return }
            self.selectBlock(index, copy: true)
        }
        content.addSubview(canvas)

        statusView.orientation = .vertical
        statusView.alignment = .centerX
        statusView.spacing = 10
        spinner.style = .spinning
        spinner.controlSize = .regular
        statusMessage.alignment = .center
        statusMessage.preferredMaxLayoutWidth = 320
        retryButton = ENButton(L("Try Again"), style: .secondary, target: self, action: #selector(retry))
        retryButton.identifier = NSUserInterfaceItemIdentifier("ocr.retry")
        [spinner, statusTitle, statusMessage, retryButton].forEach(statusView.addArrangedSubview)
        statusView.translatesAutoresizingMaskIntoConstraints = false
        statusView.identifier = NSUserInterfaceItemIdentifier("ocr.status")

        let divider = CardView(fill: Theme.line, border: nil, radius: 0)
        content.addSubview(divider)

        let scroll = resultsScroll
        scroll.translatesAutoresizingMaskIntoConstraints = false
        // Layer-backed, so new results cross-fade in.
        scroll.wantsLayer = true
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.card
        scroll.autohidesScrollers = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ocr.results.column"))
        column.resizingMask = .autoresizingMask
        sidebarTable.addTableColumn(column)
        sidebarTable.headerView = nil
        sidebarTable.style = .plain
        sidebarTable.intercellSpacing = .zero
        sidebarTable.selectionHighlightStyle = .none
        sidebarTable.gridStyleMask = []
        sidebarTable.backgroundColor = Theme.card
        sidebarTable.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        // Its rows hold the controls; the list itself isn't a stop for the keyboard.
        sidebarTable.refusesFirstResponder = true
        sidebarTable.identifier = NSUserInterfaceItemIdentifier("ocr.results")
        sidebarTable.setAccessibilityLabel(L("Recognized Text"))
        sidebarTable.dataSource = self
        sidebarTable.delegate = self
        scroll.documentView = sidebarTable
        content.addSubview(scroll)
        content.addSubview(statusView)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 52),
            headerRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 84),
            headerRow.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            headerRow.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            headerLine.topAnchor.constraint(equalTo: header.bottomAnchor),
            headerLine.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            headerLine.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            headerLine.heightAnchor.constraint(equalToConstant: 1),

            canvas.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: canvas.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.widthAnchor.constraint(equalToConstant: 380),

            statusView.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            statusView.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            statusView.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -40)
        ])
    }

    // MARK: Recognition

    func recognizeAndShow(image: NSImage, title: String? = nil) {
        self.image = image
        cgImage = image.cgImageValue
        titleLabel.stringValue = title.map { L("Recognized Text · %@", $0) } ?? L("Recognized Text")
        window?.title = titleLabel.stringValue
        canvas.image = image
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        recognize()
    }

    private var languages: RecognitionLanguages? {
        let choices = OCRLanguageChoice.all
        let index = languagePopup.indexOfSelectedItem
        return choices.indices.contains(index) ? choices[index].languages : nil
    }

    private func recognize() {
        cancellation?.cancel()
        let id = UUID()
        recognitionID = id
        result = CaptureRecognitionResult()
        selectedBlock = nil
        copiedBlock = nil
        // Resolved here, from the language popup.
        let languages = self.languages ?? L10n.recognitionLanguages
        activeLanguages = languages
        guard let cgImage else {
            cancellation = nil
            state = .failed(CaptureError.imageUnavailable.localizedDescription)
            render()
            return
        }
        state = .recognizing
        render()
        let cancellation = RecognitionCancellation()
        self.cancellation = cancellation
        Self.recognitionQueue.async { [weak self] in
            let outcome = Result { try CaptureRecognition.recognize(cgImage, languages: languages, cancellation: cancellation) }
            DispatchQueue.main.async {
                guard let self, self.recognitionID == id else { return }
                self.cancellation = nil
                self.apply(outcome)
            }
        }
    }

    /// Shows a finished recognition. Also used by tests with a prepared result.
    func apply(_ outcome: Result<CaptureRecognitionResult, Error>) {
        switch outcome {
        case .success(let result):
            self.result = result
            state = result.isEmpty ? .empty : .done
        case .failure(let error):
            result = CaptureRecognitionResult()
            state = .failed(error.localizedDescription)
        }
        selectedBlock = nil
        copiedBlock = nil
        render()
        // New results start at the top, not where the previous capture's list was scrolled to.
        sidebarTable.scroll(.zero)
        switch state {
        case .done where !result.blocks.isEmpty: announce(L("Text · %d blocks", result.blocks.count))
        case .done: announce(L("QR Codes · %d", result.codes.count))
        case .empty: announce(L("No text or QR code found"))
        case .failed: announce(L("Recognition failed"))
        case .idle, .recognizing: break
        }
    }

    /// Text of one block as shown in the list and copied.
    func text(ofBlock index: Int) -> String {
        guard result.blocks.indices.contains(index) else { return "" }
        let block = result.blocks[index]
        return settings.ocrKeepsLineBreaks ? block.lines.joined(separator: "\n") : block.text
    }

    var allText: String { result.joinedText(keepLineBreaks: settings.ocrKeepsLineBreaks) }

    func selectBlock(_ index: Int, copy: Bool) {
        guard result.blocks.indices.contains(index) else { return }
        let previous = selectedBlock
        selectedBlock = index
        copiedBlock = copy ? index : nil
        canvas.selectedBlock = index
        // Bold text can wrap differently, so the rows whose selection changed are measured again.
        let changed = IndexSet(Set([previous, index].compactMap { $0 }).map { firstBlockRow + $0 }.filter { $0 < sidebarRows.count })
        sidebarTable.noteHeightOfRows(withIndexesChanged: changed)
        for row in changed {
            guard case .block(let block) = sidebarRows[row],
                  let cell = sidebarTable.view(atColumn: 0, row: row, makeIfNecessary: false) as? OCRBlockRow else { continue }
            cell.setState(selected: block == selectedBlock, copied: block == copiedBlock)
        }
        sidebarTable.scrollRowToVisible(firstBlockRow + index)
        if copy {
            writeToPasteboard(text(ofBlock: index))
            announce(L("Copied"))
        } else {
            announce(text(ofBlock: index))
        }
    }

    private func moveSelection(by step: Int) {
        guard !result.blocks.isEmpty else { return }
        let index = selectedBlock.map { $0 + step } ?? (step > 0 ? 0 : result.blocks.count - 1)
        selectBlock(min(max(index, 0), result.blocks.count - 1), copy: false)
    }

    private func writeToPasteboard(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func announce(_ message: String) {
        guard let window, window.isVisible, !message.isEmpty else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Rendering

    private func render() {
        if state != renderedState {
            renderedState = state
            canvas.wantsLayer = true
            statusView.wantsLayer = true
            for view in [resultsScroll, canvas, statusView] as [NSView] { RecordingMotion.crossFade(view, duration: 0.2) }
        }
        canvas.blocks = result.blocks
        canvas.codes = result.codes
        canvas.selectedBlock = selectedBlock
        copyAllButton.isEnabled = state == .done && !result.blocks.isEmpty

        sidebarRows = []
        sidebarCells = [:]
        blockHeights = [:]
        defer { sidebarTable.reloadData() }
        let width = Self.sidebarWidth
        switch state {
        case .idle:
            statusView.isHidden = true
            spinner.stopAnimation(nil)
            return
        case .recognizing:
            statusView.isHidden = false
            spinner.isHidden = false
            spinner.startAnimation(nil)
            statusTitle.stringValue = L("Recognizing text and QR codes…")
            statusMessage.stringValue = L("Everything stays on this Mac.")
            retryButton.isHidden = true
            return
        case .empty:
            showStatus(title: L("No text or QR code found"), message: L("Try a larger area, a sharper image or another recognition language."), retry: false)
            return
        case .failed(let message):
            showStatus(title: L("Recognition failed"), message: message, retry: true)
            return
        case .done:
            statusView.isHidden = true
            spinner.stopAnimation(nil)
        }

        if !result.codes.isEmpty {
            let section = NSStackView.vertical([makeLabel(L("QR Codes · %d", result.codes.count), size: 13, weight: .bold)], spacing: 10)
            for (index, code) in result.codes.enumerated() { section.addArrangedSubview(qrCard(code, index: index, width: width)) }
            sidebarCells[.codes] = OCRSidebarCell(section, top: 18, bottom: 0)
            sidebarRows.append(.codes)
        }

        if !result.blocks.isEmpty {
            let heading = makeLabel(L("Text · %d blocks", result.blocks.count), size: 13, weight: .bold)
            let hint = makeLabel(L("Click a block on the left to copy it"), size: 12, color: Theme.secondaryText)
            let titleRow = NSStackView.horizontal([heading, Spacer(), hint], spacing: 8, alignment: .firstBaseline)
            titleRow.size(width: width)
            sidebarCells[.heading] = OCRSidebarCell(titleRow, top: 18, bottom: 10)
            sidebarRows.append(.heading)
            firstBlockRow = sidebarRows.count
            blockLabelWidths = OCRBlockRow.labelWidths()
            sidebarRows += result.blocks.indices.map { .block($0) }
        }

        footer.stringValue = L("About %d characters, recognized on this Mac. Nothing is uploaded.", result.characterCount)
        footer.preferredMaxLayoutWidth = width
        let footerLine = CardView(fill: Theme.line, border: nil, radius: 0)
        footerLine.size(width: width, height: 1)
        let footerBox = NSStackView.vertical([footerLine, footer], spacing: 12)
        footerBox.size(width: width)
        sidebarCells[.footer] = OCRSidebarCell(footerBox, top: 18, bottom: 18)
        sidebarRows.append(.footer)
    }

    /// Height of a block's card: its text wrapped like the label, measured without building the row.
    private func blockHeight(_ index: Int) -> CGFloat {
        let selected = index == selectedBlock
        if !selected, let height = blockHeights[index] { return height }
        measuringLabel.font = OCRBlockRow.font(selected: selected)
        measuringLabel.stringValue = text(ofBlock: index)
        let width = index == copiedBlock ? blockLabelWidths.copied : blockLabelWidths.normal
        let textHeight = measuringLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 16
        let height = ceil(max(textHeight, 24)) + OCRBlockRow.verticalPadding
        if !selected { blockHeights[index] = height }
        return height
    }

    private func showStatus(title: String, message: String, retry: Bool) {
        statusView.isHidden = false
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        statusTitle.stringValue = title
        statusMessage.stringValue = message
        retryButton.isHidden = !retry
    }

    private func qrCard(_ code: RecognizedCode, index: Int, width: CGFloat) -> NSView {
        let card = CardView(fill: Theme.infoTint, border: NSColor.dynamic(light: NSColor(hex: 0xC9D9F2), dark: NSColor(hex: 0x2A3D5C)), radius: 10)
        let kind = makeLabel(code.url != nil ? L("Link") : L("Text"), size: 12, weight: .semibold, color: Theme.infoText)
        let payload = makeLabel(code.payload, size: 13, lines: 6, selectable: true)
        payload.font = Theme.mono(13)
        payload.lineBreakMode = .byCharWrapping
        payload.preferredMaxLayoutWidth = width - 28
        var buttons: [NSView] = []
        if let url = code.url {
            let open = ENButton(L("Open in Browser"), style: .info, size: .small, target: self, action: #selector(openCode(_:)))
            // The address as the browser will receive it, e.g. an international domain in its ASCII form.
            open.toolTip = url.absoluteString
            open.tag = index
            open.identifier = NSUserInterfaceItemIdentifier("ocr.qr.open.\(index)")
            buttons.append(open)
            // The site the link goes to, in the form the browser gets it, before it is opened.
            if let host = url.host, !host.isEmpty {
                let site = makeLabel(host, size: 12, color: Theme.infoText)
                site.font = Theme.mono(12)
                site.lineBreakMode = .byTruncatingMiddle
                site.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                site.identifier = NSUserInterfaceItemIdentifier("ocr.qr.host.\(index)")
                buttons.append(site)
            }
        }
        let copy = ENButton(code.url != nil ? L("Copy Link") : L("Copy"), style: .secondary, size: .small, target: self, action: #selector(copyCode(_:)))
        copy.tag = index
        copy.identifier = NSUserInterfaceItemIdentifier("ocr.qr.copy.\(index)")
        buttons.append(copy)
        let actions = NSStackView.horizontal(buttons, spacing: 8)
        // The host shortens instead of pushing Copy Link past the card's right padding.
        actions.widthAnchor.constraint(lessThanOrEqualToConstant: width - 28).isActive = true
        let stack = NSStackView.vertical([kind, payload, actions], spacing: 10)
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        card.addSubview(stack)
        stack.pinEdges(to: card)
        card.size(width: width)
        return card
    }

    // MARK: Actions

    @objc private func languageChanged() {
        settings.ocrLanguageChoice = languagePopup.indexOfSelectedItem
        // Picking the same languages again doesn't read a large capture a second time.
        if (languages ?? L10n.recognitionLanguages) == activeLanguages, state != .idle, !isFailed { return }
        recognize()
    }

    private var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    @objc private func lineBreaksChanged() {
        settings.ocrKeepsLineBreaks = lineBreakSwitch.state == .on
        blockHeights = [:]
        sidebarTable.reloadData()
    }

    @objc func copyAllText() {
        let text = allText
        guard !text.isEmpty else { return }
        writeToPasteboard(text)
        Toast.show(L("Copied"), detail: L("%d characters", text.count))
    }

    /// Edit > Copy (⌘C) when no text is selected in a label: the selected block, otherwise all text.
    @objc func copy(_ sender: Any?) {
        if let selectedBlock { selectBlock(selectedBlock, copy: true) } else { copyAllText() }
    }

    @objc private func copyBlock(_ sender: NSButton) { selectBlock(sender.tag, copy: true) }

    @objc private func openCode(_ sender: NSButton) {
        guard result.codes.indices.contains(sender.tag), let url = result.codes[sender.tag].url else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func copyCode(_ sender: NSButton) {
        guard result.codes.indices.contains(sender.tag) else { return }
        writeToPasteboard(result.codes[sender.tag].payload)
        Toast.show(L("Copied"))
    }

    @objc private func retry() { recognize() }

    func windowWillClose(_ notification: Notification) {
        // Stop recognizing and drop the image and results, so a large capture isn't kept in memory.
        cancellation?.cancel()
        cancellation = nil
        recognitionID = UUID()
        image = nil
        cgImage = nil
        canvas.image = nil
        result = CaptureRecognitionResult()
        selectedBlock = nil
        copiedBlock = nil
        state = .idle
        render()
    }

    #if DEBUG
    var canvasForTesting: OCRImageCanvas { canvas }
    var isRecognizingForTesting: Bool { cancellation != nil }
    func setKeepLineBreaksForTesting(_ keep: Bool) {
        lineBreakSwitch.state = keep ? .on : .off
        lineBreaksChanged()
    }
    func showForTesting(image: NSImage, result: CaptureRecognitionResult, title: String) {
        self.image = image
        cgImage = image.cgImageValue
        titleLabel.stringValue = L("Recognized Text · %@", title)
        canvas.image = image
        apply(.success(result))
    }
    #endif
}

extension OCRWindowController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copy(_:)) { return state == .done && !result.blocks.isEmpty }
        return true
    }
}

extension OCRWindowController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { sidebarRows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard sidebarRows.indices.contains(row) else { return 1 }
        switch sidebarRows[row] {
        case .block(let index): return blockHeight(index) + (index == result.blocks.count - 1 ? 0 : OCRBlockRow.gap)
        case let other: return max(sidebarCells[other]?.height ?? 1, 1)
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard sidebarRows.indices.contains(row) else { return nil }
        switch sidebarRows[row] {
        case .block(let index):
            let cell = tableView.makeView(withIdentifier: OCRBlockRow.reuseIdentifier, owner: nil) as? OCRBlockRow
                ?? OCRBlockRow(target: self, action: #selector(copyBlock(_:)))
            cell.configure(index: index, text: text(ofBlock: index), widths: blockLabelWidths,
                           selected: index == selectedBlock, copied: index == copiedBlock, last: index == result.blocks.count - 1)
            return cell
        case let other:
            return sidebarCells[other]
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
}
