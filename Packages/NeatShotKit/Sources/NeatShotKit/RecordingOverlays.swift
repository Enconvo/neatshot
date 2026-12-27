import Cocoa
import AVFoundation
import Carbon

// The windows on screen around a screen recording: the selection overlay with its setup bar, the dashed frame,
// click rings, the keystroke display and the camera bubble.

// MARK: - Selection overlay

/// The live (not frozen) screen dimmed around what is recorded: the window under the pointer (click it), an area
/// (drag), or the whole display (F). The setup bar sits at the bottom; Start Recording on the selection.
final class RecordingSelectionView: NSView {
    let screenFrame: NSRect
    let displayID: CGDirectDisplayID
    let backingScale: CGFloat
    let modeBar = OverlayModeBar()
    let setupBar: RecordingSetupBar
    let frameView = RecordingSelectionFrame()
    let startBadge = RecordingStartBadge()
    private let sizeChip = RecordingSizeChip()
    /// A line under Start Recording for a moment: what came of Resize Window.
    private let noteChip = RecordingSizeChip()
    private var noteWork: DispatchWorkItem?
    /// The screen without the menu bar and the Dock (global coordinates): what Resize Window keeps a window within.
    var visibleFrame: NSRect
    private var windows: [DetectedWindow]
    private(set) var selection: NSRect? { didSet { selectionChanged() } }
    private(set) var selectedWindow: DetectedWindow?
    private var hovered: DetectedWindow?

    var onStart: ((RecordingTarget) -> Void)?
    var onCancel: (() -> Void)?
    var onSwitchMode: ((CaptureMode) -> Void)?
    var onRecordSteps: (() -> Void)?
    /// Resize Window was chosen without the permission it needs.
    var onAllowResizing: (() -> Void)?
    /// The selection changed (made, dragged, a window picked, cleared).
    var onSelectionChange: (() -> Void)?

    private enum Handle: CaseIterable { case bottomLeft, bottom, bottomRight, right, topRight, top, topLeft, left }
    private enum Drag { case create(NSPoint), move(NSPoint, NSRect), resize(Handle, NSRect) }
    private var drag: Drag?
    private var mouseDownPoint: NSPoint?
    private var isDragging = false
    /// A drag from the press made a real area, not a wobbly click.
    private var createdArea = false
    /// The selection is the last recording's, not one the user made: a click on a window outside it still picks it.
    private(set) var isRestored = false
    private var animatedIn = false
    static let minimumSide: CGFloat = 16

    init(frame: NSRect, screenFrame: NSRect, displayID: CGDirectDisplayID, backingScale: CGFloat, windows: [DetectedWindow],
         options: RecordingOptions, keystrokesAllowed: Bool) {
        self.screenFrame = screenFrame
        self.displayID = displayID
        self.backingScale = backingScale
        self.windows = windows
        visibleFrame = NSScreen.screens.first { $0.frame == screenFrame }?.visibleFrame ?? screenFrame
        setupBar = RecordingSetupBar(options: options, keystrokesAllowed: keystrokesAllowed)
        super.init(frame: frame)
        wantsLayer = true
        setOverlayIdentifier("rec.overlay")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Select the area to record"))
        frameView.frame = bounds
        frameView.autoresizingMask = [.width, .height]
        addSubview(frameView)
        startBadge.button.target = self
        startBadge.button.action = #selector(startFromBadge)
        startBadge.isHidden = true
        startBadge.sizeButton.target = self
        startBadge.sizeButton.action = #selector(showWindowSizes)
        addSubview(startBadge)
        sizeChip.isHidden = true
        addSubview(sizeChip)
        noteChip.isHidden = true
        addSubview(noteChip)
        modeBar.isRecordingScreen = true
        modeBar.onSelectMode = { [weak self] mode in self?.onSwitchMode?(mode) }
        modeBar.onRecord = { [weak self] in self?.onRecordSteps?() }
        // Record Screen again records: what's selected, or the whole screen when nothing is.
        modeBar.onRecordScreen = { [weak self] in self?.startFromModeBar() }
        modeBar.onExit = { [weak self] in self?.onCancel?() }
        addSubview(modeBar)
        setupBar.onStart = { [weak self] in self?.start() }
        setupBar.onCancel = { [weak self] in self?.onCancel?() }
        setupBar.onChooseTarget = { [weak self] target in self?.choose(target) }
        addSubview(setupBar)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        selectionChanged()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !animatedIn else { return }
        animatedIn = true
        setupBar.animateIn()
    }

    // MARK: Selection

    /// Selects a rectangle in view coordinates (also used by checks): a window, or an area.
    func select(_ rect: NSRect, window: DetectedWindow? = nil) {
        let clipped = rect.integral.intersection(bounds)
        guard !clipped.isNull, clipped.width >= Self.minimumSide, clipped.height >= Self.minimumSide else { return }
        isRestored = false
        selectedWindow = window
        setupBar.target = window == nil ? .area : .window
        selection = clipped
    }

