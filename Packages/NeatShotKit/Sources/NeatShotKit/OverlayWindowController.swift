import Cocoa

final class OverlayPanel: NSPanel {
    /// False while the overlay waits for its frozen image: becoming key would turn the front window inactive in it.
    var allowsKey = true
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
    /// Inside a host: the canvas that takes Esc even when a toolbar button or the panel itself has focus (after a
    /// click on the toolbar, or VoiceOver moving focus), so the first press warns and the second discards.
    weak var escapeTarget: NSView?

    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // A screenshot is a stationary canvas, with no window transition or app activation.
        animationBehavior = .none
        level = .screenSaver
        isOpaque = true
        hasShadow = false
        backgroundColor = .clear
        acceptsMouseMovedEvents = true
        // Set explicitly: otherwise the window server sends a click where the overlay is fully transparent (the live
        // screen under a transparent overlay, the hole around a highlighted window) to the window underneath.
        ignoresMouseEvents = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// With the pointer pushed against the top of a display, mouse events arrive at y == the window's height, just
    /// outside the content view: AppKit finds no view under them. Such events are moved just inside.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, let target = escapeTarget, target.window === self,
           firstResponder !== target, !(firstResponder is NSText) {
            // Typing in a text view keeps its Esc; anything else hands it to the canvas.
            makeFirstResponder(target)
        }
        super.sendEvent(Self.insideContent(event, size: contentView?.bounds.size ?? frame.size))
    }

    // MARK: Top edge

    /// macOS gives a press on the top row of a display to the menu bar, whatever the level of the window over it, so a
    /// selection couldn't be started from the top edge. While a region is being picked the pointer is kept one point
    /// below that row; the canvas snaps a selection started there to the edge.
    private var edgeMonitors: [Any] = []

    override func makeKeyAndOrderFront(_ sender: Any?) {
        super.makeKeyAndOrderFront(sender)
        startTopEdgeGuard()
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        startTopEdgeGuard()
    }

    override func orderOut(_ sender: Any?) {
        stopTopEdgeGuard()
        super.orderOut(sender)
    }

    override func close() {
        stopTopEdgeGuard()
        super.close()
    }

    private func startTopEdgeGuard() {
        guard edgeMonitors.isEmpty else { return }
        let handler: (NSEvent) -> Void = { [weak self] _ in self?.keepPointerOffTopEdge() }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { handler($0); return $0 }) { edgeMonitors.append(local) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: handler) { edgeMonitors.append(global) }
        keepPointerOffTopEdge()
    }

    private func stopTopEdgeGuard() {
        edgeMonitors.forEach(NSEvent.removeMonitor)
        edgeMonitors.removeAll()
    }

    private func keepPointerOffTopEdge() {
        guard isVisible, alphaValue > 0, NSEvent.pressedMouseButtons == 0,
              (contentView as? ScreenshotCanvasView)?.isSelectionLocked != true,
              let target = Self.pointerBelowTopEdge(NSEvent.mouseLocation, frame: frame,
                                                    otherDisplays: NSScreen.screens.map(\.frame).filter { $0 != frame }),
              let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        // Quartz coordinates: origin at the top left of the primary display. A warp suppresses local mouse events for
        // a quarter second unless told otherwise, which would make the pointer stick at the edge.
        CGEventSource(stateID: .combinedSessionState)?.localEventsSuppressionInterval = 0
        CGWarpMouseCursorPosition(CGPoint(x: target.x, y: primaryHeight - target.y))
    }

    /// Where to move a pointer on the top row of `frame` (AppKit coordinates); nil when it isn't there, or when a
    /// display in `otherDisplays` lies just above, where the pointer is on its way to (it has its own overlay).
    static func pointerBelowTopEdge(_ location: NSPoint, frame: NSRect, otherDisplays: [NSRect] = []) -> NSPoint? {
        guard location.x >= frame.minX, location.x < frame.maxX, location.y > frame.maxY - 1, location.y <= frame.maxY + 0.5,
              !otherDisplays.contains(where: { NSMouseInRect(NSPoint(x: location.x, y: frame.maxY + 1), $0, false) }) else { return nil }
        return NSPoint(x: location.x, y: frame.maxY - 1)
    }

    /// `event`, with a mouse location on or past the window's edge moved just inside it.
    static func insideContent(_ event: NSEvent, size: NSSize) -> NSEvent {
        // Other-button events are left alone: a rebuilt event would lose their button number.
        let mouseTypes: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                                   .rightMouseDragged, .mouseMoved]
        guard mouseTypes.contains(event.type), size.width > 1, size.height > 1 else { return event }
        let location = event.locationInWindow
        let inside = NSPoint(x: min(max(location.x, 0), size.width - 0.5), y: min(max(location.y, 0), size.height - 0.5))
        guard inside != location else { return event }
        return NSEvent.mouseEvent(with: event.type, location: inside, modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                                  windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber,
                                  clickCount: event.clickCount, pressure: event.pressure) ?? event
    }
}

final class ScreenshotCoordinator: ScreenshotCanvasDelegate {
    static let shared = ScreenshotCoordinator()

    /// The overlay taking input, of `panels`: one per display.
    private var activeWindow: OverlayPanel?
    private var panels: [OverlayPanel] = []
    private var panelScreens: [ObjectIdentifier: NSScreen] = [:]
    /// Each overlay's display as it was when frozen. Kept as values: an NSScreen read later may already describe
    /// the display as it is now.
    private var panelDisplays: [ObjectIdentifier: (frame: NSRect, scale: CGFloat)] = [:]
    /// Bumped when an overlay opens or closes, so a capture finishing late for an earlier one is dropped.
    private var session = 0
    /// The last overlay window, hidden and empty. Showing a new 5K window takes the window server 30–45 ms; this one
    /// is reused when the next capture is on the same display. Its buffers hold about 120 MB on a 5K display, so it
    /// is kept at full size only for a run of captures (`spareLifetime`).
    private var spares: [OverlayPanel] = []
    /// Spares after their lifetime, shrunk to one point, which lets their buffers go, with the display frame they
    /// cover. Growing one back for the next capture costs a few milliseconds; a new window costs the window server's 20–45.
    private var dormant: [(panel: OverlayPanel, frame: NSRect)] = []
    private var spareTimer: Timer?
    static var spareLifetime: TimeInterval = 120
    /// The display the overlay froze.
    private var overlayScreen: NSScreen?
    private var screenObserver: NSObjectProtocol?
    private(set) var isCapturing: Bool = false
    private(set) var mode: CaptureMode = .area
    /// One-off delivery override (URL automation); cleared after each capture.
    private var pendingThen: AfterCapture?
    private var delayTimer: Timer?
    private var insertion: ((Result<CaptureDocument?, Error>) -> Void)?
    /// A capture a host app opened (`EmbeddedCapture`): its overlay profile, keys and exits. nil for NeatShot's own.
    private(set) var embedded: EmbeddedCaptureSession?
    /// Full Screen inside a host opens the overlay with the whole display selected, to annotate.
    private var embeddedPreselectsFullScreen = false
    /// The overlay closes on the way to another step of the same session (recording, a delay, a retry).
    private var embeddedHandingOff = false

