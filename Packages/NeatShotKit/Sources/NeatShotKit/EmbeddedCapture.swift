import Cocoa

// MARK: - NeatShot capture inside another app (Enconvo)
//
// The only public surface of NeatShotKit. NeatShot itself never calls it: everything here is off until a host
// calls `EmbeddedCapture.start`, so NeatShot behaves exactly as before. Enconvo replaces Screen Doodle with it.
// The contract is in docs/embedded-capture.md (Enconvo) and is shared by both apps: change it in both.

public enum EmbeddedCapture {
    /// What the selection overlay opens in. `recording` opens the recording setup bar.
    public enum Mode: String, CaseIterable, Sendable {
        case area, window, fullscreen, scrolling, text, recording, colorPicker
    }

    /// How a capture ended, as the user chose it.
    public enum Exit: String, Sendable {
        /// ↩ / the send button ("Ask Enconvo"): the rendered PNG goes back to the host. ⌘↩ too when the host offers
        /// no new chat (`newChatTitle` nil).
        case sendToHost = "send"
        /// ⌘↩ / the new-chat button, when the host offers one (`newChatTitle`): the PNG goes back to the host, for a
        /// new chat instead of the one in front.
        case sendToHostNewChat = "send_new_chat"
        /// ⇧↩ / Done: copied, and the corner overlay shows; the host isn't involved.
        case done
        /// ⌘C: copied, then closed.
        case copy
        /// ⌘S / Save As.
        case save
        case pin
        case recognizeText = "recognize_text"
    }

    /// Why the overlay closed, for the host's analytics (`screen_doodle_closed` reason).
    public enum CloseReason: String, Sendable {
        case exit, esc, closeButton = "close_button", hotkey, doubleRightClick = "double_right_click", host
        case screenChange = "screen_change", selectionCancelled = "selection_cancelled", failed
    }

    public struct Options {
        public var mode: Mode = .area
        /// false: annotate the live screen without freezing it (Doodle's `doodle_capture_first` off, drawing while recording).
        public var freezesScreen = true
        /// Opened from one of the host's windows: ↩ and Done both send to the host.
        public var returnsToHost = false
        /// The host's setting that swaps ↩ and ⇧↩.
        public var swapsReturn = false
        /// The send button's title, such as "Ask Enconvo".
        public var sendTitle = "Ask"
        /// The host can take the capture into a new chat: ⌘↩ and a button beside the send button end with
        /// `sendToHostNewChat`, and this is that button's label, such as "Ask in a New Chat". nil: ⌘↩ sends as ↩ does.
        public var newChatTitle: String?
        /// Remembered toolbar state (the host keeps it: `screen_doodle_*` defaults).
        public var color: NSColor?
        public var lineWidth: CGFloat?
        public var whiteboard = false
        public var cursorHighlight = true
        public var speakAfterEachShape = true
        /// The microphone was refused: the speak toggle shows a yellow warning dot.
        public var microphoneDenied = false
        /// Save As starts here; nil for Desktop.
        public var saveDirectory: URL?
        /// Save As's file name without extension, such as "Doodle 2026-11-16 at 17.02.11".
        public var saveFileName: (Date) -> String = { date in
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            return "Doodle " + formatter.string(from: date)
        }
        /// The first-use spoken-label hint may still show (at most three doodles, never after a label landed).
        public var showsSpokenLabelHint = true
        public init() {}
    }

    public struct Result {
        /// nil when the capture was cancelled.
        public var exit: Exit?
        public var closeReason: CloseReason
        public var mode: Mode
        public var image: NSImage?
        /// For `sendToHost` and `sendToHostNewChat`: the PNG written to a temporary folder. For `save`: where it was saved.
        public var fileURL: URL?
        /// The text of every spoken label, in the order they landed.
        public var spokenLabels: [String] = []
        public var annotationCount = 0
        /// Annotations were thrown away (Esc or the hotkey twice).
        public var discardedAnnotations = false
        public init(exit: Exit?, closeReason: CloseReason, mode: Mode) {
            self.exit = exit
            self.closeReason = closeReason
            self.mode = mode
        }
    }

