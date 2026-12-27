import Cocoa

/// NeatShot inside a host app (`EmbeddedCapture`, Enconvo): the key map and its ↩/⇧↩ swap, the double Esc that
/// discards annotations, the remembered toolbar state, continuous line widths, the host's spoken-label recognizer with a
/// fake in place of the host's, the features and default keys the host offers, and the host's translations.
/// Nothing opens an overlay or reaches the microphone.
func runEmbeddedCaptureChecks() throws {
    embeddedKeyChecks()
    embeddedDiscardChecks()
    embeddedToolbarStateChecks()
    try embeddedLineWidthChecks()
    embeddedSpokenLabelChecks()
    embeddedFeatureChecks()
    embeddedLocalizationChecks()
    embeddedPenChecks()
    embeddedToolbarPlacementChecks()
    embeddedCanvasChecks()
    embeddedTextAndStepChecks()
    embeddedBoardChecks()
    embeddedSaveFormatAndSettingsChecks()
    embeddedDoneShowsCardChecks()
    embeddedEscapeRoutingChecks()
}

private func key(_ code: UInt16, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = [], swaps: Bool = false) -> EmbeddedKeyAction? {
    EmbeddedKeys.action(keyCode: code, characters: characters, modifiers: modifiers, swapsReturn: swaps)
}

private func embeddedKeyChecks() {
    check(key(36) == .send && key(76) == .send, "↩ and Enter send to the host")
    check(key(36, "", .command) == .sendNewChat && key(76, "", .command) == .sendNewChat, "⌘↩ asks for a new chat")
    check(key(36, "", .shift) == .done, "⇧↩ is Done")
    check(key(36, "", swaps: true) == .done && key(36, "", .shift, swaps: true) == .send && key(36, "", .command, swaps: true) == .sendNewChat,
          "swapping ↩ and ⇧↩ leaves ⌘↩ as it was")
    check(key(36, "", [.option]) == nil, "⌥↩ isn't an exit")
    check(key(8, "c", .command) == .copy && key(1, "s", .command) == .saveAs && key(1, "s", [.command, .shift]) == .saveAs, "⌘C copies, ⌘S saves as")
    check(key(53) == .escape && key(51) == .delete && key(117) == .delete, "Esc and Delete")
    let letters: [(String, EmbeddedKeyAction)] = [
        ("a", .tool(.arrow)), ("l", .tool(.line)), ("p", .tool(.brush)), ("h", .tool(.highlighter)), ("r", .tool(.rectangle)),
        ("o", .tool(.ellipse)), ("n", .tool(.step)), ("t", .tool(.text)), ("m", .tool(.mosaic)), ("u", .tool(.blur)),
        ("f", .tool(.spotlight)), ("v", .select), ("e", .eraser), ("i", .image), ("b", .whiteboard), ("k", .cursorHighlight),
        ("c", .colorPopover),
    ]
    check(letters.allSatisfy { key(0, $0.0) == $0.1 && key(0, $0.0.uppercased()) == $0.1 }, "the plan's tool letters, either case")
    check(key(0, "a", .command) == nil && key(0, "z", .command) == nil && key(0, "x") == nil, "other keys fall through to NeatShot's handling")
    check(Set(EmbeddedKeys.letters.keys).count == letters.count, "each letter does one thing")
}

private func embeddedDiscardChecks() {
    var guarded = EmbeddedDiscardGuard()
    let now = Date()
    check(guarded.press(hasAnnotations: false, now: now), "without annotations one Esc closes")
    check(!guarded.press(hasAnnotations: true, now: now), "with annotations the first Esc only warns")
    check(guarded.press(hasAnnotations: true, now: now.addingTimeInterval(1.5)), "a second within 2 s discards")
    check(!guarded.press(hasAnnotations: true, now: now.addingTimeInterval(2)), "after discarding, the next press warns again")
    check(!guarded.press(hasAnnotations: true, now: now.addingTimeInterval(4.5)), "a press more than 2 s later warns again")
    check(guarded.press(hasAnnotations: true, now: now.addingTimeInterval(5)), "and its second closes")
}

private func embeddedToolbarStateChecks() {
    var options = EmbeddedCapture.Options()
    var state = EmbeddedToolbarState(options: options)
    check(state.color == EmbeddedToolbarState.palette[0] && state.lineWidth == EmbeddedToolbarState.defaultLineWidth && state.cursorHighlight
          && !state.whiteboard && state.speakAfterEachShape, "defaults: Doodle's red, 4 pt, cursor highlight on, labels on")
    options.lineWidth = 99
    options.whiteboard = true
    options.cursorHighlight = false
    state = EmbeddedToolbarState(options: options)
    check(state.lineWidth == EmbeddedToolbarState.lineWidths.upperBound && state.whiteboard && !state.cursorHighlight,
          "the host's remembered state, with the width kept to the slider's range")

    // Every change is reported once, so the host can remember it.
    var events: [EmbeddedCapture.Event] = []
    let session = EmbeddedCaptureSession(options: EmbeddedCapture.Options(), onEvent: { events.append($0) }, completion: { _ in })
    session.toolbarState.lineWidth = 8
    session.toolbarState.lineWidth = 8
    session.toolbarState.whiteboard = true
    let widths = events.compactMap { event -> CGFloat? in
        if case let .toolbarStateChanged(_, width, _, _, _) = event { return width }
        return nil
    }
    check(widths == [8, 8], "each toolbar change is reported, and setting the same value again isn't")
    check(session.doneExit == .done, "Done copies and shows the corner overlay")
    var returning = EmbeddedCapture.Options()
    returning.returnsToHost = true
    check(EmbeddedCaptureSession(options: returning, onEvent: { _ in }, completion: { _ in }).doneExit == .sendToHost,
          "opened from the host's window, Done sends too")
    check(session.finishNow(.sendToHost, reason: .host) == nil, "finishing without a selection gives nothing")
    check(session.newChatExit == .sendToHost, "a host that offers no new chat gets ⌘↩ as a plain send")
    var newChat = EmbeddedCapture.Options()
    newChat.newChatTitle = "Ask in a New Chat"
    check(EmbeddedCaptureSession(options: newChat, onEvent: { _ in }, completion: { _ in }).newChatExit == .sendToHostNewChat,
          "one that offers it gets a new chat")
}

