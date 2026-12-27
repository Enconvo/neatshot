import Cocoa
import ImageIO

/// A flat pane filled in `draw(_:)` with an appearance-aware color, with optional edge lines.
final class TutorialPaneView: NSView {
    var fill: NSColor { didSet { needsDisplay = true } }
    var edges: NSRectEdge.Set = []

    init(fill: NSColor, edges: NSRectEdge.Set = []) {
        self.fill = fill; self.edges = edges
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill(); bounds.fill()
        Theme.line.setFill()
        if edges.contains(.minX) { NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill() }
        if edges.contains(.maxX) { NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill() }
        if edges.contains(.minY) { NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() }
        if edges.contains(.maxY) { NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill() }
    }
}

extension NSRectEdge {
    struct Set: OptionSet {
        let rawValue: Int
        static let minX = Set(rawValue: 1), maxX = Set(rawValue: 2), minY = Set(rawValue: 4), maxY = Set(rawValue: 8)
    }
}

/// Small list thumbnails: decoded at reduced size, with redactions and a ring at the click.
enum TutorialThumbnails {
    private static var cache: [String: NSImage] = [:]
    static let maxPixels = 192

    fileprivate static func key(for step: TutorialStep, color: NSColor) -> String {
        "\(step.imageKey)|\(step.clickPoint)|\(step.redactions)|\(color.hexString)"
    }

    /// Large sidebar screenshots must not block selection while new rows scroll into view.
    static func load(for step: TutorialStep, color: NSColor, completion: @escaping (NSImage?) -> Void) -> Operation? {
        if let image = cache[key(for: step, color: color)] { completion(image); return nil }
        if step.pixelCount <= 2_000_000 { completion(image(for: step, color: color)); return nil }
        return TutorialPreviews.load(step, maxPixels: maxPixels, prefetch: true) { decoded in
            completion(decoded.flatMap { image(for: step, color: color, downscaled: $0) })
        }
    }

    /// Thread-safe. A copy of a screenshot at thumbnail size, for a step whose image is already decoded.
    static func downscaled(_ image: CGImage) -> CGImage? {
        let ratio = min(1, CGFloat(maxPixels) / CGFloat(max(image.width, image.height, 1)))
        let width = max(1, Int(CGFloat(image.width) * ratio)), height = max(1, Int(CGFloat(image.height) * ratio))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// `downscaled` is the screenshot already reduced (see `downscaled(_:)`); otherwise the PNG is decoded here.
    static func image(for step: TutorialStep, color: NSColor, downscaled: CGImage? = nil) -> NSImage? {
        let key = Self.key(for: step, color: color)
        if let cached = cache[key] { return cached }
        guard let cg = downscaled ?? CGImageSourceCreateWithData(step.imagePNG as CFData, nil).flatMap({
            CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                        kCGImageSourceThumbnailMaxPixelSize: maxPixels] as CFDictionary)
        }) else { return nil }
        let size = NSSize(width: cg.width, height: cg.height)
        let scale = CGFloat(cg.width) / max(1, step.logicalSize.width)
        // Capture only what is drawn: the cache must not keep every full-size screenshot alive.
        let redactions = step.redactions, clickPoint = step.clickPoint
        let image = NSImage(size: size, flipped: false) { rect in
            NSImage(cgImage: cg, size: size).draw(in: rect)
            TutorialStyle.redaction.setFill()
            for redaction in redactions {
                NSRect(x: redaction.minX * scale, y: redaction.minY * scale, width: redaction.width * scale, height: redaction.height * scale).fill()
            }
            let center = NSPoint(x: clickPoint.x * scale, y: clickPoint.y * scale)
            let ring = NSBezierPath(ovalIn: NSRect(x: center.x - 7, y: center.y - 7, width: 14, height: 14))
            ring.lineWidth = 2
            color.setStroke(); ring.stroke()
            return true
        }
        if cache.count > 400 { cache.removeAll() }
        cache[key] = image
        return image
    }
}

