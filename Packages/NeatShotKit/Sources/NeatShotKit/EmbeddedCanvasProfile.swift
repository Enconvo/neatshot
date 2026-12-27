import Cocoa

/// The capture canvas inside a host app (`EmbeddedCapture`): its toolbar, keys and exits, and Doodle's extras
/// (eraser, whiteboard, cursor highlight, continuous width, held Option and the Dictation key for spoken labels).
/// Set as `ScreenshotCanvasView.embedded`; NeatShot's own captures never have one.
final class EmbeddedCanvasProfile {
    weak var session: EmbeddedCaptureSession?
    private(set) weak var canvas: ScreenshotCanvasView?
    /// The overlay under the pointer as the capture opened: it takes input and preselects for full screen.
    let isPrimary: Bool
    let preselectsFullScreen: Bool
    private(set) var toolbar: EmbeddedToolbarView!
    private let cursorHighlightView = EmbeddedCursorHighlightView()
    let spokenLabels: EmbeddedSpokenLabels
    private var monitor: Any?
    /// Erasing: each annotation the pointer touches goes; one undo step per drag.
    private(set) var isErasing = false
    private var erasedThisDrag = false
    /// The whiteboard's white board stands in for the screen; what was under it comes back when it is turned off.
    private var beforeWhiteboard: (image: NSImage, cgImage: CGImage?, awaiting: Bool)?
    /// A held or toggled key (left Option, the host's Dictation key) listening for a label or for text at the caret.
    private var heldKey: (trigger: String, downAt: Date)?
    private weak var keyLabel: SpokenLabelSession?
    private var caretRecognizer: SpokenLabelRecognizer?

    init(session: EmbeddedCaptureSession, isPrimary: Bool, preselectsFullScreen: Bool) {
        self.session = session
        self.isPrimary = isPrimary
        self.preselectsFullScreen = preselectsFullScreen
        self.spokenLabels = EmbeddedSpokenLabels(session: session)
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        caretRecognizer?.cancel()
    }

    var state: EmbeddedToolbarState {
        get { session?.toolbarState ?? EmbeddedToolbarState(options: EmbeddedCapture.Options()) }
        set { session?.toolbarState = newValue; toolbar?.update() ; cursorHighlightView.color = newValue.color }
    }

    // MARK: Attaching