private func embeddedLineWidthChecks() throws {
    var item = AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: .zero, endPoint: NSPoint(x: 100, y: 100))
    check(item.strokeWidth == StrokeSize.medium.lineWidth && item.strokeScale == 1, "without a continuous width the size's is drawn")
    item.lineWidth = 12
    check(item.strokeWidth == 12 && abs(item.strokeScale - 12 / StrokeSize.medium.lineWidth) < 0.0001, "a continuous width replaces it")
    let decoded = try JSONDecoder().decode(AnnotationItem.self, from: JSONEncoder().encode(item))
    check(decoded.lineWidth == 12, "the width survives saving the project")
    var bad = item
    bad.lineWidth = 400
    check((try? JSONDecoder().decode(AnnotationItem.self, from: JSONEncoder().encode(bad))) == nil, "an impossible width is refused")
    var plain = item
    plain.lineWidth = nil
    let json = String(data: try JSONEncoder().encode(plain), encoding: .utf8) ?? ""
    check(!json.contains("lineWidth"), "NeatShot's own annotations are saved as before")
}

// MARK: - Spoken labels from the host

private final class FakeHostRecognizer: SpokenLabelRecognizer {
    var onLevel: ((Double, TimeInterval) -> Void)?
    var onPartial: ((String) -> Void)?
    var onFinal: ((Swift.Result<String, SpokenLabelHostFailure>) -> Void)?
    private(set) var started = false, finished = false, cancelled = false
    func start() { started = true }
    func finish() { finished = true }
    func cancel() { cancelled = true }
}

private final class EmbeddedLabelCanvas: NSView, SpokenLabelCanvas {
    var onShapeFinished: ((AnnotationItem) -> Void)?
    var annotations: [AnnotationItem] = []
    var spokenLabelAnnotations: [AnnotationItem] { annotations }
    var spokenLabelArea: CGRect { bounds }
    func spokenLabelViewRect(_ rect: CGRect) -> CGRect { rect }
    var textStyle: TextStyle = .white
    var isEditingText = false
    private(set) var added: [AnnotationItem] = []
    func addSpokenLabel(_ item: AnnotationItem) {
        annotations.append(item)
        added.append(item)
    }
    @discardableResult
    func draw(_ item: AnnotationItem) -> AnnotationItem {
        annotations.append(item)
        onShapeFinished?(item)
        return item
    }
}

private func embeddedSpin(_ timeout: TimeInterval = 3, until condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
    return condition()
}