// MARK: - Step list

/// An aspect-filled thumbnail drawn in `draw(_:)` so it also appears in window snapshots.
final class TutorialThumbView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var radius: CGFloat = 5

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSColor.white.setFill(); path.fill()
        if let image, image.size.width > 0, image.size.height > 0 {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height))
            NSGraphicsContext.restoreGraphicsState()
        }
        Theme.line.setStroke(); path.lineWidth = 1; path.stroke()
    }
}

final class TutorialStepTable: NSTableView {
    var onDelete: (() -> Void)?
    /// ⌥⌘↑ / ⌥⌘↓ move the selected step: reordering without dragging.
    var onMove: ((Int) -> Void)?
    /// The context menu of a row, which is selected first.
    var menuProvider: ((Int) -> NSMenu?)?

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if flags == [.command, .option], [125, 126].contains(event.keyCode), selectedRow >= 0 {
            onMove?(event.keyCode == 126 ? -1 : 1)
        } else if [51, 117].contains(event.keyCode), selectedRow >= 0 { onDelete?() } else { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let menuProvider else { return nil }
        return menuProvider(row)
    }
}

final class TutorialStepRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawBackground(in dirtyRect: NSRect) {
        guard isSelected else { return }
        let rect = bounds.insetBy(dx: 2, dy: 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: Theme.radius, yRadius: Theme.radius)
        Theme.card.setFill(); path.fill()
        path.lineWidth = 2
        Theme.brandMark.setStroke(); path.stroke()
    }
    override var isSelected: Bool { didSet { needsDisplay = true } }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

final class TutorialStepCell: NSTableCellView {
    let number = makeLabel("", size: 12, weight: .bold, color: Theme.secondaryText)
    let thumbnail = TutorialThumbView()
    let title = makeLabel("", size: 12, color: Theme.text, lines: 2)
    private var thumbnailOperation: Operation?
    private var thumbnailKey: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        number.font = Theme.mono(12, .bold)
        number.alignment = .center
        number.size(width: 22)
        thumbnail.size(width: 64, height: 40)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView.horizontal([number, thumbnail, title], spacing: 10)
        addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { thumbnailOperation?.cancel() }

    func configure(index: Int, step: TutorialStep, color: NSColor, selected: Bool) {
        number.stringValue = "\(index + 1)"
        number.textColor = selected ? Theme.brandText : Theme.secondaryText
        title.stringValue = step.title
        title.font = Theme.font(12, selected ? .semibold : .regular)
        let key = TutorialThumbnails.key(for: step, color: color)
        if key != thumbnailKey {
            thumbnailOperation?.cancel()
            thumbnailKey = key; thumbnail.image = nil
            thumbnailOperation = TutorialThumbnails.load(for: step, color: color) { [weak self] image in
                guard let self, self.thumbnailKey == key else { return }
                self.thumbnail.image = image
            }
        }
        thumbnailOperation?.queuePriority = selected ? .high : .low
        setAccessibilityLabel(L("Step %d: %@", index + 1, step.title))
    }
}

// MARK: - Step canvas

