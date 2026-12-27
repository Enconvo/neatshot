import Cocoa

// MARK: - The embedded capture session (EmbeddedCapture.start)
//
// Everything here runs only while a host app (Enconvo) has a capture open: NeatShot's own captures never make a
// session, so `ScreenshotCoordinator.embedded` stays nil and they behave as before.

/// What a key does in the embedded overlay once a selection is made (the plan's key table; Doodle's letters win).
enum EmbeddedKeyAction: Equatable {
    case send, sendNewChat, done, copy, saveAs, escape, delete
    case tool(AnnotationTool)
    case select, eraser, image, whiteboard, cursorHighlight, colorPopover
}

enum EmbeddedKeys {
    /// The tool letters, without modifiers.
    static let letters: [String: EmbeddedKeyAction] = [
        "a": .tool(.arrow), "l": .tool(.line), "p": .tool(.brush), "h": .tool(.highlighter), "r": .tool(.rectangle),
        "o": .tool(.ellipse), "n": .tool(.step), "t": .tool(.text), "m": .tool(.mosaic), "u": .tool(.blur),
        "f": .tool(.spotlight), "v": .select, "e": .eraser, "i": .image, "b": .whiteboard, "k": .cursorHighlight,
        "c": .colorPopover,
    ]

    /// nil: the key isn't the embedded overlay's, and NeatShot's own handling runs (arrows, ⌘Z, digits…).
    static func action(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags, swapsReturn: Bool) -> EmbeddedKeyAction? {
        let flags = modifiers.intersection([.command, .shift, .option, .control])
        switch keyCode {
        case 36, 76: // Return, Enter
            // ⌘↩: a new chat when the host offers one, else a plain send.
            if flags == [.command] { return .sendNewChat }
            if flags == [.shift] { return swapsReturn ? .send : .done }
            if flags.isEmpty { return swapsReturn ? .done : .send }
            return nil
        case 53: return flags.isEmpty ? .escape : nil
        case 51, 117: return flags.isEmpty ? .delete : nil // Delete, Forward Delete
        default: break
        }
        let key = characters?.lowercased() ?? ""
        if flags == [.command] {
            if key == "c" { return .copy }
            if key == "s" { return .saveAs }
            return nil
        }
        if flags == [.command, .shift], key == "s" { return .saveAs }
        guard flags.isEmpty else { return nil }
        return letters[key]
    }
}

/// Doodle's rule for closing with annotations: the first Esc (or capture hotkey) only warns; a second within 2 s discards.
struct EmbeddedDiscardGuard {
    static let window: TimeInterval = 2
    private(set) var warnedAt: Date?

    /// True when this press closes the overlay; false when it only warns.
    mutating func press(hasAnnotations: Bool, now: Date = Date()) -> Bool {
        guard hasAnnotations else { warnedAt = nil; return true }
        if let warnedAt, now.timeIntervalSince(warnedAt) <= Self.window {
            self.warnedAt = nil
            return true
        }
        warnedAt = now
        return false
    }
}

/// The toolbar's remembered state, reported to the host with `.toolbarStateChanged`.
struct EmbeddedToolbarState: Equatable {
    var color: NSColor
    var lineWidth: CGFloat
    var whiteboard: Bool
    var cursorHighlight: Bool
    var speakAfterEachShape: Bool

    /// Doodle's palette.
    static let palette: [NSColor] = [
        NSColor(srgbRed: 1, green: 0x3B / 255.0, blue: 0x30 / 255.0, alpha: 1),
        NSColor(srgbRed: 1, green: 0x95 / 255.0, blue: 0, alpha: 1),
        NSColor(srgbRed: 1, green: 0xCC / 255.0, blue: 0, alpha: 1),
        NSColor(srgbRed: 0x34 / 255.0, green: 0xC7 / 255.0, blue: 0x59 / 255.0, alpha: 1),
        NSColor(srgbRed: 0, green: 0x7A / 255.0, blue: 1, alpha: 1),
        NSColor(srgbRed: 0xAF / 255.0, green: 0x52 / 255.0, blue: 0xDE / 255.0, alpha: 1),
        .white, .black,
    ]
    /// The slider's range, as Doodle's.
    static let lineWidths: ClosedRange<CGFloat> = 0.5...20
    static let defaultLineWidth: CGFloat = 4