private func embeddedSpokenLabelChecks() {
    let previousHost = EmbeddedCapture.spokenLabelHost
    defer { EmbeddedCapture.spokenLabelHost = previousHost }
    var recognizers: [FakeHostRecognizer] = []
    var placed: [SpokenLabelHostAnchor] = []
    EmbeddedCapture.spokenLabelHost = SpokenLabelHost(makeRecognizer: {
        let recognizer = FakeHostRecognizer()
        recognizers.append(recognizer)
        return recognizer
    }, placement: { _, anchor, _, _ in
        placed.append(anchor)
        return NSPoint(x: 11, y: 22)
    })
    var events: [EmbeddedCapture.Event] = []
    let session = EmbeddedCaptureSession(options: EmbeddedCapture.Options(), onEvent: { events.append($0) }, completion: { _ in })
    let suite = "ENShotTests-embedded-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    let canvas = EmbeddedLabelCanvas(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    let controller = SpokenLabelController(canvas: canvas, settings: settings, services: quietSpokenLabelServices)
    let labels = EmbeddedSpokenLabels(session: session)
    controller.embedded = labels
    check(controller.availability == .on, "the host's switch, not NeatShot's setting, decides whether shapes listen")

    // A finished arrow listens with the host's recognizer; its levels end it on a pause.
    let arrow = canvas.draw(AnnotationItem(tool: .arrow, color: Theme.annotationRed, size: .medium,
                                           startPoint: NSPoint(x: 200, y: 300), endPoint: NSPoint(x: 400, y: 300)))
    check(recognizers.count == 1 && recognizers[0].started, "a finished arrow starts the host's recognizer")
    check(events.contains { if case .spokenLabelHintShown = $0 { return true }; return false }, "the first label shows the hint, reported once")
    let recognizer = recognizers[0]
    recognizer.onLevel?(0.8, 0.2)
    recognizer.onPartial?("Too wide")
    var seconds: TimeInterval = 0.2
    while !recognizer.finished && seconds < 4 {
        seconds += 0.1
        recognizer.onLevel?(0.01, seconds)
    }
    check(recognizer.finished && seconds < 2, "a pause after words ends the label (finished after \(seconds) s)")
    recognizer.onFinal?(.success("Too wide"))
    check(embeddedSpin { !canvas.added.isEmpty }, "the words land")
    check(canvas.added.first?.text == "Too wide" && canvas.added.first?.startPoint == NSPoint(x: 11, y: 22),
          "the label lands as text where the host's placement put it")
    check(placed.first == arrow.spokenLabelAnchor?.hostAnchor, "the host's placement gets the arrow's anchor")
    check(session.spokenLabels == ["Too wide"], "the session keeps the label's text for the result")
    let ended = events.compactMap { event -> (String, String, String, Int, String?)? in
        if case let .spokenLabelEnded(trigger, outcome, target, chars, _, failure) = event { return (trigger, outcome, target, chars, failure) }
        return nil
    }
    check(ended.count == 1 && ended[0].0 == "auto" && ended[0].1 == "added" && ended[0].2 == "arrow" && ended[0].3 == 8 && ended[0].4 == nil,
          "the label's end is reported: auto, added, arrow, 8 characters")

    // Silence gives up.
    canvas.draw(AnnotationItem(tool: .rectangle, color: Theme.annotationRed, size: .medium,
                               startPoint: NSPoint(x: 100, y: 100), endPoint: NSPoint(x: 200, y: 200)))
    check(recognizers.count == 2, "the next shape listens with a fresh recognizer")
    seconds = 0
    while seconds < 7, controller.listeningSession != nil {
        seconds += 0.1
        recognizers[1].onLevel?(0.0, seconds)
    }
    check(controller.listeningSession == nil && recognizers[1].cancelled && seconds <= 5.5, "silence gives up and cancels the recording")
    check(embeddedSpin { events.filter { if case .spokenLabelEnded(_, "empty", "rectangle", _, _, _) = $0 { return true }; return false }.count == 1 },
          "reported as empty")

    // The host's failure is said and reported.
    let box = canvas.draw(AnnotationItem(tool: .ellipse, color: Theme.annotationRed, size: .medium,
                                         startPoint: NSPoint(x: 300, y: 100), endPoint: NSPoint(x: 400, y: 200)))
    _ = box
    recognizers[2].onLevel?(0.6, 0.3)
    recognizers[2].onFinal?(.failure(.insufficientPoints))
    check(embeddedSpin { events.contains { if case .spokenLabelEnded(_, "failed", "ellipse", _, _, "insufficient_points") = $0 { return true }; return false } },
          "a failure is reported with the host's reason")
    check(SpokenLabelFailure.host(.notSignedIn).message != SpokenLabelFailure.host(.insufficientPoints).message,
          "each host failure has its own message")

    // A label asked for by a key, with automatic labels off.
    session.toolbarState.speakAfterEachShape = false
    check(controller.availability == .off, "switched off, shapes don't listen")
    let before = recognizers.count
    let line = canvas.draw(AnnotationItem(tool: .line, color: Theme.annotationRed, size: .medium,
                                          startPoint: NSPoint(x: 10, y: 400), endPoint: NSPoint(x: 300, y: 400)))
    check(recognizers.count == before, "no recognizer for a shape while off")
    let held = controller.startLabel(for: line.id, trigger: "left_option")
    check(held != nil && recognizers.count == before + 1 && held?.trigger == "left_option", "holding left Option still labels the newest shape")
    held?.cancel()
    check(embeddedSpin { events.contains { if case .spokenLabelEnded("left_option", "cancelled", "line", _, _, _) = $0 { return true }; return false } },
          "a cancelled label is reported with its trigger")

    // Recording narrates: labels are off.
    session.toolbarState.speakAfterEachShape = true
    session.mode = .recording
    check(!labels.speaksAfterEachShape, "Speak After Each Shape is off while recording")
    controller.end()

    // V07: holding left Option to dictate and releasing it while Shift is held must still stop host dictation.
    var shiftRecognizers: [FakeHostRecognizer] = []
    EmbeddedCapture.spokenLabelHost = SpokenLabelHost(makeRecognizer: {
        let recognizer = FakeHostRecognizer()
        shiftRecognizers.append(recognizer)
        return recognizer
    })
    let shiftSuite = "ENShotTests-embedded-v07-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: shiftSuite) }
    let shiftSettings = AppSettings(defaults: UserDefaults(suiteName: shiftSuite)!)
    let shiftRig = EmbeddedRig(settings: shiftSettings)
    defer { shiftRig.close() }
    shiftRig.drag(NSPoint(x: 100, y: 100), NSPoint(x: 900, y: 600))
    shiftRig.canvas.addAnnotation(AnnotationItem(tool: .arrow, color: Theme.annotationRed, size: .medium,
                                                 startPoint: NSPoint(x: 200, y: 300), endPoint: NSPoint(x: 400, y: 300)))
    let downOption = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [.option], timestamp: 0,
                                      windowNumber: shiftRig.window.windowNumber, context: nil, characters: "",
                                      charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58)!
    shiftRig.canvas.embedded?.flagsChanged(downOption)
    check(shiftRecognizers.count == 1 && shiftRecognizers[0].started && !shiftRecognizers[0].finished,
          "holding left Option starts host dictation for the newest shape")
    // Hold longer than the 0.35 s tap threshold, then release left Option while Shift is down.
    let waitUntil = Date(timeIntervalSinceNow: 0.4)
    while Date() < waitUntil { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    let upOptionWithShift = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [.shift], timestamp: 0,
                                             windowNumber: shiftRig.window.windowNumber, context: nil, characters: "",
                                             charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58)!
    shiftRig.canvas.embedded?.flagsChanged(upOptionWithShift)
    check(shiftRecognizers[0].finished, "releasing left Option while Shift is held still stops host dictation (V07)")
}

private func embeddedFeatureChecks() {
    let shortcuts = EmbeddedCapture.defaultShortcuts
    check(shortcuts[.captureArea] != nil && shortcuts[.recordScreen] != nil && shortcuts[.captureText] != nil,
          "the capture features have NeatShot's default keys")
    check(shortcuts.allSatisfy { $0.value.modifiers.contains(.command) || $0.value.modifiers.contains(.option) || $0.value.modifiers.contains(.control) },
          "every default key has a modifier")
    check(EmbeddedCapture.Feature.allCases.allSatisfy { !$0.title.isEmpty && !$0.symbolName.isEmpty }, "every feature has a name and an icon")
    check(EmbeddedCapture.Feature.captureArea.mode == .area && EmbeddedCapture.Feature.recordScreen.mode == .recording
          && EmbeddedCapture.Feature.pinClipboard.mode == nil, "captures open the overlay; the others don't")
}