    func attach(to canvas: ScreenshotCanvasView) {
        self.canvas = canvas
        if isPrimary || session?.profile == nil { session?.profile = self }
        canvas.modeBar.embeddedLayout = true
        let toolbar = EmbeddedToolbarView(profile: self)
        toolbar.isHidden = true
        canvas.addSubview(toolbar)
        self.toolbar = toolbar
        cursorHighlightView.color = state.color
        cursorHighlightView.isHidden = true
        canvas.addSubview(cursorHighlightView)
        // Doodle's first tool, and the remembered color.
        canvas.toolbar.selectedColor = state.color
        canvas.toolbar.selectTool(.arrow)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp]) { [weak self] event in
            self?.monitored(event) ?? event
        }
        if state.whiteboard { DispatchQueue.main.async { [weak self] in self?.setWhiteboard(true, report: false) } }
        if preselectsFullScreen {
            DispatchQueue.main.async { [weak self] in self?.selectWholeDisplay() }
        }
    }

    /// Full Screen opens with the whole display selected, ready to annotate.
    func selectWholeDisplay() {
        guard let canvas else { return }
        canvas.selectionRect = canvas.bounds
        canvas.lockSelection()
        canvas.layoutChrome()
    }

    /// Window mode: the picked window becomes the selection, to annotate, rather than being captured at once.
    func select(_ window: DetectedWindow) {
        guard let canvas else { return }
        canvas.selectedWindow = window
        canvas.selectionRect = window.frame.intersection(canvas.bounds)
        canvas.lockSelection()
        canvas.layoutChrome()
    }

    // MARK: Toolbar

    var chromeRects: [CGRect] {
        guard let toolbar, !toolbar.isHidden else { return [] }
        return [toolbar.frame] + (toolbar.popover.map { [$0.frame] } ?? [])
    }

    func layoutToolbar(visible: Bool) {
        guard let canvas, let toolbar else { return }
        if visible, let labels = canvas.spokenLabels, labels.embedded == nil {
            labels.embedded = spokenLabels
            labels.onAvailabilityChange = { [weak self] _ in self?.toolbar?.update() }
        }
        toolbar.isHidden = !visible
        if !visible { toolbar.closePopover(); return }
        toolbar.update()
        toolbar.place(selection: canvas.selectionRect, in: canvas.bounds)
    }

    /// The continuous width for tools that draw a stroke; the others keep their sizes.
    func lineWidth(for tool: AnnotationTool) -> CGFloat? {
        switch tool {
        case .arrow, .line, .brush, .rectangle, .ellipse: return state.lineWidth
        default: return nil
        }
    }

    var selectedTool: AnnotationTool? { canvas?.toolbar.selectedTool }

    func choose(_ tool: AnnotationTool?) {
        isErasing = false
        canvas?.toolbar.selectTool(tool)
        toolbar?.update()
    }

    func chooseEraser() {
        canvas?.toolbar.selectTool(nil)
        isErasing = true
        NSCursor.crosshair.set()
        toolbar?.update()
    }

    func setColor(_ color: NSColor) {
        state.color = color
        canvas?.toolbar.selectedColor = color
        canvas?.toolbarDidSelectColor(color)
    }

    func setLineWidth(_ width: CGFloat) {
        let width = min(max(width, EmbeddedToolbarState.lineWidths.lowerBound), EmbeddedToolbarState.lineWidths.upperBound)
        state.lineWidth = (width * 2).rounded() / 2
        canvas?.restyleSelection { item in
            if [.arrow, .line, .brush, .rectangle, .ellipse].contains(item.tool) { item.lineWidth = state.lineWidth }
        }
        canvas?.needsDisplay = true
    }

    func toggleSpeak() {
        canvas?.spokenLabels?.toggle()
        toolbar?.update()
    }

    func toggleCursorHighlight() {
        state.cursorHighlight.toggle()
        if !state.cursorHighlight { cursorHighlightView.isHidden = true }
    }

    // MARK: Whiteboard

    func toggleWhiteboard() { setWhiteboard(!state.whiteboard, report: true) }

    private func setWhiteboard(_ on: Bool, report: Bool) {
        guard let canvas else { return }
        if report { state.whiteboard = on }
        if on {
            guard beforeWhiteboard == nil else { return }
            beforeWhiteboard = (canvas.screenImage, canvas.screenCGImage, canvas.isAwaitingScreenImage)
            let scale = max(1, canvas.pixelScale)
            guard let white = Self.whiteImage(width: Int(canvas.bounds.width * scale), height: Int(canvas.bounds.height * scale)) else { return }
            canvas.setScreenImage(NSImage(cgImage: white, size: canvas.bounds.size), cgImage: white)
        } else {
            guard let before = beforeWhiteboard else { return }
            beforeWhiteboard = nil
            if before.awaiting {
                canvas.awaitScreenImage(pixelScale: canvas.pixelScale)
            } else if let cg = before.cgImage {
                canvas.setScreenImage(before.image, cgImage: cg)
            }
        }
        canvas.needsDisplay = true
    }

    static func whiteImage(width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// A frozen overlay's display image arrived after the overlay showed: the whiteboard stays over it.
    func screenImageArrived() {
        guard state.whiteboard else { return }
        beforeWhiteboard = nil
        setWhiteboard(true, report: false)
    }

    // MARK: Image

    func insertImage() {
        guard let canvas else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        let response = panel.runModal()
        canvas.window?.makeKeyAndOrderFront(nil)
        canvas.window?.makeFirstResponder(canvas)
        guard response == .OK, let url = panel.url, let data = ImageLayer.layer(contentsOf: url) else { return }
        let area = canvas.selectionRect
        let limit = NSSize(width: area.width * 0.8, height: area.height * 0.8)
        guard let item = ImageLayer.item(data, centeredAt: NSPoint(x: area.midX, y: area.midY), pixelsPerPoint: max(1, canvas.pixelScale), limit: limit) else {
            NSSound.beep()
            return
        }
        choose(nil)
        canvas.addAnnotation(item)
    }

    // MARK: Clear

    /// Delete: the selected annotation, or every annotation when none is selected.
    func deletePressed() {
        guard let canvas else { return }
        if canvas.selectedAnnotationID != nil {
            canvas.deleteSelectedAnnotation()
            return
        }
        guard !canvas.annotations.isEmpty else { return }
        canvas.pushUndo()
        canvas.annotations.removeAll()
        canvas.updateUndoState()
        canvas.needsDisplay = true
    }

    // MARK: Keys

    func handleKey(_ event: NSEvent) -> Bool {
        guard let canvas, let session else { return false }
        // Before a selection: Esc closes; NeatShot handles the rest (arrows, ↩ on a highlighted window, Tab).
        guard canvas.isSelectionLocked else {
            if event.keyCode == 53 {
                session.escapePressed(reason: .esc)
                return true
            }
            return false
        }
        if toolbar.popover != nil, event.keyCode == 53 { toolbar.closePopover(); return true }
        guard let action = EmbeddedKeys.action(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                               modifiers: event.modifierFlags, swapsReturn: session.options.swapsReturn) else { return false }
        perform(action)
        return true
    }

    func perform(_ action: EmbeddedKeyAction) {
        guard let session else { return }
        switch action {
        case .send: session.perform(.sendToHost)
        case .sendNewChat: session.perform(session.newChatExit)
        case .done: session.perform(session.doneExit)
        case .copy: session.perform(.copy)
        case .saveAs: session.perform(.save)
        case .escape: session.escapePressed(reason: .esc)
        case .delete: deletePressed()
        case .tool(let tool): choose(tool)
        case .select: choose(nil)
        case .eraser: chooseEraser()
        case .image: insertImage()
        case .whiteboard: toggleWhiteboard()
        case .cursorHighlight: toggleCursorHighlight()
        case .colorPopover: toolbar.togglePopover()
        }
    }

    /// Left Option held (or tapped twice) speaks a label for the newest shape.
    func flagsChanged(_ event: NSEvent) {
        guard event.keyCode == 58 else { return } // left Option
        let down = event.modifierFlags.contains(.option)
        // Always deliver key-up for an active left-Option hold even if Shift/Command/Control is down (V07).
        if !down, heldKey?.trigger == "left_option" {
            keyChanged(down: false, trigger: "left_option")
            return
        }
        let others = event.modifierFlags.intersection([.command, .shift, .control])
        guard others.isEmpty else { return }
        keyChanged(down: down, trigger: "left_option")
    }

    func dictationKey(down: Bool) { keyChanged(down: down, trigger: "dictation_hotkey") }

    /// Hold to talk, or tap once to start and again to stop.
    private func keyChanged(down: Bool, trigger: String) {
        let listening = keyLabel?.phase == .listening || caretRecognizer != nil
        if down {
            if listening { stopKeyListening(); return }
            heldKey = (trigger, Date())
            startKeyListening(trigger: trigger)
        } else if let held = heldKey, held.trigger == trigger {
            heldKey = nil
            // A short tap keeps listening until the next press.
            if Date().timeIntervalSince(held.downAt) > 0.35 { stopKeyListening() }
        }
    }

    private func startKeyListening(trigger: String) {
        guard let canvas else { return }
        if let editor = canvas.textEditor {
            // Words go in at the caret of the text being typed.
            guard let host = EmbeddedCapture.spokenLabelHost else { NSSound.beep(); return }
            let recognizer = host.makeRecognizer()
            recognizer.onFinal = { [weak self, weak editor] result in
                self?.caretRecognizer = nil
                if case .success(let text) = result, let editor, !text.isEmpty {
                    editor.insertText(text, replacementRange: editor.selectedRange())
                } else if case .failure(let failure) = result {
                    Toast.show(SpokenLabelFailure.host(failure).message, symbol: "mic.slash")
                }
            }
            caretRecognizer = recognizer
            recognizer.start()
            return
        }
        guard let shape = canvas.spokenLabelAnnotations.last(where: { $0.spokenLabelAnchor != nil }),
              let labels = canvas.spokenLabels else { NSSound.beep(); return }
        keyLabel = labels.startLabel(for: shape.id, trigger: trigger)
        if keyLabel == nil { NSSound.beep() }
    }

    private func stopKeyListening() {
        heldKey = nil
        if let caretRecognizer { caretRecognizer.finish(); return }
        keyLabel?.finish()
        keyLabel = nil
    }

    // MARK: Mouse

    func mouseDown(at point: NSPoint, event: NSEvent) -> Bool {
        if toolbar?.popover != nil { toolbar.closePopover(); return true }
        guard isErasing else { return false }
        erasedThisDrag = false
        erase(at: point)
        return true
    }

    func mouseDragged(to point: NSPoint) -> Bool {
        guard isErasing else { return false }
        erase(at: point)
        return true
    }

    func mouseUp(at point: NSPoint) -> Bool { isErasing }

    private func erase(at point: NSPoint) {
        guard let canvas else { return }
        var removed = false
        while let index = canvas.annotationIndex(at: point) {
            if !erasedThisDrag { canvas.pushUndo(); erasedThisDrag = true }
            canvas.annotations.remove(at: index)
            removed = true
        }
        if removed {
            canvas.selectedAnnotationID = nil
            canvas.updateUndoState()
            canvas.needsDisplay = true
        }
    }

    private func monitored(_ event: NSEvent) -> NSEvent? {
        guard let canvas, event.window === canvas.window else { return event }
        let point = canvas.convert(event.locationInWindow, from: nil)
        switch event.type {
        case .scrollWheel where event.modifierFlags.contains(.command) && canvas.isSelectionLocked:
            // ⌘ + scroll: the line width, as in Doodle.
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 10 : event.scrollingDeltaY
            setLineWidth(state.lineWidth + delta * 0.5)
            return nil
        case .mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp:
            let shows = state.cursorHighlight && canvas.isSelectionLocked && canvas.selectionRect.contains(point)
                && !(toolbar?.frame.contains(point) ?? false)
            cursorHighlightView.isHidden = !shows
            if shows {
                cursorHighlightView.pressed = event.type == .leftMouseDown || event.type == .leftMouseDragged
                cursorHighlightView.center(at: point)
            }
            if isErasing, event.type == .mouseMoved, canvas.selectionRect.contains(point) { NSCursor.crosshair.set() }
        default: break
        }
        return event
    }

    // MARK: Export

    /// Before rendering: the text being typed is kept, and a live overlay gets its display's pixels at once.
    func prepareForExport() {
        guard let canvas else { return }
        toolbar?.closePopover()
        canvas.commitTextEditor()
        guard canvas.isAwaitingScreenImage, let window = canvas.window, let screen = window.screen else { return }
        guard let image = Self.grabBelow(window: window, screen: screen) else { return }
        canvas.setScreenImage(NSImage(cgImage: image, size: screen.frame.size), cgImage: image)
    }

    /// The display under `window`, without it or anything above it, made at once (ScreenCaptureKit answers later).
    static func grabBelow(window: NSWindow, screen: NSScreen) -> CGImage? {
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let handle = dlopen(nil, RTLD_LAZY), let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: Create.self)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let frame = screen.frame
        let rect = CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
        let belowWindow: UInt32 = 1 << 2 // kCGWindowListOptionOnScreenBelowWindow
        let bestResolution: UInt32 = 1 << 3 // kCGWindowImageBestResolution
        guard let below = window.cgWindowID else { return nil }
        return create(rect, belowWindow, below, bestResolution)?.takeRetainedValue()
    }
}