    /// The setup bar's target: the whole display, a window or an area.
    var targetKind: RecordingSetupBar.Target { setupBar.target }

    func choose(_ target: RecordingSetupBar.Target) {
        hovered = nil
        isRestored = false
        let previous = selection
        selectedWindow = nil
        setupBar.target = target
        switch target {
        case .fullScreen: selection = bounds
        case .window: selection = nil
        // A window or area already picked stays, to adjust as an area; from the whole display, drag one.
        case .area: selection = previous == bounds ? nil : previous
        }
    }

    func selectFullScreen() { choose(.fullScreen) }

    /// Chooses what the last recording recorded, when it is here: the display, the window while it is on screen, the
    /// area on its display. Return then starts recording it again; a click on a window outside it picks that window.
    func restore(_ last: RecordingLastSource?) {
        guard let last else { return }
        defer { isRestored = selection != nil }
        switch last.kind {
        case .fullScreen:
            choose(.fullScreen)
        case .window:
            guard let id = last.windowID, let window = windows.first(where: { $0.windowID == id }) else { return }
            select(window.frame, window: window)
        case .area:
            guard let rect = last.rect?.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY), bounds.contains(rect) else { return choose(.area) }
            select(rect)
        }
    }

    /// What is chosen, to choose it again next time.
    var chosenSource: RecordingLastSource? {
        guard let target else { return nil }
        switch targetKind {
        case .fullScreen: return RecordingLastSource(kind: .fullScreen)
        case .window where target.windowID != nil: return RecordingLastSource(kind: .window, windowID: target.windowID)
        default: return RecordingLastSource(kind: .area, rect: target.rect)
        }
    }

    private var isCreating: Bool {
        if case .create? = drag { return isDragging }
        return false
    }

    private func selectionChanged() {
        setupBar.canStart = selection != nil
        setupBar.selectionPixelSize = selection.map { RecordingGeometry.pixelSize(points: $0.size, scale: backingScale, codec: setupBar.options.codec) }
        layoutChrome()
        updateFrame()
        setAccessibilityValue(selection.map { L("Selected %@", pixelText(for: $0)) })
        onSelectionChange?()
    }

    /// The ring, the Start Recording pill and the size chip follow the selection; a click or a target morphs.
    private func updateFrame() {
        let shape: RecordingSelectionFrame.Shape?
        if let selection {
            shape = .init(rect: selection, radius: selectedWindow == nil ? 0 : 12, handles: targetKind != .fullScreen && !isCreating)
        } else if targetKind == .window, let hovered {
            shape = .init(rect: hovered.frame, radius: 12, handles: false)
        } else {
            shape = nil
        }
        frameView.set(shape, animated: drag == nil)
        // Over what was restored, the window a click picks instead.
        frameView.hover = selection != nil && isRestored ? hovered?.frame : nil
        updateStartBadge()
        if let selection, isDragging {
            sizeChip.text = pixelText(for: selection)
            var origin = NSPoint(x: selection.minX, y: selection.maxY + 8)
            if origin.y + sizeChip.frame.height > bounds.maxY - 4 { origin = NSPoint(x: selection.minX + 8, y: selection.maxY - 8 - sizeChip.frame.height) }
            sizeChip.setFrameOrigin(origin)
            sizeChip.isHidden = false
        } else {
            sizeChip.isHidden = true
        }
    }

    private func updateStartBadge() {
        guard let selection, !isDragging else { startBadge.isHidden = true; return }
        let wasHidden = startBadge.isHidden, oldFrame = startBadge.frame
        startBadge.update(detail: detailText(for: selection), offersSizes: !windowSizes.isEmpty)
        let size = startBadge.frame.size, content = startBadge.contentSize, margin = RecordingStartBadge.margin
        var origin = NSPoint(x: round(selection.midX - size.width / 2), y: round(selection.midY - size.height / 2))
        if selection.width < content.width + 24 || selection.height < content.height + 24 {
            // Too small to hold it: under the selection, or over it when the screen ends there.
            origin.y = selection.minY - 10 - size.height + margin
            if origin.y + margin < bounds.minY + RecordingBarStyle.barHeight + 40 { origin.y = selection.maxY + 10 - margin }
        }
        origin.x = max(bounds.minX - margin + 8, min(origin.x, bounds.maxX - size.width + margin - 8))
        origin.y = max(bounds.minY - margin + 8, min(origin.y, bounds.maxY - size.height + margin - 8))
        startBadge.setFrameOrigin(origin)
        startBadge.isHidden = false
        if wasHidden || (drag == nil && startBadge.frame != oldFrame) { startBadge.animateIn() }
    }

    /// "Terminal · 1040 × 720": the window's app, or the display, and the size in pixels.
    private func detailText(for rect: NSRect) -> String {
        let name: String?
        if let window = selectedWindow { name = window.ownerName.isEmpty ? window.title : window.ownerName } else if rect == bounds { name = L("Display") } else { name = nil }
        return [name, pixelText(for: rect)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func pixelText(for rect: NSRect) -> String {
        Format.pixels(Int((rect.width * backingScale).rounded()), Int((rect.height * backingScale).rounded()))
    }

    // MARK: Resize Window

    /// The sizes the picked window can be given on this screen; none for an area or the display.
    var windowSizes: [CGSize] {
        guard selectedWindow != nil, targetKind == .window else { return [] }
        return RecordingWindowSize.presets.filter { $0.width <= visibleFrame.width && $0.height <= visibleFrame.height }
    }

    @objc func showWindowSizes() {
        setupBar.toggle(.windowSize, makeWindowSizeMenu(), under: startBadge.convert(startBadge.sizeButton.frame, to: self))
    }

    /// Resize Window: the sizes, the window's own checked.
    func makeWindowSizeMenu() -> RecordingChoiceMenu? {
        guard let window = selectedWindow, !windowSizes.isEmpty else { return nil }
        let rows = windowSizes.map { size in
            RecordingChoiceMenu.Row(title: Format.pixels(Int(size.width), Int(size.height)), isChecked: RecordingWindowSize.matches(window.frame, size),
                                    identifier: "rec.menu.windowSize.\(Int(size.width))x\(Int(size.height))") { [weak self] in
                self?.setupBar.closeMenu()
                self?.resizeWindow(to: size)
            }
        }
        return RecordingChoiceMenu(header: L("Resize Window"), rows: rows, identifier: "rec.menu.windowSize", minWidth: 170)
    }

    /// Gives the picked window `size`, kept on the screen, and picks it again where it is now.
    func resizeWindow(to size: CGSize) {
        guard let window = selectedWindow else { return }
        guard RecordingWindowSize.isAllowed() else { onAllowResizing?(); return }
        switch RecordingWindowSize.resize(window.windowID, size, visibleFrame) {
        case .success(let global):
            let frame = global.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY).integral.intersection(bounds)
            guard !frame.isNull else { return }
            let resized = DetectedWindow(windowID: window.windowID, ownerName: window.ownerName, title: window.title, frame: frame)
            if let index = windows.firstIndex(where: { $0.windowID == window.windowID }) { windows[index] = resized }
            select(frame, window: resized)
            if !RecordingWindowSize.matches(global, size) {
                showNote(L("Resized to %@, the closest size this window takes", Format.pixels(Int(global.width.rounded()), Int(global.height.rounded()))))
            }
        case .failure(.notAllowed):
            onAllowResizing?()
        case .failure(.fixedSize):
            showNote(L("This window can't be resized"))
        case .failure(.tooLarge):
            showNote(L("The window doesn't fit on this screen at %@", Format.pixels(Int(size.width), Int(size.height))))
        case .failure(.notFound):
            showNote(L("The window couldn't be resized"))
        }
    }

    /// `text` under Start Recording for a few seconds, and read out.
    private func showNote(_ text: String) {
        noteWork?.cancel()
        noteChip.text = text
        let anchor = startBadge.isHidden ? (selection ?? bounds) : startBadge.frame.insetBy(dx: RecordingStartBadge.margin, dy: RecordingStartBadge.margin)
        var origin = NSPoint(x: round(anchor.midX - noteChip.frame.width / 2), y: anchor.minY - 8 - noteChip.frame.height)
        origin.x = max(bounds.minX + 8, min(origin.x, bounds.maxX - noteChip.frame.width - 8))
        origin.y = max(bounds.minY + 8, origin.y)
        noteChip.setFrameOrigin(origin)
        noteChip.isHidden = false
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        let work = DispatchWorkItem { [weak self] in self?.noteChip.isHidden = true }
        noteWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    #if DEBUG
    var noteForTesting: String? { noteChip.isHidden ? nil : noteChip.text }
    #endif

    /// The selection as a recording target, in global coordinates.
    var target: RecordingTarget? {
        guard let selection else { return nil }
        let global = selection.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY)
        let title: String
        if let window = selectedWindow {
            title = window.title.isEmpty ? window.ownerName : window.title
        } else if selection == bounds {
            title = L("Full Screen")
        } else {
            // The feature's name: "Screen Recording" alone is the permission's ("画面収録とシステムオーディオ録音" in ja).
            title = L("Screen recording")
        }
        return RecordingTarget(displayID: displayID, rect: global, windowID: selectedWindow.map(\.windowID), title: title,
                               sourceApp: selectedWindow.flatMap { $0.ownerName.isEmpty ? nil : $0.ownerName })
    }

    func start() {
        guard let target else { NSSound.beep(); return }
        setupBar.closeMenu()
        onStart?(target)
    }

    @objc private func startFromBadge() { start() }

    /// Record Screen in the mode bar, already on: starts like Enter, with the whole screen when nothing is selected.
    func startFromModeBar() {
        if selection == nil { choose(.fullScreen) }
        start()
    }

    private func window(at point: NSPoint) -> DetectedWindow? { windows.first { $0.frame.contains(point) } }

    /// The window a click at `point` picks: in pick mode, or over what was restored where a press doesn't move or
    /// resize it (anywhere over the display).
    private func pickableWindow(at point: NSPoint) -> DetectedWindow? {
        if selection == nil { return targetKind == .window ? window(at: point) : nil }
        guard isRestored else { return nil }
        if targetKind != .fullScreen, let selection, selection.contains(point) || handle(at: point) != nil { return nil }
        return window(at: point)
    }

    // MARK: Layout

    /// The mode bar at the top and the setup bar at the bottom, both out of the way while a selection is dragged.
    func layoutChrome() {
        modeBar.isHidden = isDragging
        modeBar.setFrameOrigin(NSPoint(x: round(bounds.midX - modeBar.frame.width / 2), y: bounds.maxY - 14 - modeBar.frame.height))
        setupBar.isHidden = isDragging
        if isDragging { setupBar.closeMenu() }
        let size = setupBar.frame.size
        setupBar.setFrameOrigin(NSPoint(x: max(bounds.minX + 8, round(bounds.midX - size.width / 2)), y: bounds.minY + 24))
        setupBar.updateFocusRing()
    }

    override func layout() {
        super.layout()
        layoutChrome()
    }


    private func point(of handle: Handle, in rect: NSRect) -> NSPoint {
        RecordingSelectionFrame.handlePoints(rect)[Handle.allCases.firstIndex(of: handle) ?? 0]
    }

    private func handle(at point: NSPoint) -> Handle? {
        guard let selection, targetKind != .fullScreen else { return nil }
        return Handle.allCases.first { let p = self.point(of: $0, in: selection); return abs(p.x - point.x) <= 7 && abs(p.y - point.y) <= 7 }
    }

    private func resized(_ rect: NSRect, _ handle: Handle, to point: NSPoint) -> NSRect {
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        switch handle {
        case .bottomLeft: minX = point.x; minY = point.y
        case .bottom: minY = point.y
        case .bottomRight: maxX = point.x; minY = point.y
        case .right: maxX = point.x
        case .topRight: maxX = point.x; maxY = point.y
        case .top: maxY = point.y
        case .topLeft: minX = point.x; maxY = point.y
        case .left: minX = point.x
        }
        return NSRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
    }

    // MARK: Mouse and keys

    override func mouseMoved(with event: NSEvent) {
        guard selection == nil && targetKind == .window || isRestored else { return }
        let next = pickableWindow(at: convert(event.locationInWindow, from: nil))
        if next?.windowID != hovered?.windowID { hovered = next; updateFrame() }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let panel = setupBar.openPanel {
            if !panel.frame.contains(point) { setupBar.closeMenu() }
            return
        }
        mouseDownPoint = point
        isDragging = false
        createdArea = false
        if targetKind == .fullScreen {
            // The whole display is chosen: a drag picks an area instead, a click changes nothing (restored, it picks a window).
            drag = .create(point)
        } else if let selection, let handle = handle(at: point) {
            drag = .resize(handle, selection)
        } else if let selection, selection.contains(point) {
            drag = .move(point, selection)
        } else {
            drag = .create(point)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint, let drag else { return }
        var point = convert(event.locationInWindow, from: nil)
        point.x = max(bounds.minX, min(point.x, bounds.maxX)); point.y = max(bounds.minY, min(point.y, bounds.maxY))
        if !isDragging {
            guard hypot(point.x - start.x, point.y - start.y) > 3 else { return }
            isDragging = true
            hovered = nil
        }
        switch drag {
        case .create(let origin):
            let rect = NSRect(x: min(origin.x, point.x), y: min(origin.y, point.y), width: abs(point.x - origin.x), height: abs(point.y - origin.y)).integral
            // Only a real area (not a wobbly click) replaces what's chosen; a drag always picks an area.
            if !createdArea, rect.width < Self.minimumSide || rect.height < Self.minimumSide { return }
            createdArea = true
            isRestored = false
            selectedWindow = nil
            setupBar.target = .area
            selection = rect
        case .move(let origin, let rect):
            var moved = rect.offsetBy(dx: point.x - origin.x, dy: point.y - origin.y)
            moved.origin.x = max(bounds.minX, min(moved.minX, bounds.maxX - moved.width))
            moved.origin.y = max(bounds.minY, min(moved.minY, bounds.maxY - moved.height))
            isRestored = false
            selectedWindow = nil
            setupBar.target = .area
            selection = moved.integral
        case .resize(let handle, let rect):
            isRestored = false
            selectedWindow = nil
            setupBar.target = .area
            selection = resized(rect, handle, to: point).integral
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { drag = nil; mouseDownPoint = nil; isDragging = false; createdArea = false; selectionChanged() }
        let point = convert(event.locationInWindow, from: nil)
        if case .create(let origin)? = drag, !createdArea {
            // A click picks the window under the pointer, also over the last recording's area or display (a drag makes
            // an area). A click that moved a few points (a trackpad press) is a click too.
            if targetKind == .window || isRestored, let window = window(at: isDragging ? origin : point) {
                hovered = nil
                select(window.frame, window: window)
            }
            return
        }
        if isDragging, let selection, selection.width < Self.minimumSide || selection.height < Self.minimumSide { self.selection = nil }
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape:
            if setupBar.openPanel != nil { setupBar.closeMenu(returningFocus: true) } else { onCancel?() }
        case kVK_Return, kVK_ANSI_KeypadEnter:
            // A focused button takes Return; otherwise it starts recording.
            if !setupBar.pressFocused() { start() }
        case kVK_Tab:
            setupBar.moveFocus(backwards: event.modifierFlags.contains(.shift))
        case kVK_LeftArrow, kVK_UpArrow, kVK_RightArrow, kVK_DownArrow:
            let step = [kVK_LeftArrow, kVK_UpArrow].contains(Int(event.keyCode)) ? -1 : 1
            if !setupBar.moveChoice(by: step) { super.keyDown(with: event) }
        case kVK_Space:
            if !setupBar.pressFocused() { super.keyDown(with: event) }
        case kVK_ANSI_F where event.modifierFlags.intersection([.command, .option, .control]).isEmpty:
            hovered = nil
            selectFullScreen()
        default:
            super.keyDown(with: event)
        }
    }
    /// Esc reaching here another way (⌘.) closes an open menu first, as the Esc key does.
    override func cancelOperation(_ sender: Any?) {
        if setupBar.openPanel != nil { setupBar.closeMenu(returningFocus: true) } else { onCancel?() }
    }
}

// MARK: - Recording frame

/// Borderless window that shows nothing but its view and lets clicks through.
class RecordingChromeWindow: NSPanel {
    init(frame: NSRect, level: NSWindow.Level, clickThrough: Bool = true) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        ignoresMouseEvents = clickThrough
        hidesOnDeactivate = false; isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The red dashed line around the area being recorded. Left out of the video.
final class RecordingFrameView: NSView {
    var paused = false { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        path.lineWidth = 2
        path.setLineDash([7, 5], count: 2, phase: 0)
        (paused ? Theme.hudWarningText : Theme.recording).setStroke()
        path.stroke()
    }
}

// MARK: - Click rings

/// A ring that grows and fades where the user clicked. These windows are recorded.
final class RecordingClickRings {
    private var pool: [RecordingChromeWindow] = []
    private var busy: Set<ObjectIdentifier> = []
    var color: NSColor
    static let side: CGFloat = 64
    private(set) var shownCount = 0

    init(color: NSColor) { self.color = color }

    /// `point` in global AppKit coordinates.
    func show(at point: NSPoint) {
        let window = pool.first { !busy.contains(ObjectIdentifier($0)) } ?? makeWindow()
        let id = ObjectIdentifier(window)
        busy.insert(id)
        shownCount += 1
        window.setFrame(NSRect(x: point.x - Self.side / 2, y: point.y - Self.side / 2, width: Self.side, height: Self.side), display: false)
        guard let layer = window.contentView?.layer?.sublayers?.first as? CAShapeLayer else { return }
        // Sharp on the display clicked. Nothing here animates implicitly: the ring's look is set at once.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.strokeColor = color.cgColor
        layer.fillColor = color.withAlphaComponent(0.18).cgColor
        layer.contentsScale = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }?.backingScaleFactor ?? 2
        layer.opacity = 0
        CATransaction.commit()
        window.orderFrontRegardless()
        let duration = 0.5
        // The ring holds for a moment, then fades as it finishes growing. Reduce Motion: it fades where it is.
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = Motion.isReduced ? [0.8, 0.8, 0] : [1, 1, 0]
        fade.keyTimes = [0, 0.3, 1]
        fade.timingFunctions = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeIn)]
        var animations: [CAAnimation] = [fade]
        if !Motion.isReduced {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.35; scale.toValue = 1
            scale.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
            animations.append(scale)
        }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        layer.add(group, forKey: "click")
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self, weak window] in
            window?.orderOut(nil)
            self?.busy.remove(id)
        }
    }

    private func makeWindow() -> RecordingChromeWindow {
        let window = RecordingChromeWindow(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side), level: .screenSaver)
        let view = NSView(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        view.wantsLayer = true
        let ring = CAShapeLayer()
        ring.frame = view.bounds
        ring.path = CGPath(ellipseIn: view.bounds.insetBy(dx: 4, dy: 4), transform: nil)
        ring.lineWidth = 3
        ring.opacity = 0
        view.layer?.addSublayer(ring)
        window.contentView = view
        pool.append(window)
        return window
    }

    var windowNumbers: [Int] { pool.map(\.windowNumber) }

    func close() {
        pool.forEach { $0.orderOut(nil); $0.close() }
        pool.removeAll()
        busy.removeAll()
    }
}