private func embeddedLocalizationChecks() {
    let previous = EmbeddedCapture.localize
    defer { EmbeddedCapture.localize = previous }
    let neatShots = L("Settings")
    EmbeddedCapture.localize = { $0 == "Settings" ? "Host Settings" : nil }
    check(L("Settings") == "Host Settings", "the host's translation wins")
    check(L("Cancel") == L10n.string("Cancel") && !L("Cancel").isEmpty, "without one, NeatShot's")
    EmbeddedCapture.localize = nil
    check(L("Settings") == neatShots, "and NeatShot's own text is back without the host")
}

private func embeddedPenChecks() {
    let ended = Date()
    check(EmbeddedPenView.opacity(endedAt: nil, now: ended.addingTimeInterval(10)) == 1, "a mark being drawn stays")
    check(EmbeddedPenView.opacity(endedAt: ended, now: ended.addingTimeInterval(2)) == 1, "a finished mark stays whole for a while")
    let fading = EmbeddedPenView.opacity(endedAt: ended, now: ended.addingTimeInterval(2.7))
    check(fading > 0 && fading < 1, "then fades")
    check(EmbeddedPenView.opacity(endedAt: ended, now: ended.addingTimeInterval(3)) == 0, "and is gone after 3 s")
}

// MARK: - Toolbar placement and a canvas with the host's profile

private func embeddedToolbarPlacementChecks() {
    let bounds = NSRect(x: 0, y: 0, width: 1200, height: 800), size = NSSize(width: 600, height: 42)
    let below = EmbeddedToolbarView.origin(size: size, selection: NSRect(x: 300, y: 300, width: 400, height: 300), bounds: bounds)
    check(below == NSPoint(x: 200, y: 248), "the toolbar sits centered below the selection (\(below))")
    let above = EmbeddedToolbarView.origin(size: size, selection: NSRect(x: 300, y: 20, width: 400, height: 300), bounds: bounds)
    check(above.y == 330, "with no room below, above it")
    let inside = EmbeddedToolbarView.origin(size: size, selection: bounds, bounds: bounds)
    check(inside.y == 10 && inside.x == 300, "a selection filling the screen keeps it inside the bottom edge")
    let edge = EmbeddedToolbarView.origin(size: size, selection: NSRect(x: 0, y: 300, width: 100, height: 100), bounds: bounds)
    check(edge.x == 8, "never off the screen's side")
    check(EmbeddedToolbarView.dock(for: NSRect(x: 10, y: 300, width: 42, height: 400), in: bounds) == .left
          && EmbeddedToolbarView.dock(for: NSRect(x: 1150, y: 300, width: 42, height: 400), in: bounds) == .right
          && EmbeddedToolbarView.dock(for: NSRect(x: 300, y: 10, width: 600, height: 42), in: bounds) == .bottom
          && EmbeddedToolbarView.dock(for: NSRect(x: 300, y: 300, width: 600, height: 42), in: bounds) == .floating,
          "dropped near an edge it docks there; elsewhere it floats")
}

private final class EmbeddedRig {
    static let size = NSSize(width: 1200, height: 800)
    let window: NSWindow
    let canvas: ScreenshotCanvasView
    let session: EmbeddedCaptureSession
    let desktop: CGImage
    var events: [EmbeddedCapture.Event] = []
    var results: [EmbeddedCapture.Result] = []

    init(_ options: EmbeddedCapture.Options = EmbeddedCapture.Options(), settings: AppSettings, mode: CaptureMode = .area,
         windows: [DetectedWindow] = []) {
        desktop = testImage(width: Int(Self.size.width), height: Int(Self.size.height))
        window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: Self.size), styleMask: [.borderless],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: Self.size), screenImage: NSImage(cgImage: desktop, size: Self.size),
                                      screenCGImage: desktop, detectedWindows: windows, mode: mode, settings: settings)
        var events: [EmbeddedCapture.Event] = []
        var results: [EmbeddedCapture.Result] = []
        session = EmbeddedCaptureSession(options: options, onEvent: { events.append($0) }, completion: { results.append($0) })
        window.contentView = canvas
        window.makeFirstResponder(canvas)
        canvas.embedded = EmbeddedCanvasProfile(session: session, isPrimary: true, preselectsFullScreen: false)
        sync = { [unowned self] in self.events = events; self.results = results }
    }
    private var sync: () -> Void = {}
    func refresh() { sync() }

    func send(_ type: NSEvent.EventType, _ point: NSPoint) {
        let event = mouseEvent(type, point.x, point.y, window: window)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }
    func drag(_ from: NSPoint, _ to: NSPoint) {
        send(.leftMouseDown, from)
        send(.leftMouseDragged, NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2))
        send(.leftMouseDragged, to)
        send(.leftMouseUp, to)
    }
    func press(_ chars: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        canvas.keyDown(with: keyEvent(chars, code: code, window: window, modifiers: modifiers))
        refresh()
    }
    var toolbar: EmbeddedToolbarView? { canvas.embedded?.toolbar }
    func close() { canvas.embedded = nil; window.contentView = nil; window.close() }
}

