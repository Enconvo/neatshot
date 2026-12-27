import Cocoa

/// Shapes a crop can keep (Crop › Aspect Ratio in the editor).
enum CropRatio: CaseIterable {
    case free, original, square, standard, classic, wide, portraitStandard, portraitClassic, story

    var title: String {
        switch self {
        case .free: return L("Freeform")
        case .original: return L("Original")
        case .square: return "1:1"
        case .standard: return "4:3"
        case .classic: return "3:2"
        case .wide: return "16:9"
        case .portraitStandard: return "3:4"
        case .portraitClassic: return "2:3"
        case .story: return "9:16"
        }
    }

    /// Width over height for an image of `size`; nil for a free crop.
    func value(for size: NSSize) -> CGFloat? {
        switch self {
        case .free: return nil
        case .original: return size.width / max(1, size.height)
        case .square: return 1
        case .standard: return 4.0 / 3.0
        case .classic: return 3.0 / 2.0
        case .wide: return 16.0 / 9.0
        case .portraitStandard: return 3.0 / 4.0
        case .portraitClassic: return 2.0 / 3.0
        case .story: return 9.0 / 16.0
        }
    }
}

/// Edits a capture project. View coordinates map to document coordinates by a
/// translation only (zoom comes from the enclosing scroll view's magnification):
/// without crop or background they are identical.
final class ProjectCanvasView: NSView, NSMenuItemValidation {
    private(set) var document: CaptureDocument
    /// The document changed (annotations, crop, background or title).
    var onChange: (() -> Void)?
    var onToolChange: ((AnnotationTool?) -> Void)?
    /// Selection, crop mode or text editing changed.
    var onStateChange: (() -> Void)?
    /// A shape was just drawn with a tool (not text) and committed, such as one a spoken label (`SpokenLabels`) goes beside.
    var onShapeFinished: ((AnnotationItem) -> Void)?
    var onSave: (() -> Void)?
    var onCopy: (() -> Void)?

    /// nil is the select / move tool.
    var tool: AnnotationTool? {
        didSet {
            finishTextEditing()
            if tool != nil { selectedID = nil; if isCropping { isCropping = false } }
            // Nothing drawn depends on the tool: the selection is cleared above, and blur or mosaic assets
            // repaint once they are ready.
            _ = assets
            onToolChange?(tool)
            onStateChange?()
        }
    }
    /// Crop mode shows the whole image with the crop frame on top.
    var isCropping = false {
        didSet {
            guard isCropping != oldValue else { return }
            finishTextEditing()
            if isCropping { selectedID = nil; if tool != nil { tool = nil } }
            layoutCanvas()
            onStateChange?()
        }
    }
    /// Shows the beautified result while a background is enabled ("Original" turns it off).
    var previewsBeautify = true { didSet { layoutCanvas() } }

    // Style for new annotations; also applied to the selection.
    var color = AppSettings.shared.annotationColor
    var strokeSize: StrokeSize = AppSettings.shared.annotationSize
    var fill: FillStyle = .none
    var arrowStyle: ArrowStyle = .tapered
    var textStyle: TextStyle = .plain
    /// New text's size in points, from the font size stepper; nil is the size's.
    var fontSize: CGFloat?
    var stepStyle: StepStyle = .numbers
    /// Only new mosaics take it: a drawn mosaic keeps its shape.
    var mosaicShape: MosaicShape = .rectangle
    var spotlightShape: SpotlightShape = .rectangle
    /// How strongly new mosaics and blurs hide what they cover.
    var strength: RedactionStrength = .medium
    /// New crops and crop handles keep this shape.
    var cropRatio: CropRatio = .free { didSet { if cropRatio != oldValue { onStateChange?() } } }
    /// Where each tool's style is remembered (`AppSettings.annotationToolStyles`), and its starting color and size.
    var settings = AppSettings.shared
    /// A turn of a large image is being made in the background; others wait for it.
    private(set) var isTurning = false

    private(set) var selectedID: UUID? {
        didSet {
            guard selectedID != oldValue else { return }
            // The outline and handles are an overlay: selecting repaints nothing of the image.
            syncSelectionOverlay()
            onStateChange?()
        }
    }
    private let selectionOverlay = EditorSelectionOverlay()
    /// Shown until the display image is ready: pixels already decoded for this capture, or its history thumbnail,
    /// so the editor's first frame shows the image rather than an empty canvas.
    private var placeholderCG: CGImage?
    #if DEBUG
    private(set) var drawsForTesting = 0
    /// Area repainted since the last reset, in view points.
    var drawnAreaForTesting: CGFloat = 0
    /// Time spent in `draw(_:)`, in seconds.
    private(set) var drawSecondsForTesting: Double = 0
    var selectionOverlayForTesting: NSView { selectionOverlay }
    var hasPlaceholderForTesting: Bool { placeholderCG != nil }
    #endif
    private var current: AnnotationItem?
    private var drag: Drag = .none
    /// Highlighter strokes drawn along text snap to it (`SmartHighlighter`).
    var snapsHighlighterToText = AppSettings.shared.highlighterSnapsToText { didSet { if snapsHighlighterToText != oldValue { onStateChange?() } } }
    /// Highlighter strokes whose text is still being read.
    private(set) var snappingCount = 0
    private let history = UndoManager()
    /// Decoded once and drawn directly; a second NSImage copy would double the memory of long captures.
    private var baseCG: CGImage?
    private var displayCG: CGImage?
    /// A large capture decoded once (`MappedPixels`), at its own size, at half that for a Retina capture, and a long
    /// one's overview: the smallest that still has a pixel for each one on screen is drawn.
    private var levels: [CGImage] = []
    private var nativeCG: CGImage? { levels.first }
    private var preparingDisplay = false
    private var displayOperation: Operation?
    private static let displayQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "ENShot.EditorImageDecode"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    /// Pixels per point of the base image.
    private let pixelScale: CGFloat
    private let previewAssets = PreviewRenderAssets()
    private(set) var textEditor: AnnotationTextView?
    private var editingID: UUID?
    private var editingTop: CGFloat = 0
    private var editingBefore: EditState?
    /// While true, continuous changes extend the last undo step instead of adding new ones.
    private var coalescing = false
    private var coalesceTimer: Timer?
    override var undoManager: UndoManager? { history }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private struct EditState {
        var annotations: [AnnotationItem]; var crop: CGRect?; var beautify: BeautifyStyle?; var outputScale: CGFloat?
        /// A window capture's shadow: shown or not, and where the window is, which Rotate and Resize move.
        var windowShadow: WindowShadow?
        /// The pixels, which only Rotate and Flip change; `revision` tells them apart without comparing their bytes.
        var basePNG: Data; var logicalSize: NSSize; var revision: Int
    }
    /// Which pixels the document has: each turn makes a new revision.
    private var baseRevision = 0
    private var revisions = 0
    private enum Drag {
        case none, drawing
        /// `source`: an ⌥-drag moves a copy, just above the annotation it copies; the copy is kept only if it moves.
        case moving(origin: NSPoint, before: EditState, original: AnnotationItem, source: UUID?)
        case resizing(handle: Int, before: EditState)
        /// The text tool: a click starts a line, a drag a box the text wraps in.
        case textBox(origin: NSPoint, box: NSRect?)
        case cropNew(origin: NSPoint, before: EditState)
        case cropMove(origin: NSPoint, start: CGRect, before: EditState)
        case cropResize(handle: ResizeHandle, start: CGRect, before: EditState)
    }

    static let selectionColor = NSColor(hex: 0x2F6FDB)