// MARK: - Keystrokes

/// What the keystroke display shows for a key press, or nil to show nothing.
enum KeystrokeFormatter {
    static func text(keyCode: Int, modifiers: NSEvent.ModifierFlags, characters: String?, scope: KeystrokeScope, secureInput: Bool) -> String? {
        // Passwords are never shown.
        guard !secureInput else { return nil }
        let flags = modifiers.intersection([.command, .option, .control, .shift])
        let isCombination = !flags.intersection([.command, .option, .control]).isEmpty
        guard isCombination || scope == .all else { return nil }
        let key: String
        if let label = KeyCombo.label(for: keyCode) {
            key = label
        } else if let characters, let scalar = characters.unicodeScalars.first, !CharacterSet.controlCharacters.contains(scalar),
                  !characters.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            key = characters.uppercased()
        } else {
            return nil
        }
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) && (isCombination || key.count > 1) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        return text + key
    }

    /// Typed letters run together ("HELLO"); combinations and named keys stand alone.
    static func appending(_ next: String, to current: String?, isPlainCharacter: Bool) -> String {
        guard isPlainCharacter, let current, current.count < 24, !current.contains(where: { "⌃⌥⇧⌘".contains($0) }) else { return next }
        return current + next
    }
}

/// The keys pressed, near the bottom of the recorded area. Recorded. Its window keeps one size; the card in it resizes
/// with the keys, rises in, cross-fades from one press to the next and fades out.
final class RecordingKeystrokeHUD {
    let window: RecordingChromeWindow
    private let content = NSView()
    private let card = RecordingHUDCard(radius: 14, shadowBlur: 16, shadowOffset: 8)
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?
    private var lastWasPlain = false
    private var isShowing = false
    private(set) var text: String?
    static let height: CGFloat = 52, margin: CGFloat = 24, maxWidth: CGFloat = 560