private func embeddedCanvasChecks() {
    let suite = "ENShotTests-embedded-canvas-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    settings.captureOnRelease = false

    let rig = EmbeddedRig(settings: settings)
    defer { rig.close() }
    check(rig.canvas.modeBar.embeddedLayout, "the mode bar takes the host's layout")
    check(rig.toolbar?.isHidden != false, "no toolbar before a selection")
    rig.drag(NSPoint(x: 300, y: 300), NSPoint(x: 900, y: 650))
    check(rig.canvas.isSelectionLocked && rig.toolbar?.isHidden == false && rig.canvas.toolbar.isHidden,
          "a drawn area shows the host's toolbar in place of NeatShot's")
    if let toolbar = rig.toolbar {
        check(toolbar.frame.maxY <= rig.canvas.selectionRect.minY && abs(toolbar.frame.midX - rig.canvas.selectionRect.midX) <= 1,
              "centered below the selection")
    }
    check(rig.canvas.toolbar.selectedTool == .arrow, "the arrow is the first tool, as in Doodle")

    rig.drag(NSPoint(x: 400, y: 400), NSPoint(x: 600, y: 500))
    check(rig.canvas.annotations.count == 1 && rig.canvas.annotations[0].lineWidth == EmbeddedToolbarState.defaultLineWidth,
          "an arrow drawn with the toolbar's width")
    rig.press("r", 15)
    check(rig.canvas.toolbar.selectedTool == .rectangle, "R picks the rectangle")
    rig.drag(NSPoint(x: 700, y: 350), NSPoint(x: 850, y: 450))
    check(rig.canvas.annotations.count == 2, "a rectangle")

    // Resizing the selection leaves the annotations where they are.
    let before = rig.canvas.annotations.map(\.startPoint)
    rig.drag(NSPoint(x: 900, y: 650), NSPoint(x: 950, y: 700))
    check(rig.canvas.annotations.map(\.startPoint) == before, "resizing the selection with a handle keeps annotations in place")

    rig.press("e", 14)
    check(rig.canvas.embedded?.isErasing == true, "E is the eraser")
    rig.drag(NSPoint(x: 480, y: 440), NSPoint(x: 520, y: 460))
    check(rig.canvas.annotations.count == 1 && rig.canvas.annotations[0].tool == .rectangle, "the eraser takes the whole arrow it touches")
    rig.canvas.undo()
    check(rig.canvas.annotations.count == 2, "one undo brings it back")

    rig.press("b", 11)
    check(rig.session.toolbarState.whiteboard && rig.canvas.screenCGImage !== rig.desktop, "B turns the background into a whiteboard")
    rig.press("b", 11)
    check(!rig.session.toolbarState.whiteboard && rig.canvas.screenCGImage === rig.desktop, "and B again brings the screen back")
    rig.press("k", 40)
    check(!rig.session.toolbarState.cursorHighlight, "K turns the cursor highlight off")
    check(rig.events.contains { if case .toolbarStateChanged(_, _, true, _, _) = $0 { return true }; return false },
          "toolbar changes are reported for the host to remember")

    rig.press("\u{7f}", 51)
    check(rig.canvas.annotations.isEmpty, "Delete with nothing selected clears every annotation")
    rig.canvas.undo()
    check(rig.canvas.annotations.count == 2, "and undo brings them back")

    rig.press("\u{1b}", 53)
    check(rig.results.isEmpty, "with annotations, the first Esc only warns")
    rig.press("\u{1b}", 53)
    check(rig.results.count == 1 && rig.results[0].exit == nil && rig.results[0].discardedAnnotations && rig.results[0].closeReason == .esc,
          "the second Esc discards them")

    // ↩ sends the rendered PNG to the host.
    let sender = EmbeddedRig(settings: settings)
    defer { sender.close() }
    sender.drag(NSPoint(x: 200, y: 200), NSPoint(x: 600, y: 500))
    sender.drag(NSPoint(x: 250, y: 250), NSPoint(x: 400, y: 400))
    sender.press("\r", 36)
    let sent = sender.results.first
    check(sender.results.count == 1 && sent?.exit == .sendToHost && sent?.annotationCount == 1, "↩ sends to the host")
    if let url = sent?.fileURL, let image = sent?.image {
        check(FileManager.default.fileExists(atPath: url.path) && url.pathExtension == "png" && image.size == NSSize(width: 400, height: 300),
              "as a PNG of the selection in a temporary file")
    } else {
        check(false, "the sent capture has a file and an image")
    }

    // Swapped, ⇧↩ sends.
    var swapped = EmbeddedCapture.Options()
    swapped.swapsReturn = true
    let swapper = EmbeddedRig(swapped, settings: settings)
    defer { swapper.close() }
    swapper.drag(NSPoint(x: 200, y: 200), NSPoint(x: 600, y: 500))
    swapper.press("\r", 36, .shift)
    check(swapper.results.first?.exit == .sendToHost, "with the keys swapped, ⇧↩ sends")

    // ⌘↩ sends for a new chat when the host offers one, and as ↩ does when it doesn't.
    var offering = EmbeddedCapture.Options()
    offering.newChatTitle = "Ask in a New Chat"
    let newChatRig = EmbeddedRig(offering, settings: settings)
    defer { newChatRig.close() }
    newChatRig.drag(NSPoint(x: 200, y: 200), NSPoint(x: 600, y: 500))
    newChatRig.press("\r", 36, .command)
    let newChatSent = newChatRig.results.first
    check(newChatSent?.exit == .sendToHostNewChat && newChatSent?.fileURL.map { FileManager.default.fileExists(atPath: $0.path) } == true,
          "⌘↩ sends the PNG for a new chat")
    let plainRig = EmbeddedRig(settings: settings)
    defer { plainRig.close() }
    plainRig.drag(NSPoint(x: 200, y: 200), NSPoint(x: 600, y: 500))
    plainRig.press("\r", 36, .command)
    check(plainRig.results.first?.exit == .sendToHost, "without a new chat on offer, ⌘↩ sends as ↩ does")

    // Window mode: the picked window is a selection to annotate, and presses in it draw.
    let picked = DetectedWindow(windowID: 77, ownerName: "Notes", title: "Q3", frame: NSRect(x: 200, y: 150, width: 600, height: 400))
    let windowRig = EmbeddedRig(settings: settings, mode: .window, windows: [picked])
    defer { windowRig.close() }
    windowRig.canvas.embedded?.select(picked)
    windowRig.drag(NSPoint(x: 300, y: 250), NSPoint(x: 500, y: 400))
    check(windowRig.canvas.isSelectionLocked && windowRig.canvas.selectionRect == picked.frame && windowRig.canvas.annotations.count == 1,
          "in Window mode a drag in the picked window draws instead of picking it again")

    // Full Screen: a click opens the whole display to annotate rather than capturing it.
    let fullRig = EmbeddedRig(settings: settings, mode: .fullscreen)
    defer { fullRig.close() }
    fullRig.send(.leftMouseDown, NSPoint(x: 600, y: 400))
    fullRig.send(.leftMouseUp, NSPoint(x: 600, y: 400))
    fullRig.refresh()
    check(fullRig.canvas.isSelectionLocked && fullRig.canvas.selectionRect == fullRig.canvas.bounds && fullRig.results.isEmpty,
          "in Full Screen a click selects the whole display to annotate")
    fullRig.drag(NSPoint(x: 300, y: 300), NSPoint(x: 500, y: 450))
    check(fullRig.canvas.annotations.count == 1, "and a drag then draws")

    // A host's menu bar windows have numbers beyond the window server's IDs: they are skipped, not trapped on.
    check(CGWindowID(exactly: 4_294_967_296 as Int) == nil && EmbeddedCaptureSession(options: EmbeddedCapture.Options(), onEvent: { _ in },
          completion: { _ in }).keptWindowNumbers.allSatisfy { $0 > 0 }, "window numbers that don't fit an ID are skipped")
}