/// Decoded display previews shared by guide windows. Cost is decoded pixels, never the full PNG or an export.
private enum TutorialPreviews {
    private static let limit = 64 * 1024 * 1024
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = limit
        cache.countLimit = 24
        return cache
    }()
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "ENShot.GuidePreviews"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// Cached and small images complete immediately; large PNGs are decoded serially off the UI thread.
    static func load(_ step: TutorialStep, maxPixels: Int, prefetch: Bool = false,
                     completion: @escaping (CGImage?) -> Void) -> Operation? {
        let key = "\(step.imageKey)|\(maxPixels)" as NSString
        if let image = cache.object(forKey: key) { completion(image); return nil }
        if !prefetch && step.pixelCount <= 2_000_000 { completion(image(for: step, maxPixels: maxPixels)); return nil }
        let operation = BlockOperation()
        operation.queuePriority = prefetch ? .low : .veryHigh
        operation.addExecutionBlock { [weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let image = autoreleasepool { Self.image(for: step, maxPixels: maxPixels) }
            DispatchQueue.main.async {
                if !operation.isCancelled { completion(image) }
            }
        }
        queue.addOperation(operation)
        return operation
    }

    static func image(for step: TutorialStep, maxPixels: Int) -> CGImage? {
        let key = "\(step.imageKey)|\(maxPixels)" as NSString
        if let image = cache.object(forKey: key) { return image }
        guard let source = CGImageSourceCreateWithData(step.imagePNG as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0,
                [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                 kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        let space = thumbnail.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        // Own only the small raster; a provider-backed thumbnail may otherwise retain the original PNG.
        guard let context = CGContext(data: nil, width: thumbnail.width, height: thumbnail.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: thumbnail.width, height: thumbnail.height))
        guard let image = context.makeImage() else { return nil }
        let cost = image.bytesPerRow * image.height
        if cost <= limit { cache.setObject(image, forKey: key, cost: cost) }
        return image
    }
}

/// The current step: drag the marker to move it, or drag out areas to redact.
final class TutorialStepCanvas: NSView {
    enum Mode { case normal, redact, placeMarker }

    var step: TutorialStep? {
        didSet {
            if step?.id != oldValue?.id { selectedRedaction = nil }
            if step?.imageKey != oldValue?.imageKey || step?.logicalSize != oldValue?.logicalSize {
                previewOperation?.cancel(); previewOperation = nil
                image = nil; imageKey = nil
            }
            needsDisplay = true; updateAccessibility()
        }
    }
    /// The next and previous screenshots, prepared while the user reads the current step.
    var nearbySteps: [TutorialStep] = []
    var number = 1 { didSet { needsDisplay = true } }
    var markerColor = TutorialStyle.markerColors[0].color { didSet { needsDisplay = true } }
    var mode: Mode = .normal { didSet { if mode != oldValue { onModeChange?(mode); window?.invalidateCursorRects(for: self); needsDisplay = true } } }
    /// Called with the edited step when a drag or deletion finishes.
    var onCommit: ((TutorialStep) -> Void)?
    var onNavigate: ((Int) -> Void)?
    var onModeChange: ((Mode) -> Void)?

    private var image: NSImage?
    private var imageKey: String?
    private var previewOperation: Operation?
    private var prefetchOperations: [Operation] = []
    private var prefetchKey: String?
    private(set) var selectedRedaction: Int? { didSet { needsDisplay = true } }
    private var dragStart: NSPoint?
    private var draftRedaction: CGRect?
    private var draggingMarker = false
    private var original: TutorialStep?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { previewOperation?.cancel(); prefetchOperations.forEach { $0.cancel() } }

    #if DEBUG
    var isPreviewReadyForDiagnostics: Bool { image != nil }
    private(set) var previewPixelSizeForDiagnostics: NSSize?
    #endif

    private func loadImage() {
        guard let step else { image = nil; imageKey = nil; return }
        let scale = window?.backingScaleFactor ?? 2
        let longestSide = max(imageRect.width, imageRect.height)
        guard longestSide > 0 else { return }
        // Resolve after layout, in screen pixels. Bucketing avoids decoding again for every live-resize tick.
        let maxPixels = max(256, Int(ceil(longestSide * scale / 256)) * 256)
        let key = "\(step.imageKey)|\(step.logicalSize)|\(maxPixels)"
        if key != imageKey {
            previewOperation?.cancel()
            imageKey = key
            previewOperation = TutorialPreviews.load(step, maxPixels: maxPixels) { [weak self] decoded in
                guard let self, self.imageKey == key else { return }
                self.image = decoded.map { NSImage(cgImage: $0, size: step.logicalSize) }
                #if DEBUG
                self.previewPixelSizeForDiagnostics = decoded.map { NSSize(width: $0.width, height: $0.height) }
                #endif
                self.needsDisplay = true
            }
        }
        let neighbors = "\(maxPixels)|" + nearbySteps.map(\.imageKey).joined(separator: "|")
        if neighbors != prefetchKey {
            prefetchOperations.forEach { $0.cancel() }
            prefetchKey = neighbors
            prefetchOperations = nearbySteps.compactMap { TutorialPreviews.load($0, maxPixels: maxPixels, prefetch: true) { _ in } }
        }
    }

    private func updateAccessibility() {
        guard let step else { setAccessibilityLabel(nil); return }
        setAccessibilityLabel(L("Step %d screenshot: %@", number, step.title))
        setAccessibilityHelp(L("Drag the marker to move it. In Redact mode, drag over sensitive areas."))
    }

    /// Where the screenshot is drawn, fitted inside the view.
    var imageRect: NSRect {
        guard let step else { return .zero }
        let area = bounds.insetBy(dx: 24, dy: 20)
        let scale = min(area.width / step.logicalSize.width, area.height / step.logicalSize.height, 2)
        let size = NSSize(width: step.logicalSize.width * scale, height: step.logicalSize.height * scale)
        return NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height).integral
    }
    private var scale: CGFloat { guard let step else { return 1 }; return imageRect.width / max(1, step.logicalSize.width) }

    func imagePoint(_ point: NSPoint) -> NSPoint {
        let rect = imageRect
        return NSPoint(x: (point.x - rect.minX) / scale, y: (point.y - rect.minY) / scale)
    }
    private func viewRect(_ rect: CGRect) -> NSRect {
        let origin = imageRect.origin
        return NSRect(x: origin.x + rect.minX * scale, y: origin.y + rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
    }
    private func clamp(_ point: NSPoint) -> NSPoint {
        guard let step else { return point }
        return NSPoint(x: min(max(0, point.x), step.logicalSize.width), y: min(max(0, point.y), step.logicalSize.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.canvas.setFill(); bounds.fill()
        loadImage()
        guard let step, let image else { return }
        let rect = imageRect
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.16); shadow.shadowBlurRadius = 24; shadow.shadowOffset = NSSize(width: 0, height: -8)
        shadow.set()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
        image.draw(in: rect)
        for (index, redaction) in step.redactions.enumerated() {
            let area = viewRect(redaction)
            TutorialStyle.redaction.setFill(); area.fill()
            if selectedRedaction == index {
                let outline = NSBezierPath(rect: area.insetBy(dx: -1, dy: -1)); outline.lineWidth = 2
                Theme.brand.setStroke(); outline.stroke()
            }
        }
        if let draftRedaction {
            let area = viewRect(draftRedaction)
            TutorialStyle.redaction.withAlphaComponent(0.7).setFill(); area.fill()
            let outline = NSBezierPath(rect: area); outline.lineWidth = 1.5; outline.setLineDash([5, 3], count: 2, phase: 0)
            Theme.brand.setStroke(); outline.stroke()
        }
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: rect.minX, yBy: rect.minY)
        transform.scale(by: scale)
        transform.concat()
        TutorialStyle.drawMarker(at: step.clickPoint, number: number, color: markerColor, showRing: true, showNumber: true, rightClick: step.isRightClick)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.restoreGraphicsState()

        // "Redacted" tags sit beside each block, like the design.
        for redaction in step.redactions {
            let area = viewRect(redaction)
            let text = L("Redacted") as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(11, .semibold), .foregroundColor: NSColor(hex: 0x8A4300)]
            let size = text.size(withAttributes: attributes)
            var tag = NSRect(x: area.maxX + 6, y: area.midY - 10, width: size.width + 12, height: 20)
            if tag.maxX > rect.maxX - 4 { tag.origin.x = area.minX; tag.origin.y = area.maxY + 4 }
            NSColor(hex: 0xFFF0E0).setFill()
            NSBezierPath(roundedRect: tag, xRadius: 4, yRadius: 4).fill()
            text.draw(at: NSPoint(x: tag.minX + 6, y: tag.midY - size.height / 2), withAttributes: attributes)
        }
        if mode != .normal {
            let hint = mode == .redact ? L("Drag over areas to redact · Esc to finish") : L("Click where the marker should go · Esc to cancel")
            let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(12, .medium), .foregroundColor: Theme.hudText]
            let size = (hint as NSString).size(withAttributes: attributes)
            let pill = NSRect(x: bounds.midX - size.width / 2 - 14, y: bounds.minY + 10, width: size.width + 28, height: 28)
            Theme.hudSurface(0x212121, alpha: 0.92).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 14, yRadius: 14).fill()
            (hint as NSString).draw(at: NSPoint(x: pill.minX + 14, y: pill.midY - size.height / 2), withAttributes: attributes)
        }
    }

    override func resetCursorRects() {
        if mode != .normal { addCursorRect(imageRect, cursor: .crosshair) }
        else if let step {
            let center = NSPoint(x: imageRect.minX + step.clickPoint.x * scale, y: imageRect.minY + step.clickPoint.y * scale)
            addCursorRect(NSRect(x: center.x - 22, y: center.y - 22, width: 44, height: 44), cursor: .openHand)
        }
    }

    private func hitsMarker(_ point: NSPoint) -> Bool {
        guard let step else { return false }
        let p = imagePoint(point)
        let badge = TutorialStyle.badgeCenter(for: step.clickPoint, showRing: true)
        let tolerance = max(TutorialStyle.ringDiameter / 2 + 6, 14 / scale)
        return hypot(p.x - step.clickPoint.x, p.y - step.clickPoint.y) <= tolerance || hypot(p.x - badge.x, p.y - badge.y) <= TutorialStyle.badgeDiameter / 2 + 4
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard var step else { return }
        let point = convert(event.locationInWindow, from: nil)
        original = step
        switch mode {
        case .placeMarker:
            guard imageRect.contains(point) else { mode = .normal; return }
            step.clickPoint = clamp(imagePoint(point))
            self.step = step
            mode = .normal
            onCommit?(step)
        case .redact:
            guard imageRect.contains(point) else { return }
            dragStart = clamp(imagePoint(point))
        case .normal:
            if hitsMarker(point) {
                draggingMarker = true
                NSCursor.closedHand.push()
            } else {
                let p = imagePoint(point)
                selectedRedaction = step.redactions.lastIndex { $0.contains(p) }
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard var step else { return }
        let point = clamp(imagePoint(convert(event.locationInWindow, from: nil)))
        if draggingMarker {
            step.clickPoint = point
            self.step = step
        } else if let start = dragStart {
            draftRedaction = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y))
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil; draftRedaction = nil; original = nil; needsDisplay = true }
        if draggingMarker {
            draggingMarker = false
            NSCursor.pop()
            if let step, step.clickPoint != original?.clickPoint { onCommit?(step) }
            window?.invalidateCursorRects(for: self)
        } else if let draft = draftRedaction, draft.width >= 4, draft.height >= 4, var step {
            step.redactions.append(draft.integral)
            self.step = step
            selectedRedaction = step.redactions.count - 1
            onCommit?(step)
        }
    }

    func deleteSelectedRedaction() {
        guard var step, let index = selectedRedaction, step.redactions.indices.contains(index) else { return }
        step.redactions.remove(at: index)
        selectedRedaction = nil
        self.step = step
        onCommit?(step)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: if selectedRedaction != nil { deleteSelectedRedaction() } else { super.keyDown(with: event) }
        case 53: if mode != .normal { mode = .normal } else { selectedRedaction = nil }
        case 123: onNavigate?(-1)
        case 124: onNavigate?(1)
        default: super.keyDown(with: event)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }
}