    /// Opens the overlay for a host's session. False when a capture is already under way.
    func startEmbedded(_ session: EmbeddedCaptureSession, mode: EmbeddedCapture.Mode) -> Bool {
        guard !isCapturing, !isCountingDown, !isShowingOverlay, insertion == nil, embedded == nil else { return false }
        RecordingCoordinator.shared.cancelSelection()
        embedded = session
        embeddedPreselectsFullScreen = mode == .fullscreen
        let captureMode: CaptureMode = mode == .fullscreen ? .area : mode.captureMode
        self.mode = captureMode
        begin(captureMode)
        guard isCapturing else { embedded = nil; return false }
        return true
    }

    func closeEmbeddedOverlay() {
        closeOverlay()
    }

    func embeddedSessionEnded(_ session: EmbeddedCaptureSession) {
        if embedded === session { embedded = nil }
    }

    /// Closes the overlay without ending the host's session, which goes on in `next`.
    private func handOffEmbedded(_ next: () -> Void) {
        embeddedHandingOff = true
        closeOverlay()
        embeddedHandingOff = false
        next()
    }

    /// A one-off capture returned to an existing editor, without copying, saving or adding a History entry.
    @discardableResult
    func captureForInsertion(_ completion: @escaping (Result<CaptureDocument?, Error>) -> Void) -> Bool {
        guard !isCapturing, !isCountingDown, !isShowingOverlay, insertion == nil else { return false }
        RecordingCoordinator.shared.cancelSelection()
        insertion = completion
        mode = .area
        begin(.area)
        guard isCapturing else { insertion = nil; return false }
        return true
    }

    private func finishInsertion(_ selection: CaptureSelection) -> Bool {
        guard let completion = insertion else { return false }
        insertion = nil
        closeOverlay()
        selection.makeDocument(background: true) { completion($0.map { Optional($0) }) }
        return true
    }

    private init() {}

    #if DEBUG
    var canvasForDiagnostics: ScreenshotCanvasView? { activeWindow?.contentView as? ScreenshotCanvasView }
    #endif

    private var canvas: ScreenshotCanvasView? { activeWindow?.contentView as? ScreenshotCanvasView }

    /// Starts a capture in `mode`, optionally after a countdown.
    func start(_ mode: CaptureMode, delay: TimeInterval = 0, then: AfterCapture? = nil) {
        start(mode, delay: delay, then: then) { [weak self] in self?.begin(mode) }
    }

    /// Captures the area selected last in the overlay again, without the overlay, optionally after a countdown.
    func startPreviousArea(delay: TimeInterval = 0, then: AfterCapture? = nil) {
        start(.area, delay: delay, then: then) { [weak self] in self?.capturePreviousArea() }
    }