    /// What happens while the overlay is open, for the host to record or remember.
    public enum Event {
        case opened(mode: Mode, freezesScreen: Bool)
        case toolbarStateChanged(color: NSColor, lineWidth: CGFloat, whiteboard: Bool, cursorHighlight: Bool, speakAfterEachShape: Bool)
        case saveDirectoryChosen(URL)
        case spokenLabelHintShown
        /// trigger: left_option, dictation_hotkey or auto. outcome: added, empty, cancelled or failed.
        case spokenLabelEnded(trigger: String, outcome: String, target: String, chars: Int, durationMs: Int, failure: String?)
        /// A screen recording finished and was written to `url`.
        case recordingFinished(URL, duration: TimeInterval)
    }

    /// A capture overlay or recording is open.
    public static var isActive: Bool { EmbeddedCaptureSession.current != nil }

    /// Opens the overlay. Returns false when one is already open. `completion` runs once, on the main thread.
    @discardableResult
    public static func start(_ options: Options, onEvent: @escaping (Event) -> Void = { _ in },
                             completion: @escaping (Result) -> Void) -> Bool {
        guard EmbeddedCaptureSession.current == nil else { return false }
        let session = EmbeddedCaptureSession(options: options, onEvent: onEvent, completion: completion)
        EmbeddedCaptureSession.current = session
        session.begin()
        return true
    }

    /// Ends the open overlay now as if the user chose `exit`, and returns its result (nil when nothing is open or
    /// the selection isn't made yet). The Smart Bar uses it to take an open doodle along with a message.
    @discardableResult
    public static func finish(_ exit: Exit, reason: CloseReason = .host) -> Result? {
        EmbeddedCaptureSession.current?.finishNow(exit, reason: reason)
    }

    public static func cancel(reason: CloseReason = .host) {
        EmbeddedCaptureSession.current?.cancel(reason: reason)
    }

    /// The host's capture hotkey while the overlay is open: closes it, asking for a second press within 2 s when it has
    /// annotations (Doodle's rule).
    public static func hotkeyPressed(reason: CloseReason = .hotkey) {
        EmbeddedCaptureSession.current?.hotkeyPressed(reason: reason)
    }

    /// The host's Dictation key, taken over while the overlay is open: a spoken label for the newest shape, or words
    /// at the caret while text is typed. `down` false ends a held key; a toggled key sends down twice.
    public static func dictationKey(down: Bool) {
        EmbeddedCaptureSession.current?.dictationKey(down: down)
    }

    // MARK: Hooks the host sets once, before the first `start`

    /// Spoken labels: the host's recognizer and label placement. Without it NeatShot's own (`SpokenLabelServices`) run.
    public static var spokenLabelHost: SpokenLabelHost?
    /// Translates NeatShotKit's interface text (English keys, NeatShot's Localizable.strings). nil: NeatShot's own.
    public static var localize: ((String) -> String?)?
    /// "Ask Enconvo" in the corner overlay and on the finished-recording card: the file goes to the host's input box.
    public static var askHost: ((URL) -> Void)?
    /// "Save to Recordings" on the finished-recording card.
    public static var saveRecordingToHost: ((URL) -> Void)?
    /// Called just before an overlay shows, so the host can hide its own panels.
    public static var willShowOverlay: () -> Void = {}
}

// MARK: - Spoken labels from the host

/// Where a spoken label describes, in overlay view coordinates (origin bottom left).
public enum SpokenLabelHostAnchor: Equatable {
    case segment(start: CGPoint, end: CGPoint, lineWidth: CGFloat)
    case box(CGRect, lineWidth: CGFloat)
    case strokeEnd(point: CGPoint, previous: CGPoint, lineWidth: CGFloat)
    case counter(center: CGPoint)
    case pointer(CGPoint)
}

/// Why a spoken label failed, each with its own message.
public enum SpokenLabelHostFailure: String, Error, Sendable {
    case microphoneDenied = "microphone_denied"
    case notSignedIn = "not_signed_in"
    case insufficientPoints = "insufficient_points"
    case transcriptionFailed = "transcription_failed"
}

/// One spoken label's recording and transcription, made by the host for each label.
public protocol SpokenLabelRecognizer: AnyObject {
    /// The microphone level 0…1 and seconds recorded, on the main thread: the overlay draws the bars and ends an
    /// automatic label on a pause from it.
    var onLevel: ((Double, TimeInterval) -> Void)? { get set }
    /// Words heard so far.
    var onPartial: ((String) -> Void)? { get set }
    /// The label's text (empty when nothing was said) or why it failed. Called once.
    var onFinal: ((Swift.Result<String, SpokenLabelHostFailure>) -> Void)? { get set }
    func start()
    /// Stop recording and transcribe what was heard.
    func finish()
    func cancel()
}