    init(area: NSRect) {
        let width = min(max(area.width, 160), Self.maxWidth) + Self.margin * 2
        let frame = NSRect(x: round(area.midX - width / 2), y: area.minY + 40 - Self.margin, width: width, height: Self.height + Self.margin * 2)
        window = RecordingChromeWindow(frame: frame, level: .statusBar)
        content.frame = NSRect(origin: .zero, size: frame.size)
        content.wantsLayer = true
        content.setOverlayIdentifier("rec.keys")
        label.font = Theme.font(24, .semibold)
        label.textColor = .white
        label.alignment = .center
        // The latest keys stay in view.
        label.lineBreakMode = .byTruncatingHead
        card.addSubview(label)
        content.addSubview(card)
        window.contentView = content
    }

    /// Near the bottom of `area`, and at least 12 points above `floor`: the top of the controls, when they sit inside
    /// the area. The window keeps its size.
    func place(in area: NSRect, above floor: CGFloat? = nil) {
        var y = area.minY + 40
        if let floor { y = max(y, floor + 12) }
        window.setFrameOrigin(NSPoint(x: round(area.midX - window.frame.width / 2), y: y - Self.margin))
    }

    func show(_ next: String, isPlainCharacter: Bool) {
        let combined = lastWasPlain ? KeystrokeFormatter.appending(next, to: text, isPlainCharacter: isPlainCharacter) : next
        lastWasPlain = isPlainCharacter
        text = combined
        if isShowing { RecordingMotion.crossFade(label, duration: 0.1) }
        label.stringValue = combined
        let width = min(content.bounds.width - Self.margin * 2, max(64, textWidth(label) + 36))
        card.frame = NSRect(x: round((content.bounds.width - width) / 2), y: Self.margin, width: width, height: Self.height)
        label.frame = NSRect(x: 12, y: round((Self.height - 30) / 2), width: width - 24, height: 30)
        if !isShowing {
            isShowing = true
            if let layer = content.layer {
                layer.removeAnimation(forKey: "rec.fade")
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.opacity = 1
                CATransaction.commit()
            }
            window.orderFrontRegardless()
            RecordingMotion.appear(card, rise: 6, scale: 0.96, duration: 0.22)
        }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    private func hide() {
        isShowing = false
        text = nil
        lastWasPlain = false
        guard let layer = content.layer else { window.orderOut(nil); return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? 1
        fade.toValue = 0
        fade.duration = Self.fadeOut
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        layer.add(fade, forKey: "rec.fade")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 0
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeOut) { [weak self] in
            guard let self, !self.isShowing else { return }
            self.window.orderOut(nil)
        }
    }
    static let fadeOut: TimeInterval = 0.2

    #if DEBUG
    var isShowingForTesting: Bool { isShowing }
    var cardFrameForTesting: NSRect { card.frame }
    func hideForTesting() { hideWork?.cancel(); hide() }
    #endif

    func close() {
        hideWork?.cancel()
        window.orderOut(nil)
        window.close()
    }
}

/// Listens to key presses everywhere (Input Monitoring) without changing them.
final class KeystrokeTap {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private let handler: (NSEvent) -> Void

