import Cocoa

/// The canvas crops the selection once and hands it over with its annotations; the coordinator makes the
/// document from it, off the main thread when it is large.
protocol ScreenshotCanvasDelegate: AnyObject {
    func canvasDidCancel()
    /// Done: Return, ⌘C, a double-click or the check button.
    func canvasDidFinish(_ selection: CaptureSelection, selectionRectInScreen: NSRect)
    func canvasDidRequestSave(_ selection: CaptureSelection)
    func canvasDidRequestPin(_ selection: CaptureSelection, selectionRectInScreen: NSRect)
    func canvasDidRequestOCR(_ selection: CaptureSelection)
    func canvasDidRequestBeautify(_ selection: CaptureSelection)
    /// Scrolling mode: the region in canvas coordinates and its frozen pixels, without the pointer, as the first frame.
    func canvasDidRequestScrollingCapture(region: NSRect, firstFrame: CGImage)
    /// Window mode: the user clicked a window to capture it on its own.
    func canvasDidPickWindow(_ window: DetectedWindow)
    /// The user chose a delay: close the overlay and capture again later.
    func canvasDidRequestRestart(mode: CaptureMode, delay: TimeInterval)
    func canvasDidRequestRecording()
    /// Several displays each have an overlay; these keep one of them taking input at a time.
    /// A press on `canvas`: false leaves it to the overlay of another display, which has work in progress.
    func canvasShouldHandleMouseDown(_ canvas: ScreenshotCanvasView) -> Bool
    /// The pointer came onto `canvas`'s display.
    func canvasPointerDidEnter(_ canvas: ScreenshotCanvasView)
    func canvasDidSwitchMode(_ canvas: ScreenshotCanvasView, to mode: CaptureMode)
    /// A live overlay (`isLive`) needs its display's pixels: to finish, or for a tool that reads them.
    func canvasNeedsScreenImage(_ canvas: ScreenshotCanvasView, finishing: Bool)
}

extension ScreenshotCanvasDelegate {
    func canvasShouldHandleMouseDown(_ canvas: ScreenshotCanvasView) -> Bool { true }
    func canvasPointerDidEnter(_ canvas: ScreenshotCanvasView) {
        if let window = canvas.window, window.isVisible, !window.isKeyWindow { window.makeKey() }
    }
    func canvasDidSwitchMode(_ canvas: ScreenshotCanvasView, to mode: CaptureMode) {}
    func canvasNeedsScreenImage(_ canvas: ScreenshotCanvasView, finishing: Bool) {}
}

extension ScreenshotCanvasDelegate {
    func canvasDidRequestBeautify(_ selection: CaptureSelection) {}
    func canvasDidPickWindow(_ window: DetectedWindow) {}
    func canvasDidRequestRestart(mode: CaptureMode, delay: TimeInterval) {}
    func canvasDidRequestRecording() {}
}

/// The pointer as it looked when the screen was frozen.
struct CursorSnapshot {
    let image: NSImage
    /// Frame in canvas coordinates (in a `CaptureSelection`, in its own).
    let frame: NSRect
}

/// A finished selection: the frozen pixels under it and what goes with them. Making one costs no encoding.
/// PNG-encoding a 6K selection takes about half a second, so `makeDocument` does it off the main thread.
struct CaptureSelection {
    /// The selected pixels, without the pointer.
    let image: CGImage
    let logicalSize: NSSize
    /// In selection coordinates.
    let annotations: [AnnotationItem]
    let title: String
    let kind: CaptureKind
    let sourceApp: String?
    /// The pointer drawn into the capture, in selection coordinates.
    let cursor: CursorSnapshot?
    /// A window clicked in area mode, whole: captured live instead, with its corners and shadow (see `WindowCapture`).
    var windowID: CGWindowID? = nil
    /// ⇧ was held at Done, or at the Return that finished: Settings' automatic Beautify leaves this capture out.
    var skipsAutoBeautify = false
    /// The live window's shadow, kept apart from it (`WindowShadow`).
    var windowShadow: WindowShadow? = nil

    /// The document, made on the calling thread.
    func document() throws -> CaptureDocument {
        var pixels = image
        if let cursor, let withCursor = ScreenshotCanvasView.composite(image, cursor: cursor, in: NSRect(origin: .zero, size: logicalSize)) {
            pixels = withCursor
        }
        var document = try CaptureDocument(image: pixels, logicalSize: logicalSize, annotations: annotations, title: title, kind: kind, sourceApp: sourceApp)
        document.windowShadow = windowShadow
        return document
    }

    /// Like `CaptureDocument.make`, which it mirrors: a large selection is encoded, and has the pointer drawn in, in
    /// the background, in one job so captures keep their order. `completion` runs on the main thread, at once when small
    /// unless `background`.
    func makeDocument(background: Bool = false, completion: @escaping (Result<CaptureDocument, Error>) -> Void) {
        let selection = self, createdAt = Date()
        CaptureWork.run(pixels: Double(image.width) * Double(image.height), title: L("Saving screenshot…"), background: background, {
            Result {
                var document = try selection.document()
                document.createdAt = createdAt
                return document
            }
        }, done: completion)
    }
}

/// The frozen screen: selection, window picking, loupe, color picking and annotation.
final class ScreenshotCanvasView: NSView, OverlayToolbarDelegate {
    weak var delegate: ScreenshotCanvasDelegate?

    private(set) var screenImage: NSImage
    private(set) var screenCGImage: CGImage?
    /// The overlay shows before ScreenCaptureKit returns the frozen image (see `awaitScreenImage`): until then the
    /// canvas is transparent over the live screen, and what needs the image waits for it.
    private(set) var isAwaitingScreenImage = false
    private var actionAwaitingImage: (() -> Void)?
    /// Freeze the screen while selecting is off: no image is coming by itself. The display is captured when finishing,
    /// or when blur, pixelate or the color picker need its pixels (`canvasNeedsScreenImage`).
    var isLive = false
    private let previewAssets = PreviewRenderAssets()
    private let detectedWindows: [DetectedWindow]
    private let settings: AppSettings
    private var showsCaptureHints: Bool
    private var settingsObserver: NSObjectProtocol?
    var cursorSnapshot: CursorSnapshot? { didSet { needsDisplay = true } }
    /// Pixels per point of the frozen screen.
    private(set) var pixelScale: CGFloat

    var mode: CaptureMode = .area { didSet { if mode != oldValue { modeDidChange() } } }
    var insertsImage = false {
        didSet { toolbar.insertsImage = insertsImage; layoutChrome() }
    }

    // Selection
    var isSelectionLocked = false
    var selectionRect: NSRect = .zero
    /// The window a click selected; sets the document kind and source app.
    var selectedWindow: DetectedWindow?
    private var hoveredWindow: DetectedWindow?
    private(set) var mouseLocation: NSPoint = .zero
    private var mouseInside = false
    private(set) var lockAspect = false
    /// The shape an area selection takes (Settings › the mode bar's Size).
    private(set) var selectionPreset: SelectionPreset
    private var spaceHeld = false
    private var colorFormat: Int
    private var copiedText: String?
    private var copiedTimer: Timer?

    private enum DragMode {
        case none
        case creatingSelection(origin: NSPoint)
        case movingSelection(initialRect: NSRect, mouseOrigin: NSPoint)
        case resizingSelection(handle: ResizeHandle, initialRect: NSRect)
        case drawingAnnotation
        case movingAnnotation(id: UUID, origin: NSPoint, snapshot: [AnnotationItem], moved: Bool)
        /// The text tool: a click starts a line, a drag a box the text wraps in.
        case creatingText(origin: NSPoint, box: NSRect?)
    }
    private var dragMode: DragMode = .none
    /// The copy an ⌥-drag moves, at its start, and the annotation it copies; kept only if the drag moves it.
    private var duplicate: (copy: AnnotationItem, source: UUID)?

    // Annotations
    var annotations: [AnnotationItem] = []
    /// Called with each annotation the user finishes drawing: spoken labels listen after it.
    var onShapeFinished: ((AnnotationItem) -> Void)?
    /// Speak After Each Shape, from the toolbar's first showing: an overlay closed without annotating never sets it up.
    private(set) var spokenLabels: SpokenLabelController?
    private(set) var undoStack: [[AnnotationItem]] = []
    /// Highlighter strokes whose text is still being read (`SmartHighlighter`).
    private(set) var snappingCount = 0
    private var redoStack: [[AnnotationItem]] = []
    private var currentAnnotation: AnnotationItem?
    var selectedAnnotationID: UUID?

    #if DEBUG
    var isRedactionPreviewReadyForDiagnostics: Bool {
        let items = annotations + (currentAnnotation.map { [$0] } ?? [])
        return previewAssets.isReady(PreviewRenderAssets.needs(items))
    }
    #endif

    // Inline text
    private(set) var textEditor: OverlayTextEditor?
    private var editingTextIndex: Int?
    private var editingTextID: UUID?
    private var textSnapshot: [AnnotationItem]?