    init(options: EmbeddedCapture.Options) {
        color = options.color ?? Self.palette[0]
        lineWidth = min(max(options.lineWidth ?? Self.defaultLineWidth, Self.lineWidths.lowerBound), Self.lineWidths.upperBound)
        whiteboard = options.whiteboard
        cursorHighlight = options.cursorHighlight
        speakAfterEachShape = options.speakAfterEachShape
    }
}

extension EmbeddedCapture.Mode {
    var captureMode: CaptureMode {
        switch self {
        case .area, .recording: return .area
        case .window: return .window
        case .fullscreen: return .fullscreen
        case .scrolling: return .scrolling
        case .text: return .text
        case .colorPicker: return .colorPicker
        }
    }

    init(_ mode: CaptureMode) {
        switch mode {
        case .area: self = .area
        case .window: self = .window
        case .fullscreen: self = .fullscreen
        case .scrolling: self = .scrolling
        case .text: self = .text
        case .colorPicker: self = .colorPicker
        }
    }
}

final class EmbeddedCaptureSession {
    static var current: EmbeddedCaptureSession?

    let options: EmbeddedCapture.Options
    let onEvent: (EmbeddedCapture.Event) -> Void
    private var completion: ((EmbeddedCapture.Result) -> Void)?
    var mode: EmbeddedCapture.Mode
    var toolbarState: EmbeddedToolbarState {
        didSet {
            guard toolbarState != oldValue else { return }
            onEvent(.toolbarStateChanged(color: toolbarState.color, lineWidth: toolbarState.lineWidth, whiteboard: toolbarState.whiteboard,
                                         cursorHighlight: toolbarState.cursorHighlight, speakAfterEachShape: toolbarState.speakAfterEachShape))
        }
    }
    /// The spoken labels' text, in the order they landed.
    var spokenLabels: [String] = []
    var discardGuard = EmbeddedDiscardGuard()
    /// The host's windows on screen as the overlay opened: captures keep them (NeatShot leaves its own windows out).
    private(set) var hostWindows: Set<CGWindowID> = []
    /// Set while the session closes the overlay itself, so the coordinator doesn't report an unexpected close.
    private(set) var isEnding = false
    /// The overlay canvas taking input, and its profile.
    weak var profile: EmbeddedCanvasProfile?
    /// The pen layer and the finished-recording hand-off while recording.
    var recording: EmbeddedRecording?
    /// A feature opened from the host's menu (`EmbeddedCapture.perform`) rather than `start`.
    var feature: EmbeddedCapture.Feature?

    init(options: EmbeddedCapture.Options, onEvent: @escaping (EmbeddedCapture.Event) -> Void,
         completion: @escaping (EmbeddedCapture.Result) -> Void) {
        self.options = options
        self.onEvent = onEvent
        self.completion = completion
        self.mode = options.mode
        self.toolbarState = EmbeddedToolbarState(options: options)
    }

    var isFinished: Bool { completion == nil }

    /// Inside a host, NeatShot's rule of leaving its own windows out of captures would leave out the host's: the
    /// host's windows on screen as the overlay opened stay in, and so do the recording pen's marks.
    var keptWindowNumbers: Set<CGWindowID> {
        let visible = Set(NSApp.windows.compactMap { $0.isVisible ? $0.cgWindowID : nil })
        return hostWindows.intersection(visible).union(recording?.keptWindowNumbers ?? [])
    }

    func begin() {
        EmbeddedCapture.isHosted = true
        EmbeddedCapture.askTitle = options.sendTitle
        EmbeddedCapture.willShowOverlay()
        hostWindows = Set(NSApp.windows.compactMap { window -> CGWindowID? in
            guard window.isVisible, !(window is OverlayPanel) else { return nil }
            return window.cgWindowID
        })
        onEvent(.opened(mode: options.mode, freezesScreen: options.freezesScreen))
        if options.mode == .recording {
            startRecording(on: nil)
            return
        }
        guard ScreenshotCoordinator.shared.startEmbedded(self, mode: options.mode) else {
            end(EmbeddedCapture.Result(exit: nil, closeReason: .failed, mode: options.mode))
            return
        }
    }

    func modeChanged(_ mode: CaptureMode) { self.mode = EmbeddedCapture.Mode(mode) }

    // MARK: Exits