// MARK: - Text boxes and steps

private func embeddedTextAndStepChecks() {
    let suite = "ENShotTests-embedded-text-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    settings.captureOnRelease = false

    let rig = EmbeddedRig(settings: settings)
    defer { rig.close() }
    rig.drag(NSPoint(x: 100, y: 100), NSPoint(x: 1100, y: 700))
    rig.press("t", 17)
    rig.send(.leftMouseDown, NSPoint(x: 300, y: 500))
    rig.send(.leftMouseUp, NSPoint(x: 300, y: 500))
    guard let editor = rig.canvas.textEditor else { check(false, "a click with the text tool opens a text box"); return }
    editor.insertText("Hi", replacementRange: NSRange(location: NSNotFound, length: 0))
    let short = editor.frame
    editor.insertText(" there, a longer label", replacementRange: NSRange(location: NSNotFound, length: 0))
    let long = editor.frame
    check(long.width > short.width + 40 && abs(long.height - short.height) < 1 && abs(long.maxY - short.maxY) < 1,
          "a text box grows wider as it's typed, keeping its top (\(short.size) \u{2192} \(long.size))")
    editor.insertText("\nsecond line", replacementRange: NSRange(location: NSNotFound, length: 0))
    check(editor.frame.height > long.height + 8 && abs(editor.frame.maxY - long.maxY) < 1, "a new line grows it downward")
    rig.canvas.commitTextEditor()
    check(rig.canvas.annotations.last?.text == "Hi there, a longer label\nsecond line", "the typed text is kept")

    // A box dragged out with the text tool wraps at its width and grows taller.
    rig.drag(NSPoint(x: 300, y: 300), NSPoint(x: 440, y: 260))
    guard let boxed = rig.canvas.textEditor, let wrap = boxed.wrapWidth else { check(false, "a drag with the text tool opens a box with a width"); return }
    boxed.insertText("One", replacementRange: NSRange(location: NSNotFound, length: 0))
    let oneLine = boxed.frame.height
    boxed.insertText(" two three four five six seven eight nine ten", replacementRange: NSRange(location: NSNotFound, length: 0))
    check(abs(boxed.frame.width - wrap) < 1 && boxed.frame.height > oneLine * 2.5,
          "typing past the box's width wraps: the width stays \(Int(wrap)) and it grows taller (\(Int(oneLine)) \u{2192} \(Int(boxed.frame.height)))")
    rig.canvas.commitTextEditor()

    // Steps count 1, 2, 3 in a capture, and from 1 again in the next.
    rig.press("n", 45)
    for x in [500, 600, 700] {
        rig.send(.leftMouseDown, NSPoint(x: CGFloat(x), y: 600))
        rig.send(.leftMouseUp, NSPoint(x: CGFloat(x), y: 600))
    }
    check(rig.canvas.annotations.filter { $0.tool == .step }.map(\.stepNumber) == [1, 2, 3], "steps count 1, 2, 3")
    let next = EmbeddedRig(settings: settings)
    defer { next.close() }
    next.drag(NSPoint(x: 100, y: 100), NSPoint(x: 1100, y: 700))
    next.press("n", 45)
    next.send(.leftMouseDown, NSPoint(x: 500, y: 600))
    next.send(.leftMouseUp, NSPoint(x: 500, y: 600))
    check(next.canvas.annotations.filter { $0.tool == .step }.map(\.stepNumber) == [1], "the next capture's steps start at 1 again")
}

// MARK: - The boards' corner card and recording bar