/// Doodle's cursor highlight: a soft disc around the pointer, a ring while pressed. On screen only, never captured.
final class EmbeddedCursorHighlightView: NSView {
    var color: NSColor = .systemRed { didSet { needsDisplay = true } }
    var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }

    init() { super.init(frame: NSRect(x: 0, y: 0, width: 56, height: 56)) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func center(at point: NSPoint) {
        setFrameOrigin(NSPoint(x: point.x - frame.width / 2, y: point.y - frame.height / 2))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        if pressed {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 10, dy: 10))
            ring.lineWidth = 3
            color.withAlphaComponent(0.75).setStroke()
            ring.stroke()
        } else {
            let disc = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
            color.withAlphaComponent(0.12).setFill()
            disc.fill()
            disc.lineWidth = 1
            color.withAlphaComponent(0.25).setStroke()
            disc.stroke()
        }
    }
}

/// Spoken labels inside a host: its recognizer, switch, hint and analytics (`SpokenLabelController.embedded`).
final class EmbeddedSpokenLabels {
    weak var session: EmbeddedCaptureSession?
    private var hintReported = false

    init(session: EmbeddedCaptureSession) { self.session = session }

    var microphoneDenied: Bool { session?.options.microphoneDenied ?? false }
    /// Off while recording: the microphone narrates then.
    var speaksAfterEachShape: Bool { (session?.toolbarState.speakAfterEachShape ?? false) && session?.mode != .recording }
    var hasRecognizer: Bool { EmbeddedCapture.spokenLabelHost != nil }
    var showsHint: Bool { session?.options.showsSpokenLabelHint ?? false }
    var placement: ((CGSize, SpokenLabelHostAnchor, CGRect, [CGRect]) -> CGPoint)? { EmbeddedCapture.spokenLabelHost?.placement }