    /// What Done (⇧↩, the Done button) does: copy and show the corner overlay, or send when opened from the host.
    var doneExit: EmbeddedCapture.Exit { options.returnsToHost ? .sendToHost : .done }

    /// What ⌘↩ and the new-chat button do: a new chat when the host offers one, else a plain send.
    var newChatExit: EmbeddedCapture.Exit { options.newChatTitle == nil ? .sendToHost : .sendToHostNewChat }

    /// An exit the user chose in the overlay. Waits for spoken labels still being transcribed.
    func perform(_ exit: EmbeddedCapture.Exit, reason: EmbeddedCapture.CloseReason = .exit) {
        guard let canvas = profile?.canvas else { return }
        if canvas.spokenLabels?.deferUntilLabelsLand({ [weak self] in self?.perform(exit, reason: reason) }) == true { return }
        if exit == .save {
            saveAs(reason: reason)
            return
        }
        guard finishNow(exit, reason: reason) != nil else { NSSound.beep(); return }
    }

    /// Ends the overlay now with `exit` and returns its result; nil when no selection is made yet. Renders on the main
    /// thread (the Smart Bar needs the image at once).
    func finishNow(_ exit: EmbeddedCapture.Exit, reason: EmbeddedCapture.CloseReason) -> EmbeddedCapture.Result? {
        if exit == .save { return saveAs(reason: reason) }
        guard let profile, let canvas = profile.canvas, canvas.isSelectionLocked else { return nil }
        profile.prepareForExport()
        guard let selection = try? canvas.makeSelection(), let document = try? selection.document(),
              let png = try? document.renderedPNG(), let image = NSImage(data: png) else { return nil }
        var result = EmbeddedCapture.Result(exit: exit, closeReason: reason, mode: mode)
        result.image = image
        result.annotationCount = canvas.annotations.count
        result.spokenLabels = spokenLabels
        let rectInScreen = canvas.selectionInScreen
        closeOverlay()
        switch exit {
        case .sendToHost, .sendToHostNewChat:
            result.fileURL = Self.writeTemporaryPNG(png, name: options.saveFileName(Date()))
        case .done:
            // Copied, kept in NeatShot's history for the corner overlay's Edit, and the corner overlay (the Quick board's
            // card) shown unless Show Quick Overlay (ENShot.ShowQuickOverlay) is off; then a Copied toast.
            CaptureActions.deliver(document, then: .copy, autoBeautify: false, showsQuickOverlay: AppSettings.shared.showQuickOverlay)
        case .copy:
            Self.copyPNG(png)
            Toast.showCopied(Format.pixels(document.exportPixelSize))
        case .pin:
            PinManager.shared.pin(image: image, screenRect: rectInScreen, documentID: nil)
        case .recognizeText:
            OCRWindowController.shared.recognizeAndShow(image: image)
        case .save:
            break
        }
        end(result)
        return result
    }