public struct SpokenLabelHost {
    public var makeRecognizer: () -> SpokenLabelRecognizer
    /// Where a label of `size` goes beside `anchor` in `bounds`, clear of `avoiding`. nil: NeatShot's placement.
    public var placement: ((CGSize, SpokenLabelHostAnchor, CGRect, [CGRect]) -> CGPoint)?
    public init(makeRecognizer: @escaping () -> SpokenLabelRecognizer,
                placement: ((CGSize, SpokenLabelHostAnchor, CGRect, [CGRect]) -> CGPoint)? = nil) {
        self.makeRecognizer = makeRecognizer
        self.placement = placement
    }
}

// MARK: - Features the host's menu bar and hotkeys open

extension EmbeddedCapture {
    /// NeatShot's capture features, for the host's menu bar and hotkeys. Captures open the embedded overlay
    /// (`start` with `options`); the others open NeatShot's own window or panel.
    public enum Feature: String, CaseIterable, Sendable {
        case captureArea, captureWindow, captureFullscreen, captureScrolling, captureText, recordScreen
        case pickColor, pixelInspector, pinClipboard, history, phone, recordSteps, openImage, editLastCapture
        case capturePreviousArea, captureWithTimer, restoreRecentlyClosed, togglePins, annotateClipboard

        /// The feature's name in the kit's language (`localize`).
        public var title: String {
            switch self {
            case .pixelInspector: return L("Pixel Inspector")
            case .history: return L("Open History")
            case .annotateClipboard: return L("Annotate Clipboard Image")
            default: return appAction?.title ?? rawValue
            }
        }

        /// An SF Symbol for the host's menus.
        public var symbolName: String {
            switch self {
            case .pixelInspector: return "eyedropper.halffull"
            case .history: return "clock.arrow.circlepath"
            default: return appAction?.symbolName ?? "camera.viewfinder"
            }
        }

        var appAction: AppAction? {
            switch self {
            case .captureArea: return .captureArea
            case .captureWindow: return .captureWindow
            case .captureFullscreen: return .captureFullscreen
            case .captureScrolling: return .captureScrolling
            case .captureText: return .captureText
            case .recordScreen: return .recordScreen
            case .pickColor: return .pickColor
            case .pinClipboard: return .pinClipboard
            case .history: return .openHistory
            case .phone: return .phone
            case .recordSteps: return .recordSteps
            case .openImage: return .openImage
            case .editLastCapture: return .editLastCapture
            case .capturePreviousArea: return .capturePreviousArea
            case .captureWithTimer: return .captureWithTimer
            case .restoreRecentlyClosed: return .restoreRecentlyClosed
            case .togglePins: return .togglePins
            case .annotateClipboard: return .openClipboard
            case .pixelInspector: return nil
            }
        }

        /// The overlay mode a capture feature opens in (`perform` sets `Options.mode` to it); nil for features that open
        /// a window or panel instead.
        public var mode: Mode? {
            switch self {
            case .captureArea, .captureWithTimer: return .area
            case .captureWindow: return .window
            case .captureFullscreen: return .fullscreen
            case .captureScrolling: return .scrolling
            case .captureText: return .text
            case .recordScreen: return .recording
            case .pickColor: return .colorPicker
            default: return nil
            }
        }
    }