    private func start(_ mode: CaptureMode, delay: TimeInterval, then: AfterCapture?, begin: @escaping () -> Void) {
        guard !isCapturing, delayTimer == nil else { return }
        // A screenshot shortcut while the recording overlay is open switches to the screenshot.
        RecordingCoordinator.shared.cancelSelection()
        self.mode = mode
        pendingThen = then
        var remaining = Int(delay.rounded(.up))
        guard remaining > 0 else { begin(); return }
        Toast.show(L("Capturing in %d s", remaining), symbol: "timer", duration: 0.95)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            remaining -= 1
            guard remaining <= 0 else {
                Toast.show(L("Capturing in %d s", remaining), symbol: "timer", duration: 0.95)
                return
            }
            timer.invalidate()
            self?.delayTimer = nil
            // NeatShot's interface, including the countdown toast, is left out of the capture (pins stay; see CaptureExclusion).
            // The countdown is over: its toast goes, so it can't stop the fallback capture either.
            Toast.hide()
            begin()
        }
        // Common modes: the countdown keeps running while a menu is open, which is what a delay is for.
        RunLoop.main.add(timer, forMode: .common)
        delayTimer = timer
    }

    /// The overlay is on screen (not a countdown, nor a window or full-screen capture being made).
    var isShowingOverlay: Bool { !panels.isEmpty }
    var isCountingDown: Bool { delayTimer != nil }

    /// Another capture took over during the countdown: the delayed one doesn't happen.
    func cancelDelay() {
        guard let delayTimer else { return }
        delayTimer.invalidate()
        self.delayTimer = nil
        pendingThen = nil
        Toast.hide()
    }

    /// Opens the capture overlay; `scrolling` selects the scrolling capture region.
    func startScreenshot(scrolling: Bool = false) {
        mode = scrolling ? .scrolling : .area
        begin(mode)
    }

    /// The display under the pointer. At a display's top edge the pointer reports y == maxY, just outside its frame.
    static func screen(containing point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
            ?? NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }
            ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// `showsEarly`: the overlay shows at once, transparent over the live screen, and gets the frozen image when
    /// ScreenCaptureKit returns it (55–220 ms on a 5K display), instead of appearing only then. ScreenCaptureKit leaves
    /// NeatShot's windows out, so the overlay isn't in the image; it takes no key focus until then, so the front window
    /// doesn't turn inactive in the capture.
    private func begin(_ mode: CaptureMode, showsEarly: Bool = true) {
        guard !isCapturing, canCapture() else { return }
        CaptureLatency.mark("permission")
        // Determine the screen where the mouse cursor is currently located
        let mouseLocation = NSEvent.mouseLocation
        guard let screen = Self.screen(containing: mouseLocation) else {
            pendingThen = nil
            return
        }
        CaptureLatency.mark("screen")
        isCapturing = true
        if mode == .fullscreen { captureFullScreen(screen); return }

        session += 1
        // Every display gets an overlay, so a selection can be made on any of them; the one under the pointer first.
        for target in [screen] + NSScreen.screens.filter({ $0 != screen }) {
            openOverlay(on: target, mode: mode, pointer: target == screen ? mouseLocation : nil, showsEarly: showsEarly)
        }
        // Text mode reads the selection: the recognition models load while it is being made.
        if mode == .text { CaptureRecognition.prewarm() }
    }

    /// One capture at a time, with Screen Recording allowed.
    private func canCapture() -> Bool {
        // A new scrolling capture would replace the running one and lose its frames.
        guard !ScrollCaptureController.shared.isActive else {
            pendingThen = nil
            ScrollCaptureController.shared.bringForward()
            return false
        }
        guard ScreenCaptureManager.shared.hasScreenRecordingPermission || ScreenCaptureManager.shared.requestPermission() else {
            pendingThen = nil
            CaptureUI.showScreenRecordingNeeded()
            return false
        }
        return true
    }

    /// The area selected last, on the display showing most of it, captured and delivered as the overlay would.
    private func capturePreviousArea(settings: AppSettings = .shared) {
        guard !isCapturing else { return }
        guard let area = settings.lastCaptureArea,
              let (display, visible) = PreviousArea.locate(area, on: NSScreen.screens.map(\.frame)),
              let screen = NSScreen.screens.first(where: { $0.frame == display }) else {
            pendingThen = nil
            Toast.show(L("No previous area"), detail: L("Select an area once, and this captures the same area again."), symbol: AppAction.capturePreviousArea.symbolName)
            return
        }
        guard canCapture() else { return }
        isCapturing = true
        let clipboard = ClipboardRequest()
        // Quit waits for the image, then for its document (see `CaptureWork.hold`).
        let release = CaptureWork.hold()
        ScreenCaptureManager.shared.captureDisplay(screen) { [weak self] result in
            defer { release() }
            guard let self else { return }
            let then = self.takeThen()
            self.isCapturing = false
            let retry: () -> Void = { [weak self] in self?.startPreviousArea() }
            guard case .success(let cgImage) = result else { Self.showCaptureFailure(result, retry: retry); return }
            guard let image = PreviousArea.crop(cgImage, display: display, area: visible) else { CaptureUI.showCaptureFailed(retry: retry); return }
            CaptureDocument.make(image: image, logicalSize: visible.size, kind: .area) { [weak self] result in
                do { self?.send(.delivered(try result.get(), then: then, clipboard: clipboard)) } catch { CaptureUI.show(error) }
            }
        }
    }

    /// Freeze the screen while selecting is off: the overlay opens over the live screen and takes input at once; its
    /// display is captured when the canvas needs it (`canvasNeedsScreenImage`). Picking a color always freezes.
    static func opensLive(_ mode: CaptureMode, settings: AppSettings = .shared) -> Bool {
        !settings.freezesScreenWhileSelecting && mode != .colorPicker
    }

    /// `pointer`: the display is the one under the pointer, which takes input first and shows the pointer.
    private func openOverlay(on screen: NSScreen, mode: CaptureMode, pointer: NSPoint?, showsEarly: Bool) {
        let live = embedded.map { !$0.options.freezesScreen && mode != .colorPicker } ?? Self.opensLive(mode)
        if live { openLiveOverlay(on: screen, mode: mode, pointer: pointer); return }
        let frame = screen.frame, scale = screen.backingScaleFactor, session = self.session
        // The capture is asked for first; the pointer and the windows are read while ScreenCaptureKit works.
        var cursor: CursorSnapshot?
        var detectedWindows: [DetectedWindow] = []
        var earlyPanel: OverlayPanel?
        ScreenCaptureManager.shared.captureDisplay(screen, showsCursor: false) { [weak self] result in
            if pointer != nil { CaptureLatency.mark("grab.main") }
            // Closed meanwhile (Esc, or a window picked: that capture is made on its own).
            guard let self, self.session == session, self.isCapturing else { return }
            // A display disconnected, moved or rescaled while it was captured would leave the overlay on a stale frame.
            guard case .success(let cgImage) = result,
                  NSScreen.screens.contains(where: { $0.frame == frame && $0.backingScaleFactor == scale }) else {
                // The user may already be selecting on another display's early overlay: that one isn't dropped unseen.
                let inUse = earlyPanel.map { panel in
                    panel === self.activeWindow || (panel.contentView as? ScreenshotCanvasView)?.isIdleForOtherDisplay == false
                } ?? false
                var failed = false
                if case .failure = result { failed = true }
                switch Self.failureResponse(onPointerDisplay: pointer != nil, earlyOverlay: earlyPanel != nil, inUse: inUse, failed: failed) {
                case .dropDisplay:
                    // Another display, not in use: the capture goes on without it.
                    if let earlyPanel { self.remove(earlyPanel) }
                case .retryWithoutEarlyOverlay:
                    // The backup capture can't run while the overlay is on screen: try again without showing it first.
                    self.closeOverlay(preservingInsertion: true)
                    self.begin(mode, showsEarly: false)
                case .giveUp:
                    self.closeOverlay()
                    self.pendingThen = nil
                    Self.showCaptureFailure(result, retry: { [weak self] in self?.start(mode) })
                }
                return
            }
            // The mosaic and blur copies are made by the canvas when those tools are first used.
            let image = NSImage(cgImage: cgImage, size: frame.size)
            if let earlyPanel, let canvas = earlyPanel.contentView as? ScreenshotCanvasView {
                earlyPanel.isOpaque = true
                canvas.setScreenImage(image, cgImage: cgImage)
                canvas.embedded?.screenImageArrived()
                earlyPanel.allowsKey = true
                if earlyPanel === self.activeWindow {
                    earlyPanel.makeKeyAndOrderFront(nil)
                    earlyPanel.makeFirstResponder(canvas)
                }
            } else {
                self.presentOverlayWindow(on: screen, mode: mode, screenImage: image, screenCGImage: cgImage,
                                          detectedWindows: detectedWindows, cursor: cursor, takesInput: pointer != nil)
            }
            if pointer != nil { CaptureLatency.finish() }
        }
        // Remember the pointer; the frozen image is taken without it and the canvas draws it when Show Cursor is on.
        if let pointer {
            CaptureLatency.mark("grab.asked")
            cursor = Self.cursorSnapshot(on: screen, at: pointer)
        }
        // The windows on the display, read before the overlay shows (the completion above runs later, on the main queue).
        detectedWindows = ScreenCaptureManager.shared.detectOnScreenWindows(for: screen)
        if pointer != nil { CaptureLatency.mark("windows") }
        if showsEarly {
            earlyPanel = presentOverlayWindow(on: screen, mode: mode, screenImage: nil, screenCGImage: nil,
                                              detectedWindows: detectedWindows, cursor: cursor, takesInput: pointer != nil)
        }
    }

    private func openLiveOverlay(on screen: NSScreen, mode: CaptureMode, pointer: NSPoint?) {
        let cursor = pointer.flatMap { Self.cursorSnapshot(on: screen, at: $0) }
        let panel = presentOverlayWindow(on: screen, mode: mode, screenImage: nil, screenCGImage: nil,
                                         detectedWindows: ScreenCaptureManager.shared.detectOnScreenWindows(for: screen),
                                         cursor: cursor, takesInput: pointer != nil)
        guard let canvas = panel.contentView as? ScreenshotCanvasView else { return }
        canvas.isLive = true
        panel.allowsKey = true
        if panel === activeWindow {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(canvas)
        }
        if pointer != nil { CaptureLatency.finish() }
    }

    /// A live overlay's display capture under way, so a second request waits for the same image.
    private var liveCaptureSession: Int?
    /// After the overlays step aside, before the display is captured: the window under them gets the keyboard back
    /// and draws as active, as it would in a frozen capture.
    static var liveSettleDelay: TimeInterval = 0.1

    #if DEBUG
    /// Set by checks, which can't capture the screen: stands in for ScreenCaptureKit's capture of a live overlay's display.
    var displayImageForTesting: ((NSScreen) -> CGImage?)?
    #endif

    func canvasNeedsScreenImage(_ canvas: ScreenshotCanvasView, finishing: Bool) {
        guard let panel = canvas.window as? OverlayPanel, panels.contains(where: { $0 === panel }), liveCaptureSession != session,
              let screen = panelScreens[ObjectIdentifier(panel)] ?? overlayScreen else { return }
        let session = self.session, mode = self.mode, frame = screen.frame
        liveCaptureSession = session
        // To finish, the overlays step aside first; a tool that wants the pixels freezes the screen under them.
        if finishing { panels.forEach { $0.orderOut(nil) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + (finishing ? Self.liveSettleDelay : 0)) { [weak self] in
            guard let self, self.session == session else { return }
            self.captureLiveDisplay(screen) { [weak self] result in
                guard let self, self.session == session, self.isCapturing else { return }
                self.liveCaptureSession = nil
                guard case .success(let cgImage) = result else {
                    self.closeOverlay()
                    self.pendingThen = nil
                    Self.showCaptureFailure(result, retry: { [weak self] in self?.start(mode) })
                    return
                }
                panel.isOpaque = true
                canvas.setScreenImage(NSImage(cgImage: cgImage, size: frame.size), cgImage: cgImage)
                // Still open after finishing (nothing was selected): the overlays come back, frozen now.
                guard finishing, self.panels.contains(where: { $0 === panel }) else { return }
                self.panels.forEach { $0.orderFrontRegardless() }
                self.activate(canvas)
            }
        }
    }

    private func captureLiveDisplay(_ screen: NSScreen, completion: @escaping (Result<CGImage, ScreenCaptureFailure>) -> Void) {
        #if DEBUG
        if let displayImageForTesting {
            let image = displayImageForTesting(screen)
            DispatchQueue.main.async { completion(image.map { .success($0) } ?? .failure(.unavailable)) }
            return
        }
        #endif
        ScreenCaptureManager.shared.captureDisplay(screen, showsCursor: false, completion: completion)
    }

    enum FailureResponse { case dropDisplay, retryWithoutEarlyOverlay, giveUp }

    /// What a display's capture failing (or its display changing) does. `inUse`: the user went to that display's
    /// early overlay or is selecting there. `failed`: ScreenCaptureKit failed, rather than the display changing.
    static func failureResponse(onPointerDisplay: Bool, earlyOverlay: Bool, inUse: Bool, failed: Bool) -> FailureResponse {
        if !onPointerDisplay && !inUse { return .dropDisplay }
        return earlyOverlay && failed ? .retryWithoutEarlyOverlay : .giveUp
    }

    /// Takes one display's overlay away (its capture failed); the others stay.
    private func remove(_ panel: OverlayPanel) {
        panels.removeAll { $0 === panel }
        panelScreens[ObjectIdentifier(panel)] = nil
        panelDisplays[ObjectIdentifier(panel)] = nil
        panel.orderOut(nil)
        panel.contentView = nil
        keepSparePanel(panel)
        if activeWindow === panel { activeWindow = panels.first; overlayScreen = activeWindow.flatMap { panelScreens[ObjectIdentifier($0)] } }
        if panels.isEmpty { closeOverlay() }
    }

    /// Explains a capture that produced no image. When ScreenCaptureKit failed and its fallback would have shown
    /// NeatShot's own windows, says so, since closing them lets the next attempt work.
    static func showCaptureFailure(_ result: Result<CGImage, ScreenCaptureFailure>, retry: @escaping () -> Void) {
        guard case .failure(.ownWindowsOnScreen) = result else { CaptureUI.showCaptureFailed(retry: retry); return }
        NoticeCenter.shared.show(Notice(style: .error, title: L("Couldn't capture this screen"),
            message: L("macOS screen capture didn't respond, and the backup method would include NeatShot's own windows. Close NeatShot's windows on this display, then try again."),
            actions: [NoticeAction(title: L("Close"), handler: {}), NoticeAction(title: L("Try Again"), isPrimary: true, handler: retry)],
            key: "capture.failed"))
    }

    /// Full screen needs no selection: capture and deliver right away.
    private func captureFullScreen(_ screen: NSScreen) {
        let size = screen.frame.size, clipboard = ClipboardRequest()
        // Quit waits for the image, then for its document (see `CaptureWork.hold`).
        let release = CaptureWork.hold()
        ScreenCaptureManager.shared.captureDisplay(screen) { [weak self] result in
            defer { release() }
            guard let self else { return }
            guard case .success(let cgImage) = result else {
                self.isCapturing = false
                self.pendingThen = nil
                Self.showCaptureFailure(result, retry: { [weak self] in self?.start(.fullscreen) })
                return
            }
            // A 6K display takes about half a second to encode, off the main thread, and may wait behind a long
            // background save. The after-capture action is taken now, so a new capture can start meanwhile.
            let then = self.pendingThen
            self.pendingThen = nil
            self.isCapturing = false
            CaptureDocument.make(image: cgImage, logicalSize: size, title: L("Full Screen"), kind: .fullscreen) { result in
                do { CaptureActions.deliver(try result.get(), then: then, clipboard: clipboard) } catch { CaptureUI.show(error) }
            }
        }
    }

    static func cursorSnapshot(on screen: NSScreen, at location: NSPoint) -> CursorSnapshot? {
        guard let cursor = NSCursor.currentSystem else { return nil }
        let size = cursor.image.size
        let local = NSPoint(x: location.x - screen.frame.minX, y: location.y - screen.frame.minY)
        let frame = NSRect(x: local.x - cursor.hotSpot.x, y: local.y - (size.height - cursor.hotSpot.y), width: size.width, height: size.height)
        return CursorSnapshot(image: cursor.image, frame: frame)
    }

    /// Without `screenImage` the overlay shows transparent, without key focus, until the image is set (see `begin`).
    @discardableResult
    private func presentOverlayWindow(on screen: NSScreen, mode: CaptureMode, screenImage: NSImage?, screenCGImage: CGImage?,
                                      detectedWindows: [DetectedWindow], cursor: CursorSnapshot?, takesInput: Bool = true) -> OverlayPanel {
        let spare = takeSparePanel(for: screen)
        let panel = spare ?? OverlayPanel(screen: screen)
        if takesInput { spare == nil ? CaptureLatency.mark("panel.new") : CaptureLatency.mark("panel.spare") }
        let canvasView = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: screen.frame.size),
                                              screenImage: screenImage ?? NSImage(size: screen.frame.size),
                                              screenCGImage: screenCGImage, detectedWindows: detectedWindows, mode: mode)
        if takesInput { CaptureLatency.mark("canvas.made") }
        canvasView.insertsImage = insertion != nil
        if screenImage == nil {
            canvasView.awaitScreenImage(pixelScale: screen.backingScaleFactor)
            panel.isOpaque = false
            panel.allowsKey = false
        }
        canvasView.cursorSnapshot = cursor
        canvasView.delegate = self
        canvasView.modeBar.onRecordScreen = { [weak self] in self?.switchToScreenRecording() }
        if let embedded {
            canvasView.embedded = EmbeddedCanvasProfile(session: embedded, isPrimary: takesInput,
                                                        preselectsFullScreen: embeddedPreselectsFullScreen && takesInput)
        }
        panel.contentView = canvasView
        if takesInput { CaptureLatency.mark("canvas.set") }

        panels.append(panel)
        panelScreens[ObjectIdentifier(panel)] = screen
        panelDisplays[ObjectIdentifier(panel)] = (screen.frame, screen.backingScaleFactor)
        if takesInput || activeWindow == nil {
            activeWindow = panel
            overlayScreen = screen
        }
        observeDisplayChanges()
        // Nonactivating panels can receive keys without bringing the app's other windows forward.
        if panel.allowsKey, panel === activeWindow {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(canvasView)
        } else {
            panel.orderFrontRegardless()
        }
        if takesInput {
            CaptureLatency.mark("ordered")
            markWhenOnScreen(panel)
        }
        canvasView.animateChromeIn()
        (mode == .window ? NSCursor.pointingHand : NSCursor.crosshair).set()
        return panel
    }

    /// Waits for the overlay to show: an overlay closed before it ever does (the display asleep) stops the wait,
    /// rather than keeping its window and marking a later capture's "onscreen".
    private var onScreenObserver: NSObjectProtocol?

    /// The window server reports the overlay visible: about when its first frame is composited.
    private func markWhenOnScreen(_ panel: NSWindow) {
        stopWaitingForOnScreen()
        guard !panel.occlusionState.contains(.visible) else { CaptureLatency.mark("onscreen"); return }
        onScreenObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel,
                                                                  queue: .main) { [weak self, weak panel] _ in
            guard let panel, panel.occlusionState.contains(.visible) else { return }
            CaptureLatency.mark("onscreen")
            self?.stopWaitingForOnScreen()
        }
    }

    private func stopWaitingForOnScreen() {
        if let onScreenObserver { NotificationCenter.default.removeObserver(onScreenObserver) }
        onScreenObserver = nil
    }

    #if DEBUG
    func markWhenOnScreenForTesting(_ panel: NSWindow) { markWhenOnScreen(panel) }
    var isWaitingForOnScreenForTesting: Bool { onScreenObserver != nil }
    #endif

    /// The frozen images no longer match a display that moved, changed resolution or was disconnected.
    private func observeDisplayChanges() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.panels.isEmpty else { return }
            let current = NSScreen.screens.map { ($0.frame, $0.backingScaleFactor) }
            let stale = self.panelDisplays.values.contains { display in !current.contains { $0.0 == display.frame && $0.1 == display.scale } }
            if stale { self.canvasDidCancel() }
        }
    }

    private func keepSparePanel(_ panel: OverlayPanel) {
        if !spares.contains(where: { $0 === panel }) { spares.append(panel) }
        spareTimer?.invalidate()
        spareTimer = Timer.scheduledTimer(withTimeInterval: Self.spareLifetime, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.spareTimer = nil
            // One per display: those of displays that went away are closed.
            let frames = NSScreen.screens.map(\.frame)
            for spare in self.spares {
                guard frames.contains(spare.frame), !self.dormant.contains(where: { $0.frame == spare.frame }) else { spare.close(); continue }
                self.dormant.append((spare, spare.frame))
                spare.setFrame(NSRect(origin: spare.frame.origin, size: NSSize(width: 1, height: 1)), display: false)
            }
            self.spares.removeAll()
            self.dormant.removeAll { entry in
                guard !frames.contains(entry.frame) else { return false }
                entry.panel.close()
                return true
            }
        }
    }

    /// Once one of the app's windows leaves full screen, macOS no longer shows the panels it had over other apps in full
    /// screen: the overlay took the keyboard there without showing. Such a panel isn't on the active Space, and setting
    /// its collection behavior again doesn't help, so it goes and a new one is made.
    private func dropStrandedPanels() {
        let stranded = (spares + dormant.map(\.panel)).filter { !$0.isOnActiveSpace }
        guard !stranded.isEmpty else { return }
        spares.removeAll { panel in stranded.contains { $0 === panel } }
        dormant.removeAll { entry in stranded.contains { $0 === entry.panel } }
        stranded.forEach { $0.close() }
    }

    private func takeSparePanel(for screen: NSScreen) -> OverlayPanel? {
        dropStrandedPanels()
        if !spares.contains(where: { $0.frame == screen.frame }), let index = dormant.firstIndex(where: { $0.frame == screen.frame }) {
            let panel = dormant.remove(at: index).panel
            panel.setFrame(screen.frame, display: false)
            spares.append(panel)
        }
        guard let index = spares.firstIndex(where: { $0.frame == screen.frame }) else { return nil }
        let panel = spares.remove(at: index)
        panel.allowsKey = true
        panel.isOpaque = true
        panel.level = .screenSaver
        return panel
    }

    func closeOverlay(preservingInsertion: Bool = false) {
        if let embedded, !embedded.isEnding, !embeddedHandingOff, !preservingInsertion {
            // A display change or a failed capture closed a host's overlay: its session ends too.
            self.embedded = nil
            DispatchQueue.main.async { embedded.overlayClosedUnexpectedly() }
        }
        let cancelledInsertion = preservingInsertion ? nil : insertion
        if !preservingInsertion { insertion = nil }
        CaptureLatency.cancel()
        // Every way the overlay leaves the screen (orderOut, a spare closed later) comes through here.
        stopWaitingForOnScreen()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        NSCursor.arrow.set()
        for panel in panels {
            // Ordering a 5K window out makes the window server wait 20–50 ms: the overlay turns invisible at once and
            // leaves the screen on the next turn, after the capture's work has started.
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            // Keys still reaching it meanwhile don't finish or cancel the capture again.
            (panel.contentView as? ScreenshotCanvasView)?.delegate = nil
            (panel.contentView as? ScreenshotCanvasView)?.spokenLabels?.end()
            DispatchQueue.main.async { [weak self] in
                panel.orderOut(nil)
                panel.alphaValue = 1
                panel.ignoresMouseEvents = false
                // The canvas, with its full-screen image, goes; the window stays for the next capture.
                panel.contentView = nil
                self?.keepSparePanel(panel)
            }
        }
        panels.removeAll()
        panelScreens.removeAll()
        panelDisplays.removeAll()
        session += 1
        activeWindow = nil
        overlayScreen = nil
        isCapturing = false
        cancelledInsertion?(.success(nil))
        // After the capture's own work: the next overlay's toolbar.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { OverlayToolbarView.prepareNext() }
    }

    /// Soon after launch: what the first capture shortcut would otherwise do for the first time on its way to the
    /// overlay: first uses of the singletons, the window list, ScreenCaptureKit's list, the bars' drawing and a new
    /// window took 40–60 ms of the first press.
    func prewarm() {
        guard ScreenCaptureManager.shared.hasScreenRecordingPermission else { return }
        _ = ScrollCaptureController.shared.isActive
        RecordingCoordinator.shared.cancelSelection()
        if let screen = NSScreen.main { _ = ScreenCaptureManager.shared.detectOnScreenWindows(for: screen) }
        // The list read at launch can miss NeatShot itself, before its first window is registered.
        ShareableContentCache.refresh()
        prewarmBars()
        // The rest on a later turn, so a click or key meanwhile isn't held up by all of it at once.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.prewarmSelectionDrawing() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { QuickCapturePanel.shared.prewarm() }
        // Each display's overlay window, dormant (see `dormant`): shown once, invisible, so the window server has it.
        for screen in NSScreen.screens where !dormant.contains(where: { $0.frame == screen.frame }) && !spares.contains(where: { $0.frame == screen.frame }) {
            let panel = OverlayPanel(screen: screen)
            panel.setFrame(NSRect(origin: screen.frame.origin, size: NSSize(width: 1, height: 1)), display: false)
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            panel.orderFrontRegardless()
            panel.orderOut(nil)
            panel.alphaValue = 1
            panel.ignoresMouseEvents = false
            dormant.append((panel, screen.frame))
        }
    }

    private static let prewarmSize = NSSize(width: 1200, height: 800)

    /// The overlay's bars drawn once, off screen: their fonts and symbols load now.
    func prewarmBars() {
        let size = Self.prewarmSize
        let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(size: size), screenCGImage: nil, detectedWindows: [])
        canvas.awaitScreenImage(pixelScale: 1)
        if let bitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) { canvas.cacheDisplay(in: canvas.bounds, to: bitmap) }
        OverlayToolbarView.prepareNext()
    }

    /// The overlay drawn in a window as the first capture will draw it, with a selection dragged on it: its frame, size
    /// badge and toolbar, and the window's layers, otherwise load under the user's first selection (the first overlay
    /// took 170 ms to show in checks, its toolbar 30 ms; 30 and 6 ms after this). The window is far off screen, and only
    /// the create-selection path runs, which sets no cursor.
    func prewarmSelectionDrawing() {
        guard !isShowingOverlay else { return }
        let size = Self.prewarmSize
        let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(size: size), screenCGImage: nil, detectedWindows: [])
        canvas.awaitScreenImage(pixelScale: 1)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: canvas.frame.size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.contentView = canvas
        window.orderFrontRegardless()
        let steps: [(NSEvent.EventType, NSPoint)] = [(.leftMouseDown, NSPoint(x: 300, y: 200)), (.leftMouseDragged, NSPoint(x: 600, y: 400)),
                                                     (.leftMouseDragged, NSPoint(x: 900, y: 600)), (.leftMouseUp, NSPoint(x: 900, y: 600))]
        for (type, point) in steps {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { break }
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
            window.displayIfNeeded()
        }
        CATransaction.flush()
        window.orderOut(nil)
        window.contentView = nil
        OverlayToolbarView.prepareNext()
    }

    /// Where a finished overlay's capture goes.
    enum Outcome {
        /// `clipboard`: taken when the capture was asked for, before its document was made (see `CaptureActions.deliver`).
        case delivered(CaptureDocument, then: AfterCapture?, clipboard: ClipboardRequest)
        /// Kept in history without the after-capture actions; a large one is written in the background.
        case recorded(CaptureDocument)
        case pinned(NSImage, screenRect: NSRect, documentID: UUID)
        /// `copiesText`: copied at once, without the window (`AppSettings.copiesTextAtOnce`), unless something newer was copied.
        case recognized(NSImage, copiesText: ClipboardRequest?)
        case beautified(CaptureDocument)
        case scrolling(screen: NSScreen, region: NSRect, first: CGImage, then: AfterCapture?)
    }

    #if DEBUG
    /// Set by checks: outcomes come here instead of reaching history, the clipboard or new windows.
    var outcomeForTesting: ((Outcome) -> Void)?
    /// What the last outcome sent there passed for `CaptureActions.deliver`'s `autoBeautify`.
    private(set) var autoBeautifyForTesting = true

    /// Lets checks drive a canvas in their own off-screen panel as if `begin` had opened it; `others` stand for the
    /// overlays of other displays.
    /// `display`: the frame of the display it froze, to check display changes.
    func adoptForTesting(_ panel: OverlayPanel, others: [OverlayPanel] = [], display: NSRect? = nil, then: AfterCapture?) {
        activeWindow = panel
        panels = [panel] + others
        if let display, let scale = NSScreen.screens.first?.backingScaleFactor {
            panelDisplays[ObjectIdentifier(panel)] = (display, scale)
            observeDisplayChanges()
        }
        overlayScreen = NSScreen.screens.first
        isCapturing = true
        pendingThen = then
        for panel in panels { (panel.contentView as? ScreenshotCanvasView)?.delegate = self }
    }
    #endif

    /// `autoBeautify`: false when ⇧ was held at Done (`CaptureSelection.skipsAutoBeautify`).
    private func send(_ outcome: Outcome, autoBeautify: Bool = true) {
        #if DEBUG
        if let outcomeForTesting { autoBeautifyForTesting = autoBeautify; outcomeForTesting(outcome); return }
        #endif
        switch outcome {
        case .delivered(let document, let then, let clipboard):
            CaptureActions.deliver(document, then: then, clipboard: clipboard, autoBeautify: autoBeautify)
        case .recorded(let document):
            CaptureStore.shared.save(document) { error in
                if let error { CaptureUI.show(error) } else { NotificationCenter.default.post(name: .captureCompleted, object: document.id) }
            }
        case .pinned(let image, let screenRect, let documentID):
            PinManager.shared.pin(image: image, screenRect: screenRect, documentID: documentID)
        case .recognized(let image, let clipboard):
            if let clipboard, let cgImage = image.cgImageValue { InstantText.copy(cgImage, clipboard: clipboard, showing: image) }
            else { OCRWindowController.shared.recognizeAndShow(image: image) }
        case .beautified(let document):
            ProjectEditorController.open(document, inspector: .beautify)
        case .scrolling(let screen, let region, let first, let then):
            ScrollCaptureController.shared.start(screen: screen, region: region, first: first, then: then)
        }
    }

    /// The after-capture action of the capture that is ending. Taken before its document is made: a new capture,
    /// with its own action, can start meanwhile.
    private func takeThen() -> AfterCapture? {
        defer { pendingThen = nil }
        return pendingThen
    }

    /// Closes the overlay at once and hands the selection's document to `body`. A large selection is encoded
    /// off the main thread (a 6K screen takes about half a second), behind any earlier capture still being saved.
    /// `background`: even a small selection is made and delivered off the main thread, so nothing waits for its encoding
    /// and the history write (about a tenth of a second for a 3 MP selection). Every toolbar action uses it.
    private func finish(_ selection: CaptureSelection, background: Bool = false, _ body: @escaping (CaptureDocument) -> Void) {
        closeOverlay()
        selection.makeDocument(background: background) { result in
            do { body(try result.get()) } catch { CaptureUI.show(error) }
        }
    }

    /// Renders a document for a pin or text recognition, off the main thread when large. Queued ahead of the
    /// history save (the same queue), so the result doesn't wait for it.
    private func render(_ document: CaptureDocument, _ body: @escaping (NSImage) -> Void) {
        CaptureWork.run(document, title: L("Preparing screenshot…"), { Result { try document.renderedImage() } }) { image in
            do { body(try image.get()) } catch { CaptureUI.show(error) }
        }
    }

    // MARK: - ScreenshotCanvasDelegate

    func canvasDidCancel() {
        // Right-click with annotations asks for a second one within 2 s, as Esc does (Doodle's double right-click).
        if let embedded { embedded.escapePressed(reason: .doubleRightClick); return }
        pendingThen = nil
        closeOverlay()
    }

    // MARK: Several displays

    func canvasShouldHandleMouseDown(_ canvas: ScreenshotCanvasView) -> Bool {
        guard let current = self.canvas, current !== canvas else { return true }
        // Annotations or text on the other display aren't thrown away by a stray click here.
        guard current.canYieldToOtherDisplay else { return false }
        current.resetForOtherDisplay()
        activate(canvas)
        return true
    }

    func canvasPointerDidEnter(_ canvas: ScreenshotCanvasView) {
        if let current = self.canvas, current !== canvas {
            // The keyboard follows the pointer unless a selection is held on the other display.
            guard current.isIdleForOtherDisplay else { return }
            // The window it highlighted isn't what Return would capture any more.
            current.resetForOtherDisplay()
            activate(canvas)
        } else if let panel = canvas.window as? OverlayPanel, panel.isVisible, panel.allowsKey, !panel.isKeyWindow {
            // Back from where a click may have activated another app: take the keyboard again.
            panel.makeKey()
        }
    }

    func canvasDidSwitchMode(_ canvas: ScreenshotCanvasView, to mode: CaptureMode) {
        self.mode = mode
        embedded?.modeChanged(mode)
        if mode == .text { CaptureRecognition.prewarm() }
        for panel in panels { (panel.contentView as? ScreenshotCanvasView).map { if $0 !== canvas { $0.followMode(mode) } } }
    }

    private func activate(_ canvas: ScreenshotCanvasView) {
        guard let panel = canvas.window as? OverlayPanel, panels.contains(where: { $0 === panel }) else { return }
        activeWindow = panel
        overlayScreen = panelScreens[ObjectIdentifier(panel)]
        panel.escapeTarget = embedded == nil ? nil : canvas
        if panel.allowsKey {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(canvas)
        }
    }

    func canvasDidFinish(_ selection: CaptureSelection, selectionRectInScreen: NSRect) {
        if finishInsertion(selection) { return }
        if let embedded {
            if canvas?.mode == .text {
                finishEmbeddedText(selection, session: embedded)
            } else if let canvas, canvas.isSelectionLocked {
                embedded.perform(embedded.doneExit)
            } else if let canvas {
                // ↩ on a highlighted window or area: annotate it first.
                canvas.selectionRect = NSRect(origin: NSPoint(x: selectionRectInScreen.minX - (canvas.window?.frame.minX ?? 0),
                                                              y: selectionRectInScreen.minY - (canvas.window?.frame.minY ?? 0)),
                                              size: selectionRectInScreen.size)
                canvas.lockSelection()
                canvas.layoutChrome()
            }
            return
        }
        DeliveryLatency.start(selection.windowID == nil ? "done" : "window.done", at: NSApp.currentEvent?.timestamp)
        let then = takeThen(), clipboard = ClipboardRequest()
        if let windowID = selection.windowID { finishWindow(selection, windowID: windowID, then: then, clipboard: clipboard); return }
        let autoBeautify = !selection.skipsAutoBeautify
        finish(selection, background: true) { [weak self] document in
            DeliveryLatency.mark("document")
            self?.send(.delivered(document, then: then, clipboard: clipboard), autoBeautify: autoBeautify)
        }
    }

    /// A window clicked in area mode is captured live, as window mode does: rounded corners on transparency, with
    /// the shadow when that's on. The pointer is the one frozen with the screen; the frozen crop is the fallback.
    private func finishWindow(_ selection: CaptureSelection, windowID: CGWindowID, then: AfterCapture?, clipboard: ClipboardRequest) {
        closeOverlay()
        isCapturing = true
        let release = CaptureWork.hold()
        captureWindowImage(windowID, showsCursor: false) { [weak self] image, scale, shape in
            defer { release() }
            guard let self else { return }
            self.isCapturing = false
            let live = image.flatMap { WindowCapture.selection(selection, replacingWith: $0, scale: scale, shape: shape) }
            (live ?? selection).makeDocument(background: true) { [weak self] result in
                DeliveryLatency.mark("document")
                do { self?.send(.delivered(try result.get(), then: then, clipboard: clipboard), autoBeautify: !selection.skipsAutoBeautify) }
                catch { CaptureUI.show(error) }
            }
        }
    }

    #if DEBUG
    /// Set by checks, which can't capture the screen: stands in for ScreenCaptureKit's window capture (id, shadow).
    var windowImageForTesting: ((CGWindowID, Bool) -> (CGImage?, CGFloat))?
    #endif

    /// The window's image and pixels per point, and where the window is inside the shadow that came with it.
    private func captureWindowImage(_ windowID: CGWindowID, showsCursor: Bool? = nil, completion: @escaping (CGImage?, CGFloat, WindowCapture.Shape?) -> Void) {
        let shadow = AppSettings.shared.windowCaptureShadow
        #if DEBUG
        if let windowImageForTesting {
            let (image, scale) = windowImageForTesting(windowID, shadow)
            // As a real capture is measured: a shape only for a window inside a shadow.
            let shape = image.flatMap { image in
                WindowCapture.shape(of: image).flatMap { CGFloat(image.width) - $0.body.width > 2 || CGFloat(image.height) - $0.body.height > 2 ? $0 : nil }
            }
            DispatchQueue.main.async { completion(image, scale, shadow ? shape : nil) }
            return
        }
        #endif
        ScreenCaptureManager.shared.captureShapedWindow(windowID, showsCursor: showsCursor, includesShadow: shadow, completion: completion)
    }

    func canvasDidRequestScrollingCapture(region: NSRect, firstFrame: CGImage) {
        guard let screen = overlayScreen else { canvasDidCancel(); return }
        if let embedded {
            self.embedded = nil
            embedded.handedOffToScrolling()
        }
        let then = takeThen()
        closeOverlay()
        send(.scrolling(screen: screen, region: region, first: firstFrame, then: then))
    }

    func canvasDidRequestSave(_ selection: CaptureSelection) {
        if finishInsertion(selection) { return }
        // The toolbar's Save is the user's explicit choice and wins over the automation default.
        pendingThen = nil
        let clipboard = ClipboardRequest()
        if let windowID = selection.windowID { finishWindow(selection, windowID: windowID, then: .save, clipboard: clipboard); return }
        finish(selection, background: true) { [weak self] in self?.send(.delivered($0, then: .save, clipboard: clipboard)) }
    }

    func canvasDidRequestPin(_ selection: CaptureSelection, selectionRectInScreen: NSRect) {
        if finishInsertion(selection) { return }
        pendingThen = nil
        finish(selection, background: true) { [weak self] document in
            // The pin stays where the selection was.
            self?.render(document) { self?.send(.pinned($0, screenRect: selectionRectInScreen, documentID: document.id)) }
            self?.send(.recorded(document))
        }
    }

    func canvasDidRequestOCR(_ selection: CaptureSelection) {
        if finishInsertion(selection) { return }
        if let embedded { finishEmbeddedText(selection, session: embedded); return }
        // Text mode only reads the selection; the toolbar button also keeps the capture.
        let keeps = canvas?.mode != .text
        // Capture Text can copy the text at once instead; the toolbar button always opens the window.
        let clipboard = !keeps && AppSettings.shared.copiesTextAtOnce ? ClipboardRequest() : nil
        pendingThen = nil
        finish(selection, background: true) { [weak self] document in
            self?.render(document) { self?.send(.recognized($0, copiesText: clipboard)) }
            if keeps { self?.send(.recorded(document)) }
        }
    }

    /// Recognize Text inside a host works as in NeatShot (the text copied at once, or its window); the session ends with it.
    private func finishEmbeddedText(_ selection: CaptureSelection, session: EmbeddedCaptureSession) {
        let clipboard = AppSettings.shared.copiesTextAtOnce ? ClipboardRequest() : nil
        handOffEmbedded { self.embedded = nil }
        selection.makeDocument(background: true) { [weak self] result in
            guard let document = try? result.get() else { return }
            self?.render(document) { self?.send(.recognized($0, copiesText: clipboard)) }
        }
        session.end(EmbeddedCapture.Result(exit: .recognizeText, closeReason: .exit, mode: .text))
    }

    func canvasDidRequestBeautify(_ selection: CaptureSelection) {
        if finishInsertion(selection) { return }
        pendingThen = nil
        finish(selection, background: true) { [weak self] document in
            var document = document
            document.beautify = AppSettings.shared.defaultBeautify
            self?.send(.recorded(document))
            self?.send(.beautified(document))
        }
    }

    func canvasDidPickWindow(_ window: DetectedWindow) {
        guard let canvas else { return }
        if let profile = canvas.embedded { profile.select(window); return }
        DeliveryLatency.start("window", at: NSApp.currentEvent?.timestamp)
        // The frozen pixels are the fallback, encoded only when the live capture fails. Cropped now (it copies
        // nothing), so the canvas and its full-screen copies go with the overlay.
        let fallback = try? canvas.selection(for: window.frame, window: window)
        let clipboard = ClipboardRequest()
        closeOverlay()
        isCapturing = true
        let release = CaptureWork.hold()
        captureWindowImage(window.windowID) { [weak self] image, scale, shape in
            defer { release() }
            guard let self else { return }
            // Encoding may wait behind a long background save: the after-capture action is taken now, as for full screen.
            let then = self.takeThen()
            self.isCapturing = false
            let failed = { CaptureUI.showCaptureFailed(retry: { [weak self] in self?.start(.window) }) }
            let useFrozenPixels = { [weak self] in
                guard let fallback else { failed(); return }
                fallback.makeDocument { result in
                    guard let document = try? result.get() else { failed(); return }
                    self?.send(.delivered(document, then: then, clipboard: clipboard))
                }
            }
            guard let image, scale > 0 else { useFrozenPixels(); return }
            CaptureDocument.make(image: image, logicalSize: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale),
                                 title: window.title.isEmpty ? window.ownerName : window.title, kind: .window,
                                 sourceApp: window.ownerName.isEmpty ? nil : window.ownerName) { [weak self] result in
                guard var document = try? result.get() else { useFrozenPixels(); return }
                // The shadow stays apart from the window, to be turned off later.
                document.windowShadow = shape?.shadow(imageHeight: image.height, scale: scale)
                DeliveryLatency.mark("document")
                self?.send(.delivered(document, then: then, clipboard: clipboard))
            }
        }
    }

    func canvasDidRequestRestart(mode: CaptureMode, delay: TimeInterval) {
        if let embedded {
            // The delay menu: the overlay opens again after the countdown, in the same session.
            handOffEmbedded { self.embedded = nil }
            Toast.show(L("Capturing in %d s", Int(delay.rounded(.up))), symbol: "timer", duration: 0.95)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                Toast.hide()
                guard !embedded.isFinished else { return }
                if self?.startEmbedded(embedded, mode: EmbeddedCapture.Mode(mode)) != true { embedded.cancel(reason: .failed) }
            }
            return
        }
        let then = pendingThen
        closeOverlay()
        start(mode, delay: delay, then: then)
    }

    /// Record Screen in the mode bar: the recording overlay takes over, on the live screen.
    func switchToScreenRecording() {
        pendingThen = nil
        let screen = overlayScreen, closing = panels
        if let embedded {
            handOffEmbedded { self.embedded = nil }
            closing.forEach { $0.orderOut(nil) }
            embedded.startRecording(on: screen)
            return
        }
        closeOverlay()
        // Off screen now, not on the next turn, so the recording overlay is the front window when it takes the keyboard.
        closing.forEach { $0.orderOut(nil) }
        // Fresh, in pick mode: the click that picked a window here picks one there, whatever was recorded last.
        RecordingCoordinator.shared.begin(on: screen, restoringLastSource: false)
    }

    func canvasDidRequestRecording() {
        pendingThen = nil
        closeOverlay()
        StepRecorder.shared.start()
    }
}