private func embeddedBoardChecks() {
    // Quick board: preview, Copied, Save / Edit / Pin / Recognize Text, then the host's button across the card.
    let card = EmbeddedQuickCard(frame: .zero)
    let shot = QuickCaptureItem(id: UUID(), title: "Shot", pixelSize: NSSize(width: 800, height: 600), createdAt: Date(), copied: true,
                                image: NSImage(cgImage: testImage(width: 80, height: 60), size: NSSize(width: 80, height: 60)))
    card.update(shot, askTitle: "Ask Enconvo", savesToRecordings: true)
    card.frame = NSRect(x: 0, y: 0, width: EmbeddedQuickCard.imageWidth, height: card.contentHeight)
    card.layoutSubtreeIfNeeded()
    check(card.buttonTitlesForTesting == [[L("Save"), L("Edit"), L("Pin"), L("Recognize Text")], ["Ask Enconvo"]]
          && card.badgeForTesting == L("Copied") && !card.isPlayShownForTesting,
          "the screenshot card has the Quick board's actions and Copied")
    check(card.contentHeight == 8 + 180 + 8 + 32 + 8 + 34 + 8 && card.drag.frame.height == 180 && card.drag.frame.width == 304,
          "at the board's sizes (\(card.drag.frame))")
    var pressed: [EmbeddedQuickCard.Action] = []
    card.onAction = { pressed.append($0) }
    for action in [EmbeddedQuickCard.Action.save, .edit, .pin, .recognize, .ask, .close] { card.press(action) }
    check(pressed == [.save, .edit, .pin, .recognize, .ask, .close], "each button does its action")

    // RecordDone board: play, "mm:ss \u{b7} MP4", Save / Edit Video / Export GIF, then Save to Recordings and the host's button.
    var video = shot
    video.isRecording = true
    video.duration = 134
    video.mediaBadge = "MP4"
    card.update(video, askTitle: "Ask Enconvo", savesToRecordings: true)
    check(card.buttonTitlesForTesting == [[L("Save"), L("Edit Video"), L("Export GIF")], [L("Save to Recordings"), "Ask Enconvo"]]
          && card.badgeForTesting == "02:14 \u{b7} MP4" && card.isPlayShownForTesting && card.contentHeight == 8 + 190 + 8 + 32 + 8 + 34 + 8,
          "the recording card has the RecordDone board's actions, play button and length")
    card.update(video, askTitle: nil, savesToRecordings: false)
    check(card.buttonTitlesForTesting[1].isEmpty && card.contentHeight == 8 + 190 + 8 + 32 + 8, "without the host's hooks the second row goes")
    EmbeddedCapture.allowsVideoEditing = false
    card.update(video, askTitle: "Ask Enconvo", savesToRecordings: true)
    let setup = RecordingOptionsPopover()
    setup.update(options: RecordingOptions(), keystrokesAllowed: true, opensEditor: true)
    let shortSetup = setup.frame.height
    EmbeddedCapture.allowsVideoEditing = true
    setup.update(options: RecordingOptions(), keystrokesAllowed: true, opensEditor: true)
    check(card.buttonTitlesForTesting[0] == [L("Save"), L("Export GIF")] && shortSetup < setup.frame.height,
          "with video editing hidden, the recording card has no Edit Video and the setup has no Open in Editor row")

    // Recording board: timer, Pen, Pause, Discard, Stop; no marker or restart.
    let pill = RecordingControlPill(options: RecordingOptions(), stopShortcut: "\u{2303}\u{2325}M", board: true)
    pill.onPen = {}
    check(pill.boardTitlesForTesting == [L("Pen"), L("Pause"), L("Discard"), L("Stop")] && pill.visibleNeatShotButtonsForTesting == 0
          && pill.controlsFrame.height == RecordingControlPill.boardHeight, "the recording bar has the Recording board's controls only")
    pill.update(phase: .paused, elapsed: 5, level: 0)
    check(pill.boardTitlesForTesting[1] == L("Resume"), "paused, Pause reads Resume")
    var stopped = false, discarded = false
    pill.onStop = { stopped = true }
    pill.onDiscard = { discarded = true }
    pill.pressBoardForTesting("stop")
    pill.pressBoardForTesting("discard")
    check(stopped && discarded, "Stop and Discard do theirs")
    let neatShot = RecordingControlPill(options: RecordingOptions(), stopShortcut: nil)
    check(neatShot.boardTitlesForTesting.isEmpty && neatShot.visibleNeatShotButtonsForTesting == 5, "NeatShot's own bar is unchanged")
}

// MARK: - Save As format, and the keys a host's settings page writes

private func embeddedSaveFormatAndSettingsChecks() {
    // Save As writes the format chosen in Settings; WebP only where this build can write it.
    check(EmbeddedCaptureSession.saveFormat(.png) == .png && EmbeddedCaptureSession.saveFormat(.jpeg) == .jpeg
          && EmbeddedCaptureSession.saveFormat(.heic) == .heic
          && EmbeddedCaptureSession.saveFormat(.webp) == (WebPEncoder.isAvailable ? .webp : .png),
          "Save As uses Settings' format, WebP falling back to PNG without libcaesium")
    do {
        let document = try TestEnv.document()
        let png = try document.renderedPNG()
        check(try EmbeddedCaptureSession.saveData(document: document, png: png, format: .png, sRGB: false) == png, "a PNG is written as rendered")
        for format in [ImageFormat.jpeg, .heic] + (WebPEncoder.isAvailable ? [.webp] : []) {
            let data = try EmbeddedCaptureSession.saveData(document: document, png: png, format: format, sRGB: false)
            let source = CGImageSourceCreateWithData(data as CFData, nil)
            let type = source.flatMap { CGImageSourceGetType($0) as String? }
            let image = source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            check(type == format.type.identifier && image?.width == testImage().width,
                  "Save As as \(format.title) writes a \(format.title) file (\(type ?? "unreadable"), .\(format.fileExtension))")
        }
    } catch {
        check(false, "Save As encodes: \(error)")
    }

    // Keys and defaults Enconvo's settings page writes.
    let suite = "ENShotTests-embedded-keys-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults)
    check(settings.showQuickOverlay && settings.imageFormat == .png, "ShowQuickOverlay defaults on, ImageFormat to PNG")
    defaults.set(false, forKey: "ENShot.ShowQuickOverlay")
    defaults.set("heic", forKey: "ENShot.ImageFormat")
    check(!settings.showQuickOverlay && settings.imageFormat == .heic, "ENShot.ShowQuickOverlay and ENShot.ImageFormat are read as written")
    settings.imageFormat = .jpeg
    check(defaults.string(forKey: "ENShot.ImageFormat") == "jpeg", "ImageFormat is stored as png/jpeg/heic/webp")
    for raw in ["png", "jpeg", "heic", "webp"] { check(ImageFormat(rawValue: raw) != nil, "ImageFormat keeps \(raw)") }

    let fresh = settings.recordingOptions
    check(fresh.format == .video && fresh.recordsSystemAudio && !fresh.showsCamera && fresh.showsClicks && fresh.showsKeystrokes
          && fresh.countdown == 3 && fresh.microphoneID == nil, "recording options' defaults are kept")
    let written: [String: Any] = ["format": "gif", "recordsSystemAudio": false, "showsCamera": true, "showsClicks": false,
                                  "showsKeystrokes": false, "countdown": 5, "microphoneID": "mic-1"]
    defaults.set(try! JSONSerialization.data(withJSONObject: written), forKey: "ENShot.RecordingOptions")
    let read = settings.recordingOptions
    check(read.format == .gif && !read.recordsSystemAudio && read.showsCamera && !read.showsClicks && !read.showsKeystrokes
          && read.countdown == 5 && read.microphoneID == "mic-1", "ENShot.RecordingOptions written by a host's page is read field by field")
    for countdown in [0, 3, 5] {
        defaults.set(try! JSONSerialization.data(withJSONObject: ["countdown": countdown]), forKey: "ENShot.RecordingOptions")
        check(settings.recordingOptions.countdown == countdown, "countdown \(countdown) is kept")
    }
    settings.recordingOptions = read
    let stored = (try? JSONSerialization.jsonObject(with: defaults.data(forKey: "ENShot.RecordingOptions") ?? Data())) as? [String: Any] ?? [:]
    check(["format", "recordsSystemAudio", "showsCamera", "showsClicks", "showsKeystrokes", "countdown", "microphoneID"].allSatisfy { stored[$0] != nil }
          && stored["format"] as? String == "gif" && stored["countdown"] as? Int == 5, "those fields are stored under their names")
}