    // Chrome
    let toolbar = OverlayToolbarView.takePrepared()
    /// Inside a host app (`EmbeddedCapture`): its toolbar, keys and exits. nil in NeatShot's own captures.
    var embedded: EmbeddedCanvasProfile? {
        didSet { embedded?.attach(to: self) }
    }
    let modeBar = OverlayModeBar()
    let hintBar = OverlayHintBar()
    private let tooltip = OverlayTooltipView()
    private let ratioButton: OverlayHUDButton
    /// On the size badge, before the lock: the size list, for the selection already made.
    private let presetButton: OverlayHUDButton
    private var sizeMenu: OverlaySizeMenu?
    // Over the frozen screen and under the bars: the dim, border and handles, the size and window chips and the
    // loupe. Each is a layer of its own, so hovering and dragging never redraw the screen itself.
    private let selectionFrame = OverlaySelectionFrame()
    private let windowChip = OverlayChip()
    private let sizeChip = OverlayChip()
    private let loupe = OverlayLoupeView()
    private let crosshair = OverlayCrosshair()
    #if DEBUG
    private(set) var drawsForTesting = 0
    var crosshairForTesting: OverlayCrosshair { crosshair }
    var selectionFrameForTesting: OverlaySelectionFrame { selectionFrame }
    var loupeViewForTesting: OverlayLoupeView { loupe }
    var sizeChipForTesting: OverlayChip { sizeChip }
    var windowChipForTesting: OverlayChip { windowChip }
    #endif
    private var delayMenu: OverlayDelayMenu?
    /// ⇧ at Done or at the finishing Return (`CaptureSelection.skipsAutoBeautify`).
    private var finishesWithoutBeautify = false
    /// `mosaicImage` nil: made from `screenCGImage` when the mosaic tool is first used.
    init(frame: NSRect, screenImage: NSImage, screenCGImage: CGImage?, mosaicImage: NSImage? = nil, detectedWindows: [DetectedWindow],
         mode: CaptureMode = .area, settings: AppSettings = .shared) {
        self.screenImage = screenImage
        self.screenCGImage = screenCGImage
        self.detectedWindows = detectedWindows
        self.settings = settings
        self.showsCaptureHints = settings.showCaptureHints
        self.mode = mode
        self.colorFormat = settings.colorFormat
        if let screenCGImage { pixelScale = CGFloat(screenCGImage.width) / max(1, frame.width) }
        else { pixelScale = screenImage.representations.first.map { CGFloat($0.pixelsWide) / max(1, screenImage.size.width) } ?? 1 }
        ratioButton = OverlayHUDButton(kind: .icon, symbol: "lock.open", label: L("Lock Aspect Ratio"), identifier: "overlay.lockRatio")
        presetButton = OverlayHUDButton(kind: .icon, symbol: "aspectratio", label: L("Selection Size"), identifier: "overlay.sizePreset")
        selectionPreset = settings.selectionPreset
        super.init(frame: frame)
        previewAssets.reset(image: screenCGImage, logicalSize: frame.size, mosaic: mosaicImage)
        previewAssets.onChange = { [weak self] in self?.needsDisplay = true }
        // A plain view's label is never read: as a group, VoiceOver announces the overlay around its bars.
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Screenshot Overlay"))
        setOverlayIdentifier("overlay.canvas")

        selectionFrame.frame = bounds
        crosshair.frame = bounds
        for view in [selectionFrame, crosshair, windowChip, sizeChip, loupe] as [NSView] { addSubview(view) }
        toolbar.delegate = self
        toolbar.selectedColor = settings.annotationColor
        toolbar.useColors(from: settings)
        toolbar.selectedSize = settings.annotationSize
        toolbar.snapsToText = settings.highlighterSnapsToText
        toolbar.isHidden = true
        addSubview(toolbar)

        modeBar.mode = mode
        modeBar.showsCursor = settings.showCursor
        modeBar.onSelectMode = { [weak self] mode in self?.switchMode(mode) }
        modeBar.onRecord = { [weak self] in self?.delegate?.canvasDidRequestRecording() }
        modeBar.onPhone = { [weak self] in
            self?.delegate?.canvasDidCancel()
            PhoneCaptureWindowController.show()
        }
        modeBar.onDelay = { [weak self] button in self?.toggleDelayMenu(below: button) }
        modeBar.onSize = { [weak self] button in self?.toggleSizeMenu(from: button) }
        modeBar.sizePreset = selectionPreset
        modeBar.onToggleCursor = { [weak self] in self?.toggleCursor() }
        modeBar.onExit = { [weak self] in self?.delegate?.canvasDidCancel() }
        addSubview(modeBar)
        hintBar.onClose = { [weak self] in self?.settings.showCaptureHints = false }
        addSubview(hintBar)
        tooltip.isHidden = true
        addSubview(tooltip)
        ratioButton.target = self
        ratioButton.action = #selector(toggleAspectLock)
        ratioButton.isHidden = true
        addSubview(ratioButton)
        presetButton.target = self
        presetButton.action = #selector(presetButtonClicked)
        presetButton.isHidden = true
        addSubview(presetButton)

        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        // All displays share this preference; closing one hint bar hides the others as well.
        settingsObserver = NotificationCenter.default.addObserver(forName: .settingsChanged, object: settings, queue: .main) { [weak self] _ in
            // A size chosen on another display's overlay applies here too.
            if let self, self.selectionPreset != self.settings.selectionPreset { self.followSelectionPreset() }
            guard let self, self.showsCaptureHints != self.settings.showCaptureHints else { return }
            self.showsCaptureHints = self.settings.showCaptureHints
            self.layoutChrome()
        }
        layoutChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) } }

    override var acceptsFirstResponder: Bool { true }
    /// The frozen screen covers every pixel, so nothing behind the canvas is ever drawn.
    override var isOpaque: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        selectionFrame.frame = bounds
        layoutChrome()
    }

    /// Starts with the loupe and window highlight under the pointer, before it moves.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateLastArea()
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point) else { return }
        mouseLocation = point
        mouseInside = true
        hoveredWindow = windowUnder(point)
        needsDisplay = true
    }

    // MARK: - State helpers

    private var isCreatingOrResizing: Bool {
        switch dragMode {
        case .creatingSelection, .resizingSelection: return true
        default: return false
        }
    }

    var isDragging: Bool {
        if case .none = dragMode { return false }
        return true
    }

    /// Drawing, moving or resizing the selection itself.
    var isAdjustingSelection: Bool {
        if case .movingSelection = dragMode { return true }
        return isCreatingOrResizing
    }

    /// Points this close to the top edge count as on it: the pointer can't press the top row itself (see OverlayPanel).
    static let topEdgeSnap: CGFloat = 1.5

    private func isOverChrome(_ point: NSPoint) -> Bool {
        [modeBar, hintBar].contains { !$0.isHidden && $0.frame.contains(point) }
    }

    /// The rectangle currently shown un-dimmed.
    private var activeDisplayRect: NSRect {
        if isSelectionLocked || isCreatingOrResizing { return selectionRect }
        if let placed = placedSelection { return placed }
        switch mode {
        case .fullscreen: return bounds
        case .colorPicker: return .zero
        default: return hoveredWindow?.frame ?? .zero
        }
    }

    /// True while a whole window or the screen is highlighted (not a drawn selection).
    private var isHighlightingWindow: Bool {
        !isSelectionLocked && !isCreatingOrResizing && placedSelection == nil && (mode == .fullscreen || hoveredWindow != nil)
    }

    /// While picking an area with an exact size: that size under the pointer, where a click puts it.
    private var placedSelection: NSRect? {
        guard mode == .area, !isSelectionLocked, !isDragging, mouseInside, sizeMenu == nil, delayMenu == nil, !isOverChrome(mouseLocation) else { return nil }
        return placedRect(at: mouseLocation)
    }

    /// The exact size centered on `point`, on the pixel grid; nil unless an area selection has one.
    private func placedRect(at point: NSPoint) -> NSRect? {
        guard mode == .area else { return nil }
        return selectionPreset.placedRect(at: point, in: bounds).map(pixelAligned)
    }

    private var showsLoupe: Bool {
        guard mouseInside, screenCGImage != nil, delayMenu == nil, sizeMenu == nil, [.area, .text, .scrolling, .colorPicker].contains(mode) else { return false }
        if case .movingSelection = dragMode { return false }
        // The loupe would sit half hidden under the mode and hint bars.
        if !isDragging && isOverChrome(mouseLocation) { return false }
        return !isSelectionLocked || isCreatingOrResizing
    }

    /// The crosshair lines, while nothing is selected yet in a mode that selects an area.
    private var showsCrosshair: Bool {
        guard settings.showsCrosshair, mouseInside, !isSelectionLocked, !isDragging, delayMenu == nil, sizeMenu == nil,
              [.area, .text, .scrolling].contains(mode) else { return false }
        return !isOverChrome(mouseLocation)
    }

    private func windowUnder(_ point: NSPoint) -> DetectedWindow? {
        switch mode {
        case .area, .text, .scrolling: return detectedWindows.first { $0.frame.contains(point) }
        case .window: return detectedWindows.first { $0.windowID != 0 && $0.frame.contains(point) }
        default: return nil
        }
    }

    private func hitTestResizeHandle(at point: NSPoint) -> ResizeHandle? {
        guard isSelectionLocked, selectionRect.width > 0 else { return nil }
        return ResizeHandle.allCases.first { $0.handleRect(in: selectionRect, size: 14).contains(point) }
    }

    /// Counters are drawn over everything else (`AnnotationRenderer.drawAll`), so they're reached first.
    func annotationIndex(at point: NSPoint, tool: AnnotationTool? = nil) -> Int? {
        annotations.lastIndex { $0.tool == .step && (tool ?? .step) == .step && $0.contains(point) }
            ?? annotations.lastIndex { ($0.tool == tool || tool == nil) && $0.contains(point) }
    }

    private var selectedAnnotationIndex: Int? {
        selectedAnnotationID.flatMap { id in annotations.firstIndex { $0.id == id } }
    }

    // MARK: - Mode

    private func modeDidChange() {
        modeBar.mode = mode
        updateLastArea()
        hoveredWindow = windowUnder(mouseLocation)
        closeDelayMenu()
        closeSizeMenu()
        layoutChrome(redraw: !annotations.isEmpty)
        freezeIfLive(for: nil)
    }

    func switchMode(_ newMode: CaptureMode) {
        guard !insertsImage, !isSelectionLocked, !isDragging else { return }
        mode = newMode
        delegate?.canvasDidSwitchMode(self, to: newMode)
    }

    // MARK: - Previous area

    /// Capture Previous Area and the mode bar's Last Area bring back the area selected here.
    private func rememberArea() {
        guard isSelectionLocked, [.area, .text, .scrolling].contains(mode), let window else { return }
        settings.lastCaptureArea = window.convertToScreen(selectionRect)
    }

    /// The area selected last, in this canvas, when it is on this display and the mode selects an area.
    private var lastArea: NSRect? {
        guard [.area, .text, .scrolling].contains(mode), let window, let area = settings.lastCaptureArea else { return nil }
        let rect = pixelAligned(window.convertFromScreen(area).intersection(bounds))
        return rect.width >= 10 && rect.height >= 10 ? rect : nil
    }

    private func updateLastArea() {
        let available = lastArea != nil
        guard available != (modeBar.onLastArea != nil) else { return }
        modeBar.onLastArea = available ? { [weak self] in self?.selectLastArea() } : nil
    }

    /// Last Area: the area selected last, held to adjust, annotate or finish.
    func selectLastArea() {
        guard !isSelectionLocked, !isDragging, let rect = lastArea else { NSSound.beep(); return }
        selectionRect = rect
        selectedWindow = nil
        lockSelection()
    }

    /// Another display's overlay switched mode.
    func followMode(_ newMode: CaptureMode) {
        guard !isSelectionLocked, !isDragging, mode != newMode else { return }
        mode = newMode
    }

    // MARK: - Several displays

    /// Nothing that would be lost if the overlay of another display took over: no annotations, text or drag.
    var canYieldToOtherDisplay: Bool { annotations.isEmpty && textEditor == nil && !isDragging }
    /// Not drawing or holding a selection: the keyboard can follow the pointer to another display.
    var isIdleForOtherDisplay: Bool { !isSelectionLocked && !isDragging && textEditor == nil }

    /// Another display's overlay took over: this one drops its selection and hover.
    func resetForOtherDisplay() {
        guard canYieldToOtherDisplay else { return }
        if isSelectionLocked { unlockSelection() } else { selectionRect = .zero; selectedWindow = nil }
        hoveredWindow = nil
        mouseInside = false
        layoutChrome(redraw: false)
    }

    private func cycleMode(backwards: Bool) {
        // The color picker is its own action, outside the mode bar.
        guard mode != .colorPicker else { return }
        let modes = OverlayModeBar.modes
        let index = modes.firstIndex(of: mode) ?? 0
        switchMode(modes[(index + (backwards ? modes.count - 1 : 1)) % modes.count])
    }

    private func toggleCursor() {
        settings.showCursor.toggle()
        modeBar.showsCursor = settings.showCursor
        needsDisplay = true
    }

    @objc private func toggleAspectLock() {
        setAspectLock(!lockAspect)
        window?.makeFirstResponder(self)
    }

    private func setAspectLock(_ locked: Bool) {
        lockAspect = locked
        ratioButton.symbol = lockAspect ? "lock" : "lock.open"
        ratioButton.isOn = lockAspect
        ratioButton.label = lockAspect ? L("Unlock Aspect Ratio") : L("Lock Aspect Ratio")
        needsDisplay = true
    }

    // MARK: - Selection size

    @objc private func presetButtonClicked() { toggleSizeMenu(from: presetButton) }

    /// The size list under `button` (the mode bar's Size, or the badge's), or over it when there's no room below.
    private func toggleSizeMenu(from button: NSView) {
        if sizeMenu != nil { closeSizeMenu(); return }
        closeDelayMenu()
        let suggested = isSelectionLocked ? selectionRect.size : selectionPreset.pointSize
        let menu = OverlaySizeMenu(current: selectionPreset, custom: settings.customSelectionSizes, pixelScale: pixelScale, suggested: suggested)
        let anchor = convert(button.bounds, from: button)
        var origin = NSPoint(x: anchor.minX, y: anchor.minY - 8 - menu.frame.height)
        if origin.y < bounds.minY + 4 { origin.y = min(anchor.maxY + 8, bounds.maxY - 4 - menu.frame.height) }
        origin.x = max(bounds.minX + 4, min(origin.x, bounds.maxX - 4 - menu.frame.width))
        menu.setFrameOrigin(origin)
        menu.onSelect = { [weak self] preset in self?.chooseSelectionPreset(preset) }
        menu.onRemove = { [weak self] preset in
            guard let self else { return }
            self.settings.customSelectionSizes.removeAll { $0 == preset }
            self.closeSizeMenu()
            self.toggleSizeMenu(from: button)
        }
        menu.onCancel = { [weak self] in self?.closeSizeMenu() }
        addSubview(menu)
        sizeMenu = menu
        RecordingMotion.appear(menu, scale: 0.96, anchor: NSPoint(x: 20, y: origin.y < anchor.minY ? menu.bounds.maxY : 0), duration: 0.16)
        syncOverlay(animated: false)
    }

    private func closeSizeMenu() {
        guard let menu = sizeMenu else { return }
        let typing = menu.window?.firstResponder is NSText
        menu.removeFromSuperview()
        sizeMenu = nil
        if typing { window?.makeFirstResponder(self) }
        syncOverlay(animated: false)
    }

    /// Picks the shape for this selection and the next ones: a held selection takes it at once, about its center.
    func chooseSelectionPreset(_ preset: SelectionPreset) {
        closeSizeMenu()
        settings.rememberSelectionSize(preset)
        selectionPreset = preset
        modeBar.sizePreset = preset
        settings.selectionPreset = preset
        if isSelectionLocked, mode == .area, !preset.isFree {
            let old = selectionRect
            selectionRect = pixelAligned(preset.applied(to: selectionRect, in: bounds))
            if selectionRect != old {
                selectedWindow = nil
                if !annotations.isEmpty { invalidateSelection(from: old, to: selectionRect) }
            }
        }
        window?.makeFirstResponder(self)
        layoutChrome(redraw: false)
    }

    private func followSelectionPreset() {
        selectionPreset = settings.selectionPreset
        modeBar.sizePreset = selectionPreset
        syncOverlay(animated: false)
    }

    private func toggleDelayMenu(below button: NSView) {
        if delayMenu != nil { closeDelayMenu(); return }
        let menu = OverlayDelayMenu(current: 0)
        let anchor = convert(button.bounds, from: button)
        menu.setFrameOrigin(NSPoint(x: anchor.minX, y: anchor.minY - 10 - menu.frame.height))
        menu.onSelect = { [weak self] seconds in
            guard let self else { return }
            self.closeDelayMenu()
            self.modeBar.setDelayTitle(seconds)
            self.layoutChrome()
            if seconds > 0 { self.delegate?.canvasDidRequestRestart(mode: self.mode, delay: TimeInterval(seconds)) }
        }
        addSubview(menu)
        delayMenu = menu
        RecordingMotion.appear(menu, scale: 0.96, anchor: NSPoint(x: 20, y: menu.bounds.maxY), duration: 0.16)
        syncOverlay(animated: false)
    }

    private func closeDelayMenu() {
        guard let menu = delayMenu else { return }
        menu.removeFromSuperview()
        delayMenu = nil
        syncOverlay(animated: false)
    }

    // MARK: - Chrome layout

    /// `redraw`: the screen under the chrome changed too. Picking, moving or resizing a selection without
    /// annotations changes only the layers over it.
    func layoutChrome(redraw: Bool = true) {
        guard bounds.width > 0 else { return }
        modeBar.isHidden = insertsImage || isSelectionLocked || isDragging || mode == .colorPicker || textEditor != nil
        modeBar.maximumWidth = bounds.width - 32
        modeBar.setFrameOrigin(NSPoint(x: round(bounds.midX - modeBar.frame.width / 2), y: bounds.maxY - 14 - modeBar.frame.height))
        updateToolbarPosition()
        updateRatioButton()
        hintBar.items = hintItems
        hintBar.setFrameOrigin(NSPoint(x: round(bounds.midX - hintBar.frame.width / 2), y: 24))
        let blockers = (toolbar.isHidden ? [] : [toolbar.frame]) + (textEditor.map { [$0.frame] } ?? [])
        hintBar.isHidden = !showsCaptureHints || hintBar.frame.width > bounds.width - 16 || blockers.contains { $0.intersects(hintBar.frame.insetBy(dx: -6, dy: -6)) }
        if toolbar.isHidden { tooltip.isHidden = true }
        if redraw { needsDisplay = true } else { syncOverlay(animated: false) }
    }

    private var hintItems: [OverlayHintBar.Item] {
        if textEditor != nil { return [.key("↩", L("New line")), .key("ESC", L("Finish text"))] }
        if insertsImage {
            return [.text(L("Select an area to insert into the editor")), .key("Enter", L("Insert Screenshot")), .key("ESC", L("Cancel"))]
        }
        if isSelectionLocked {
            if mode == .scrolling { return [.key("Enter", L("Start scrolling capture")), .key("ESC", L("Exit"))] }
            // Inside a host app ↩ sends to the host and ⇧↩ is Done (swapped by its setting), not NeatShot's Done and copy.
            if let session = embedded?.session {
                let swaps = session.options.swapsReturn
                return [.key(swaps ? "⇧↩" : "↩", session.options.sendTitle), .key(swaps ? "↩" : "⇧↩", L("Done")),
                        .key("⌘C", L("Copy")), .key("⌘S", L("Save")), .key("⌘Z", L("Undo")), .key("ESC", L("Exit"))]
            }
            // Only while this capture would get the automatic Beautify: a picked window is delivered as a window capture.
            let plain: [OverlayHintBar.Item] = settings.autoBeautifies(selectedWindow != nil ? .window : .area)
                ? [.key("⇧Enter", L("Done without Beautify"))] : []
            // The highlighter says how to skip its snap instead.
            let last: OverlayHintBar.Item = toolbar.selectedTool == .highlighter && toolbar.snapsToText
                ? .text(L("Drag along a line of text to mark it · Hold ⌘ to draw freely")) : .text(L("Double-click the selection to finish"))
            return [.key("Enter", L("Done and copy"))] + plain + [.key("⌘S", L("Save")), .key("⌘Z", L("Undo")), .key("⇧⌘Z", L("Redo")),
                    .key("⌫", L("Delete selected annotation")), last]
        }
        let tab: OverlayHintBar.Item = .key("Tab", L("Switch mode"))
        let exit: OverlayHintBar.Item = .key("ESC", L("Exit"))
        switch mode {
        case .colorPicker:
            return [.text(L("Click to copy the color")), .key("C", L("Copy color")), .key("⇧", L("Switch format")), exit]
        case .window:
            return [.text(L("Click a window to capture it")), tab, exit]
        case .fullscreen:
            return [.text(L("Click to capture the whole screen")), tab, exit]
        case .text:
            return [.text(settings.copiesTextAtOnce ? L("Select the text to copy") : L("Select the text to recognize")), .key(L("Space"), L("Move selection")), tab, exit]
        case .scrolling:
            return [.text(L("Select the area that scrolls")), .key(L("Space"), L("Move selection")), tab, exit]
        case .area where settings.captureOnRelease:
            return [.text(L("Click to capture a window")), .separator, .text(L("Drag to capture an area")), .key("⌥", L("Hold to annotate first")),
                    .key(L("Space"), L("Move selection")), .key("⇧", L("Square")), tab, exit]
        case .area:
            return [.text(L("Click to select a window")), .separator, .text(L("Drag to select an area")),
                    .key(L("Space"), L("Move selection")), .key("⇧", L("Square")), tab, exit]
        }
    }

    private func updateToolbarPosition() {
        if let embedded {
            // The host's toolbar stands in; NeatShot's stays hidden and keeps the tool state.
            toolbar.isHidden = true
            let shows = isSelectionLocked && mode != .text && mode != .scrolling && !isAdjustingSelection
                && selectionRect.width >= 10 && selectionRect.height >= 10
            if shows, spokenLabels == nil { makeSpokenLabels() }
            embedded.layoutToolbar(visible: shows)
            return
        }
        // Hidden while the selection moves or resizes; it returns beside the new position on mouse-up.
        guard isSelectionLocked, mode != .text, !isAdjustingSelection, selectionRect.width >= 10, selectionRect.height >= 10 else {
            toolbar.isHidden = true
            return
        }
        let revealing = toolbar.isHidden
        toolbar.layout = mode == .scrolling ? .scrolling : .annotate
        if spokenLabels == nil, toolbar.layout == .annotate { makeSpokenLabels() }
        let mainHeight = OverlayToolbarView.mainBarHeight
        let fullHeight = mainHeight + OverlayToolbarView.gap + OverlayToolbarView.styleBarHeight
        let spaceBelow = selectionRect.minY - 8
        let spaceAbove = bounds.maxY - selectionRect.maxY - 8
        let below = spaceBelow >= fullHeight + 8 || spaceBelow >= spaceAbove && spaceBelow >= mainHeight + 8
        toolbar.styleBarAbove = !below
        let size = toolbar.frame.size
        var x = selectionRect.maxX - toolbar.mainBarSize.width
        x = max(8, min(x, bounds.width - size.width - 8))
        var y: CGFloat
        if below {
            y = selectionRect.minY - 8 - size.height
        } else if spaceAbove >= mainHeight + 8 {
            y = selectionRect.maxY + 8
            if let badge = sizeBadgeRect(for: selectionRect), badge.intersects(NSRect(x: x, y: y, width: size.width, height: size.height)) {
                y = badge.maxY + 6
            }
        } else {
            toolbar.styleBarAbove = true
            y = selectionRect.minY + 8
        }
        y = max(8, min(y, bounds.height - size.height - 8))
        toolbar.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
        toolbar.canUndo = !undoStack.isEmpty
        toolbar.canRedo = !redoStack.isEmpty
        toolbar.isHidden = false
        // It grows out of the selection's edge it sits by: a short scale and fade (Reduce Motion: the fade).
        if revealing, window != nil {
            let mainFrame = toolbar.mainBar.frame
            let besideTop = toolbar.frame.minY >= selectionRect.maxY
            let anchor = NSPoint(x: mainFrame.maxX, y: besideTop ? mainFrame.minY : mainFrame.maxY)
            RecordingMotion.appear(toolbar, rise: besideTop ? 6 : -6, scale: 0.96, anchor: anchor, duration: 0.18)
        }
    }

    func makeSpokenLabels() {
        let labels = SpokenLabelController(canvas: self, settings: settings)
        labels.onAvailabilityChange = { [weak self] in self?.toolbar.showSpokenLabels($0) }
        toolbar.showSpokenLabels(labels.availability)
        spokenLabels = labels
    }

    /// The bars fade in and rise a few points as the overlay opens; Reduce Motion keeps the fade.
    func animateChromeIn() {
        for bar in [modeBar, hintBar] as [NSView] where !bar.isHidden { RecordingMotion.appear(bar, rise: 8, duration: 0.22) }
    }

    private func updateRatioButton() {
        guard isSelectionLocked || isCreatingOrResizing, let badge = sizeBadgeRect(for: selectionRect), mode != .text else {
            ratioButton.isHidden = true
            presetButton.isHidden = true
            return
        }
        ratioButton.frame = NSRect(x: badge.maxX - 26, y: badge.minY + 3, width: 22, height: 20)
        ratioButton.isHidden = !isSelectionLocked
        presetButton.frame = NSRect(x: badge.maxX - 26 - 24, y: badge.minY + 3, width: 22, height: 20)
        presetButton.isHidden = !isSelectionLocked || mode != .area
        presetButton.isOn = !selectionPreset.isFree
        presetButton.label = modeBar.sizeButton.label
    }

    // MARK: - Frozen image

    /// Shows the overlay before the frozen image exists: transparent over the live screen, with `pixelScale` points
    /// to pixels. The selection can be drawn meanwhile; finishing it waits for `setScreenImage`.
    func awaitScreenImage(pixelScale: CGFloat) {
        isAwaitingScreenImage = true
        previewAssets.reset(image: nil, logicalSize: bounds.size)
        self.pixelScale = pixelScale
        needsDisplay = true
    }

    func setScreenImage(_ image: NSImage, cgImage: CGImage) {
        screenImage = image
        screenCGImage = cgImage
        pixelScale = CGFloat(cgImage.width) / max(1, bounds.width)
        previewAssets.reset(image: cgImage, logicalSize: bounds.size)
        isAwaitingScreenImage = false
        needsDisplay = true
        if let action = actionAwaitingImage {
            actionAwaitingImage = nil
            action()
        }
    }

    /// True when `action` (a step that needs the frozen image) was kept to run once the image arrives.
    private func deferUntilScreenImage(_ action: @escaping () -> Void) -> Bool {
        guard isAwaitingScreenImage else { return false }
        actionAwaitingImage = action
        if isLive { delegate?.canvasNeedsScreenImage(self, finishing: true) }
        return true
    }

    /// A live overlay is frozen from here on: the tool or mode chosen reads the screen's pixels.
    private func freezeIfLive(for tool: AnnotationTool?) {
        guard isLive, isAwaitingScreenImage, tool == .mosaic || tool == .blur || mode == .colorPicker else { return }
        delegate?.canvasNeedsScreenImage(self, finishing: false)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        isAwaitingScreenImage ? CaptureLatency.mark("draw.early") : CaptureLatency.mark("draw.frozen")
        if isAwaitingScreenImage {
            NSColor.clear.setFill()
            dirtyRect.fill(using: .copy)
        } else {
            screenImage.draw(in: dirtyRect, from: dirtyRect, operation: .copy, fraction: 1)
        }
        // Over the live screen the pointer is there itself.
        if settings.showCursor, !(isLive && isAwaitingScreenImage), let cursor = cursorSnapshot { cursor.image.draw(in: cursor.frame) }

        #if DEBUG
        drawsForTesting += 1
        #endif
        // The dim, border, handles, chips and loupe are subviews over this (see syncOverlay).
        let display = activeDisplayRect
        let hasDisplay = display.width > 1 && display.height > 1

        if hasDisplay {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: display).addClip()
            var items = annotations
            if let currentAnnotation { items.append(currentAnnotation) }
            // The chosen blur or mosaic tool's strength is made before its first stroke.
            let assets = previewAssets.prepare(PreviewRenderAssets.needs(items, tool: toolbar.selectedTool, strength: toolbar.strength))
            AnnotationRenderer.drawAll(items, in: bounds, assets: assets)
            NSGraphicsContext.restoreGraphicsState()
            drawSelectedAnnotationOutline()
            if case .creatingText(_, let box?) = dragMode { drawTextBox(box) }
        }
    }

    /// Anything that redraws the screen brings the layers over it up to date first.
    override func viewWillDraw() {
        syncOverlay(animated: false)
        super.viewWillDraw()
    }

    /// Puts the dim, border, handles, chips and loupe where the state says. Cheap when nothing changed: hovering
    /// and dragging call it on every event instead of redrawing the screen. `animated`: a new frame morphs into place.
    private func syncOverlay(animated: Bool) {
        guard bounds.width > 0 else { return }
        let display = activeDisplayRect
        let hasDisplay = display.width > 1 && display.height > 1
        let highlight = isHighlightingWindow
        let shape = hasDisplay ? OverlaySelectionFrame.Shape(rect: display, isHighlight: highlight, radius: highlight && display != bounds ? 10 : 0,
                                                             handles: !highlight && placedSelection == nil && (mode != .text || isCreatingOrResizing)) : nil
        selectionFrame.set(shape, dims: mode != .colorPicker, animated: animated && window != nil)

        if hasDisplay && highlight {
            let (content, rect) = windowChipLayout(for: display)
            windowChip.content = content
            if windowChip.frame != rect { windowChip.frame = rect }
            windowChip.isHidden = false
        } else {
            windowChip.isHidden = true
        }
        if hasDisplay && !highlight, let badge = sizeBadgeRect(for: display) {
            sizeChip.content = OverlayChip.Content(detail: sizeBadgeText(for: display))
            if sizeChip.frame != badge { sizeChip.frame = badge }
            sizeChip.isHidden = false
        } else {
            sizeChip.isHidden = true
        }

        if crosshair.frame != bounds { crosshair.frame = bounds }
        crosshair.show(at: showsCrosshair ? mouseLocation : nil, scale: pixelScale)
        if showsLoupe, let image = screenCGImage {
            loupe.image = image
            loupe.sample = OverlayLoupeView.Sample(point: mouseLocation, pixel: pixelPoint(mouseLocation), canvasHeight: bounds.height,
                                                   format: colorFormat, copied: copiedText)
            let rect = loupeRect(at: mouseLocation)
            if loupe.frame.origin != rect.origin { loupe.setFrameOrigin(rect.origin) }
            loupe.isHidden = false
        } else {
            loupe.isHidden = true
        }
    }

    /// The box a text drag is drawing.
    private func drawTextBox(_ box: NSRect) {
        let path = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
        path.lineWidth = 1
        path.setLineDash([4, 3], count: 2, phase: 0)
        Theme.brand.setStroke(); path.stroke()
    }

    private func drawSelectedAnnotationOutline() {
        guard isSelectionLocked, toolbar.selectedTool == nil, let index = selectedAnnotationIndex else { return }
        let rect = annotations[index].hitBounds.insetBy(dx: -2, dy: -2)
        let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        path.lineWidth = 1.5
        NSColor(white: 0, alpha: 0.5).setStroke(); path.stroke()
        path.setLineDash([5, 4], count: 2, phase: 0)
        NSColor.white.setStroke(); path.stroke()
    }

    /// Selection size in physical pixels, top-left of the selection.
    private func sizeBadgeRect(for rect: NSRect) -> NSRect? {
        guard rect.width > 1, rect.height > 1 else { return nil }
        let buttons: CGFloat = !isSelectionLocked || mode == .text ? 0 : mode == .area ? 2 : 1
        let width = OverlayChip.width(of: OverlayChip.Content(detail: sizeBadgeText(for: rect)), trailing: buttons == 0 ? 8 : 4 + 26 + (buttons - 1) * 24)
        var origin = NSPoint(x: rect.minX, y: rect.maxY + 6)
        if origin.y + 26 > bounds.maxY - 4 { origin = NSPoint(x: rect.minX + 6, y: rect.maxY - 26 - 6) }
        origin.x = max(4, min(origin.x, bounds.maxX - width - 4))
        return NSRect(x: origin.x, y: origin.y, width: width, height: 26)
    }

    private func sizeBadgeText(for rect: NSRect) -> String {
        Format.pixels(Int((rect.width * pixelScale).rounded()), Int((rect.height * pixelScale).rounded()))
    }

    private func windowChipText() -> (title: String, hint: String, isScreen: Bool) {
        let hint: String
        switch mode {
        case .window: hint = L("Click to capture the window")
        case .fullscreen: hint = L("Click to capture")
        case .text: hint = L("Click to recognize text")
        default: hint = L("Click to select the window")
        }
        guard mode != .fullscreen, let window = hoveredWindow, window.windowID != 0 else { return (L("Full Screen"), hint, true) }
        var title = window.ownerName
        if !window.title.isEmpty, window.title != window.ownerName { title += " — " + window.title }
        if title.count > 60 { title = String(title.prefix(59)) + "…" }
        return (title, hint, false)
    }

    /// The chip naming the window under the pointer, above it or inside its top edge, clear of the mode bar.
    private func windowChipLayout(for rect: NSRect) -> (OverlayChip.Content, NSRect) {
        let (title, hint, isScreen) = windowChipText()
        let content = OverlayChip.Content(symbol: isScreen ? "display" : "macwindow", title: title, detail: sizeBadgeText(for: rect), hint: hint)
        let width = OverlayChip.width(of: content)
        let height = OverlayChip.height
        var origin = NSPoint(x: rect.minX, y: rect.maxY + 8)
        func blocked(_ origin: NSPoint) -> Bool {
            !modeBar.isHidden && NSRect(origin: origin, size: NSSize(width: width, height: height)).intersects(modeBar.frame.insetBy(dx: -4, dy: -4))
        }
        if origin.y + height > bounds.maxY - 4 || blocked(origin) {
            origin = NSPoint(x: rect.minX + 8, y: rect.maxY - height - 8)
            if blocked(origin) { origin.y = modeBar.frame.minY - height - 10 }
        }
        origin.x = max(4, min(origin.x, bounds.maxX - width - 4))
        return (content, NSRect(origin: origin, size: NSSize(width: width, height: height)))
    }

    // MARK: Loupe

    private static let loupeWidth: CGFloat = 172
    private static let loupeHeight: CGFloat = 274

    private func loupeRect(at point: NSPoint) -> NSRect {
        var x = point.x + 26
        if x + Self.loupeWidth > bounds.maxX - 8 { x = point.x - 26 - Self.loupeWidth }
        let below = NSRect(x: x, y: point.y - 16 - Self.loupeHeight, width: Self.loupeWidth, height: Self.loupeHeight)
        let above = NSRect(x: x, y: point.y + 16, width: Self.loupeWidth, height: Self.loupeHeight)
        // The hint and mode bars are subviews and would cover the loupe's color readout.
        let chrome = [hintBar, modeBar].filter { !$0.isHidden }.map(\.frame)
        func fits(_ rect: NSRect) -> Bool {
            rect.minY >= 8 && rect.maxY <= bounds.maxY - 8 && !chrome.contains { $0.intersects(rect) }
        }
        if fits(below) { return below }
        if fits(above) { return above }
        return below.minY < 8 ? above : below
    }

    #if DEBUG
    var loupeRectForTesting: NSRect { loupeRect(at: mouseLocation) }
    var hoveredWindowForTesting: DetectedWindow? { hoveredWindow }
    #endif

    private func pixelPoint(_ point: NSPoint) -> (x: Int, y: Int) {
        (Int(floor(point.x * pixelScale)), Int(floor((bounds.height - point.y) * pixelScale)))
    }

    private func sampledColor(at point: NSPoint) -> (r: Int, g: Int, b: Int)? {
        guard let cg = screenCGImage else { return nil }
        let pixel = pixelPoint(point)
        return OverlayColorText.sample(cg, x: pixel.x, y: pixel.y)
    }

    // A full redraw of a 5K/6K screen per mouse event stutters; drags mark only what changed.

    /// The selection moved or changed size while dragging: its frame, chips and the loupe follow on their layers.
    /// The screen under them only redraws where annotations are clipped to the selection.
    private func selectionDidChange(from old: NSRect) {
        if !annotations.isEmpty { invalidateSelection(from: old, to: selectionRect) }
        syncOverlay(animated: false)
    }

    /// Both selection rectangles with their border, handles and size badges.
    private func invalidateSelection(from old: NSRect, to new: NSRect) {
        var dirty = NSRect.null
        for rect in [old, new] where rect.width > 0 || rect.height > 0 {
            dirty = dirty.union(rect.insetBy(dx: -12, dy: -12))
            if let badge = sizeBadgeRect(for: rect) { dirty = dirty.union(badge.insetBy(dx: -4, dy: -4)) }
        }
        if !dirty.isNull { setNeedsDisplay(dirty) }
    }

    /// The area an annotation covers before and after a change, with room for arrow heads,
    /// stroke widths and the selection outline. A spotlight dims the whole selection.
    private func invalidateAnnotations(_ items: [AnnotationItem]) {
        var dirty = NSRect.null
        for item in items {
            dirty = dirty.union(item.tool == .spotlight ? selectionRect.insetBy(dx: -4, dy: -4) : item.hitBounds.insetBy(dx: -32, dy: -32))
        }
        if !dirty.isNull { setNeedsDisplay(dirty) }
    }

    // MARK: - Mouse

    override func mouseEntered(with event: NSEvent) {
        mouseInside = true
        // Back from another display, where a click may have activated another app, or onto another display's overlay:
        // the delegate decides whether this overlay takes the keyboard (Escape, Return and tool keys).
        delegate?.canvasPointerDidEnter(self)
    }

    override func mouseExited(with event: NSEvent) {
        mouseInside = false
        syncOverlay(animated: false)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        mouseLocation = point
        mouseInside = true
        if !toolbar.isHidden && toolbar.frame.contains(point) { NSCursor.arrow.set(); return }
        if !isSelectionLocked {
            let hovered = windowUnder(point)
            if hovered?.windowID != hoveredWindow?.windowID || hovered?.frame != hoveredWindow?.frame {
                hoveredWindow = hovered
            }
            // The highlight morphs to the window under the pointer; the loupe follows it. Nothing under them redraws.
            // An exact size follows the pointer instead.
            syncOverlay(animated: placedSelection == nil)
            if !modeBar.isHidden && modeBar.frame.contains(point) { NSCursor.arrow.set() }
            else if mode == .window || mode == .fullscreen { NSCursor.pointingHand.set() }
            else { NSCursor.crosshair.set() }
        } else {
            updateCursorForLockedSelection(at: point)
        }
    }

    private func updateCursorForLockedSelection(at point: NSPoint) {
        if toolbar.selectedTool == nil, let handle = hitTestResizeHandle(at: point) {
            switch handle {
            case .middleLeft, .middleRight: NSCursor.resizeLeftRight.set()
            case .topCenter, .bottomCenter: NSCursor.resizeUpDown.set()
            default: NSCursor.crosshair.set()
            }
        } else if selectionRect.contains(point) {
            if let tool = toolbar.selectedTool {
                (tool == .text ? NSCursor.iBeam : NSCursor.crosshair).set()
            } else if annotationIndex(at: point) != nil || (annotations.isEmpty && mode != .text) {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
        } else {
            NSCursor.arrow.set()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if textEditor != nil { commitTextEditor(); return }
        if isSelectionLocked && annotations.isEmpty && toolbar.selectedTool == nil {
            // Right-click returns to picking a window or region.
            unlockSelection()
        } else {
            delegate?.canvasDidCancel()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard delegate?.canvasShouldHandleMouseDown(self) ?? true else { NSSound.beep(); return }
        let point = convert(event.locationInWindow, from: nil)
        mouseLocation = point
        if let menu = delayMenu, !menu.frame.contains(point) { closeDelayMenu(); return }
        if let menu = sizeMenu, !menu.frame.contains(point) { closeSizeMenu(); return }
        if textEditor != nil { commitTextEditor(); return }

        switch mode {
        case .colorPicker:
            copyColor(at: point, finish: true)
            return
        // Inside a host app a picked window becomes a selection to annotate: once it is, presses draw.
        case .window where !(embedded != nil && isSelectionLocked):
            if let window = windowUnder(point) { delegate?.canvasDidPickWindow(window) }
            return
        case .fullscreen where !isSelectionLocked:
            // Inside a host app the whole display opens to annotate rather than being captured at once.
            if let embedded { embedded.selectWholeDisplay(); return }
            selectionRect = bounds
            selectedWindow = nil
            isSelectionLocked = true
            toolbarDidClickDone()
            return
        default: break
        }

        if event.clickCount == 2 && isSelectionLocked && selectionRect.contains(point) && toolbar.selectedTool == nil
            && annotationIndex(at: point) == nil && mode != .text {
            toolbarDidClickDone()
            return
        }

        guard isSelectionLocked else {
            beginSelection(at: point)
            return
        }
        if let embedded, embedded.mouseDown(at: point, event: event) { return }

        if toolbar.selectedTool == nil, let handle = hitTestResizeHandle(at: point) {
            dragMode = .resizingSelection(handle: handle, initialRect: selectionRect)
            layoutChrome(redraw: false)
            return
        }

        guard selectionRect.contains(point) else {
            if annotations.isEmpty && toolbar.selectedTool == nil {
                // Clicking outside an empty selection starts a new one.
                unlockSelection()
                beginSelection(at: point)
            }
            return
        }

        if let tool = toolbar.selectedTool, mode != .scrolling {
            selectedAnnotationID = nil
            switch tool {
            case .text:
                // Existing text is edited at once; new text starts on mouse-up, after any drag for its box.
                if let index = annotationIndex(at: point, tool: .text) { beginTextEditing(at: point, existing: index) }
                else { dragMode = .creatingText(origin: point, box: nil) }
            case .step:
                // Numbers and letters count separately.
                let style = toolbar.stepStyle
                let next = (annotations.filter { $0.tool == .step && $0.stepStyle == style }.map(\.stepNumber).max() ?? 0) + 1
                let item = AnnotationItem(tool: .step, color: toolbar.selectedColor, size: toolbar.selectedSize, startPoint: point, stepNumber: next,
                                          stepStyle: style)
                pushUndo()
                annotations.append(item)
                selectedAnnotationID = item.id
                updateUndoState()
                onShapeFinished?(item)
            default:
                dragMode = .drawingAnnotation
                currentAnnotation = AnnotationItem(tool: tool, color: toolbar.selectedColor, size: toolbar.selectedSize,
                                                   startPoint: point, endPoint: point, points: [point],
                                                   fill: tool.supportsFill ? toolbar.fill : FillStyle.none,
                                                   arrowStyle: tool == .arrow ? toolbar.arrowStyle : .tapered,
                                                   mosaicShape: tool == .mosaic ? toolbar.mosaicShape : .brush,
                                                   spotlightShape: tool == .spotlight ? toolbar.spotlightShape : .rectangle)
                currentAnnotation?.lineWidth = embedded?.lineWidth(for: tool)
                if tool == .mosaic || tool == .blur { currentAnnotation?.strength = toolbar.strength }
            }
        } else if mode != .scrolling, let index = annotationIndex(at: point) {
            selectedAnnotationID = annotations[index].id
            syncToolbarToSelection()
            if event.clickCount == 2 && annotations[index].tool == .text {
                beginTextEditing(at: point, existing: index)
                return
            }
            let snapshot = annotations
            var id = annotations[index].id
            // ⌥ moves a copy, just above the annotation.
            let copies = event.modifierFlags.contains(.option)
            if copies {
                var copy = annotations[index]
                copy.id = UUID()
                annotations.insert(copy, at: index + 1)
                duplicate = (copy, id)
                id = copy.id
                selectedAnnotationID = id
            }
            dragMode = .movingAnnotation(id: id, origin: point, snapshot: snapshot, moved: false)
            (copies ? NSCursor.dragCopy : NSCursor.closedHand).set()
        } else if annotations.isEmpty {
            dragMode = .movingSelection(initialRect: selectionRect, mouseOrigin: point)
            NSCursor.closedHand.set()
            layoutChrome(redraw: false)
        } else {
            selectedAnnotationID = nil
            syncToolbarToSelection()
        }
        // Picking up the empty selection to move it changes only the layers over the screen.
        if case .movingSelection = dragMode { return }
        needsDisplay = true
    }

    private func beginSelection(at point: NSPoint) {
        // The pointer is kept a point below the top row while picking (OverlayPanel): a selection started there
        // starts at the edge.
        var point = point
        if point.y >= bounds.maxY - Self.topEdgeSnap { point.y = bounds.maxY }
        selectedWindow = nil
        dragMode = .creatingSelection(origin: point)
        // An exact size stays where a click would put it until the drag goes further.
        selectionRect = placedRect(at: point) ?? NSRect(origin: point, size: .zero)
        layoutChrome(redraw: !annotations.isEmpty)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let embedded, embedded.mouseDragged(to: point) { mouseLocation = point; return }
        let previous = mouseLocation
        mouseLocation = point
        var clamped = NSPoint(x: max(bounds.minX, min(point.x, bounds.maxX)), y: max(bounds.minY, min(point.y, bounds.maxY)))
        if clamped.y >= bounds.maxY - Self.topEdgeSnap { clamped.y = bounds.maxY }
        let shift = event.modifierFlags.contains(.shift)

        switch dragMode {
        case .creatingSelection(var origin):
            if spaceHeld {
                // Space moves the whole selection while drawing it.
                origin.x += point.x - previous.x
                origin.y += point.y - previous.y
                dragMode = .creatingSelection(origin: origin)
            }
            // ⇧ squares any selection; otherwise an area takes the chosen shape.
            let preset: SelectionPreset = shift || lockAspect ? .ratio(.square) : mode == .area ? selectionPreset : .free
            let old = selectionRect
            if hypot(point.x - origin.x, point.y - origin.y) < 5, !shift, let placed = placedRect(at: origin) {
                selectionRect = placed
            } else {
                selectionRect = pixelAligned(preset.dragRect(from: origin, to: clamped, in: bounds))
            }
            selectionDidChange(from: old)

        case .movingSelection(let initialRect, let mouseOrigin):
            var x = initialRect.minX + point.x - mouseOrigin.x
            var y = initialRect.minY + point.y - mouseOrigin.y
            x = max(0, min(x, bounds.width - initialRect.width))
            y = max(0, min(y, bounds.height - initialRect.height))
            let old = selectionRect
            selectionRect = pixelAligned(NSRect(x: x, y: y, width: initialRect.width, height: initialRect.height))
            selectionDidChange(from: old)
            updateRatioButton()

        case .resizingSelection(let handle, let initialRect):
            let old = selectionRect
            let shaped = mode == .area && !selectionPreset.isFree
            selectionRect = pixelAligned(resizedRect(from: initialRect, handle: handle, to: clamped, keepAspect: shift || lockAspect || shaped))
            selectionDidChange(from: old)
            updateRatioButton()

        case .drawingAnnotation:
            guard var item = currentAnnotation else { break }
            let old = item
            var inside = NSPoint(x: max(selectionRect.minX, min(clamped.x, selectionRect.maxX)),
                                 y: max(selectionRect.minY, min(clamped.y, selectionRect.maxY)))
            if shift { inside = constrained(inside, from: item.startPoint, region: item.isRegion) }
            if item.isStroke { item.points.append(inside) } else { item.endPoint = inside }
            currentAnnotation = item
            if item.isStroke, item.points.count >= 3 {
                // A new point only reshapes the end of the smoothed stroke, around its last three points.
                let tail = item.points.suffix(3).reduce(NSRect.null) { $0.union(NSRect(origin: $1, size: NSSize(width: 1, height: 1))) }
                setNeedsDisplay(tail.insetBy(dx: -40, dy: -40))
            } else {
                invalidateAnnotations([old, item])
            }

        case .movingAnnotation(let id, let origin, let snapshot, _):
            guard let original = snapshot.first(where: { $0.id == id }) ?? duplicate.flatMap({ $0.copy.id == id ? $0.copy : nil }),
                  let index = annotations.firstIndex(where: { $0.id == id }) else { break }
            let old = annotations[index]
            var dx = point.x - origin.x, dy = point.y - origin.y
            // ⇧ keeps the move on one axis, as in the editor.
            if shift { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
            annotations[index] = original.translated(x: dx, y: dy)
            dragMode = .movingAnnotation(id: id, origin: origin, snapshot: snapshot, moved: true)
            invalidateAnnotations([old, annotations[index]])

        case .creatingText(let origin, let old):
            let inside = NSPoint(x: max(selectionRect.minX, min(clamped.x, selectionRect.maxX)),
                                 y: max(selectionRect.minY, min(clamped.y, selectionRect.maxY)))
            // A box starts once the drag is wider than a slip of the hand.
            let box = abs(inside.x - origin.x) < 10 ? nil
                : NSRect(x: min(origin.x, inside.x), y: min(origin.y, inside.y), width: abs(inside.x - origin.x), height: abs(inside.y - origin.y))
            dragMode = .creatingText(origin: origin, box: box)
            for rect in [old, box].compactMap({ $0 }) { setNeedsDisplay(rect.insetBy(dx: -4, dy: -4)) }

        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let embedded, embedded.mouseUp(at: point) { mouseLocation = point; return }
        mouseLocation = point
        // Space only moves the selection being drawn; its key-up may go to another responder.
        spaceHeld = false
        // Ending a selection drag changes only the layers over the screen, unless annotations are clipped to it.
        var redraw = true
        switch dragMode {
        case .creatingSelection, .movingSelection, .resizingSelection: redraw = !annotations.isEmpty
        default: break
        }

        switch dragMode {
        case .creatingSelection(let origin):
            dragMode = .none
            if hypot(point.x - origin.x, point.y - origin.y) < 5 {
                // A click puts an exact size there, or else picks the window under the pointer.
                if let placed = placedRect(at: origin) {
                    selectionRect = placed
                    selectedWindow = nil
                    lockSelection()
                } else if let window = windowUnder(origin) {
                    selectionRect = window.frame
                    selectedWindow = window.windowID == 0 ? nil : window
                    lockSelection()
                } else {
                    selectionRect = .zero
                }
            } else if selectionRect.width >= 10 && selectionRect.height >= 10 {
                lockSelection()
            } else {
                selectionRect = .zero
            }
            // Capture on release: done at once, unless ⌥ keeps the selection to annotate it first.
            if isSelectionLocked, mode == .area, settings.captureOnRelease, !event.modifierFlags.contains(.option) {
                toolbarDidClickDone()
                return
            }

        case .movingSelection(let initialRect, _), .resizingSelection(_, let initialRect):
            dragMode = .none
            // No longer the clicked window: the capture is an area, named after the window under it.
            if selectionRect != initialRect { selectedWindow = nil }
            updateCursorForLockedSelection(at: point)

        case .drawingAnnotation:
            dragMode = .none
            if let item = currentAnnotation, isMeaningful(item) {
                pushUndo()
                annotations.append(item)
                selectedAnnotationID = item.id
                updateUndoState()
                // ⌘ held at release draws freely, as in the editor.
                if item.tool == .highlighter && toolbar.snapsToText && !event.modifierFlags.contains(.command) { snapToText(item) }
                onShapeFinished?(item)
            }
            currentAnnotation = nil

        case .movingAnnotation(_, _, let snapshot, let moved):
            dragMode = .none
            if moved {
                undoStack.append(snapshot)
                redoStack.removeAll()
                updateUndoState()
            } else if let duplicate {
                // ⌥-click without a drag: no copy.
                annotations = snapshot
                selectedAnnotationID = duplicate.source
            }
            duplicate = nil
            updateCursorForLockedSelection(at: point)

        case .creatingText(let origin, let box):
            dragMode = .none
            if let box {
                setNeedsDisplay(box.insetBy(dx: -4, dy: -4))
                beginTextEditing(at: NSPoint(x: box.minX, y: box.maxY), width: max(AnnotationItem.minimumTextWidth, box.width), fromTop: true)
            } else {
                beginTextEditing(at: origin)
            }

        case .none:
            break
        }
        layoutChrome(redraw: redraw)
    }

    private func isMeaningful(_ item: AnnotationItem) -> Bool {
        if item.isRegion { return item.boundingRect.width > 2 || item.boundingRect.height > 2 }
        switch item.tool {
        case .rectangle, .ellipse, .blur, .spotlight, .image: return item.boundingRect.width > 2 || item.boundingRect.height > 2
        case .arrow, .line: return hypot(item.endPoint.x - item.startPoint.x, item.endPoint.y - item.startPoint.y) > 5
        case .brush, .mosaic, .highlighter: return item.points.count >= 2
        case .text, .step: return false
        }
    }

    /// Shift: squares and circles, 45° arrows, straight strokes.
    private func constrained(_ point: NSPoint, from start: NSPoint, region: Bool) -> NSPoint {
        let dx = point.x - start.x, dy = point.y - start.y
        if region {
            let side = max(abs(dx), abs(dy))
            return NSPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
        }
        let angle = atan2(dy, dx)
        let snapped = (angle / (.pi / 4)).rounded() * (.pi / 4)
        let length = hypot(dx, dy)
        return NSPoint(x: start.x + cos(snapped) * length, y: start.y + sin(snapped) * length)
    }

    private func resizedRect(from rect: NSRect, handle: ResizeHandle, to point: NSPoint, keepAspect: Bool) -> NSRect {
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        switch handle {
        case .topLeft: minX = point.x; maxY = point.y
        case .topCenter: maxY = point.y
        case .topRight: maxX = point.x; maxY = point.y
        case .middleLeft: minX = point.x
        case .middleRight: maxX = point.x
        case .bottomLeft: minX = point.x; minY = point.y
        case .bottomCenter: minY = point.y
        case .bottomRight: maxX = point.x; minY = point.y
        }
        var result = NSRect(x: min(minX, maxX), y: min(minY, maxY), width: max(12, abs(maxX - minX)), height: max(12, abs(maxY - minY)))
        if keepAspect, rect.height > 0 {
            let ratio = rect.width / rect.height
            switch handle {
            case .topCenter, .bottomCenter: result.size.width = result.height * ratio
            default: result.size.height = result.width / ratio
            }
            // Keep the edge opposite the handle fixed.
            if [.topLeft, .middleLeft, .bottomLeft].contains(handle) { result.origin.x = rect.maxX - result.width }
            if [.bottomLeft, .bottomCenter, .bottomRight].contains(handle) { result.origin.y = rect.maxY - result.height }
            result = result.intersection(bounds)
        }
        return result
    }

    func lockSelection() {
        isSelectionLocked = true
        dragMode = .none
        // A picked window's rounded highlight morphs into the square selection with its handles.
        syncOverlay(animated: true)
        layoutChrome(redraw: !annotations.isEmpty)
        // Text mode recognizes the selection right away.
        if mode == .text { toolbarDidClickOCR() }
    }

    /// `rect` on the pixel grid of the frozen screen, so the size badge, the crop and the document agree
    /// (trackpads report fractional points).
    private func pixelAligned(_ rect: NSRect) -> NSRect {
        guard pixelScale > 0 else { return rect }
        func snap(_ value: CGFloat) -> CGFloat { (value * pixelScale).rounded() / pixelScale }
        return NSRect(x: snap(rect.minX), y: snap(rect.minY), width: snap(rect.width), height: snap(rect.height))
    }

    private func unlockSelection() {
        isSelectionLocked = false
        selectionRect = .zero
        selectedWindow = nil
        selectedAnnotationID = nil
        // The lock button is hidden until the next selection; a hidden lock must not square it.
        if lockAspect { setAspectLock(false) }
        closeSizeMenu()
        hoveredWindow = windowUnder(mouseLocation)
        layoutChrome()
    }

    // MARK: - Undo

    /// The smart highlighter, as in the editor: once the text under a new stroke is read, the stroke becomes a band over it.
    private func snapToText(_ item: AnnotationItem) {
        guard let image = screenCGImage else { return }
        snappingCount += 1
        SmartHighlighter.snap(item, in: image, logicalSize: bounds.size) { [weak self] snapped in
            guard let self else { return }
            self.snappingCount -= 1
            // Only the stroke as drawn: not once it's moved, restyled or undone.
            guard let snapped, let index = self.annotations.firstIndex(where: { $0.id == item.id }),
                  self.annotations[index].points == item.points, self.annotations[index].size == item.size else { return }
            self.annotations[index] = snapped
            self.needsDisplay = true
        }
    }

    func pushUndo() {
        undoStack.append(annotations)
        redoStack.removeAll()
    }

    /// Adds a finished annotation (a spoken label) as an undo step of its own. Text being typed keeps it: undoing the
    /// typing leaves the label, and undoing again removes it.
    func addAnnotation(_ item: AnnotationItem) {
        undoStack.append(textSnapshot ?? annotations)
        redoStack.removeAll()
        annotations.append(item)
        textSnapshot?.append(item)
        updateUndoState()
    }

    func updateUndoState() {
        toolbar.canUndo = !undoStack.isEmpty
        toolbar.canRedo = !redoStack.isEmpty
        needsDisplay = true
    }

    func undo() {
        // A drag records its own undo step on mouse-up, from the annotations it started with.
        guard !isDragging else { return }
        commitTextEditor()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(annotations)
        annotations = previous
        if selectedAnnotationIndex == nil { selectedAnnotationID = nil }
        updateUndoState()
    }

    func redo() {
        guard !isDragging else { return }
        commitTextEditor()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(annotations)
        annotations = next
        updateUndoState()
    }

    func deleteSelectedAnnotation() {
        guard !isDragging, let index = selectedAnnotationIndex else { return }
        pushUndo()
        annotations.remove(at: index)
        selectedAnnotationID = nil
        updateUndoState()
    }

    private func nudge(dx: CGFloat, dy: CGFloat) {
        if let index = selectedAnnotationIndex, toolbar.selectedTool == nil {
            pushUndo()
            annotations[index] = annotations[index].translated(x: dx, y: dy)
            updateUndoState()
        } else if isSelectionLocked && annotations.isEmpty {
            let old = selectionRect
            selectionRect.origin.x = max(0, min(selectionRect.minX + dx, bounds.width - selectionRect.width))
            selectionRect.origin.y = max(0, min(selectionRect.minY + dy, bounds.height - selectionRect.height))
            if selectionRect != old { selectedWindow = nil }
            layoutChrome(redraw: false)
        }
    }

    /// Shows the selected annotation's style so it can be changed.
    private func syncToolbarToSelection() {
        if toolbar.selectedTool == nil, let index = selectedAnnotationIndex {
            let item = annotations[index]
            toolbar.styleTool = item.tool
            toolbar.selectedColor = item.color
            toolbar.selectedSize = item.size
            toolbar.fill = item.fill
            toolbar.arrowStyle = item.arrowStyle
            toolbar.textStyle = item.textStyle
            toolbar.stepStyle = item.stepStyle
            toolbar.selectedMosaicShape = item.mosaicShape
            toolbar.spotlightShape = item.spotlightShape
            if item.tool == .mosaic || item.tool == .blur { toolbar.strength = item.strength }
        } else {
            toolbar.styleTool = toolbar.selectedTool
        }
        layoutChrome()
    }

    /// Compares annotations by content. Keys sorted: the encoder's key order can differ between two encodings.
    private static let comparisonEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()

    func restyleSelection(_ change: (inout AnnotationItem) -> Void) {
        guard toolbar.selectedTool == nil, let index = selectedAnnotationIndex else { return }
        var item = annotations[index]
        change(&item)
        // An unchanged style (the color already chosen) adds no undo step.
        guard (try? Self.comparisonEncoder.encode(item)) != (try? Self.comparisonEncoder.encode(annotations[index])) else { return }
        pushUndo()
        annotations[index] = item
        updateUndoState()
    }

    // MARK: - Inline text

    /// `width`: a box the text wraps in. `fromTop`: `point` is the box's top-left corner, not the middle of the first line.
    private func beginTextEditing(at point: NSPoint, existing index: Int? = nil, width: CGFloat? = nil, fromTop: Bool = false) {
        commitTextEditor()
        var color = toolbar.selectedColor, size = toolbar.selectedSize, style = toolbar.textStyle, wrapWidth = width
        var text = ""
        var left = point.x
        let top: CGFloat
        textSnapshot = annotations
        if let index {
            let item = annotations[index]
            color = item.color; size = item.size; style = item.textStyle; wrapWidth = item.textWidth; text = item.text
            left = item.startPoint.x
            top = item.startPoint.y + item.textSize.height
            editingTextIndex = index
            editingTextID = item.id
            annotations.remove(at: index)
            toolbar.selectedColor = color; toolbar.selectedSize = size; toolbar.textStyle = style
        } else if fromTop {
            top = point.y
            editingTextIndex = nil
            editingTextID = nil
        } else {
            let font = AnnotationItem(tool: .text, color: color, size: size, textStyle: style).textFont
            top = min(selectionRect.maxY, point.y + (font.ascender - font.descender) / 2 + (style.hasLabel ? 4 : 0))
            editingTextIndex = nil
            editingTextID = nil
        }
        let editor = OverlayTextEditor(origin: NSPoint(x: left, y: top - 24), top: top, color: color, size: size, textStyle: style, wrapWidth: wrapWidth)
        editor.string = text
        editor.fitToText()
        editor.onFinish = { [weak self] in self?.commitTextEditor() }
        editor.onResize = { [weak self] in self?.needsDisplay = true }
        addSubview(editor)
        textEditor = editor
        window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        layoutChrome()
    }

    func commitTextEditor() {
        guard let editor = textEditor else { return }
        textEditor = nil
        let snapshot = textSnapshot ?? annotations
        let text = editor.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            var item = AnnotationItem(tool: .text, color: editor.annotationColor, size: editor.size, text: text, textStyle: editor.textStyle,
                                      textWidth: editor.wrapWidth)
            if let id = editingTextID { item.id = id }
            item.startPoint = NSPoint(x: editor.frame.minX, y: editor.anchorTop - item.textSize.height)
            undoStack.append(snapshot)
            redoStack.removeAll()
            if let index = editingTextIndex { annotations.insert(item, at: min(index, annotations.count)) } else { annotations.append(item) }
            selectedAnnotationID = item.id
        } else if editingTextIndex != nil {
            // Clearing an existing label deletes it.
            undoStack.append(snapshot)
            redoStack.removeAll()
        }
        editingTextIndex = nil
        editingTextID = nil
        textSnapshot = nil
        editor.removeFromSuperview()
        window?.makeFirstResponder(self)
        updateUndoState()
        layoutChrome()
    }

    // MARK: - Color

    private func copyColor(at point: NSPoint, finish: Bool) {
        if deferUntilScreenImage({ [weak self] in self?.copyColor(at: point, finish: finish) }) { return }
        guard let rgb = sampledColor(at: point) else { return }
        let text = OverlayColorText.string(rgb, format: colorFormat)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        settings.rememberColor(OverlayColorText.string(rgb, format: 0))
        if finish {
            delegate?.canvasDidCancel()
            Toast.show(L("Copied %@", text), symbol: "eyedropper")
            return
        }
        copiedText = text
        copiedTimer?.invalidate()
        copiedTimer = Timer.scheduledTimer(withTimeInterval: 1.4, repeats: false) { [weak self] _ in
            self?.copiedText = nil
            self?.syncOverlay(animated: false)
        }
        syncOverlay(animated: false)
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if delayMenu != nil, event.keyCode == 53 { closeDelayMenu(); return }
        if sizeMenu != nil, event.keyCode == 53 { closeSizeMenu(); return }
        if textEditor != nil {
            // The editor owns typing; stray keys never reach tools.
            if event.keyCode == 53 { commitTextEditor() }
            return
        }
        if let embedded, embedded.handleKey(event) { return }

        switch event.keyCode {
        case 53: // Escape
            delegate?.canvasDidCancel()
            return
        case 36, 76: // Return / Enter
            finishesWithoutBeautify = flags.contains(.shift)
            handleReturn()
            return
        case 48: // Tab
            if !isSelectionLocked { cycleMode(backwards: flags.contains(.shift)) }
            return
        case 51, 117: // Delete
            if isSelectionLocked { deleteSelectedAnnotation() }
            return
        case 49: // Space
            if case .creatingSelection = dragMode { spaceHeld = true }
            return
        case 123, 124, 125, 126: // Arrows
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            let delta: [UInt16: (CGFloat, CGFloat)] = [123: (-step, 0), 124: (step, 0), 125: (0, -step), 126: (0, step)]
            if let move = delta[event.keyCode] { nudge(dx: move.0, dy: move.1) }
            return
        default: break
        }

        if flags.contains(.command), handleCommandKey(event) { return }

        guard flags.intersection([.command, .control, .option]).isEmpty, let chars = Self.shortcutLetter(of: event) else {
            super.keyDown(with: event)
            return
        }
        if chars == "c", !isSelectionLocked, showsLoupe || mode == .colorPicker {
            copyColor(at: mouseLocation, finish: mode == .colorPicker)
            return
        }
        // [ and ], as in the editor: the size, or how strongly a blur or a mosaic box hides.
        if isSelectionLocked, mode != .scrolling, mode != .text, !isDragging, chars == "[" || chars == "]" {
            stepStyle(up: chars == "]")
            return
        }
        // 1 to 7, as in the editor: the palette's colors.
        if isSelectionLocked, mode != .scrolling, mode != .text, !isDragging, let digit = Int(chars), (1...Theme.palette.count).contains(digit) {
            chooseColor(at: digit - 1)
            return
        }
        // Bare tool keys act only on a locked selection and never during a drag.
        if isSelectionLocked, mode != .scrolling, mode != .text, !isDragging,
           let tool = AnnotationTool.allCases.first(where: { $0.shortcut == chars }) {
            toolbar.selectTool(tool)
            updateCursorForLockedSelection(at: mouseLocation)
            return
        }
        super.keyDown(with: event)
    }

    /// [ and ]: the next size or strength down or up, for the selection or what's drawn next, as the style bar shows it.
    /// A brushed mosaic steps its size; what has neither (a spotlight, or no tool) beeps.
    private func stepStyle(up: Bool) {
        let step = up ? 1 : -1
        // From the selection's own style: an undo can leave the bar showing another.
        let item = toolbar.selectedTool == nil ? selectedAnnotationIndex.map { annotations[$0] } : nil
        if toolbar.offersSizes {
            guard let next = StrokeSize(rawValue: (item?.size ?? toolbar.selectedSize).rawValue + step) else { NSSound.beep(); return }
            toolbar.selectedSize = next
            toolbarDidSelectSize(next)
            announce(next.title)
        } else if toolbar.offersStrength {
            guard let next = RedactionStrength(rawValue: (item?.strength ?? toolbar.strength).rawValue + step) else { NSSound.beep(); return }
            toolbar.select(.strength(next))
            announce(next.title)
        } else {
            NSSound.beep()
        }
    }

    /// 1 to 7: the palette's colors, for the selection or what's drawn next. A tool without a color beeps.
    private func chooseColor(at index: Int) {
        guard toolbar.styleTool?.supportsColorSelection ?? true else { NSSound.beep(); return }
        let entry = Theme.palette[index]
        toolbar.selectedColor = entry.color
        toolbarDidSelectColor(entry.color)
        announce(entry.name)
    }

    /// ⌘D, as in the editor: a copy of the selected annotation 16 pt below and to the right (above and to the left at
    /// the selection's edge), above it and selected, in one undo step. A counter's copy keeps its number, as with ⌥-drag.
    private func duplicateSelectedAnnotation() {
        guard !isDragging, let index = selectedAnnotationIndex else { NSSound.beep(); return }
        let original = annotations[index]
        var copy = original.translated(x: 16, y: -16)
        if !selectionRect.contains(copy.hitBounds) { copy = original.translated(x: -16, y: 16) }
        copy.id = UUID()
        pushUndo()
        annotations.insert(copy, at: index + 1)
        selectedAnnotationID = copy.id
        updateUndoState()
        announce(L("Duplicate"))
    }

    #if DEBUG
    private(set) var lastAnnouncementForTesting: String?
    #endif

    /// Says what a key changed to VoiceOver users; everyone else sees it on the style bar.
    private func announce(_ text: String) {
        #if DEBUG
        lastAnnouncementForTesting = text
        #endif
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Command shortcuts are handled before any menu can claim them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, window?.firstResponder === self, event.modifierFlags.contains(.command), handleCommandKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    private func handleCommandKey(_ event: NSEvent) -> Bool {
        guard textEditor == nil, !event.modifierFlags.contains(.control), !event.modifierFlags.contains(.option) else { return false }
        switch Self.shortcutLetter(of: event) ?? "" {
        case "z":
            if event.modifierFlags.contains(.shift) { redo() } else { undo() }
        case "s" where isSelectionLocked:
            toolbarDidClickSave()
        case "c" where isSelectionLocked:
            toolbarDidClickDone()
        case "d" where isSelectionLocked && !event.modifierFlags.contains(.shift):
            duplicateSelectedAnnotation()
        default:
            return false
        }
        return true
    }

    /// The letter a key stands for in shortcuts, lowercased. A non-Latin layout (Cyrillic, Greek, Hebrew…) types other
    /// letters: then the key's place on a US keyboard decides, so R still draws rectangles and ⌘Z still undoes.
    static func shortcutLetter(of event: NSEvent) -> String? {
        if let chars = event.charactersIgnoringModifiers?.lowercased(), chars.unicodeScalars.count == 1,
           chars.unicodeScalars.allSatisfy(\.isASCII) {
            return chars
        }
        return usLetters[event.keyCode]
    }

    /// Key codes of the letter keys (kVK_ANSI_A…).
    private static let usLetters: [UInt16: String] = [
        0: "a", 11: "b", 8: "c", 2: "d", 14: "e", 3: "f", 5: "g", 4: "h", 34: "i", 38: "j", 40: "k", 37: "l", 46: "m",
        45: "n", 31: "o", 35: "p", 12: "q", 15: "r", 1: "s", 17: "t", 32: "u", 9: "v", 13: "w", 7: "x", 16: "y", 6: "z"
    ]

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceHeld = false; return }
        super.keyUp(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        embedded?.flagsChanged(event)
        // A tap on Shift (outside a drag) switches the color format in the loupe.
        if event.keyCode == 56 || event.keyCode == 60, event.modifierFlags.contains(.shift), !isDragging, !isSelectionLocked, showsLoupe {
            colorFormat = (colorFormat + 1) % OverlayColorText.formatCount
            settings.colorFormat = colorFormat
            syncOverlay(animated: false)
        }
        super.flagsChanged(with: event)
    }

    private func handleReturn() {
        if isSelectionLocked { toolbarDidClickDone(); return }
        switch mode {
        case .fullscreen where embedded != nil:
            embedded?.selectWholeDisplay()
        case .fullscreen:
            selectionRect = bounds
            isSelectionLocked = true
            toolbarDidClickDone()
        case .window:
            if let window = hoveredWindow ?? windowUnder(mouseLocation) { delegate?.canvasDidPickWindow(window) }
        case .colorPicker:
            copyColor(at: mouseLocation, finish: true)
        default:
            // Return captures what a click would select: the exact size under the pointer, or the window.
            if let placed = placedSelection {
                selectionRect = placed
                selectedWindow = nil
                isSelectionLocked = true
                toolbarDidClickDone()
                return
            }
            guard let window = hoveredWindow else { return }
            selectionRect = window.frame
            selectedWindow = window.windowID == 0 ? nil : window
            isSelectionLocked = true
            if mode == .text { toolbarDidClickOCR() } else { toolbarDidClickDone() }
        }
    }

    // MARK: - Rendering

    func renderSelectedImage() -> NSImage? {
        try? makeDocument().renderedImage()
    }

    /// What the delegate is handed. Only a crop: the delegate encodes it, off the main thread when large.
    private func finishedSelection() -> CaptureSelection? {
        do {
            let selection = try makeSelection()
            rememberArea()
            return selection
        } catch {
            // The overlay stays open so the selection can be changed or the capture cancelled.
            NSSound.beep()
            return nil
        }
    }

    func makeSelection() throws -> CaptureSelection {
        commitTextEditor()
        let rect = (isSelectionLocked || isCreatingOrResizing ? selectionRect : activeDisplayRect).intersection(bounds)
        return try selection(for: rect, window: selectedWindow, annotations: annotations)
    }

    /// The finished capture, encoded on the calling thread.
    func makeDocument() throws -> CaptureDocument {
        try makeSelection().document()
    }

    /// The frozen pixels under `rect`, without annotations (window capture fallback).
    func selection(for rect: NSRect, window: DetectedWindow?) throws -> CaptureSelection {
        try selection(for: rect.intersection(bounds), window: window, annotations: [])
    }

    func document(for rect: NSRect, window: DetectedWindow?) throws -> CaptureDocument {
        try selection(for: rect, window: window).document()
    }

    var frozenCGImage: CGImage? {
        var imageRect = bounds
        return screenCGImage ?? screenImage.cgImage(forProposedRect: &imageRect, context: nil, hints: nil)
    }

    /// The whole pixels of `cg` under `rect`, and the area they cover in canvas points.
    /// The tolerance keeps a rectangle already on the pixel grid from growing by a pixel.
    private func pixelArea(of rect: NSRect, in cg: CGImage) -> (pixels: CGRect, area: NSRect)? {
        guard rect.width >= 2, rect.height >= 2 else { return nil }
        let sx = CGFloat(cg.width) / bounds.width
        let sy = CGFloat(cg.height) / bounds.height
        let x0 = floor(rect.minX * sx + 0.01), x1 = ceil(rect.maxX * sx - 0.01)
        let y0 = floor((bounds.height - rect.maxY) * sy + 0.01), y1 = ceil((bounds.height - rect.minY) * sy - 0.01)
        let pixels = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard !pixels.isNull, pixels.width >= 2, pixels.height >= 2 else { return nil }
        let area = NSRect(x: pixels.minX / sx, y: bounds.height - pixels.maxY / sy, width: pixels.width / sx, height: pixels.height / sy)
        return (pixels, area)
    }

    /// The frozen pixels of the selection, without annotations or the pointer, and the area they cover:
    /// the first frame of a scrolling capture.
    func selectedPixels() -> (image: CGImage, area: NSRect)? {
        guard let cg = frozenCGImage, let (pixels, area) = pixelArea(of: selectionRect.intersection(bounds), in: cg),
              let image = cg.cropping(to: pixels) else { return nil }
        return (image, area)
    }

    private func selection(for rect: NSRect, window: DetectedWindow?, annotations: [AnnotationItem]) throws -> CaptureSelection {
        // A crop shares the frozen pixels; nothing is copied until the document is encoded.
        // `area` matches the cropped pixels exactly, so the document keeps the screen's pixel scale.
        guard let cg = frozenCGImage, let (pixels, area) = pixelArea(of: rect, in: cg), area.width >= 2, area.height >= 2,
              let image = cg.cropping(to: pixels) else { throw CaptureError.imageUnavailable }
        var cursor: CursorSnapshot?
        if settings.showCursor, let snapshot = cursorSnapshot, snapshot.frame.intersects(area) {
            cursor = CursorSnapshot(image: snapshot.image, frame: snapshot.frame.offsetBy(dx: -area.minX, dy: -area.minY))
        }
        let source = window ?? detectedWindows.first { $0.windowID != 0 && $0.frame.contains(NSPoint(x: area.midX, y: area.midY)) }
        let isFullScreen = abs(area.width - bounds.width) < 0.5 && abs(area.height - bounds.height) < 0.5 && window == nil
        let kind: CaptureKind = isFullScreen ? .fullscreen : (window != nil ? .window : .area)
        var title = L("Screenshot")
        if let window, !window.title.isEmpty { title = window.title }
        else if isFullScreen { title = L("Full Screen") }
        let app = source.map(\.ownerName).flatMap { $0.isEmpty ? nil : $0 }
        var selection = CaptureSelection(image: image, logicalSize: area.size, annotations: annotations.map { $0.translated(x: -area.minX, y: -area.minY) },
                                         title: title, kind: kind, sourceApp: isFullScreen ? nil : app, cursor: cursor)
        if let window, abs(area.width - window.frame.width) < 1, abs(area.height - window.frame.height) < 1 { selection.windowID = window.windowID }
        return selection
    }

    /// Draws the remembered pointer into the cropped capture. Draws into its own context, so it may run in the background.
    static func composite(_ image: CGImage, cursor: CursorSnapshot, in rect: NSRect) -> CGImage? {
        let scale = CGFloat(image.width) / max(1, rect.width)
        guard let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        cursor.image.draw(in: NSRect(x: (cursor.frame.minX - rect.minX) * scale, y: (cursor.frame.minY - rect.minY) * scale,
                                     width: cursor.frame.width * scale, height: cursor.frame.height * scale))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    var selectionInScreen: NSRect {
        window.map { $0.convertToScreen(selectionRect) } ?? selectionRect
    }

    // MARK: - OverlayToolbarDelegate

    func toolbarDidSelectTool(_ tool: AnnotationTool?) {
        freezeIfLive(for: tool)
        commitTextEditor()
        if tool != nil { selectedAnnotationID = nil }
        // The blur and the mosaic start at the strength last chosen for them, here or in the editor.
        if let tool, tool == .mosaic || tool == .blur { toolbar.strength = settings.annotationToolStyles[tool.rawValue]?.strength ?? .medium }
        window?.makeFirstResponder(self)
        layoutChrome()
        updateCursorForLockedSelection(at: mouseLocation)
    }

    func toolbarDidSelectSize(_ size: StrokeSize) {
        textEditor?.size = size
        // A band snapped to text takes the size's width again.
        restyleSelection { item in if item.size != size { item.size = size; item.highlightHeight = nil } }
        window?.makeFirstResponder(textEditor ?? self)
        needsDisplay = true
    }

    func toolbarDidSelectColor(_ color: NSColor) {
        textEditor?.annotationColor = color
        restyleSelection { item in if item.tool.supportsColorSelection { item.color = color } }
        window?.makeFirstResponder(textEditor ?? self)
        needsDisplay = true
    }

    func toolbarDidChangeOption(_ option: OverlayToolbarView.Option) {
        switch option {
        case .fill(let fill): restyleSelection { item in if item.tool.supportsFill { item.fill = fill } }
        case .arrow(let style): restyleSelection { item in if item.tool == .arrow { item.arrowStyle = style } }
        case .text(let style):
            textEditor?.textStyle = style
            restyleSelection { item in if item.tool == .text { item.textStyle = style } }
        case .step(let style): restyleSelection { item in if item.tool == .step { item.stepStyle = style } }
        case .spotlight(let shape): restyleSelection { item in if item.tool == .spotlight { item.spotlightShape = shape } }
        case .snapToText:
            settings.highlighterSnapsToText = toolbar.snapsToText
            layoutChrome()
        // The size buttons come and go with the shape.
        case .mosaic: layoutChrome()
        case .strength(let strength):
            restyleSelection { item in if item.tool == .mosaic || item.tool == .blur { item.strength = strength } }
            if let tool = toolbar.styleTool, tool == .mosaic || tool == .blur {
                var styles = settings.annotationToolStyles
                styles[tool.rawValue, default: AnnotationToolStyle()].strength = strength
                settings.annotationToolStyles = styles
            }
        }
        window?.makeFirstResponder(textEditor ?? self)
        needsDisplay = true
    }

    func toolbarDidClickUndo() { undo() }
    func toolbarDidClickRedo() { redo() }
    func toolbarDidClickSpokenLabels() { spokenLabels?.toggle() }

    func toolbarDidHover(_ rect: NSRect?, title: String, shortcut: String?) {
        guard let rect, !toolbar.isHidden else { tooltip.isHidden = true; return }
        tooltip.show(title, key: shortcut)
        let main = toolbar.mainBar.frame.offsetBy(dx: toolbar.frame.minX, dy: toolbar.frame.minY)
        let x = max(4, min(toolbar.frame.minX + rect.minX, bounds.maxX - tooltip.frame.width - 4))
        var y = toolbar.styleBarAbove ? main.minY - 10 - tooltip.frame.height : main.maxY + 10
        if y < 4 || y + tooltip.frame.height > bounds.maxY - 4 { y = toolbar.styleBarAbove ? main.maxY + 10 : main.minY - 10 - tooltip.frame.height }
        tooltip.setFrameOrigin(NSPoint(x: x, y: y))
    }

    func toolbarDidClickOCR() {
        if deferUntilScreenImage({ [weak self] in self?.toolbarDidClickOCR() }) { return }
        if spokenLabels?.deferUntilLabelsLand({ [weak self] in self?.toolbarDidClickOCR() }) == true { return }
        guard let selection = finishedSelection() else { return }
        delegate?.canvasDidRequestOCR(selection)
    }

    func toolbarDidClickPin() {
        if deferUntilScreenImage({ [weak self] in self?.toolbarDidClickPin() }) { return }
        if spokenLabels?.deferUntilLabelsLand({ [weak self] in self?.toolbarDidClickPin() }) == true { return }
        guard let selection = finishedSelection() else { return }
        delegate?.canvasDidRequestPin(selection, selectionRectInScreen: selectionInScreen)
    }

    func toolbarDidClickBeautify() {
        if deferUntilScreenImage({ [weak self] in self?.toolbarDidClickBeautify() }) { return }
        if spokenLabels?.deferUntilLabelsLand({ [weak self] in self?.toolbarDidClickBeautify() }) == true { return }
        guard let selection = finishedSelection() else { return }
        delegate?.canvasDidRequestBeautify(selection)
    }

    func toolbarDidClickSave() {
        if deferUntilScreenImage({ [weak self] in self?.toolbarDidClickSave() }) { return }
        if spokenLabels?.deferUntilLabelsLand({ [weak self] in self?.toolbarDidClickSave() }) == true { return }
        guard let selection = finishedSelection() else { return }
        delegate?.canvasDidRequestSave(selection)
    }

    func toolbarDidClickCancel() {
        commitTextEditor()
        delegate?.canvasDidCancel()
    }

    func toolbarDidClickDone() {
        // A click on Done: ⇧ then leaves out the automatic Beautify. Not ⇧ at a release that captures, which locks the ratio.
        if let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type), event.window === window, !toolbar.isHidden,
           toolbar.frame.contains(convert(event.locationInWindow, from: nil)) {
            finishesWithoutBeautify = event.modifierFlags.contains(.shift)
        }
        if deferUntilScreenImage({ [weak self] in self?.toolbarDidClickDone() }) { return }
        if spokenLabels?.deferUntilLabelsLand({ [weak self] in self?.toolbarDidClickDone() }) == true { return }
        if mode == .scrolling {
            // The scrolling capture stitches raw frames: the first one needs no document and no pointer.
            guard let first = selectedPixels() else { NSSound.beep(); return }
            rememberArea()
            delegate?.canvasDidRequestScrollingCapture(region: first.area, firstFrame: first.image)
            return
        }
        guard var selection = finishedSelection() else { return }
        selection.skipsAutoBeautify = finishesWithoutBeautify
        delegate?.canvasDidFinish(selection, selectionRectInScreen: selectionInScreen)
    }
}