    /// A key combination: a virtual key code (kVK_*) and Cocoa modifier flags.
    public struct Shortcut: Equatable, Sendable {
        public var keyCode: UInt16
        public var modifiers: NSEvent.ModifierFlags
        /// As menus show it, such as ⌥Z.
        public var displayString: String
        public init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, displayString: String) {
            self.keyCode = keyCode
            self.modifiers = modifiers
            self.displayString = displayString
        }
    }

    /// NeatShot's default key for each feature that has one, for the host to offer.
    public static var defaultShortcuts: [Feature: Shortcut] {
        var shortcuts: [Feature: Shortcut] = [:]
        for feature in Feature.allCases {
            guard let combo = feature.appAction?.defaultShortcut else { continue }
            shortcuts[feature] = Shortcut(keyCode: UInt16(combo.keyCode), modifiers: combo.modifierFlags, displayString: combo.displayString)
        }
        return shortcuts
    }

    /// Opens `feature`. A capture opens the embedded overlay with `options` (its mode set from the feature) and ends
    /// like `start`; returns false when an overlay is already open. The others open NeatShot's windows and return true.
    @discardableResult
    public static func perform(_ feature: Feature, options: Options = Options(), onEvent: @escaping (Event) -> Void = { _ in },
                               completion: @escaping (Result) -> Void = { _ in }) -> Bool {
        isHosted = true
        if let mode = feature.mode {
            var options = options
            options.mode = mode
            if feature == .captureWithTimer {
                let delay = Int(AppSettings.shared.selfTimerDelay.rounded(.up))
                guard delay > 0 else { return start(options, onEvent: onEvent, completion: completion) }
                Toast.show(L("Capturing in %d s", delay), symbol: "timer", duration: 0.95)
                DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay)) {
                    Toast.hide()
                    start(options, onEvent: onEvent, completion: completion)
                }
                return true
            }
            return start(options, onEvent: onEvent, completion: completion)
        }
        switch feature {
        case .pixelInspector: openPixelInspector()
        case .pinClipboard: PinManager.shared.pinClipboard()
        case .history: history()
        case .phone: PhoneCaptureWindowController.show()
        case .recordSteps: StepRecorder.shared.start()
        case .openImage: OpenImage.showPanel()
        case .annotateClipboard: OpenImage.openClipboard()
        case .editLastCapture: editLastCapture()
        case .capturePreviousArea: ScreenshotCoordinator.shared.startPreviousArea()
        case .restoreRecentlyClosed:
            if !QuickCapturePanel.shared.restoreRecentlyClosed() {
                Toast.show(L("Nothing to restore"), detail: L("Captures you close in the quick overlay can be brought back."), symbol: "arrow.uturn.backward")
            }
        case .togglePins: PinManager.shared.toggleHidden()
        default: break
        }
        return true
    }

    /// The host's own history, when it has one; otherwise `perform(.history)` opens the kit's history window.
    public static var openHistory: (() -> Void)?
    /// false hides the video editor everywhere a recording shows (the finished-recording card, history, the corner
    /// overlay): opening a recording plays it in the default video app instead.
    public static var allowsVideoEditing: Bool {
        get { RecordingHooks.videoEditing }
        set { RecordingHooks.videoEditing = newValue }
    }

    private static func history() {
        if let openHistory { openHistory() } else { HistoryWindowController.show() }
    }

    private static func editLastCapture() {
        CaptureIndex.shared.load { result in
            guard let latest = (try? result.get())?.first else {
                Toast.show(L("No captures yet"), detail: L("Take a screenshot, and this opens it in the editor."), symbol: "pencil")
                return
            }
            CaptureActions.open(latest.id, store: CaptureIndex.shared.store)
        }
    }

    /// The Pixel Inspector reads a picture: the clipboard's, or an area selected for it.
    private static func openPixelInspector() {
        if let image = NSImage(pasteboard: .general), image.size.width > 0 {
            PixelInspectorWindow.open(image, title: L("Clipboard Image"))
            return
        }
        var options = Options()
        options.mode = .area
        options.returnsToHost = true
        start(options) { result in
            if let image = result.image { PixelInspectorWindow.open(image) }
        }
    }

    /// A host has used the kit: its corner overlay shows the host's buttons.
    static var isHosted = false

    /// A recording in progress, for the host's menu bar item (the Recording board: "the menu bar icon shows the time,
    /// and a click stops it"). The kit has no status item of its own inside a host.
    public struct RecordingStatus: Equatable, Sendable {
        /// Whole seconds recorded.
        public var elapsed: TimeInterval
        public var isPaused: Bool
        /// As the controls show it, such as 02:14.
        public var text: String
    }

    /// Called on the main thread with each new second of an embedded recording and when it pauses or resumes; with nil
    /// when it ends (stopped, discarded or failed). Set it once; the host shows `text` beside its menu bar icon.
    public static var recordingStatusChanged: ((RecordingStatus?) -> Void)?

    /// Stops the embedded recording in progress, as its Stop button does (the menu bar item's click). False when none
    /// is recording.
    @discardableResult
    public static func stopRecording() -> Bool {
        guard let recording = RecordingCoordinator.shared.embedded, recording.isRecording else { return false }
        recording.stop()
        return true
    }
    /// The send button's title of the newest session, for the corner overlay ("Ask Enconvo").
    static var askTitle = "Ask"
}

// MARK: - Localization