    init?(handler: @escaping (NSEvent) -> Void) {
        self.handler = handler
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<KeystrokeTap>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = owner.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            } else if type == .keyDown, let nsEvent = NSEvent(cgEvent: event) {
                owner.handler(nsEvent)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: mask,
                                          callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return nil }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func invalidate() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil
    }

    deinit { invalidate() }
}

// MARK: - Camera

/// Moves its window when dragged, from the first click (NeatShot stays in the background while recording).
private final class RecordingDragSurface: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
}

/// A running camera picture for the bubble and, while the camera is recorded beside the video, its frames.
final class RecordingCameraFeed {
    let layer: CALayer
    let deviceID: String
    private let frames: RecordingCameraFrames?
    private let stopFeed: () -> Void
    init(layer: CALayer, deviceID: String, frames: RecordingCameraFrames? = nil, stop: @escaping () -> Void) {
        self.layer = layer; self.deviceID = deviceID; self.frames = frames; stopFeed = stop
    }
    func stop() { frames?.handler = nil; stopFeed() }

    /// Where the camera's pictures go, with their host time, on the camera's queue; only for a feed opened to record.
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)? {
        get { frames?.handler }
        set { frames?.handler = newValue }
    }

    /// The chosen camera (or the default one) in a mirrored preview, once access was given; nil without one. One that
    /// `records` also hands out its pictures at up to 1280 × 720, as the camera sees them.
    static func open(_ cameraID: String?, queue: DispatchQueue, records: Bool = false) -> RecordingCameraFeed? {
        guard RecordingAccess.opensDevices, RecordingAccess.authorization(.video) == .authorized,
              let device = cameraID.flatMap({ AVCaptureDevice(uniqueID: $0) }) ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else { return nil }
        let session = AVCaptureSession()
        if session.canAddInput(input) { session.addInput(input) }
        // Asked once the camera is in, so the size is one it has.
        let preset: AVCaptureSession.Preset = !records ? .medium : session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
        if session.canSetSessionPreset(preset) { session.sessionPreset = preset }
        var frames: RecordingCameraFrames?
        if records {
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            let delivery = RecordingCameraFrames()
            output.setSampleBufferDelegate(delivery, queue: delivery.queue)
            if session.canAddOutput(output) {
                session.addOutput(output)
                if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = false
                }
                frames = delivery
            }
        }
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        if let connection = preview.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        queue.async {
            session.startRunning()
            frames?.clock = session.synchronizationClock
        }
        return RecordingCameraFeed(layer: preview, deviceID: device.uniqueID, frames: frames) { queue.async { session.stopRunning() } }
    }
}