// MARK: - Export popover

/// Format, options and a size estimate before choosing where to save.
final class TutorialExportViewController: NSViewController {
    static var lastFormat: TutorialExportOptions.Format = .pdf
    static var lastOptions = TutorialExportOptions()

    var guide: TutorialDocument { didSet { refresh() } }
    var onExport: ((TutorialExportOptions.Format, TutorialExportOptions) -> Void)?
    var onCancel: (() -> Void)?

    private let formatControl = NSSegmentedControl(labels: ["HTML", "Markdown", "PDF"], trackingMode: .selectOne, target: nil, action: nil)
    private let preview = TutorialPagePreview()
    private let numbers = NSButton(checkboxWithTitle: L("Show step numbers"), target: nil, action: nil)
    private let markers = NSButton(checkboxWithTitle: L("Show click markers"), target: nil, action: nil)
    private let notes = NSButton(checkboxWithTitle: L("Include notes"), target: nil, action: nil)
    private let onePerPage = NSButton(checkboxWithTitle: L("One step per page"), target: nil, action: nil)
    private let footer = NSButton(checkboxWithTitle: L("Show NeatShot in the footer"), target: nil, action: nil)
    private let estimate = makeLabel("", size: 12, color: Theme.secondaryText)
    private let exportButton = ENButton(L("Export PDF…"), style: .primary, size: .regular)