extension EmbeddedCapture {
    /// Where the kit reads its own strings (the package's resource bundle inside the host app), and the language it
    /// picked there: for the host's diagnostics. nil when the bundle wasn't found and the strings fall back to English.
    public static var stringsBundleURL: URL? { L10n.bundle === Bundle.main ? nil : L10n.bundle.bundleURL }
    public static var stringsLanguage: String { L10n.bundle.preferredLocalizations.first ?? "en" }
    /// A kit string as the user sees it now, for the host's checks (such as "Pin").
    public static func localizedString(_ key: String) -> String { L10n.string(key) }

    /// The kit's text for `key`, from the host's `localize` when set.
    static func hostText(_ key: String) -> String? { localize?(key) }
}

#if DEBUG
// MARK: - Acceptance runs (Debug builds only)

extension EmbeddedCapture {
    /// Debug builds: selects `rect` (global screen points, origin bottom left, as NSScreen frames) in the open overlay,
    /// as a drag would, and shows the toolbar. False when no overlay is open.
    @discardableResult
    public static func debugSelect(_ rect: CGRect) -> Bool {
        guard let canvas = EmbeddedCaptureSession.current?.profile?.canvas, let window = canvas.window else { return false }
        let origin = canvas.convert(window.convertPoint(fromScreen: rect.origin), from: nil)
        canvas.selectionRect = NSRect(origin: origin, size: rect.size).intersection(canvas.bounds)
        canvas.lockSelection()
        canvas.layoutChrome()
        return true
    }

    /// Debug builds: a drag from `start` to `end` (global screen points) through the overlay's own mouse handling, with
    /// the tool chosen now, so acceptance screenshots show real annotations whatever reaches the window server.
    /// Returns the overlay's annotation count after it, or nil when no overlay is open.
    @discardableResult
    public static func debugDrag(from start: CGPoint, to end: CGPoint, steps: Int = 8) -> Int? {
        guard let canvas = EmbeddedCaptureSession.current?.profile?.canvas, let window = canvas.window else { return nil }
        func send(_ type: NSEvent.EventType, _ point: CGPoint) {
            let location = window.convertPoint(fromScreen: point)
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                                 pressure: type == .leftMouseUp ? 0 : 1) else { return }
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
        send(.leftMouseDown, start)
        let count = max(1, steps)
        for step in 1...count {
            let t = CGFloat(step) / CGFloat(count)
            send(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
        }
        send(.leftMouseUp, end)
        return canvas.annotations.count
    }

    /// Debug builds: a key press in the open overlay, through its own key handling (tool letters, ↩, ⇧↩, Esc…).
    @discardableResult
    public static func debugKey(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        guard let canvas = EmbeddedCaptureSession.current?.profile?.canvas, let window = canvas.window,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, characters: characters,
                                           charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) else { return false }
        // As a key pressed: through the app (its event monitors, such as a spoken label's Esc), to the key window and
        // its first responder. Nothing is delivered when the overlay isn't the key window: `debugFocus` says why.
        guard window.isKeyWindow else { return false }
        NSApp.sendEvent(event)
        return true
    }

    /// Debug builds: where keys go now, for acceptance runs: whether the overlay is the key window, what has focus,
    /// and what takes Esc first (typing, a menu, the color popover, a spoken label).
    public static var debugFocus: [String: String] {
        guard let canvas = EmbeddedCaptureSession.current?.profile?.canvas, let window = canvas.window else { return ["overlay": "none"] }
        return [
            "overlay": "open",
            "overlayIsKey": String(window.isKeyWindow),
            "appIsActive": String(NSApp.isActive),
            "keyWindow": NSApp.keyWindow.map { String(describing: type(of: $0)) + " " + ($0.title.isEmpty ? "#\($0.windowNumber)" : $0.title) } ?? "none",
            "firstResponder": window.firstResponder.map { String(describing: type(of: $0)) } ?? "none",
            "editingText": String(canvas.isEditingText),
            "colorPopover": String(canvas.embedded?.toolbar.popover != nil),
            "spokenLabelTakesEsc": String(canvas.spokenLabels?.takesEscape == true),
            "annotations": String(canvas.annotations.count),
            "escapeWarnedAt": EmbeddedCaptureSession.current?.discardGuard.warnedAt.map { String(format: "%.1fs ago", -$0.timeIntervalSinceNow) } ?? "never"
        ]
    }

    /// Debug builds: the open overlay's annotation count, nil when none is open.
    public static var debugAnnotationCount: Int? { EmbeddedCaptureSession.current?.profile?.canvas?.annotations.count }
}
#endif