/// Hands a recorded camera's pictures on with their host time, from its own queue.
final class RecordingCameraFrames: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let queue = DispatchQueue(label: "ENShot.CameraFrames", qos: .userInitiated)
    private let lock = NSLock()
    private var receiver: ((CVPixelBuffer, CMTime) -> Void)?
    private var sessionClock: CMClock?

    var handler: ((CVPixelBuffer, CMTime) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return receiver }
        set { lock.lock(); receiver = newValue; lock.unlock() }
    }
    /// The capture session's clock, which the pictures' times are on.
    var clock: CMClock? {
        get { lock.lock(); defer { lock.unlock() }; return sessionClock }
        set { lock.lock(); sessionClock = newValue; lock.unlock() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let handler, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if let clock { time = CMSyncConvertTime(time, from: clock, to: CMClockGetHostTimeClock()) }
        handler(pixels, time)
    }
}

/// The camera in a circle or rounded square that can be dragged anywhere. Recorded into the video, or, when the camera
/// is recorded beside it (`RecordingOptions.recordsCameraTrack`), a preview left out of it that hands out the pictures.
/// A camera unplugged while recording leaves the placeholder; plugging it (or, without a chosen camera, any camera) back in resumes it.
final class RecordingCameraBubble: NSObject {
    let window: RecordingChromeWindow
    private var feed: RecordingCameraFeed?
    private let queue = DispatchQueue(label: "ENShot.CameraBubble")
    private let cameraID: String?
    /// Whether its pictures are recorded beside the video.
    private let records: Bool
    private let size: CameraSize
    private let shape: CameraShape
    /// Dragged, or moved along with a recorded window, since it was made or last placed (`place(in:)`).
    private(set) var wasMoved = false
    private var isPlacing = false
    /// Where the pictures go while they are recorded (`RecordingEngine.cameraFrames`).
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)? { didSet { feed?.onFrame = onFrame } }
    /// The bubble moved: dragged, or along with a recorded window.
    var onMove: (() -> Void)?
    private let placeholder = NSImageView()
    private var observers: [NSObjectProtocol] = []
    private var closed = false
    /// Opens the camera picture; replaced in checks.
    static var openFeed: (String?, DispatchQueue, Bool) -> RecordingCameraFeed? = { RecordingCameraFeed.open($0, queue: $1, records: $2) }

    static func side(for size: CameraSize) -> CGFloat {
        switch size {
        case .small: return 120
        case .medium: return 180
        case .large: return 240
        }
    }

    /// Where a bubble `side` points wide goes in `area`: in its bottom-right corner.
    static func frame(side: CGFloat, in area: NSRect) -> NSRect { NSRect(x: area.maxX - side - 24, y: area.minY + 24, width: side, height: side) }

    init(options: RecordingOptions, area: NSRect) {
        let side = Self.side(for: options.cameraSize)
        let frame = Self.frame(side: side, in: area)
        window = RecordingChromeWindow(frame: frame, level: .statusBar, clickThrough: false)
        window.isMovableByWindowBackground = true
        cameraID = options.cameraID
        records = options.recordsCameraTrack
        size = options.cameraSize
        shape = options.cameraShape
        super.init()
        let view = RecordingDragSurface(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.setOverlayIdentifier("rec.camera")
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel(L("Camera"))
        let layer = view.layer!
        layer.backgroundColor = NSColor(hex: 0x2C2C2C).cgColor
        layer.cornerRadius = side * options.cameraShape.cornerFraction
        layer.masksToBounds = true
        layer.borderColor = NSColor(white: 1, alpha: 0.85).cgColor
        layer.borderWidth = 3
        window.contentView = view
        placeholder.image = NSImage.symbol("person.crop.circle", size: side * 0.3, weight: .regular)?.tinted(Theme.hudSecondaryText)
        placeholder.frame = view.bounds
        view.addSubview(placeholder)
        startFeed()
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { [weak self] note in
                guard let device = note.object as? AVCaptureDevice else { return }
                self?.cameraDisconnected(device.uniqueID)
            },
            center.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: .main) { [weak self] note in
                guard let device = note.object as? AVCaptureDevice, device.hasMediaType(.video) else { return }
                self?.cameraConnected(device.uniqueID)
            },
            center.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self] _ in
                guard let self else { return }
                if !self.isPlacing { self.wasMoved = true }
                self.onMove?()
            },
        ]
    }

    /// Whether it shows the camera `options` choose, as they choose it.
    func matches(_ options: RecordingOptions) -> Bool {
        cameraID == options.cameraID && records == options.recordsCameraTrack && size == options.cameraSize && shape == options.cameraShape
    }

    /// Back in `area`'s bottom-right corner, as made there.
    func place(in area: NSRect) {
        let frame = Self.frame(side: window.frame.width, in: area)
        isPlacing = true
        if frame != window.frame { window.setFrame(frame, display: true) }
        isPlacing = false
        wasMoved = false
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    /// The camera picture is showing (not the placeholder).
    var showsCamera: Bool { feed != nil }

    private func startFeed() {
        guard feed == nil, let feed = Self.openFeed(cameraID, queue, records), let layer = window.contentView?.layer else { return }
        feed.onFrame = onFrame
        feed.layer.frame = layer.bounds
        layer.insertSublayer(feed.layer, at: 0)
        self.feed = feed
        placeholder.isHidden = true
    }

    /// The camera went away: its frozen last picture gives way to the placeholder.
    func cameraDisconnected(_ deviceID: String) {
        guard let feed, feed.deviceID == deviceID else { return }
        feed.stop()
        feed.layer.removeFromSuperlayer()
        self.feed = nil
        placeholder.isHidden = false
    }

    /// A camera was plugged in: the chosen one, or any when none was chosen, comes back into the bubble.
    func cameraConnected(_ deviceID: String) {
        guard feed == nil, !closed, cameraID == nil || cameraID == deviceID else { return }
        startFeed()
    }

    func show() { window.orderFrontRegardless() }

    func close() {
        closed = true
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        feed?.stop()
        feed = nil
        window.orderOut(nil)
        window.close()
    }
}