// MARK: - Done shows the corner card

private func embeddedDoneShowsCardChecks() {
    let suite = "ENShotTests-embedded-done-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    let store = TestEnv.store("embedded-done-card")
    func deliver(_ overlay: Bool?) -> CaptureDocument? {
        guard let document = try? TestEnv.document(title: "Done \(String(describing: overlay))") else { return nil }
        var delivered = false
        Toast.lastMessageForTesting = nil
        CaptureActions.deliver(document, store: store, settings: settings, then: .copy, autoBeautify: false, showsQuickOverlay: overlay) { _ in delivered = true }
        let deadline = Date(timeIntervalSinceNow: 10)
        while !delivered, Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return delivered ? document : nil
    }
    let quick = QuickCapturePanel.shared
    quick.closeAll()
    let done = deliver(true)
    check(done.map { quick.itemIDsForTesting.contains($0.id) } == true && Toast.lastMessageForTesting != L("Copied"),
          "an embedded Done with Show Quick Overlay on copies and shows the corner card, not only a Copied toast")
    check(NSPasteboard.general.data(forType: .png) != nil, "and the capture is on the clipboard")
    quick.closeAll()
    let off = deliver(false)
    check(off.map { !quick.itemIDsForTesting.contains($0.id) } == true && Toast.lastMessageForTesting == L("Copied"),
          "with Show Quick Overlay off, Done copies with a Copied toast")
    let own = deliver(nil)
    check(own.map { !quick.itemIDsForTesting.contains($0.id) } == true && Toast.lastMessageForTesting == L("Copied"),
          "NeatShot's own Copy still only copies")
    quick.closeAll()
    Toast.hide()
}

// MARK: - Esc in a real overlay panel

private final class FocusTaker: NSView {
    override var acceptsFirstResponder: Bool { true }
}

private func embeddedEscapeRoutingChecks() {
    let suite = "ENShotTests-embedded-esc-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    settings.captureOnRelease = false
    guard let screen = NSScreen.main else { check(false, "a screen for the overlay"); return }

    // The note the first Esc gives must show over the overlay (screen saver level), not under it.
    let panel = OverlayPanel(screen: screen)
    panel.alphaValue = 0
    panel.orderFrontRegardless()
    defer { panel.orderOut(nil) }
    Toast.show("Over the overlay")
    check(Toast.levelForTesting > panel.level.rawValue, "a toast shows above an open overlay (\(Toast.levelForTesting) > \(panel.level.rawValue))")
    Toast.hide()

    // The canvas in a real overlay panel, with focus moved off it (a toolbar button, VoiceOver).
    let rig = EmbeddedRig(settings: settings)
    defer { rig.close() }
    rig.drag(NSPoint(x: 100, y: 100), NSPoint(x: 1100, y: 700))
    rig.press("r", 15)
    rig.drag(NSPoint(x: 300, y: 300), NSPoint(x: 500, y: 450))
    check(!rig.canvas.annotations.isEmpty, "a shape to discard")
    rig.window.contentView = nil
    let content = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
    panel.contentView = content
    rig.canvas.frame = content.bounds
    content.addSubview(rig.canvas)
    let other = FocusTaker(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    content.addSubview(other)
    panel.escapeTarget = rig.canvas
    panel.makeFirstResponder(other)
    func esc() {
        panel.sendEvent(keyEvent("\u{1b}", code: 53, window: panel))
        rig.refresh()
    }
    esc()
    check(rig.results.isEmpty && rig.session.discardGuard.warnedAt != nil && Toast.lastMessageForTesting == L("Press Esc again to discard your marks")
          && Toast.levelForTesting > panel.level.rawValue,
          "with focus off the canvas, the first Esc still warns, above the overlay")
    esc()
    check(rig.results.count == 1 && rig.results[0].discardedAnnotations && rig.results[0].closeReason == .esc,
          "and the second within 2 s discards")

    // debugKey goes the way a key press does, and only into a key overlay.
    let previous = EmbeddedCaptureSession.current
    EmbeddedCaptureSession.current = rig.session
    defer { EmbeddedCaptureSession.current = previous }
    let focus = EmbeddedCapture.debugFocus
    check(focus["overlay"] == "open" && focus["overlayIsKey"] == String(panel.isKeyWindow) && focus["annotations"] != nil
          && focus["spokenLabelTakesEsc"] == "false", "debugFocus says where keys go (\(focus))")
    if !panel.isKeyWindow {
        check(!EmbeddedCapture.debugKey("\u{1b}", keyCode: 53), "debugKey delivers nothing while the overlay isn't the key window")
    }
    Toast.hide()
}