    init(guide: TutorialDocument) {
        self.guide = guide
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let title = makeLabel(L("Export Guide"), size: 14, weight: .bold)
        formatControl.target = self; formatControl.action = #selector(changed)
        formatControl.segmentDistribution = .fillEqually
        formatControl.setAccessibilityLabel(L("Format"))
        RecUI.identify(formatControl, "tutorial.export.format")
        for (box, id) in [(numbers, "numbers"), (markers, "markers"), (notes, "notes"), (onePerPage, "onePerPage"), (footer, "footer")] {
            box.target = self; box.action = #selector(changed)
            box.font = Theme.font(12)
            RecUI.identify(box, "tutorial.export." + id)
        }
        preview.size(width: 110, height: 150)
        let checks = NSStackView.vertical([numbers, markers, notes, onePerPage, footer], spacing: 8)
        let middle = NSStackView.horizontal([preview, checks], spacing: 12, alignment: .top)
        let cancel = ENButton(L("Cancel"), style: .secondary, target: self, action: #selector(cancelExport))
        cancel.keyEquivalent = "\u{1b}"
        exportButton.target = self; exportButton.action = #selector(export)
        exportButton.keyEquivalent = "\r"
        RecUI.identify(exportButton, "tutorial.export.confirm")
        let buttons = NSStackView.horizontal([Spacer(), cancel, exportButton], spacing: 8)
        let stack = NSStackView.vertical([title, formatControl, middle, estimate, buttons], spacing: 14)
        for view in [formatControl, buttons] { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        let container = NSView()
        container.addSubview(stack)
        stack.pinEdges(to: container, insets: NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
        container.widthAnchor.constraint(equalToConstant: 340).isActive = true
        view = container
        let options = Self.lastOptions
        formatControl.selectedSegment = Self.lastFormat.rawValue
        numbers.state = options.showNumbers ? .on : .off
        markers.state = options.showMarkers ? .on : .off
        notes.state = options.includeNotes ? .on : .off
        onePerPage.state = options.onePerPage ? .on : .off
        footer.state = options.footer ? .on : .off
        refresh()
    }

    var format: TutorialExportOptions.Format { TutorialExportOptions.Format(rawValue: max(0, formatControl.selectedSegment)) ?? .pdf }
    var options: TutorialExportOptions {
        TutorialExportOptions(showNumbers: numbers.state == .on, showMarkers: markers.state == .on, includeNotes: notes.state == .on,
                              onePerPage: onePerPage.state == .on, footer: footer.state == .on)
    }

    @objc private func changed() {
        Self.lastFormat = format; Self.lastOptions = options
        refresh()
    }

    private func refresh() {
        guard isViewLoaded else { return }
        let format = self.format, options = self.options
        onePerPage.isEnabled = format == .pdf
        let size = Format.bytes(guide.estimatedSize(format: format, options: options))
        switch format {
        case .pdf:
            estimate.stringValue = L("%d pages · A4 · about %@", guide.estimatedPageCount(options: options), size)
            exportButton.title = L("Export PDF…")
        case .html:
            estimate.stringValue = L("One file with %d images · about %@", guide.steps.count, size)
            exportButton.title = L("Export HTML…")
        case .markdown:
            estimate.stringValue = L("README and %d images · about %@", guide.steps.count, size)
            exportButton.title = L("Export Markdown…")
        }
        exportButton.isEnabled = !guide.steps.isEmpty
        preview.options = options
        preview.markerColor = guide.markerNSColor
        preview.portrait = format != .pdf || !options.onePerPage
    }

    @objc private func export() { onExport?(format, options) }
    @objc private func cancelExport() { onCancel?() }
}

/// A schematic page showing what the options change.
final class TutorialPagePreview: NSView {
    var options = TutorialExportOptions() { didSet { needsDisplay = true } }
    var markerColor = TutorialStyle.markerColors[0].color { didSet { needsDisplay = true } }
    var portrait = true { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Page preview"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        // A PDF with one step per page is landscape A4, like the export.
        let box = bounds.insetBy(dx: 2, dy: 2)
        let landscapeHeight = (box.width * 595 / 842).rounded()
        let page = portrait ? box : NSRect(x: box.minX, y: (box.midY - landscapeHeight / 2).rounded(), width: box.width, height: landscapeHeight)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow(); shadow.shadowColor = NSColor(white: 0, alpha: 0.1); shadow.shadowBlurRadius = 6; shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.set()
        NSColor.white.setFill(); NSBezierPath(roundedRect: page, xRadius: 4, yRadius: 4).fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor(hex: 0xE4E4E4).setStroke()
        NSBezierPath(roundedRect: page, xRadius: 4, yRadius: 4).stroke()
        let inner = page.insetBy(dx: 10, dy: 10)
        let slots = options.onePerPage || !portrait ? 1 : 2
        let slotHeight = (inner.height - CGFloat(slots - 1) * 8) / CGFloat(slots)
        for slot in 0..<slots {
            let top = inner.maxY - CGFloat(slot) * (slotHeight + 8)
            var y = top
            Theme.ink.setFill()
            NSRect(x: inner.minX, y: y - 6, width: inner.width * (options.showNumbers ? 0.7 : 0.6), height: 6).fill()
            y -= 12
            let noteRows = options.includeNotes ? 2 : 0
            let imageHeight = slotHeight - 12 - CGFloat(noteRows) * 7 - 4
            let imageRect = NSRect(x: inner.minX, y: y - imageHeight, width: inner.width, height: imageHeight)
            NSColor(hex: 0xF4F4F4).setFill(); NSBezierPath(roundedRect: imageRect, xRadius: 3, yRadius: 3).fill()
            NSColor(hex: 0xE4E4E4).setStroke(); NSBezierPath(roundedRect: imageRect, xRadius: 3, yRadius: 3).stroke()
            if options.showMarkers {
                let ring = NSBezierPath(ovalIn: NSRect(x: imageRect.maxX - 22, y: imageRect.maxY - 20, width: 12, height: 12))
                ring.lineWidth = 2; markerColor.setStroke(); ring.stroke()
            }
            if options.showNumbers {
                markerColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: imageRect.maxX - 12, y: imageRect.maxY - 12, width: 8, height: 8)).fill()
            }
            y = imageRect.minY - 6
            NSColor(hex: 0xD1D1D1).setFill()
            for row in 0..<noteRows { NSRect(x: inner.minX, y: y - 3, width: inner.width * (row == 0 ? 1 : 0.8), height: 3).fill(); y -= 7 }
        }
        if options.footer {
            NSColor(hex: 0x9F9F9F).setFill()
            NSRect(x: page.midX - 14, y: page.minY + 4, width: 28, height: 2).fill()
        }
    }
}