    func makeRecognizer() -> SpokenLabelRecognizer? { EmbeddedCapture.spokenLabelHost?.makeRecognizer() }

    func toggle() { session?.toolbarState.speakAfterEachShape.toggle() }

    func onHintShown() {
        guard !hintReported else { return }
        hintReported = true
        session?.onEvent(.spokenLabelHintShown)
    }

    func ended(_ label: SpokenLabelSession, _ outcome: SpokenLabelSession.Outcome, _ shape: AnnotationItem?) {
        let report = Self.report(outcome)
        if case .heard(let words) = outcome, !words.isEmpty { session?.spokenLabels.append(words) }
        session?.onEvent(.spokenLabelEnded(trigger: label.trigger, outcome: report.outcome, target: Self.kind(of: shape),
                                           chars: report.chars, durationMs: Int(Date().timeIntervalSince(label.startedAt) * 1000),
                                           failure: report.failure))
    }

    static func report(_ outcome: SpokenLabelSession.Outcome) -> (outcome: String, chars: Int, failure: String?) {
        switch outcome {
        case .heard(let words): return words.isEmpty ? ("empty", 0, nil) : ("added", words.count, nil)
        case .empty: return ("empty", 0, nil)
        case .cancelled: return ("cancelled", 0, nil)
        case .failed(let failure): return ("failed", 0, failure.reportName)
        }
    }