    init(document: CaptureDocument) {
        self.document = document
        baseCG = document.baseCGImage
        displayCG = baseCG
        pixelScale = baseCG.map { CGFloat($0.width) / max(1, document.logicalSize.width) } ?? 1
        super.init(frame: NSRect(origin: .zero, size: document.logicalSize))
        history.groupsByEvent = false
        history.levelsOfUndo = 200
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Screenshot being edited"))
        identifier = NSUserInterfaceItemIdentifier("editor.canvas")
        setAccessibilityIdentifier("editor.canvas")
        selectionOverlay.canvas = self
        selectionOverlay.isHidden = true
        addSubview(selectionOverlay)
        // Pictures dropped on the canvas become layers.
        registerForDraggedTypes([.fileURL, .png, .tiff])
        layoutCanvas()
        previewAssets.onChange = { [weak self] in self?.needsDisplay = true }
        prepareDisplayImage()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { displayOperation?.cancel() }

    /// PNG providers decode on the first draw, and a crop of one decodes all of it again. A large capture is decoded
    /// once, in the background (`MappedPixels`), so opening the editor, zooming and scrolling never decode it; a long
    /// one also gets a bounded overview, to draw it zoomed out.
    private func prepareDisplayImage() {
        guard let baseCG else { return }
        let pixels = Double(baseCG.width) * Double(baseCG.height)
        guard pixels > 2_000_000 else {
            previewAssets.reset(image: baseCG, logicalSize: document.logicalSize, seed: document.id)
            return
        }
        let ratio = pixels <= 24_000_000 ? 1 : min(sqrt(8_000_000 / pixels), 4096 / Double(max(baseCG.width, baseCG.height)))
        let width = max(1, Int(Double(baseCG.width) * ratio)), height = max(1, Int(Double(baseCG.height) * ratio))
        let retina = CGFloat(baseCG.width) / docBounds.width >= 1.5
        preparingDisplay = true
        displayCG = nil
        placeholderCG = EncodedPixels.image(for: document.id, encodedAs: document.basePNG)
            ?? CaptureStore.shared.thumbnail(document.id)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard operation?.isCancelled == false else { return }
            let native = MappedPixels.decode(baseCG)
            // Drawn at 1× or zoomed out, a Retina capture's own pixels would be resampled on every frame.
            let half = native.flatMap { native in
                retina ? MappedPixels.decode(native.image, width: (native.image.width + 1) / 2, height: (native.image.height + 1) / 2)?.image : nil
            }
            var overview: CGImage?
            if ratio < 1 {
                let source = half ?? native?.image ?? baseCG
                let space = source.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
                let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                context?.interpolationQuality = .high
                context?.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
                overview = context?.makeImage()
            }
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self, operation?.isCancelled == false else { return }
                // The decoded pixels stand in for the PNG's everywhere, so its decode isn't kept as well.
                if let native { self.baseCG = native.image }
                self.levels = [native?.image ?? baseCG, half, overview].compactMap { $0 }
                #if DEBUG
                self.nativeIsMappedForDiagnostics = native?.mapped == true
                #endif
                self.displayCG = overview ?? native?.image ?? baseCG
                self.placeholderCG = nil
                self.preparingDisplay = false
                self.previewAssets.reset(image: self.baseCG, logicalSize: self.document.logicalSize, seed: self.document.id)
                _ = self.assets
                self.displayOperation = nil
                self.needsDisplay = true
            }
        }
        displayOperation = operation
        Self.displayQueue.addOperation(operation)
    }

    /// New pixels (a turn, or undoing one): what was decoded from the old ones is dropped.
    private func reloadBase(_ image: CGImage?) {
        displayOperation?.cancel(); displayOperation = nil
        preparingDisplay = false
        placeholderCG = nil
        levels = []
        baseCG = image ?? document.basePixels
        displayCG = baseCG
        prepareDisplayImage()
        // Not the history thumbnail, which shows the old pixels.
        if EncodedPixels.image(for: document.id, encodedAs: document.basePNG) == nil { placeholderCG = image }
    }

    #if DEBUG
    var isPreviewReadyForDiagnostics: Bool {
        !preparingDisplay && previewAssets.isReady(assetNeeds, blurs: PreviewRenderAssets.blurAreas(assetItems))
    }
    var displayPixelSizeForDiagnostics: NSSize { displayCG.map { NSSize(width: $0.width, height: $0.height) } ?? .zero }
    /// Whether the decoded pixels are in a mapped file, rather than in memory.
    private(set) var nativeIsMappedForDiagnostics = false
    /// A large capture's own pixels are ready to draw when zoomed in.
    var isDetailReadyForDiagnostics: Bool { nativeCG != nil }
    /// The decoded pixels drawn for the visible part, and where they are.
    var detailPreviewForDiagnostics: (image: CGImage, frame: NSRect)? {
        guard let nativeCG else { return nil }
        let viewport = visibleRect.offsetBy(dx: -offset.x, dy: -offset.y).insetBy(dx: -32, dy: -32).intersection(docBounds)
        let sx = CGFloat(nativeCG.width) / docBounds.width, sy = CGFloat(nativeCG.height) / docBounds.height
        let pixels = CGRect(x: viewport.minX * sx, y: (docBounds.height - viewport.maxY) * sy, width: viewport.width * sx, height: viewport.height * sy)
            .integral.intersection(CGRect(x: 0, y: 0, width: nativeCG.width, height: nativeCG.height))
        guard let part = nativeCG.cropping(to: pixels) else { return nil }
        return (part, NSRect(x: pixels.minX / sx, y: docBounds.height - pixels.maxY / sy, width: pixels.width / sx, height: pixels.height / sy))
    }
    #endif

    // MARK: Geometry

    private var docBounds: NSRect { NSRect(origin: .zero, size: document.logicalSize) }
    /// As it's exported: its corners at least as round as a window it frames (`CaptureDocument.renderedBeautify`).
    private var activeBeautify: BeautifyStyle? {
        guard previewsBeautify, !isCropping else { return nil }
        return document.renderedBeautify
    }
    /// Where the visible content sits in view coordinates.
    var contentFrameInView: NSRect {
        let content = document.contentRect
        if isCropping { return docBounds }
        guard let style = activeBeautify else { return NSRect(origin: .zero, size: content.size) }
        let canvas = BeautifyRenderer.canvasSize(content: content.size, style: style)
        return BeautifyRenderer.contentFrame(content: content.size, canvas: canvas, style: style)
    }
    /// View position of document point (0, 0).
    private var offset: NSPoint {
        if isCropping { return .zero }
        let frame = contentFrameInView, content = document.contentRect
        return NSPoint(x: frame.minX - content.minX, y: frame.minY - content.minY)
    }
    private func docPoint(_ viewPoint: NSPoint) -> NSPoint { NSPoint(x: viewPoint.x - offset.x, y: viewPoint.y - offset.y) }
    private func viewRect(_ docRect: NSRect) -> NSRect { docRect.offsetBy(dx: offset.x, dy: offset.y) }
    /// Where `rect` (document coordinates) is in this view.
    func viewRect(forDocument rect: NSRect) -> NSRect { viewRect(rect) }

    /// The part of the export the canvas shows, without the selection, at most `side` points across in pixels: the
    /// image under the pointer in a drag. Drawn from the view, so a long capture costs no more than its visible part.
    func exportPreview(side: CGFloat = 440) -> NSImage? {
        let shown = (isCropping ? (document.crop ?? docBounds) : bounds).intersection(visibleRect).integral
        guard shown.width >= 1, shown.height >= 1 else { return nil }
        let scale = min(1, side / max(shown.width, shown.height)) * (window?.backingScaleFactor ?? 2)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: max(1, Int(shown.width * scale)),
                                            pixelsHigh: max(1, Int(shown.height * scale)), bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        bitmap.size = shown.size
        let hidden = selectionOverlay.isHidden
        selectionOverlay.isHidden = true
        cacheDisplay(in: shown, to: bitmap)
        selectionOverlay.isHidden = hidden
        let image = NSImage(size: shown.size)
        image.addRepresentation(bitmap)
        return image
    }
    /// Drawing is limited to what will be exported.
    private var drawableRect: NSRect { isCropping ? docBounds : document.contentRect }
    private func clamp(_ p: NSPoint, to rect: NSRect) -> NSPoint {
        NSPoint(x: max(rect.minX, min(p.x, rect.maxX)), y: max(rect.minY, min(p.y, rect.maxY)))
    }
    private var magnification: CGFloat { enclosingScrollView?.magnification ?? 1 }

    /// Resizes the view for crop / background changes and keeps the text editor in place.
    /// When only `changed` annotations differ, just their area is repainted.
    func layoutCanvas(changed: [AnnotationItem]? = nil) {
        let size: NSSize
        if isCropping { size = document.logicalSize }
        else if let style = activeBeautify { size = BeautifyRenderer.canvasSize(content: document.contentRect.size, style: style) }
        else { size = document.contentRect.size }
        if frame.size != size {
            setFrameSize(size)
            if let clip = enclosingScrollView?.contentView {
                clip.setBoundsOrigin(clip.constrainBoundsRect(clip.bounds).origin)
                enclosingScrollView?.reflectScrolledClipView(clip)
            }
            needsDisplay = true
        } else if let changed {
            invalidate(changed)
        } else {
            needsDisplay = true
        }
        // The window shadow on or off can keep the size and change the outline.
        updateShadowPath()
        positionTextEditor()
    }

    // MARK: Invalidation
    // Long scrolling captures can be tens of thousands of points tall: drags and edits
    // repaint only what changed instead of resampling the whole image on every event.

    /// Document area an annotation and its selection handles can paint.
    private func paintRect(_ item: AnnotationItem) -> NSRect {
        // Step badges grow with the number; arrow heads and strokes reach past the hit area.
        let rect = item.tool == .step ? item.hitBounds.insetBy(dx: -24, dy: -24) : item.hitBounds
        let margin = 16 + 12 / magnification
        return rect.insetBy(dx: -margin, dy: -margin)
    }

    /// Repaints the area of annotations that were added, removed or changed.
    private func invalidate(_ items: [AnnotationItem]) {
        // A spotlight dims everything outside it, so adding or changing one affects the whole image.
        if items.contains(where: { $0.tool == .spotlight }) { needsDisplay = true; return }
        for item in items { setNeedsDisplay(viewRect(paintRect(item))) }
    }

    /// Repaints the crop overlay where it moved from `old` to `new`.
    private func invalidateCrop(_ old: NSRect, _ new: NSRect) {
        let margin = 14 / magnification
        for crop in [old, new] {
            setNeedsDisplay(crop.insetBy(dx: -margin, dy: -margin))
            setNeedsDisplay(cropBadge(for: crop).rect.insetBy(dx: -2, dy: -2))
        }
        // The dimmed area changes only between the two frames.
        setNeedsDisplay(old.union(new))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateShadowPath()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateShadowPath()
    }

    /// The editor gives the canvas a drop shadow. A shadow path keeps Core Animation from
    /// rendering the (possibly huge) layer offscreen to find its outline on every frame.
    private func updateShadowPath() {
        let bounds = NSRect(origin: .zero, size: frame.size)
        // A window shown whole on its own has rounded corners, and so has its shadow.
        if activeBeautify == nil, !isCropping, let window = document.windowClip, window.rect == document.contentRect {
            layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: window.radius, cornerHeight: window.radius, transform: nil)
        } else {
            layer?.shadowPath = CGPath(rect: bounds, transform: nil)
        }
    }

    #if DEBUG
    var shadowPathForTesting: CGPath? { layer?.shadowPath }
    #endif

    // MARK: Drawing

    private var assetItems: [AnnotationItem] { document.annotations + (current.map { [$0] } ?? []) }

    private var assetNeeds: Set<PreviewRenderAssets.Need> { PreviewRenderAssets.needs(assetItems, tool: tool, strength: strength) }

    /// A large capture's blurs are made only where they are.
    private var assets: RenderAssets { previewAssets.prepare(assetNeeds, blurs: PreviewRenderAssets.blurAreas(assetItems)) }

    /// Places the selection overlay before each repaint: annotations move, and handles keep their size on screen.
    override func viewWillDraw() {
        super.viewWillDraw()
        syncSelectionOverlay()
    }

    private var shownSelection: AnnotationItem? { editingID == nil ? selectedItem : nil }

    private func syncSelectionOverlay() {
        guard let item = shownSelection else {
            if !selectionOverlay.isHidden { selectionOverlay.isHidden = true }
            return
        }
        let outline = item.tool == .text ? item.hitBounds.insetBy(dx: 2, dy: 2) : item.hitBounds
        let covered = handleRects(for: item).reduce(outline) { $0.union($1) }
        let frame = viewRect(covered.insetBy(dx: -3 / magnification, dy: -3 / magnification))
        if selectionOverlay.frame != frame { selectionOverlay.frame = frame }
        selectionOverlay.isHidden = false
        selectionOverlay.needsDisplay = true
    }

    /// Draws the selection in the overlay's coordinates.
    fileprivate func drawSelectionOverlay(in overlay: NSView) {
        guard let item = shownSelection else { return }
        let transform = NSAffineTransform()
        transform.translateX(by: offset.x - overlay.frame.minX, yBy: offset.y - overlay.frame.minY)
        transform.concat()
        drawSelection(item)
    }

    override func draw(_ dirtyRect: NSRect) {
        #if DEBUG
        drawsForTesting += 1
        drawnAreaForTesting += dirtyRect.width * dirtyRect.height
        let started = CFAbsoluteTimeGetCurrent()
        defer { drawSecondsForTesting += CFAbsoluteTimeGetCurrent() - started }
        #endif
        let frame = contentFrameInView
        var clip = NSBezierPath(rect: frame)
        if let style = activeBeautify {
            // Shadows ignore the zoom transform; scaling them keeps the preview proportional to the export.
            BeautifyRenderer.drawBackdrop(style, canvas: bounds, content: frame, shadowScale: convert(NSSize(width: 1, height: 1), to: nil).width)
            let radius = min(style.cornerRadius, min(frame.width, frame.height) / 2)
            clip = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
        }
        NSGraphicsContext.saveGraphicsState()
        clip.addClip()
        let transform = NSAffineTransform()
        transform.translateX(by: offset.x, yBy: offset.y)
        transform.concat()
        // A window shown without its shadow: its rounded corners, as it's exported.
        if let window = document.windowClip { NSBezierPath(roundedRect: window.rect, xRadius: window.radius, yRadius: window.radius).addClip() }
        drawBase(in: dirtyRect.offsetBy(dx: -offset.x, dy: -offset.y))
        let visible = document.annotations.filter { $0.id != editingID } + (current.map { [$0] } ?? [])
        AnnotationRenderer.drawAll(visible, in: docBounds, assets: assets, shadowScale: convert(NSSize(width: 1, height: 1), to: nil).width)
        NSGraphicsContext.restoreGraphicsState()
        if isCropping { drawCropOverlay() }
        if case .textBox(_, let box?) = drag {
            let path = NSBezierPath(rect: viewRect(box))
            path.lineWidth = 1.5 / magnification
            path.setLineDash([4 / magnification, 3 / magnification], count: 2, phase: 0)
            Self.selectionColor.setStroke(); path.stroke()
        }
        if let editor = textEditor {
            Self.selectionColor.setStroke()
            let path = NSBezierPath(rect: editor.frame.insetBy(dx: -3, dy: -3))
            path.lineWidth = 1.5 / magnification
            path.stroke()
        }
    }

    /// Draws only the part of the base image under `dirty` (document coordinates), so a small
    /// repaint of a long capture doesn't resample the whole image.
    private func drawBase(in dirty: NSRect) {
        guard let shown = displayCG ?? placeholderCG, let context = NSGraphicsContext.current?.cgContext else { return }
        // Of the decoded sizes, the smallest with a pixel for each one on screen, and only the part being drawn.
        let wanted = magnification * (window?.backingScaleFactor ?? 1)
        let baseCG = levels.last { CGFloat($0.width) / docBounds.width * 1.05 >= wanted } ?? levels.first ?? shown
        // A margin keeps resampling at the edge of the repainted area identical to a full redraw.
        let pad = max(2, 4 / magnification)
        let needed = dirty.insetBy(dx: -pad, dy: -pad).intersection(docBounds)
        guard !needed.isEmpty else { return }
        let sx = CGFloat(baseCG.width) / docBounds.width, sy = CGFloat(baseCG.height) / docBounds.height
        let pixels = CGRect(x: needed.minX * sx, y: (docBounds.height - needed.maxY) * sy, width: needed.width * sx, height: needed.height * sy)
            .integral.intersection(CGRect(x: 0, y: 0, width: baseCG.width, height: baseCG.height))
        guard !pixels.isEmpty, let part = baseCG.cropping(to: pixels) else { return }
        context.interpolationQuality = .high
        context.draw(part, in: CGRect(x: pixels.minX / sx, y: docBounds.height - pixels.maxY / sy, width: pixels.width / sx, height: pixels.height / sy))
    }

    private func handleRects(for item: AnnotationItem) -> [NSRect] {
        let side = 8 / magnification
        func square(_ p: NSPoint) -> NSRect { NSRect(x: p.x - side / 2, y: p.y - side / 2, width: side, height: side) }
        if item.isRegion {
            let r = item.boundingRect
            return [NSPoint(x: r.minX, y: r.maxY), NSPoint(x: r.maxX, y: r.maxY), NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX, y: r.minY)].map(square)
        }
        switch item.tool {
        // A curved arrow's third handle bends it.
        case .arrow, .line:
            return [square(item.startPoint), square(item.endPoint)] + (item.tool == .arrow && item.arrowStyle == .curved ? [square(item.curveMidpoint)] : [])
        // The sides set the width the text wraps at.
        case .text:
            let r = item.hitBounds.insetBy(dx: 2, dy: 2)
            return [NSPoint(x: r.minX, y: r.midY), NSPoint(x: r.maxX, y: r.midY)].map(square)
        default: return []
        }
    }

    private func drawSelection(_ item: AnnotationItem) {
        let width = 1.5 / magnification
        Self.selectionColor.setStroke()
        let outline = item.tool.isSegment ? nil : NSBezierPath(rect: item.tool == .text ? item.hitBounds.insetBy(dx: 2, dy: 2) : item.hitBounds)
        if let outline {
            outline.lineWidth = width
            if item.tool != .text { outline.setLineDash([4 / magnification, 3 / magnification], count: 2, phase: 0) }
            outline.stroke()
        }
        for rect in handleRects(for: item) {
            NSColor.white.setFill(); rect.fill()
            let border = NSBezierPath(rect: rect); border.lineWidth = width; border.stroke()
        }
    }

    private var cropRect: NSRect { document.crop.map { $0.intersection(docBounds) } ?? docBounds }

    private func drawCropOverlay() {
        let crop = cropRect
        let dim = NSBezierPath(rect: bounds)
        dim.append(NSBezierPath(rect: crop))
        dim.windingRule = .evenOdd
        NSColor(white: 0, alpha: 0.5).setFill(); dim.fill()
        let line = 1 / magnification
        NSColor(white: 1, alpha: 0.45).setStroke()
        for i in 1...2 {
            let x = crop.minX + crop.width * CGFloat(i) / 3, y = crop.minY + crop.height * CGFloat(i) / 3
            let grid = NSBezierPath()
            grid.move(to: NSPoint(x: x, y: crop.minY)); grid.line(to: NSPoint(x: x, y: crop.maxY))
            grid.move(to: NSPoint(x: crop.minX, y: y)); grid.line(to: NSPoint(x: crop.maxX, y: y))
            grid.lineWidth = line; grid.stroke()
        }
        Theme.brand.setStroke()
        let border = NSBezierPath(rect: crop); border.lineWidth = 2 / magnification; border.stroke()
        // The guides the crop is caught on, across the image.
        if caughtGuides.x != nil || caughtGuides.y != nil {
            let guides = NSBezierPath()
            if let x = caughtGuides.x { guides.move(to: NSPoint(x: x, y: 0)); guides.line(to: NSPoint(x: x, y: docBounds.height)) }
            if let y = caughtGuides.y { guides.move(to: NSPoint(x: 0, y: y)); guides.line(to: NSPoint(x: docBounds.width, y: y)) }
            guides.lineWidth = 1 / magnification
            guides.setLineDash([5 / magnification, 3 / magnification], count: 2, phase: 0)
            Theme.annotationYellow.setStroke(); guides.stroke()
        }
        for handle in ResizeHandle.allCases {
            let rect = handle.handleRect(in: crop, size: 10 / magnification)
            NSColor.white.setFill(); rect.fill()
            Theme.brand.setStroke()
            let path = NSBezierPath(rect: rect); path.lineWidth = 1.5 / magnification; path.stroke()
        }
        let badge = cropBadge(for: crop)
        let pad = 5 / magnification
        Theme.hudBackground.setFill()
        NSBezierPath(roundedRect: badge.rect, xRadius: 4 / magnification, yRadius: 4 / magnification).fill()
        badge.label.draw(at: NSPoint(x: badge.rect.minX + pad, y: badge.rect.minY + pad / 2), withAttributes: badge.attributes)
    }

    /// The pixel-size badge above the crop frame (inside it when there's no room above).
    private func cropBadge(for crop: NSRect) -> (rect: NSRect, label: NSString, attributes: [NSAttributedString.Key: Any]) {
        let label = Format.pixels(NSSize(width: crop.width * pixelScale, height: crop.height * pixelScale)) as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.digits(11 / magnification, .medium), .foregroundColor: Theme.hudText]
        let size = label.size(withAttributes: attributes)
        let pad = 5 / magnification
        var badge = NSRect(x: crop.minX, y: crop.maxY + 4 / magnification, width: size.width + pad * 2, height: size.height + pad)
        if badge.maxY > bounds.maxY { badge.origin.y = crop.maxY - badge.height - 4 / magnification; badge.origin.x += 4 / magnification }
        return (badge, label, attributes)
    }

    // MARK: State and undo

    private var state: EditState {
        get {
            EditState(annotations: document.annotations, crop: document.crop, beautify: document.beautify, outputScale: document.outputScale,
                      windowShadow: document.windowShadow, basePNG: document.basePNG, logicalSize: document.logicalSize, revision: baseRevision)
        }
        set {
            document.annotations = newValue.annotations; document.crop = newValue.crop; document.beautify = newValue.beautify
            document.outputScale = newValue.outputScale; document.windowShadow = newValue.windowShadow
            if newValue.revision != baseRevision {
                document.basePNG = newValue.basePNG; document.logicalSize = newValue.logicalSize
                baseRevision = newValue.revision
                reloadBase(nil)
            }
        }
    }

    private func restore(_ snapshot: EditState) {
        endCoalescing()
        let previous = state
        history.registerUndo(withTarget: self) { $0.restore(previous) }
        state = snapshot
        if let selectedID, !document.annotations.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
        layoutCanvas(); onChange?()
    }

    /// Records one undo step. `changed` names the annotations whose area needs repainting (nil repaints everything).
    private func commit(_ before: EditState, _ actionName: String, changed: [AnnotationItem]? = nil) {
        endCoalescing()
        history.beginUndoGrouping()
        history.registerUndo(withTarget: self) { $0.restore(before) }
        history.setActionName(actionName)
        history.endUndoGrouping()
        layoutCanvas(changed: changed); onChange?()
    }

    private func endCoalescing() {
        coalesceTimer?.invalidate(); coalesceTimer = nil
        coalescing = false
    }

    /// Ends a continuous change (slider released), so the next change starts a new undo step.
    func endContinuousChange() { endCoalescing() }

    /// While text is being typed, undo and redo apply to the typing; otherwise to the document.
    func undo() {
        if let editor = textEditor {
            if let typing = editor.undoManager, typing.canUndo {
                typing.undo()
                editingTextChanged(editor.string)
            } else {
                finishTextEditing()
            }
            return
        }
        if history.canUndo { history.undo() }
    }

    func redo() {
        if let editor = textEditor {
            if let typing = editor.undoManager, typing.canRedo {
                typing.redo()
                editingTextChanged(editor.string)
            }
            return
        }
        if history.canRedo { history.redo() }
    }

    var canUndo: Bool { isEditingText || history.canUndo }
    var canRedo: Bool { textEditor.map { $0.undoManager?.canRedo == true } ?? history.canRedo }

    // MARK: Editing API

    var selectedItem: AnnotationItem? { document.annotations.first { $0.id == selectedID } }

    func select(_ id: UUID?) {
        finishTextEditing()
        if id != nil, tool != nil { tool = nil }
        if id != nil, isCropping { isCropping = false }
        selectedID = id
    }

    /// A tool chosen in the toolbar or by its key: it draws with what it was last used with, or a new tool with the
    /// color and size from Settings.
    func choose(_ tool: AnnotationTool?) {
        if let tool {
            let style = settings.annotationToolStyles[tool.rawValue] ?? AnnotationToolStyle()
            color = style.color.flatMap { NSColor(hexString: $0) } ?? settings.annotationColor
            strokeSize = style.size ?? settings.annotationSize
            fontSize = style.fontSize
            fill = style.fill ?? .none
            arrowStyle = style.arrowStyle ?? .tapered
            textStyle = style.textStyle ?? .plain
            stepStyle = style.stepStyle ?? .numbers
            mosaicShape = style.mosaicShape ?? .rectangle
            spotlightShape = style.spotlightShape ?? .rectangle
            strength = style.strength ?? .medium
        }
        self.tool = tool
    }

    /// Keeps a style change for the tool it was made with: the text being typed, the selection's or the chosen tool.
    /// One made with none of them is every tool's.
    private func remember(for only: AnnotationTool? = nil, _ change: (inout AnnotationToolStyle) -> Void) {
        let target = only ?? (editingID != nil ? .text : selectedItem?.tool ?? tool)
        guard target != .image else { return }
        var styles = settings.annotationToolStyles
        for tool in target.map({ [$0] }) ?? AnnotationTool.toolbarOrder { change(&styles[tool.rawValue, default: AnnotationToolStyle()]) }
        settings.annotationToolStyles = styles
    }

    func changeStyle(color: NSColor? = nil, size: StrokeSize? = nil, fill: FillStyle? = nil, arrowStyle: ArrowStyle? = nil,
                     textStyle: TextStyle? = nil, stepStyle: StepStyle? = nil, mosaicShape: MosaicShape? = nil,
                     spotlightShape: SpotlightShape? = nil, strength: RedactionStrength? = nil) {
        if let color { self.color = color }
        if let size {
            strokeSize = size
            // For text, a size is one of the font size's quick picks.
            if (selectedItem?.tool ?? tool) == .text || textEditor != nil { fontSize = nil }
        }
        if let fill { self.fill = fill }
        if let arrowStyle { self.arrowStyle = arrowStyle }
        if let textStyle { self.textStyle = textStyle }
        if let stepStyle { self.stepStyle = stepStyle }
        if let mosaicShape { self.mosaicShape = mosaicShape }
        if let spotlightShape { self.spotlightShape = spotlightShape }
        if let strength {
            self.strength = strength
            // Its picture is made before it's drawn with, as a chosen tool's is.
            _ = assets
        }
        remember { style in
            if let color { style.color = color.hexString }
            if let size { style.size = size; style.fontSize = nil }
            if let fill { style.fill = fill }
            if let arrowStyle { style.arrowStyle = arrowStyle }
            if let textStyle { style.textStyle = textStyle }
            if let stepStyle { style.stepStyle = stepStyle }
            if let mosaicShape { style.mosaicShape = mosaicShape }
            if let spotlightShape { style.spotlightShape = spotlightShape }
            if let strength { style.strength = strength }
        }
        if let editor = textEditor, let editingID, let index = document.annotations.firstIndex(where: { $0.id == editingID }) {
            if let color { document.annotations[index].color = color }
            if let size { document.annotations[index].size = size; document.annotations[index].fontSize = nil }
            if let textStyle { document.annotations[index].textStyle = textStyle }
            editor.apply(document.annotations[index], scale: convert(NSSize(width: 1, height: 1), to: nil).width)
            positionTextEditor()
            return
        }
        guard let index = document.annotations.firstIndex(where: { $0.id == selectedID }) else { onStateChange?(); return }
        let before = state
        let original = document.annotations[index]
        var item = original
        if let color, item.tool.supportsColorSelection { item.color = color }
        // A band snapped to text takes the size's width again.
        if let size, size != item.size || item.fontSize != nil { item.size = size; item.highlightHeight = nil; item.fontSize = nil }
        if let fill, item.tool.supportsFill { item.fill = fill }
        if let arrowStyle, item.tool == .arrow { item.arrowStyle = arrowStyle }
        if let textStyle, item.tool == .text { item.textStyle = textStyle }
        if let stepStyle, item.tool == .step { item.stepStyle = stepStyle }
        if let spotlightShape, item.tool == .spotlight { item.spotlightShape = spotlightShape }
        if let strength, item.tool == .mosaic || item.tool == .blur { item.strength = strength }
        document.annotations[index] = item
        commit(before, L("Change Style"), changed: [original, item])
    }

    /// The font size stepper: the selected or edited text's size in points, and new text's. It stays within
    /// `AnnotationItem.fontSizes`.
    func changeFontSize(_ points: CGFloat) {
        let range = AnnotationItem.fontSizes
        let value = min(max(points.rounded(), range.lowerBound), range.upperBound)
        fontSize = value
        remember(for: .text) { $0.fontSize = value }
        if let editor = textEditor, let editingID, let index = document.annotations.firstIndex(where: { $0.id == editingID }) {
            document.annotations[index].fontSize = value
            editor.apply(document.annotations[index], scale: convert(NSSize(width: 1, height: 1), to: nil).width)
            positionTextEditor()
            return
        }
        guard let index = document.annotations.firstIndex(where: { $0.id == selectedID }), document.annotations[index].tool == .text,
              document.annotations[index].textFontSize != value else { onStateChange?(); return }
        let before = state
        let original = document.annotations[index]
        document.annotations[index].fontSize = value
        commit(before, L("Font Size"), changed: [original, document.annotations[index]])
    }

    func deleteSelection() {
        finishTextEditing()
        guard let selectedID, let removed = selectedItem else { return }
        let before = state
        document.annotations.removeAll { $0.id == selectedID }
        self.selectedID = nil
        commit(before, L("Delete"), changed: [removed])
    }

    /// ⌘D: a copy of the selection just below and to the right of it (above and to the left at the far edge), above
    /// it and selected, as one Duplicate step. A counter's copy keeps its number, as with ⌥-drag.
    func duplicateSelection() {
        finishTextEditing()
        guard let index = document.annotations.firstIndex(where: { $0.id == selectedID }) else { return }
        let before = state
        let original = document.annotations[index]
        var copy = original.translated(x: 16, y: -16)
        if !drawableRect.contains(copy.hitBounds) { copy = original.translated(x: -16, y: 16) }
        copy.id = UUID()
        document.annotations.insert(copy, at: index + 1)
        selectedID = copy.id
        commit(before, L("Duplicate"), changed: [copy])
    }

    /// 1 to 7: the palette's colors, for the selection or what's drawn next.
    private func chooseColor(at index: Int) {
        guard !isCropping, (selectedItem?.tool ?? tool)?.supportsColorSelection ?? true else { NSSound.beep(); return }
        let entry = Theme.palette[index]
        changeStyle(color: entry.color)
        announce(entry.name)
    }

    /// Font sizes [ and ] step through for text, in points.
    static let fontSteps: [CGFloat] = [8, 10, 12, 14, 16, 18, 20, 24, 28, 32, 36, 42, 48, 56, 64, 72, 96, 120, 144, 160]

    /// [ and ]: the next size down or up, for the selection or what's drawn next, as the inspector's Size shows it.
    /// Text steps through `fontSteps`; shapes without a size (blur, spotlight, a picture, a mosaic box) beep.
    private func stepSize(up: Bool) {
        let item = editingID == nil ? selectedItem : document.annotations.first { $0.id == editingID }
        let target = item?.tool ?? tool
        let mosaicBox = target == .mosaic && (item.map(\.isRegion) ?? (mosaicShape == .rectangle))
        guard !isCropping, ![.spotlight, .image].contains(target) else { NSSound.beep(); return }
        // A blur and a mosaic box have no size: the keys step how strongly they hide.
        if target == .blur || mosaicBox {
            guard let next = RedactionStrength(rawValue: (item?.strength ?? strength).rawValue + (up ? 1 : -1)) else { NSSound.beep(); return }
            changeStyle(strength: next)
            announce(next.title)
            return
        }
        if target == .text {
            let points = item?.textFontSize ?? fontSize ?? strokeSize.fontSize
            guard let next = up ? Self.fontSteps.first(where: { $0 > points }) : Self.fontSteps.last(where: { $0 < points }) else { NSSound.beep(); return }
            changeFontSize(next)
            announce(L("%d pt", Int(next)))
            return
        }
        guard let next = StrokeSize(rawValue: (item?.size ?? strokeSize).rawValue + (up ? 1 : -1)) else { NSSound.beep(); return }
        changeStyle(size: next)
        announce(target == .step ? [L("Small"), L("Medium"), L("Large")][next.rawValue] : next.title)
    }

    /// Says what a key changed to VoiceOver users; everyone else sees it in the inspector.
    private func announce(_ text: String) {
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Moves an annotation to `index` in drawing order (0 is the bottom layer).
    func moveAnnotation(_ id: UUID, to index: Int) {
        finishTextEditing()
        guard let from = document.annotations.firstIndex(where: { $0.id == id }) else { return }
        let target = max(0, min(index, document.annotations.count - 1))
        guard from != target else { return }
        let before = state
        let item = document.annotations.remove(at: from)
        document.annotations.insert(item, at: target)
        commit(before, L("Reorder"), changed: [item])
    }

    func bringToFront() { if let selectedID { moveAnnotation(selectedID, to: document.annotations.count - 1) } }
    func sendToBack() { if let selectedID { moveAnnotation(selectedID, to: 0) } }

    /// Rotate and Flip: the pixels and everything on them, in one undo step. A large image turns in the background.
    func turn(_ turn: ImageTurn) {
        guard !isTurning, let image = baseCG ?? document.basePixels else { return }
        finishTextEditing()
        isTurning = true
        let revision = baseRevision
        CaptureWork.run(pixels: Double(image.width) * Double(image.height), title: L("Turning the image…"), {
            CaptureDocument.turnedPixels(image, turn)
        }) { [weak self] turned in
            guard let self else { return }
            self.isTurning = false
            // Undone meanwhile: these pixels are of an image no longer shown.
            guard self.baseRevision == revision else { return }
            guard let turned else {
                Toast.show(L("The image couldn't be turned"), symbol: "exclamationmark.triangle")
                return
            }
            let before = self.state
            let selected = self.selectedID.flatMap { id in self.document.annotations.firstIndex { $0.id == id } }
            self.document.apply(turn, pixels: turned.pixels, png: turned.png)
            // A turned picture is a new layer (`AnnotationItem.turned`); it stays selected.
            if let selected { self.selectedID = self.document.annotations[selected].id }
            self.revisions += 1
            self.baseRevision = self.revisions
            self.reloadBase(turned.pixels)
            self.commit(before, turn.title)
        }
    }

    /// Resize…: the pixels resampled to `pixels`, the annotations and the crop scaled with them, in one undo step. A large
    /// image is resampled in the background.
    func resize(to pixels: CGSize) {
        guard !isTurning, let image = baseCG ?? document.basePixels else { return }
        let previous = CGSize(width: image.width, height: image.height)
        guard pixels != previous else { return }
        finishTextEditing()
        isTurning = true
        let revision = baseRevision
        CaptureWork.run(pixels: max(Double(image.width) * Double(image.height), Double(pixels.width) * Double(pixels.height)), title: L("Resizing the image…"), {
            CaptureDocument.resizedPixels(image, to: pixels)
        }) { [weak self] resized in
            guard let self else { return }
            self.isTurning = false
            guard self.baseRevision == revision else { return }
            guard let resized else {
                Toast.show(L("The image couldn't be resized"), symbol: "exclamationmark.triangle")
                return
            }
            let before = self.state
            self.document.resize(from: previous, to: resized.pixels, png: resized.png)
            self.revisions += 1
            self.baseRevision = self.revisions
            self.reloadBase(resized.pixels)
            self.commit(before, L("Resize"))
        }
    }

    /// The pixel size Resize… starts from.
    var pixelSize: CGSize { (baseCG ?? document.basePixels).map { CGSize(width: $0.width, height: $0.height) } ?? document.logicalSize }

    /// Image Size: the export's share of the original's pixels; nil or 1 keeps them.
    func setOutputScale(_ scale: CGFloat?) {
        let range = CaptureDocument.outputScales
        let value = scale.flatMap { abs($0 - 1) < 0.0005 ? nil : min(max($0, range.lowerBound), range.upperBound) }
        guard value != document.outputScale else { return }
        let before = state
        document.outputScale = value
        commit(before, L("Image Size"))
    }

    /// Chooses the crop's shape and crops the current crop (or the whole image) to the largest centered part of it.
    func setCropRatio(_ ratio: CropRatio) {
        cropRatio = ratio
        guard let value = ratio.value(for: document.logicalSize) else { return }
        let area = cropRect
        let exact = area.width / area.height > value ? NSSize(width: area.height * value, height: area.height)
            : NSSize(width: area.width, height: area.width / value)
        // In whole points, so the crop's rounding outward doesn't stretch the shape.
        let size = NSSize(width: exact.width.rounded(.down), height: exact.height.rounded(.down))
        setCrop(NSRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(), width: size.width, height: size.height))
    }

    func setCrop(_ rect: CGRect?) {
        let normalized = rect.map { $0.standardized.intersection(docBounds).integral }
        let crop = normalized.flatMap { $0.width >= 2 && $0.height >= 2 && $0 != docBounds ? $0 : nil }
        guard crop != document.crop else { return }
        let before = state
        document.crop = crop
        commit(before, L("Crop"))
    }

    /// `continuous` changes (slider drags) are merged into one undo step.
    func setBeautify(_ style: BeautifyStyle?, continuous: Bool = false) {
        guard style != document.beautify else { return }
        if continuous, coalescing {
            // Slider drags arrive as many small changes; they extend one undo step.
            document.beautify = style
            layoutCanvas(); onChange?()
        } else {
            let before = state
            document.beautify = style
            commit(before, L("Background"))
        }
        if continuous {
            coalescing = true
            coalesceTimer?.invalidate()
            coalesceTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in self?.endCoalescing() }
        }
    }

    /// A window capture's shadow on or off (G30), in one undo step. Off, the window is shown alone, its corners clear.
    func setWindowShadowShown(_ shown: Bool) {
        guard let shadow = document.windowShadow, shadow.shown != shown else { return }
        finishTextEditing()
        let before = state
        document.windowShadow?.shown = shown
        commit(before, L("Window Shadow"))
    }

    /// Auto Balance: crops to what the screenshot shows with even margins of its own background, centers it on `style`
    /// and turns the background on, in one step. False when its edges aren't one color: it is then only centered.
    @discardableResult
    func autoBalance(_ style: BeautifyStyle) -> Bool {
        guard let image = baseCG else { return false }
        let crop = BeautifyRenderer.balancedCrop(of: image, logicalSize: document.logicalSize, within: document.crop,
                                                 keeping: document.annotations.map(\.hitBounds))
        var beautify = style
        beautify.enabled = true
        beautify.alignment = 4
        let before = state
        if let crop { document.crop = crop == docBounds ? nil : crop }
        document.beautify = beautify
        if document.crop != before.crop || document.beautify != before.beautify { commit(before, L("Auto Balance")) }
        return crop != nil
    }

    /// `notify` false adopts a title saved elsewhere (a rename in history) without marking the project edited.
    func updateTitle(_ title: String, notify: Bool = true) {
        // Projects reject very long titles; keep what can be saved.
        let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        guard !trimmed.isEmpty, trimmed != document.title else { return }
        document.title = trimmed
        if notify { onChange?() }
    }

    // MARK: Inline text

    var isEditingText: Bool { textEditor != nil }

    /// Starts editing a new text annotation whose first line is centered on `point`.
    func beginText(at point: NSPoint) {
        var item = AnnotationItem(tool: .text, color: color, size: strokeSize, startPoint: point, text: "", textStyle: textStyle)
        item.fontSize = fontSize
        let lineHeight = ceil(item.textFont.ascender - item.textFont.descender + item.textFont.leading) + item.textInset.height * 2
        var placed = item
        placed.startPoint = NSPoint(x: point.x, y: point.y - lineHeight / 2)
        finishTextEditing()
        let before = state
        document.annotations.append(placed)
        startEditing(placed.id, before: before, top: point.y + lineHeight / 2)
    }

    /// Starts editing a new text annotation that wraps in `box`, from its top-left corner.
    func beginText(in box: NSRect) {
        var item = AnnotationItem(tool: .text, color: color, size: strokeSize, startPoint: NSPoint(x: box.minX, y: box.maxY), text: "",
                                  textStyle: textStyle, textWidth: max(AnnotationItem.minimumTextWidth, box.width))
        item.fontSize = fontSize
        finishTextEditing()
        let before = state
        document.annotations.append(item)
        startEditing(item.id, before: before, top: box.maxY)
    }

    func editText(_ id: UUID) {
        finishTextEditing()
        guard let item = document.annotations.first(where: { $0.id == id && $0.tool == .text }) else { return }
        startEditing(id, before: state, top: item.startPoint.y + item.textSize.height)
    }

    private func startEditing(_ id: UUID, before: EditState, top: CGFloat) {
        guard let item = document.annotations.first(where: { $0.id == id }) else { return }
        editingID = id
        editingBefore = before
        selectedID = id
        let editor = AnnotationTextView(item: item, scale: convert(NSSize(width: 1, height: 1), to: nil).width)
        editor.onFinish = { [weak self] in self?.finishTextEditing() }
        editor.onTextChange = { [weak self] text in self?.editingTextChanged(text) }
        editingTop = top
        textEditor = editor
        addSubview(editor)
        positionTextEditor()
        window?.makeFirstResponder(editor)
        // The editor replaces the drawn text and its selection handles.
        setNeedsDisplay(viewRect(paintRect(item)))
        onStateChange?()
    }

    private func editingTextChanged(_ text: String) {
        guard let editingID, let index = document.annotations.firstIndex(where: { $0.id == editingID }) else { return }
        document.annotations[index].text = text
        positionTextEditor()
    }

    private func positionTextEditor() {
        guard let editor = textEditor, let editingID, let index = document.annotations.firstIndex(where: { $0.id == editingID }) else { return }
        var item = document.annotations[index]
        var size = item.text.isEmpty ? NSSize(width: item.textWidth ?? 0, height: 0) : item.textSize
        let line = ceil(item.textFont.ascender - item.textFont.descender + item.textFont.leading)
        // An empty or trailing line still needs room for the insertion point.
        let lines = max(1, item.text.components(separatedBy: "\n").count)
        size.height = max(size.height, (item.textWidth == nil ? CGFloat(lines) * line : line) + item.textInset.height * 2)
        if item.text.hasSuffix("\n") && item.textWidth != nil { size.height += line }
        size.width = max(size.width, line * 0.6 + item.textInset.width * 2)
        item.startPoint.y = editingTop - size.height
        document.annotations[index].startPoint = item.startPoint
        let old = editor.frame
        editor.frame = viewRect(NSRect(origin: item.startPoint, size: NSSize(width: size.width + 4, height: size.height)))
        // Only the outline around the editor changes while typing.
        let pad = 6 / magnification
        if !old.isEmpty { setNeedsDisplay(old.insetBy(dx: -pad, dy: -pad)) }
        setNeedsDisplay(editor.frame.insetBy(dx: -pad, dy: -pad))
    }

    /// Adds `item` as an undo step of its own, such as a spoken label. While text is typed it goes under the typing: the
    /// typing's step then starts from a state with it, so undoing the typing keeps it, and undoing it next leaves the
    /// document as it was before both.
    func addAnnotation(_ item: AnnotationItem, actionName: String) {
        let before = editingBefore ?? state
        editingBefore?.annotations.append(item)
        document.annotations.append(item)
        commit(before, actionName, changed: [item])
    }

    /// Commits the text being edited. Empty text removes the annotation.
    func finishTextEditing() {
        guard let editor = textEditor, let editingID, let before = editingBefore else { return }
        textEditor = nil
        self.editingID = nil
        editingBefore = nil
        let pad = 6 / magnification
        setNeedsDisplay(editor.frame.insetBy(dx: -pad, dy: -pad))
        editor.removeFromSuperview()
        if let index = document.annotations.firstIndex(where: { $0.id == editingID }) {
            // The view's string is authoritative (typing undo may not report every change).
            document.annotations[index].text = editor.string
            if document.annotations[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                document.annotations.remove(at: index)
                if selectedID == editingID { selectedID = nil }
            }
        }
        let edited = [before.annotations.first { $0.id == editingID }, document.annotations.first { $0.id == editingID }].compactMap { $0 }
        let changed = before.annotations.count != document.annotations.count
            || zip(before.annotations, document.annotations).contains { $0.id != $1.id || $0.text != $1.text || $0.startPoint != $1.startPoint
                || $0.color != $1.color || $0.size != $1.size || $0.textStyle != $1.textStyle || $0.textWidth != $1.textWidth }
        if changed { commit(before, L("Text"), changed: edited) } else { invalidate(edited) }
        if let window, window.firstResponder === editor || window.firstResponder === window { window.makeFirstResponder(self) }
        onStateChange?()
    }

    // MARK: Mouse

    /// The annotation a click at `point` reaches: the topmost, a counter before anything else, as they're drawn
    /// (`AnnotationRenderer.drawAll`).
    private func annotation(at point: NSPoint) -> AnnotationItem? {
        document.annotations.last { $0.tool == .step && $0.contains(point) } ?? document.annotations.last { $0.contains(point) }
    }

    private func hitHandle(at doc: NSPoint) -> Int? {
        guard let item = selectedItem else { return nil }
        let slop = 4 / magnification
        return handleRects(for: item).firstIndex { $0.insetBy(dx: -slop, dy: -slop).contains(doc) }
    }

    override func mouseDown(with event: NSEvent) {
        if textEditor != nil { finishTextEditing(); window?.makeFirstResponder(self); return }
        window?.makeFirstResponder(self)
        let viewPoint = convert(event.locationInWindow, from: nil)
        let point = docPoint(viewPoint)
        if isCropping { cropMouseDown(point, free: event.modifierFlags.contains(.command)); return }
        if let tool {
            guard drawableRect.contains(point) else { return }
            switch tool {
            case .text:
                // Clicking existing text with the text tool edits it instead of stacking a new label on top. New text
                // starts on mouse-up, after any drag for its box.
                if let hit = document.annotations.last(where: { $0.tool == .text && $0.hitBounds.contains(point) }) { editText(hit.id) }
                else { drag = .textBox(origin: point, box: nil) }
            case .step:
                let before = state
                // Numbers and letters count separately.
                let number = (document.annotations.filter { $0.tool == .step && $0.stepStyle == stepStyle }.map(\.stepNumber).max() ?? 0) + 1
                let step = AnnotationItem(tool: .step, color: color, size: strokeSize, startPoint: point, stepNumber: number, stepStyle: stepStyle)
                document.annotations.append(step)
                commit(before, tool.title, changed: [step])
                onShapeFinished?(step)
            default:
                current = AnnotationItem(tool: tool, color: color, size: strokeSize, startPoint: point, endPoint: point, points: [point],
                                         fill: tool.supportsFill ? fill : FillStyle.none, arrowStyle: tool == .arrow ? arrowStyle : .tapered,
                                         mosaicShape: tool == .mosaic ? mosaicShape : .brush,
                                         spotlightShape: tool == .spotlight ? spotlightShape : .rectangle)
                if tool == .mosaic || tool == .blur { current?.strength = strength }
                drag = .drawing
            }
            return
        }
        if let handle = hitHandle(at: point) {
            drag = .resizing(handle: handle, before: state)
            return
        }
        let hit = annotation(at: point)
        selectedID = hit?.id
        if let hit {
            if event.clickCount == 2, hit.tool == .text { editText(hit.id); return }
            let before = state
            guard event.modifierFlags.contains(.option), let index = document.annotations.firstIndex(where: { $0.id == hit.id }) else {
                drag = .moving(origin: point, before: before, original: hit, source: nil); return
            }
            var copy = hit
            copy.id = UUID()
            document.annotations.insert(copy, at: index + 1)
            selectedID = copy.id
            drag = .moving(origin: point, before: before, original: copy, source: hit.id)
            NSCursor.dragCopy.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let raw = docPoint(convert(event.locationInWindow, from: nil))
        let shift = event.modifierFlags.contains(.shift)
        // ⌘ held: a crop's edges go where the pointer is, past the guides.
        let free = event.modifierFlags.contains(.command)
        switch drag {
        case .drawing:
            guard let isStroke = current?.isStroke else { return }
            let point = clamp(raw, to: drawableRect)
            if isStroke {
                // Append in place (holding a copy made every event copy the whole stroke) and repaint only the new segment.
                let tail = Array(current?.points.suffix(2) ?? []) + [point]
                current?.points.append(point)
                let margin = 24 + 2 / magnification
                let segment = tail.reduce(NSRect.null) { $0.union(NSRect(origin: $1, size: .zero)) }
                setNeedsDisplay(viewRect(segment.insetBy(dx: -margin, dy: -margin)))
            } else if let item = current {
                current?.endPoint = shift ? constrained(item, to: point) : point
                if let updated = current { invalidate([item, updated]) }
            }
        case let .moving(origin, _, original, _):
            guard let index = document.annotations.firstIndex(where: { $0.id == original.id }) else { return }
            var dx = raw.x - origin.x, dy = raw.y - origin.y
            if shift { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
            let old = document.annotations[index]
            document.annotations[index] = original.translated(x: dx, y: dy)
            invalidate([old, document.annotations[index]])
        case let .resizing(handle, before):
            guard let id = selectedID, let index = document.annotations.firstIndex(where: { $0.id == id }),
                  let original = before.annotations.first(where: { $0.id == id }) else { return }
            let old = document.annotations[index]
            document.annotations[index] = resized(original, handle: handle, to: clamp(raw, to: drawableRect))
            invalidate([old, document.annotations[index]])
        case let .textBox(origin, old):
            let point = clamp(raw, to: drawableRect)
            // A box starts once the drag is wider than a slip of the hand.
            let box = abs(point.x - origin.x) < 10 / magnification ? nil
                : NSRect(x: min(origin.x, point.x), y: min(origin.y, point.y), width: abs(point.x - origin.x), height: abs(point.y - origin.y))
            drag = .textBox(origin: origin, box: box)
            let pad = 4 / magnification
            for rect in [old, box].compactMap({ $0 }) { setNeedsDisplay(viewRect(rect.insetBy(dx: -pad, dy: -pad))) }
        case let .cropNew(origin, _):
            let old = cropRect
            let point = cropSnapped(clamp(raw, to: docBounds), free: free)
            if let ratio = cropRatio.value(for: document.logicalSize) {
                document.crop = Self.fitted(from: origin, to: point, ratio: ratio, in: docBounds)
            } else {
                document.crop = NSRect(x: min(origin.x, point.x), y: min(origin.y, point.y), width: abs(point.x - origin.x), height: abs(point.y - origin.y))
            }
            invalidateCrop(old, cropRect)
        case let .cropMove(origin, start, _):
            let old = cropRect
            var rect = cropSnapped(moving: start.offsetBy(dx: raw.x - origin.x, dy: raw.y - origin.y), free: free)
            rect.origin.x = max(0, min(rect.minX, docBounds.width - rect.width))
            rect.origin.y = max(0, min(rect.minY, docBounds.height - rect.height))
            document.crop = rect
            invalidateCrop(old, cropRect)
        case let .cropResize(handle, start, _):
            let old = cropRect
            let point = cropSnapped(clamp(raw, to: docBounds), free: free)
            document.crop = cropRatio.value(for: document.logicalSize).map { Self.resize(start, handle: handle, to: point, ratio: $0, in: docBounds) }
                ?? Self.resize(start, handle: handle, to: point)
            invalidateCrop(old, cropRect)
        case .none:
            return
        }
    }

    override func mouseUp(with event: NSEvent) {
        let mode = drag
        drag = .none
        switch mode {
        case .drawing:
            if let item = current {
                current = nil
                let distance = hypot(item.endPoint.x - item.startPoint.x, item.endPoint.y - item.startPoint.y)
                let valid = item.isStroke ? item.points.count >= 2 : (item.tool.isSegment ? distance > 5 : item.boundingRect.width > 2 && item.boundingRect.height > 2)
                if valid {
                    let before = state
                    document.annotations.append(item)
                    commit(before, item.tool.title, changed: [item])
                    // ⌘ held at release keeps this stroke as drawn, as in CleanShot.
                    if item.tool == .highlighter && snapsHighlighterToText && !event.modifierFlags.contains(.command) { snapToText(item) }
                    onShapeFinished?(item)
                } else {
                    invalidate([item])
                }
            }
        case let .moving(_, before, original, source):
            if source != nil { NSCursor.arrow.set() }
            if let moved = document.annotations.first(where: { $0.id == original.id }), moved.startPoint != original.startPoint {
                // A picture moved past the edge takes the canvas with it.
                let grown = moved.tool == .image && reveal([moved.boundingRect])
                commit(before, source == nil ? L("Move") : L("Duplicate"), changed: grown ? nil : [original, moved])
            } else if let source {
                // ⌥-click without a drag: no copy.
                document.annotations.removeAll { $0.id == original.id }
                selectedID = source
                invalidate([original])
            }
        case let .resizing(_, before):
            // A click on a handle without dragging isn't an edit.
            if let id = selectedID, let original = before.annotations.first(where: { $0.id == id }),
               let resized = document.annotations.first(where: { $0.id == id }),
               resized.startPoint != original.startPoint || resized.endPoint != original.endPoint
                || resized.curve != original.curve || resized.textWidth != original.textWidth {
                commit(before, L("Resize"), changed: [original, resized])
            }
        case let .textBox(origin, box):
            if let box {
                setNeedsDisplay(viewRect(box.insetBy(dx: -4 / magnification, dy: -4 / magnification)))
                beginText(in: box)
            } else {
                beginText(at: origin)
            }
        case let .cropNew(_, before), let .cropMove(_, _, before), let .cropResize(_, _, before):
            caughtGuides = (nil, nil)
            let rect = document.crop
            document.crop = before.crop
            if let rect, rect.width >= 4, rect.height >= 4 { setCrop(rect) } else { needsDisplay = true }
        case .none:
            break
        }
        current = nil
    }

    /// The smart highlighter: once the text under a new highlighter stroke is read, the stroke becomes a band over it.
    /// It joins the stroke's undo step, so undo removes the band and redo brings it back.
    private func snapToText(_ item: AnnotationItem) {
        guard let image = baseCG ?? document.basePixels else { return }
        let revision = baseRevision
        snappingCount += 1
        SmartHighlighter.snap(item, in: image, logicalSize: document.logicalSize) { [weak self] snapped in
            guard let self else { return }
            self.snappingCount -= 1
            // Only the stroke as drawn: not once it's moved, restyled or undone, or the image has turned.
            guard let snapped, self.baseRevision == revision,
                  let index = self.document.annotations.firstIndex(where: { $0.id == item.id }),
                  self.document.annotations[index].points == item.points, self.document.annotations[index].size == item.size else { return }
            self.document.annotations[index] = snapped
            self.layoutCanvas(changed: [item, snapped]); self.onChange?()
        }
    }

    // MARK: Image layers

    /// Combining images: each picture becomes a layer (`ImageLayer`), centered at `point` (document coordinates) or on the
    /// capture, as large as its pixels are on it. The canvas grows to take in a layer that reaches past it. One undo step;
    /// false when none of them could be added.
    @discardableResult
    func addImages(_ pictures: [Data], at point: NSPoint? = nil) -> Bool {
        guard !isTurning else { return false }
        finishTextEditing()
        if isCropping { isCropping = false }
        let center = point ?? NSPoint(x: docBounds.midX, y: docBounds.midY)
        // At most four times the capture, so the canvas stays one to work on.
        let limit = NSSize(width: max(docBounds.width, 400) * 4, height: max(docBounds.height, 400) * 4)
        let items = pictures.enumerated().compactMap { index, data in
            ImageLayer.item(data, centeredAt: NSPoint(x: center.x + CGFloat(index) * 24, y: center.y - CGFloat(index) * 24),
                            pixelsPerPoint: pixelScale, limit: limit)
        }
        guard !items.isEmpty else { return false }
        let before = state
        document.annotations += items
        reveal(items.map(\.boundingRect))
        select(items.last?.id)
        commit(before, L("Add Image"))
        return true
    }

    /// Grows the canvas, with clear pixels, and the crop when there is one, to show `rects`. Whether the canvas grew.
    @discardableResult
    private func reveal(_ rects: [NSRect]) -> Bool {
        let wanted = rects.reduce(NSRect.null) { $0.union($1) }
        if let crop = document.crop, !crop.contains(wanted) { document.crop = crop.union(wanted) }
        let bounds = docBounds.union(wanted).integral
        guard bounds != docBounds, let image = baseCG ?? document.basePixels,
              let grown = CaptureDocument.extendedPixels(image, size: document.logicalSize, to: bounds) else { return false }
        document.extend(to: bounds, pixels: grown.pixels, png: grown.png)
        revisions += 1
        baseRevision = revisions
        reloadBase(grown.pixels)
        return true
    }

    @objc func paste(_ sender: Any?) {
        if !addImages(ImageLayer.layers(from: .general)) { NSSound.beep() }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        // Not the editor's own drags, such as the capture dragged out of it.
        guard !isTurning, (sender.draggingSource as? NSView)?.window !== window, ImageLayer.canRead(sender.draggingPasteboard) else { return [] }
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard draggingUpdated(sender) == .copy else { return false }
        let point = docPoint(convert(sender.draggingLocation, from: nil))
        let added = addImages(ImageLayer.layers(from: sender.draggingPasteboard), at: point)
        if added { window?.makeFirstResponder(self) }
        return added
    }

    private func cropMouseDown(_ raw: NSPoint, free: Bool) {
        let point = clamp(raw, to: docBounds)
        let crop = cropRect
        let slop = 6 / magnification
        if let handle = ResizeHandle.allCases.first(where: { $0.handleRect(in: crop, size: 10 / magnification).insetBy(dx: -slop, dy: -slop).contains(raw) }) {
            drag = .cropResize(handle: handle, start: crop, before: state)
        } else if document.crop != nil, crop.contains(point) {
            drag = .cropMove(origin: point, start: crop, before: state)
        } else {
            drag = .cropNew(origin: cropSnapped(point, free: free), before: state)
        }
    }

    /// Where a crop's edges catch: the image's edges, its thirds and its center lines, and the annotations' edges, so a
    /// crop can end just outside an arrow or a box.
    private var cropGuides: (x: [CGFloat], y: [CGFloat]) {
        func lines(_ length: CGFloat) -> [CGFloat] { [0, length / 3, length / 2, length * 2 / 3, length] }
        // And a window capture's window.
        let shapes = document.annotations.map(\.hitBounds) + (document.windowShadow.map { [$0.window] } ?? [])
        return (lines(docBounds.width) + shapes.flatMap { [$0.minX, $0.maxX] }.filter { $0 > 0 && $0 < docBounds.width },
                lines(docBounds.height) + shapes.flatMap { [$0.minY, $0.maxY] }.filter { $0 > 0 && $0 < docBounds.height })
    }

    /// The guides a crop drag is caught on, drawn across the image while it lasts.
    private var caughtGuides: (x: CGFloat?, y: CGFloat?) = (nil, nil) {
        didSet {
            let width = 4 / magnification
            for x in [oldValue.x, caughtGuides.x].compactMap({ $0 }) { setNeedsDisplay(NSRect(x: x - width / 2, y: 0, width: width, height: docBounds.height)) }
            for y in [oldValue.y, caughtGuides.y].compactMap({ $0 }) { setNeedsDisplay(NSRect(x: 0, y: y - width / 2, width: docBounds.width, height: width)) }
        }
    }
    #if DEBUG
    var caughtGuidesForTesting: (x: CGFloat?, y: CGFloat?) { caughtGuides }
    #endif

    /// The guide nearest `value` within a few screen points, if any.
    private func guide(near value: CGFloat, in lines: [CGFloat]) -> CGFloat? {
        let reach = 6 / magnification
        return lines.filter { abs($0 - value) <= reach }.min { abs($0 - value) < abs($1 - value) }
    }

    /// `point`, caught by a guide within a few screen points along each axis, for a crop's corner or side. `free` (⌘)
    /// skips the guides.
    private func cropSnapped(_ point: NSPoint, free: Bool) -> NSPoint {
        let guides = cropGuides
        let x = free ? nil : guide(near: point.x, in: guides.x), y = free ? nil : guide(near: point.y, in: guides.y)
        caughtGuides = (x, y)
        return NSPoint(x: x ?? point.x, y: y ?? point.y)
    }

    /// `rect` being moved, shifted so that an edge or its middle a few screen points from a guide lies on it.
    private func cropSnapped(moving rect: NSRect, free: Bool) -> NSRect {
        let guides = cropGuides
        /// The nearest guide to any of `edges`, and how far that edge moves to it.
        func caught(_ edges: [CGFloat], _ lines: [CGFloat]) -> (line: CGFloat, shift: CGFloat)? {
            guard !free else { return nil }
            return edges.compactMap { edge in guide(near: edge, in: lines).map { ($0, $0 - edge) } }.min { abs($0.1) < abs($1.1) }
        }
        let x = caught([rect.minX, rect.midX, rect.maxX], guides.x), y = caught([rect.minY, rect.midY, rect.maxY], guides.y)
        caughtGuides = (x?.line, y?.line)
        return rect.offsetBy(dx: x?.shift ?? 0, dy: y?.shift ?? 0)
    }

    static func resize(_ rect: NSRect, handle: ResizeHandle, to p: NSPoint) -> NSRect {
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        switch handle {
        case .topLeft: minX = p.x; maxY = p.y
        case .topCenter: maxY = p.y
        case .topRight: maxX = p.x; maxY = p.y
        case .middleLeft: minX = p.x
        case .middleRight: maxX = p.x
        case .bottomLeft: minX = p.x; minY = p.y
        case .bottomCenter: minY = p.y
        case .bottomRight: maxX = p.x; minY = p.y
        }
        return NSRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
    }

    /// The largest rect of `ratio` (width / height) from `anchor` towards `p`, inside `bounds`.
    static func fitted(from anchor: NSPoint, to p: NSPoint, ratio: CGFloat, in bounds: NSRect) -> NSRect {
        let right = p.x >= anchor.x, up = p.y >= anchor.y
        let room = NSSize(width: right ? bounds.maxX - anchor.x : anchor.x - bounds.minX, height: up ? bounds.maxY - anchor.y : anchor.y - bounds.minY)
        let width = min(max(abs(p.x - anchor.x), abs(p.y - anchor.y) * ratio), room.width, room.height * ratio)
        let height = width / ratio
        return NSRect(x: right ? anchor.x : anchor.x - width, y: up ? anchor.y : anchor.y - height, width: width, height: height)
    }

    /// `rect` resized by `handle` to `p` keeping `ratio`: a corner from the opposite corner, a side about its middle.
    static func resize(_ rect: NSRect, handle: ResizeHandle, to p: NSPoint, ratio: CGFloat, in bounds: NSRect) -> NSRect {
        switch handle {
        case .topLeft: return fitted(from: NSPoint(x: rect.maxX, y: rect.minY), to: p, ratio: ratio, in: bounds)
        case .topRight: return fitted(from: NSPoint(x: rect.minX, y: rect.minY), to: p, ratio: ratio, in: bounds)
        case .bottomLeft: return fitted(from: NSPoint(x: rect.maxX, y: rect.maxY), to: p, ratio: ratio, in: bounds)
        case .bottomRight: return fitted(from: NSPoint(x: rect.minX, y: rect.maxY), to: p, ratio: ratio, in: bounds)
        case .middleLeft, .middleRight:
            let anchor = handle == .middleLeft ? rect.maxX : rect.minX
            let right = p.x >= anchor
            let room = min(right ? bounds.maxX - anchor : anchor - bounds.minX, 2 * min(rect.midY - bounds.minY, bounds.maxY - rect.midY) * ratio)
            let width = min(abs(p.x - anchor), room), height = width / ratio
            return NSRect(x: right ? anchor : anchor - width, y: rect.midY - height / 2, width: width, height: height)
        case .topCenter, .bottomCenter:
            let anchor = handle == .bottomCenter ? rect.maxY : rect.minY
            let up = p.y >= anchor
            let room = min(up ? bounds.maxY - anchor : anchor - bounds.minY, 2 * min(rect.midX - bounds.minX, bounds.maxX - rect.midX) / ratio)
            let height = min(abs(p.y - anchor), room), width = height * ratio
            return NSRect(x: rect.midX - width / 2, y: up ? anchor : anchor - height, width: width, height: height)
        }
    }

    private func resized(_ item: AnnotationItem, handle: Int, to p: NSPoint) -> AnnotationItem {
        var item = item
        if item.tool.isSegment {
            switch handle {
            case 0: item.startPoint = p
            case 1: item.endPoint = p
            default: item.curve = item.curve(through: p)
            }
            return item
        }
        if item.tool == .text {
            // The handles sit 3 points outside the box. Its top stays: the text rewraps downward.
            let box = NSRect(origin: item.startPoint, size: item.textSize)
            if handle == 0 {
                let left = min(p.x + 3, box.maxX - AnnotationItem.minimumTextWidth)
                item.startPoint.x = left
                item.textWidth = box.maxX - left
            } else {
                item.textWidth = max(AnnotationItem.minimumTextWidth, p.x - 3 - box.minX)
            }
            item.startPoint.y = box.maxY - item.textSize.height
            return item
        }
        let r = item.boundingRect
        // Handles: 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right; the opposite corner stays.
        let fixed = [NSPoint(x: r.maxX, y: r.minY), NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX, y: r.maxY), NSPoint(x: r.minX, y: r.maxY)][handle]
        item.startPoint = fixed
        item.endPoint = p
        if item.tool == .image {
            // A picture keeps its shape: its corner follows the pointer as far as the shape allows.
            let aspect = r.width / max(1, r.height)
            let width = max(4, abs(p.x - fixed.x)), height = max(4, abs(p.y - fixed.y))
            let size = width / height > aspect ? NSSize(width: height * aspect, height: height) : NSSize(width: width, height: width / aspect)
            item.endPoint = NSPoint(x: fixed.x + (p.x < fixed.x ? -size.width : size.width), y: fixed.y + (p.y < fixed.y ? -size.height : size.height))
        }
        return item
    }

    /// Shift draws squares, circles and 45° arrows.
    private func constrained(_ item: AnnotationItem, to p: NSPoint) -> NSPoint {
        let dx = p.x - item.startPoint.x, dy = p.y - item.startPoint.y
        if item.tool.isSegment {
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            let length = hypot(dx, dy)
            return NSPoint(x: item.startPoint.x + cos(angle) * length, y: item.startPoint.y + sin(angle) * length)
        }
        let side = max(abs(dx), abs(dy))
        return NSPoint(x: item.startPoint.x + (dx < 0 ? -side : side), y: item.startPoint.y + (dy < 0 ? -side : side))
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = docPoint(convert(event.locationInWindow, from: nil))
        guard !isCropping, let hit = annotation(at: point) else {
            super.rightMouseDown(with: event); return
        }
        select(hit.id)
        let menu = NSMenu()
        menu.addItem(menuItem(L("Bring to Front"), #selector(menuBringToFront)))
        menu.addItem(menuItem(L("Send to Back"), #selector(menuSendToBack)))
        if hit.tool == .text { menu.addItem(menuItem(L("Edit Text"), #selector(menuEditText))) }
        menu.addItem(.separator())
        menu.addItem(menuItem(L("Delete"), #selector(menuDelete)))
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func menuItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }
    @objc private func menuBringToFront() { bringToFront() }
    @objc private func menuSendToBack() { sendToBack() }
    @objc private func menuDelete() { deleteSelection() }
    @objc private func menuEditText() { if let selectedID { editText(selectedID) } }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let plain = flags.intersection([.command, .option, .control]).isEmpty
        if flags.contains(.command), chars == "s" { onSave?(); return }
        if flags.contains(.command), chars == "c" { onCopy?(); return }
        if flags.contains(.command), chars == "z" { if flags.contains(.shift) { redo() } else { undo() }; return }
        if flags == .command, chars == "d" { duplicateSelection(); return }
        // As in Preview.
        if flags == .command, chars == "r" { turn(.right); return }
        if flags == .command, chars == "l" { turn(.left); return }
        switch event.keyCode {
        case 51, 117:
            if isCropping { setCrop(nil) } else { deleteSelection() }
            return
        case 53:
            if isCropping { isCropping = false } else if tool != nil { tool = nil } else { selectedID = nil }
            return
        case 36, 76:
            if isCropping { isCropping = false; return }
            if let item = selectedItem, item.tool == .text { editText(item.id); return }
        case 123, 124, 125, 126:
            if nudge(event.keyCode, step: flags.contains(.shift) ? 10 : 1) { return }
        default: break
        }
        if plain {
            if chars == "v" { tool = nil; isCropping = false; return }
            if chars == "c" { isCropping = true; return }
            if let tool = AnnotationTool.allCases.first(where: { $0.shortcut == chars }) { choose(tool); return }
            if let digit = Int(chars), (1...Theme.palette.count).contains(digit) { chooseColor(at: digit - 1); return }
            if chars == "[" || chars == "]" { stepSize(up: chars == "]"); return }
        }
        super.keyDown(with: event)
    }

    private func nudge(_ keyCode: UInt16, step: CGFloat) -> Bool {
        guard let index = document.annotations.firstIndex(where: { $0.id == selectedID }) else { return false }
        let delta: (CGFloat, CGFloat) = [123: (-step, 0), 124: (step, 0), 125: (0, -step), 126: (0, step)][keyCode] ?? (0, 0)
        let before = state
        let original = document.annotations[index]
        document.annotations[index] = original.translated(x: delta.0, y: delta.1)
        commit(before, L("Move"), changed: [original, document.annotations[index]])
        return true
    }

    // Edit menu commands reach the canvas through the responder chain.
    @objc func copy(_ sender: Any?) { onCopy?() }
    @objc func undo(_ sender: Any?) { undo() }
    @objc func redo(_ sender: Any?) { redo() }
    @objc func delete(_ sender: Any?) { deleteSelection() }
    @objc func duplicate(_ sender: Any?) { duplicateSelection() }
    @objc func saveDocument(_ sender: Any?) { onSave?() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(undo(_:))?: return canUndo
        case #selector(redo(_:))?: return canRedo
        case #selector(delete(_:))?, #selector(duplicate(_:))?: return selectedID != nil
        case #selector(paste(_:))?: return !isTurning && ImageLayer.canRead(.general)
        default: return true
        }
    }
}

/// The editor's selection outline and handles, above the image: selecting or moving the selection repaints only this
/// small view. Layer-backed, so it is drawn at the screen's scale and zoom.
private final class EditorSelectionOverlay: NSView {
    weak var canvas: ProjectCanvasView?
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { canvas?.drawSelectionOverlay(in: self) }
}

/// Inline text editor. Enter adds a line; Esc or clicking elsewhere finishes.
final class AnnotationTextView: NSTextView {
    var onFinish: (() -> Void)?
    var onTextChange: ((String) -> Void)?
    /// Typing has its own undo stack; the canvas records the finished text as one step.
    private let typingUndo = UndoManager()
    override var undoManager: UndoManager? { typingUndo }
    private var item: AnnotationItem

    /// `scale`: window points per document point, for the shadow, which ignores the zoom.
    init(item: AnnotationItem, scale: CGFloat) {
        self.item = item
        let container = NSTextContainer(size: NSSize(width: 100_000, height: 100_000))
        container.widthTracksTextView = false
        container.lineFragmentPadding = 0
        let layout = NSLayoutManager()
        layout.addTextContainer(container)
        let storage = NSTextStorage()
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: container)
        isRichText = false
        allowsUndo = true
        isHorizontallyResizable = false
        isVerticallyResizable = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isContinuousSpellCheckingEnabled = false
        wantsLayer = true
        layer?.cornerRadius = 5
        string = item.text
        setAccessibilityIdentifier("editor.textEditor")
        setAccessibilityLabel(L("Annotation text"))
        apply(item, scale: scale)
    }
    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        item = AnnotationItem(tool: .text, color: .black, size: .medium)
        super.init(frame: frameRect, textContainer: container)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(_ item: AnnotationItem, scale: CGFloat) {
        self.item = item
        font = item.textFont
        let (textColor, label) = AnnotationRenderer.textColors(item)
        drawsBackground = item.textStyle.hasLabel
        if let label, item.textStyle.hasLabel { backgroundColor = label }
        textContainerInset = item.textInset
        textContainer?.containerSize = NSSize(width: item.textWidth.map { max(1, $0 - item.textInset.width * 2) } ?? 100_000, height: 100_000)
        var attributes: [NSAttributedString.Key: Any] = [.font: item.textFont, .foregroundColor: textColor]
        if item.textStyle == .shadow {
            // As AnnotationRenderer draws it, at the editor's zoom.
            let shadow = NSShadow()
            shadow.shadowColor = AnnotationRenderer.textContrast(item).withAlphaComponent(0.85)
            shadow.shadowBlurRadius = item.textFont.pointSize * 0.3 * scale
            shadow.shadowOffset = NSSize(width: 0, height: -item.textFont.pointSize * 0.08 * scale)
            attributes[.shadow] = shadow
        }
        self.textColor = textColor
        insertionPointColor = textColor
        typingAttributes = attributes
        if let storage = textStorage, storage.length > 0 {
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        drawUnderLetters()
        super.draw(dirtyRect)
    }

    /// What AnnotationRenderer draws under outlined and marker letters, which the text view doesn't.
    private func drawUnderLetters() {
        guard item.textStyle == .outline || item.textStyle == .marker, !string.isEmpty, let layoutManager, let textContainer else { return }
        let origin = textContainerOrigin
        if item.textStyle == .marker {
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

    override func didChangeText() {
        super.didChangeText()
        onTextChange?(string)
    }

    override func cancelOperation(_ sender: Any?) { onFinish?() }
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { DispatchQueue.main.async { [weak self] in if self?.superview != nil, self?.window?.firstResponder !== self { self?.onFinish?() } } }
        return resigned
    }
}