    /// ⌘S / Save As: a save panel in front of the overlay. Cancelled, the overlay stays.
    @discardableResult
    private func saveAs(reason: EmbeddedCapture.CloseReason) -> EmbeddedCapture.Result? {
        guard let profile, let canvas = profile.canvas, canvas.isSelectionLocked else { return nil }
        profile.prepareForExport()
        guard let selection = try? canvas.makeSelection(), let document = try? selection.document(),
              let png = try? document.renderedPNG() else { NSSound.beep(); return nil }
        let settings = AppSettings.shared
        let format = Self.saveFormat(settings.imageFormat)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.type]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = options.saveFileName(Date()) + "." + format.fileExtension
        panel.directoryURL = options.saveDirectory ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        guard panel.runModal() == .OK, let url = panel.url else {
            canvas.window?.makeKeyAndOrderFront(nil)
            canvas.window?.makeFirstResponder(canvas)
            return nil
        }
        do { try Self.saveData(document: document, png: png, format: format, sRGB: settings.convertsToSRGB).write(to: url, options: .atomic) } catch {
            CaptureUI.show(error)
            return nil
        }
        onEvent(.saveDirectoryChosen(url.deletingLastPathComponent()))
        var result = EmbeddedCapture.Result(exit: .save, closeReason: reason, mode: mode)
        result.image = NSImage(data: png)
        result.fileURL = url
        result.annotationCount = canvas.annotations.count
        result.spokenLabels = spokenLabels
        closeOverlay()
        Toast.show(L("Saved"), detail: url.lastPathComponent, symbol: "square.and.arrow.down")
        end(result)
        return result
    }

    /// The format Save As writes: Settings › Saving › Format (ENShot.ImageFormat), or PNG for WebP when this build
    /// can't write it (Enconvo has no libcaesium).
    static func saveFormat(_ chosen: ImageFormat) -> ImageFormat {
        chosen == .webp && !WebPEncoder.isAvailable ? .png : chosen
    }

    /// The file's bytes in `format`; the PNG already rendered is written as it is.
    static func saveData(document: CaptureDocument, png: Data, format: ImageFormat, sRGB: Bool) throws -> Data {
        guard format != .png || sRGB else { return png }
        return try ImageEncoder.data(from: document.renderedCGImage(), format: format, sRGB: sRGB)
    }

    /// Esc in the overlay: with annotations, the first press warns and a second within 2 s discards.
    func escapePressed(reason: EmbeddedCapture.CloseReason) {
        let annotated = !(profile?.canvas?.annotations.isEmpty ?? true)
        guard discardGuard.press(hasAnnotations: annotated) else {
            Toast.show(reason == .hotkey ? L("Press the shortcut again to discard your marks")
                       : reason == .doubleRightClick ? L("Right-click again to discard your marks") : L("Press Esc again to discard your marks"),
                       symbol: "trash", duration: EmbeddedDiscardGuard.window)
            return
        }
        var result = EmbeddedCapture.Result(exit: nil, closeReason: reason, mode: mode)
        result.discardedAnnotations = annotated
        result.annotationCount = profile?.canvas?.annotations.count ?? 0
        closeOverlay()
        end(result)
    }

    func hotkeyPressed(reason: EmbeddedCapture.CloseReason) {
        if let recording, recording.isRecording { recording.stop(); return }
        escapePressed(reason: reason)
    }

    func cancel(reason: EmbeddedCapture.CloseReason) {
        recording?.discard()
        closeOverlay()
        end(EmbeddedCapture.Result(exit: nil, closeReason: reason, mode: mode))
    }

    func dictationKey(down: Bool) { profile?.dictationKey(down: down) }

    // MARK: Hand-offs

    /// Scrolling capture runs on its own once its region is chosen; it delivers as NeatShot does (clipboard, corner overlay).
    func handedOffToScrolling() {
        isEnding = true
        end(EmbeddedCapture.Result(exit: .done, closeReason: .exit, mode: .scrolling))
    }

    /// Record in the mode bar, or a session opened in `.recording`.
    func startRecording(on screen: NSScreen?) {
        mode = .recording
        let recording = EmbeddedRecording(session: self)
        self.recording = recording
        recording.begin(on: screen)
    }

    /// The recording ended: written to `url` (nil when discarded or cancelled).
    func recordingEnded(_ url: URL?, duration: TimeInterval) {
        recording = nil
        guard let url else {
            end(EmbeddedCapture.Result(exit: nil, closeReason: .exit, mode: .recording))
            return
        }
        onEvent(.recordingFinished(url, duration: duration))
        var result = EmbeddedCapture.Result(exit: .done, closeReason: .exit, mode: .recording)
        result.fileURL = url
        end(result)
    }

    /// The overlay closed without the session (a display change, a failed capture, a window capture handed off).
    func overlayClosedUnexpectedly() {
        guard !isEnding, recording == nil else { return }
        end(EmbeddedCapture.Result(exit: nil, closeReason: .screenChange, mode: mode))
    }

    private func closeOverlay() {
        isEnding = true
        ScreenshotCoordinator.shared.closeEmbeddedOverlay()
        isEnding = false
    }

    func end(_ result: EmbeddedCapture.Result) {
        guard let completion else { return }
        self.completion = nil
        isEnding = true
        if EmbeddedCaptureSession.current === self { EmbeddedCaptureSession.current = nil }
        ScreenshotCoordinator.shared.embeddedSessionEnded(self)
        completion(result)
    }

    // MARK: Files

    static func writeTemporaryPNG(_ png: Data, name: String) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NeatShotKit", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        let url = folder.appendingPathComponent((safe.isEmpty ? "Screenshot" : safe) + ".png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    static func copyPNG(_ png: Data) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
    }
}