    /// The shape's kind in Doodle's words, for the host's analytics.
    static func kind(of shape: AnnotationItem?) -> String {
        guard let shape else { return "none" }
        switch shape.tool {
        case .arrow: return "arrow"
        case .line: return "line"
        case .brush: return "pen"
        case .highlighter: return "highlighter"
        case .rectangle: return "rectangle"
        case .ellipse: return "ellipse"
        case .step: return "counter"
        case .text: return "text"
        case .mosaic: return "mosaic"
        case .blur: return "blur"
        case .spotlight: return "spotlight"
        case .image: return "image"
        }
    }
}

extension SpokenLabelFailure {
    /// The failure as the host's analytics name it: a fixed vocabulary (`SpokenLabelHostFailure.rawValue` for the host's).
    var reportName: String {
        switch self {
        case .host(let failure): return failure.rawValue
        case .microphoneUnavailable: return "microphone_unavailable"
        case .notHeard: return "not_heard"
        case .offline: return "offline"
        case .invalidAPIKey: return "invalid_api_key"
        case .permissionDenied: return "permission_denied"
        case .accountBilling: return "account_billing"
        case .rateLimited: return "rate_limited"
        case .unavailable: return "unavailable"
        case .keychainUnavailable: return "keychain_unavailable"
        case .onDeviceUnavailable: return "on_device_unavailable"
        }
    }
}
