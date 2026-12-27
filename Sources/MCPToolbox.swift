import Cocoa
import AVFoundation

/// Runs the calls of the command layer (`MCPToolCall`), for AI assistants and the command line alike. Main thread: it
/// reads the screens and windows and starts captures the way URL actions do, and leaves rendering, encoding, file
/// reading and text recognition to background queues. Every answer is an `MCPToolResult`.
final class MCPToolbox {
    let settings: AppSettings
    let store: CaptureStore
    let source: MCPCaptureSource
    let recorder: MCPRecorder
    let interactive: MCPInteractiveCapture
    /// Tells the user an assistant (or the command line) started using NeatShot, once per name.
    var announceClient: (String) -> Void = MCPToolbox.showClientNotice
    /// Shown when Screen Recording permission is missing.
    var showPermissionNeeded: () -> Void = { CaptureUI.showScreenRecordingNeeded() }
    var copyToClipboard: (CaptureDocument, @escaping (Error?) -> Void) -> Void = { CaptureActions.copy($0, completion: $1) }
    var copyCapture: (UUID, CaptureStore, @escaping (Error?) -> Void) -> Void = { CaptureActions.copy($0, store: $1, completion: $2) }
    var pinDocument: (CaptureDocument, @escaping (Error?) -> Void) -> Void = { CaptureActions.pin($0, completion: $1) }
    /// Pins the clipboard's image; false when there is none.
    var pinClipboard: () -> Bool = {
        guard PastedImage.image(from: NSPasteboard.general) != nil else { return false }
        PinManager.shared.pinClipboard()
        return true
    }
    var openEditor: (CaptureDocument) -> Void = { ProjectEditorController.open($0) }
    var openRecording: (UUID) -> Void = { RecordingActions.edit($0) }
    var openWindow: (String) -> Void = { page in
        switch page {
        case "history": MainWindowController.shared.show(.library)
        case "settings": SettingsWindowController.shared.show(.general)
        default: MainWindowController.shared.show(.home)
        }
    }
    /// Counts down a delayed capture where the user sees it.
    var showCountdown: (Int) -> Void = { Toast.show(L("Capturing in %d s", $0), symbol: "timer", duration: 0.95) }
    /// The frontmost app's name, for a screen or region capture's history entry.
    var frontmostApp: () -> String? = { NSWorkspace.shared.frontmostApplication?.localizedName }
    var defaultMicrophone: () -> String? = { AVCaptureDevice.default(for: .audio)?.uniqueID }
    /// How often state is checked while waiting for the user, a scrolling capture or a recording.
    var pollInterval: TimeInterval = 0.1
    /// Extra seconds beyond the countdown to wait for recording startup / device prompts before cancelling.
    var recordingStartWaitMargin: TimeInterval = 20
    /// How long to wait for a capture the user finished to reach history before calling it cancelled.
    var settleTime: TimeInterval = 3
    /// The phone shown in the Phone window, which is asked first.
    var livePhone: () -> (source: PhoneSource, device: PhoneDevice)? = { PhoneCaptureWindowController.livePhone }
    /// Phones for a call made while the Phone window isn't showing one; dropped when the call ends.
    var makePhoneSource: () -> PhoneSource = { CombinedPhoneSource([PhoneDeviceSource(), AndroidPhoneSource()]) }
    /// How long a new source waits for phones: an iPhone shows up a moment after screen capture devices are allowed.
    var phoneDiscoveryTime: TimeInterval = 3

    init(settings: AppSettings = .shared, store: CaptureStore = .shared, source: MCPCaptureSource = MCPLiveCaptureSource(),
         recorder: MCPRecorder = RecordingCoordinator.shared, interactive: MCPInteractiveCapture = MCPLiveInteractiveCapture()) {
        self.settings = settings
        self.store = store
        self.source = source
        self.recorder = recorder
        self.interactive = interactive
    }

    /// One relayed request, {"tool", "arguments", "client", "channel"}.
    func handle(_ request: Data, completion: @escaping (MCPToolResult) -> Void) {
        guard let object = (try? MCPJSON.parse(request)) as? [String: Any], let name = object["tool"] as? String else {
            completion(.error("The request couldn't be read.", kind: .usage))
            return
        }
        let client = MCPSession.sanitizedClientName(object["client"] as? String ?? "")
        let channel = (object["channel"] as? String).flatMap(MCPChannel.init) ?? .mcp
        call(name, arguments: object["arguments"] as? [String: Any] ?? [:], client: client.isEmpty ? "AI assistant" : client,
             channel: channel, completion: completion)
    }

    func call(_ name: String, arguments: [String: Any], client: String, channel: MCPChannel = .mcp, completion: @escaping (MCPToolResult) -> Void) {
        guard settings.allowMCP else { completion(.error(MCPMessages.disabled, kind: .disabled)); return }
        let call: MCPToolCall
        do { call = try MCPTools.parse(name: name, arguments: arguments, channel: channel) } catch {
            completion(.error((error as? MCPArgumentError)?.message ?? "\(error)", kind: .usage))
            return
        }
        noteClient(client)
        if call.isRecording, !settings.allowMCPRecording { completion(.error(MCPMessages.recordingDisabled, kind: .disabled)); return }
        if call.capturesScreen, !source.hasScreenRecordingPermission {
            showPermissionNeeded()
            completion(.error(MCPMessages.noPermission, kind: .permission))
            return
        }
        run(call, completion: completion)
    }

    private func noteClient(_ client: String) {
        var known = settings.mcpKnownClients
        guard !known.contains(client) else { return }
        known.append(client)
        settings.mcpKnownClients = known
        announceClient(client)
    }

    static func showClientNotice(_ client: String) {
        NoticeCenter.shared.show(Notice(style: .info, title: L("%@ is using NeatShot", client),
            message: L("It can capture your screen and read the text on it. You can turn this off in Settings › Automation."),
            actions: [NoticeAction(title: L("Close"), handler: {}),
                      NoticeAction(title: L("Open Settings"), isPrimary: true, handler: { SettingsWindowController.shared.show(.automation) })],
            key: "mcp.client"))
    }

    private func run(_ call: MCPToolCall, completion: @escaping (MCPToolResult) -> Void) {
        switch call {
        case .listDisplays: completion(listDisplays())
        case .listWindows(let app): completion(listWindows(app: app))
        case .captureScreenshot(let target, let output, let cursor, let shadow, let delay, let save, let copy):
            countdown(delay, canContinue: { [self] in settings.allowMCP }, cancelled: {
                completion(.error(MCPMessages.disabled, kind: .disabled))
            }) { [self] in
                guard source.hasScreenRecordingPermission else {
                    showPermissionNeeded()
                    completion(.error(MCPMessages.noPermission, kind: .permission))
                    return
                }
                captureScreenshot(target, output: output, includeCursor: cursor, shadow: shadow, save: save, copy: copy, completion: completion)
            }
        case .captureAreaInteractive(let output, let timeout, let delay, let copy):
            captureArea(output: output, timeout: timeout, delay: delay, copy: copy, completion: completion)
        case .scrollingCapture(let window, let output, let seconds): scrollingCapture(window, output: output, maxSeconds: seconds, completion: completion)
        case .recognizeText(let source, let boxes): recognize(source) { completion(Self.textResult($0, includeBoxes: boxes)) }
        case .readQRCodes(let source): recognize(source) { completion(Self.codesResult($0)) }
        case .listRecentCaptures(let limit, let query): listRecent(limit: limit, query: query, completion: completion)
        case .getCapture(let id, let output): getCapture(id, output: output, completion: completion)
        case .pinImage(let source): pin(source, completion: completion)
        case .openInEditor(let source): edit(source, completion: completion)
        case .copyToClipboard(let id): copy(id, completion: completion)
        case .startScreenRecording(let target, let options): startRecording(target, options: options, completion: completion)
        case .stopScreenRecording(let path): stopRecording(outputPath: path, completion: completion)
        case .getRecordingStatus: completion(recordingStatus())
        case .getVideoEdit(let id): videoEdit(id, completion: completion)
        case .setVideoEdit(let id, let patch, let revision): videoEdit(id, patch: patch, expectedRevision: revision, completion: completion)
        case .exportRecording(let id, let options): exportRecording(id, options: options, completion: completion)
        case .openWindow(let page):
            openWindow(page)
            completion(.json(["opened": page]))
        case .listPhones: listPhones(completion: completion)
        case .capturePhoneScreenshot(let device, let output, let frame, let save, let copy):
            capturePhone(device, output: output, deviceFrame: frame, save: save, copy: copy, completion: completion)
        }
    }

    private func poll(timeout: TimeInterval, until condition: @escaping () -> Bool, done: @escaping (Bool) -> Void) {
        let deadline = Date(timeIntervalSinceNow: timeout)
        if condition() { done(true); return }
        let timer = Timer(timeInterval: pollInterval, repeats: true) { timer in
            if condition() { timer.invalidate(); done(true) } else if Date() > deadline { timer.invalidate(); done(false) }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func countdown(_ seconds: Int, canContinue: @escaping () -> Bool, cancelled: @escaping () -> Void, then body: @escaping () -> Void) {
        guard canContinue() else { cancelled(); return }
        guard seconds > 0 else { body(); return }
        showCountdown(seconds)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { cancelled(); return }
            self.countdown(seconds - 1, canContinue: canContinue, cancelled: cancelled, then: body)
        }
    }

    // MARK: Geometry

    private var primaryHeight: CGFloat { ScreenGeometry.primaryHeight(source.displays().map(\.frame)) }

    /// A frame in the tools' coordinates: global points, origin at the main display's top-left corner, y down.
    private func frameJSON(_ rect: CGRect) -> [String: Any] {
        Self.rectJSON(ScreenGeometry.flipped(rect, primaryHeight: primaryHeight))
    }

    private static func rectJSON(_ rect: CGRect) -> [String: Any] {
        func value(_ number: CGFloat) -> Double { (Double(number) * 10).rounded() / 10 }
        return ["x": value(rect.minX), "y": value(rect.minY), "width": value(rect.width), "height": value(rect.height)]
    }

    private func listDisplays() -> MCPToolResult {
        let displays = source.displays().map { display -> [String: Any] in
            ["id": Int(display.id), "name": display.name, "frame": frameJSON(display.frame), "scale": Double(display.scale), "main": display.isMain,
             "pixel_width": Int((display.frame.width * display.scale).rounded()), "pixel_height": Int((display.frame.height * display.scale).rounded())]
        }
        return .json(["displays": displays])
    }

    private func listWindows(app: String?) -> MCPToolResult {
        let windows = source.windows().filter { window in app.map { window.app.localizedCaseInsensitiveContains($0) } ?? true }
        var result: [String: Any] = ["windows": windows.map { ["id": Int($0.id), "app": $0.app, "title": $0.title, "frame": frameJSON($0.frame)] }]
        if !source.hasScreenRecordingPermission {
            result["note"] = "Window titles are hidden until NeatShot has Screen Recording permission."
        }
        return .json(result)
    }

    // MARK: Capturing

    /// A capture made for a tool. `screenRect` is where it was on screen (AppKit global coordinates).
    struct Captured {
        var image: CGImage
        var screenRect: CGRect
        var kind: CaptureKind
        var title: String
        var sourceApp: String?
        var note: String?
    }

    /// The display with `id`, or the main display when nil.
    func display(id: UInt32?) -> Result<MCPDisplay, MCPFailure> {
        let displays = source.displays()
        let found = id == nil ? displays.first(where: \.isMain) ?? displays.first : displays.first { $0.id == id }
        guard let found else {
            let ids = displays.map { String($0.id) }.joined(separator: ", ")
            return .failure(MCPFailure(message: "No display with id \(id.map(String.init) ?? "?"). Connected displays: \(ids). Call list_displays.", kind: .usage))
        }
        return .success(found)
    }

    func resolveWindow(id: UInt32?, app: String?, title: String?) -> Result<MCPWindow, MCPFailure> {
        let windows = source.windows()
        if let id {
            guard let window = windows.first(where: { $0.id == id }) else {
                return .failure(MCPFailure(message: "No window with id \(id) is on screen. Call list_windows for the current ids."))
            }
            return .success(window)
        }
        let match = windows.first { window in
            (app.map { window.app.localizedCaseInsensitiveContains($0) } ?? true)
                && (title.map { window.title.localizedCaseInsensitiveContains($0) } ?? true)
        }
        guard let match else {
            let wanted = [app.map { "app \"\($0)\"" }, title.map { "title \"\($0)\"" }].compactMap { $0 }.joined(separator: " and ")
            return .failure(MCPFailure(message: "No on-screen window matches \(wanted). Call list_windows to see what is open."))
        }
        return .success(match)
    }

    /// The display a rectangle (AppKit) is mostly on, and the part of the rectangle on it.
    func displayContaining(_ rect: CGRect) -> (display: MCPDisplay, visible: CGRect)? {
        source.displays().map { ($0, $0.frame.intersection(rect)) }
            .filter { !$0.1.isNull && $0.1.width >= 1 && $0.1.height >= 1 }
            .max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }
    }

    /// `visible` (AppKit global coordinates, on `display`) cut from a capture of `display`.
    private func crop(_ image: CGImage, display: MCPDisplay, to visible: CGRect) -> CGImage? {
        ScreenGeometry.crop(image, to: visible.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY), displaySize: display.frame.size)
    }

    /// The area the user selected last in the capture overlay (`AppSettings.lastCaptureArea`), in top-left global points.
    private func previousArea() -> Result<CGRect, MCPFailure> {
        guard let area = settings.lastCaptureArea else {
            return .failure(MCPFailure(message: "There's no previous area yet: the user hasn't selected an area in NeatShot's capture overlay.", kind: .usage))
        }
        return .success(ScreenGeometry.flipped(area, primaryHeight: primaryHeight))
    }

    func capture(_ target: MCPTarget, showsCursor: Bool, shadow: Bool = false, completion: @escaping (Result<Captured, MCPFailure>) -> Void) {
        switch target {
        case .previousArea:
            switch previousArea() {
            case .failure(let failure): completion(.failure(failure))
            case .success(let quartz): capture(.region(quartz), showsCursor: showsCursor, shadow: shadow, completion: completion)
            }
        case .screen(let id):
            let display: MCPDisplay
            switch self.display(id: id) {
            case .failure(let failure): completion(.failure(failure)); return
            case .success(let value): display = value
            }
            let app = frontmostApp()
            source.capture(display: display, showsCursor: showsCursor) { result in
                completion(result.map { Captured(image: $0, screenRect: display.frame, kind: .fullscreen, title: display.name, sourceApp: app) })
            }
        case .window(let id, let app, let title):
            switch resolveWindow(id: id, app: app, title: title) {
            case .failure(let failure): completion(.failure(failure))
            case .success(let window):
                source.capture(window: window, showsCursor: showsCursor, shadow: shadow) { result in
                    completion(result.map { captured in
                        Captured(image: captured.0, screenRect: window.frame, kind: .window, title: window.title.isEmpty ? window.app : window.title,
                                 sourceApp: window.app)
                    })
                }
            }
        case .region(let quartz):
            let rect = ScreenGeometry.flipped(quartz, primaryHeight: primaryHeight)
            guard let (display, visible) = displayContaining(rect) else {
                completion(.failure(MCPFailure(message: "That region isn't on any display. Call list_displays for the screen frames.", kind: .usage)))
                return
            }
            let note = visible.size == rect.size ? nil : "The region was clipped to display \(display.id) (\(display.name)), the one it is mostly on."
            let app = frontmostApp()
            source.capture(display: display, showsCursor: showsCursor) { [self] result in
                completion(result.flatMap { image in
                    guard let cropped = crop(image, display: display, to: visible) else {
                        return .failure(MCPFailure(message: "That region is too small to capture.", kind: .usage))
                    }
                    return .success(Captured(image: cropped, screenRect: visible, kind: .area, title: L("Screenshot"), sourceApp: app, note: note))
                })
            }
        }
    }

    /// Answers with `image` as the tool's output: encoded for the model unless the command line left it out, and written
    /// to the command line's output path. `info` becomes the text block. Encoding and writing run in the background.
    private func answer(image: CGImage, info: [String: Any], output: MCPOutput, completion: @escaping (MCPToolResult) -> Void) {
        let compression = settings.imageCompression
        DispatchQueue.global(qos: .userInitiated).async {
            var info = info
            var content: [[String: Any]] = []
            if let path = output.outputPath {
                do {
                    try Self.write(image, to: path, format: output.image.format, compression: compression)
                    info["output_path"] = path
                } catch {
                    let reason = (error as? MCPFailure)?.message ?? error.localizedDescription
                    completion(.error("The image couldn't be written to \(path): \(reason)", kind: error is MCPFailure ? .usage : .failed))
                    return
                }
            }
            if output.includeImage {
                guard let encoded = try? MCPImage.encode(image, options: output.image) else {
                    completion(.error("The image couldn't be encoded."))
                    return
                }
                info["returned_width"] = encoded.width
                info["returned_height"] = encoded.height
                content.append(encoded.content)
            }
            content.append(["type": "text", "text": MCPToolResult.json(info).text])
            completion(MCPToolResult(content: content))
        }
    }

    /// Writes the full-size image to a file the command line named, replacing it; compressed when Settings say so
    /// (`compression`, on this background thread).
    static func write(_ image: CGImage, to path: String, format: MCPImageFormat, compression: ImageCompression? = nil) throws {
        let url = URL(fileURLWithPath: path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw MCPFailure(message: "The folder \(url.deletingLastPathComponent().path) doesn't exist.")
        }
        let output = format == .jpeg ? MCPImage.scaled(image, maxDimension: Int.max, opaque: true) : image
        var data = try ImageEncoder.data(from: output, format: format == .jpeg ? .jpeg : .png)
        if let compression { data = ImageCompressor.compress(data, with: compression).data }
        try data.write(to: url, options: .atomic)
    }

    private func captureScreenshot(_ target: MCPTarget, output: MCPOutput, includeCursor: Bool, shadow: Bool, save: Bool, copy: Bool,
                                   completion: @escaping (MCPToolResult) -> Void) {
        capture(target, showsCursor: includeCursor, shadow: shadow) { [self] result in
            let captured: Captured
            switch result {
            case .failure(let failure): completion(.error(failure.message, kind: failure.kind)); return
            case .success(let value): captured = value
            }
            var info: [String: Any] = ["kind": captured.kind.rawValue, "pixel_width": captured.image.width, "pixel_height": captured.image.height,
                                       "frame": frameJSON(captured.screenRect), "saved_to_history": false, "copied_to_clipboard": false]
            if let app = captured.sourceApp { info["app"] = app }
            if let note = captured.note { info["note"] = note }
            let finish = { (info: [String: Any]) in self.answer(image: captured.image, info: info, output: output, completion: completion) }
            guard save || copy else { finish(info); return }
            let size = NSSize(width: captured.screenRect.width, height: captured.screenRect.height)
            let logical = size.width >= 1 && size.height >= 1 ? size : NSSize(width: captured.image.width, height: captured.image.height)
            CaptureDocument.make(image: captured.image, logicalSize: logical, title: captured.title, kind: captured.kind,
                                 sourceApp: captured.sourceApp) { [self] made in
                guard case .success(let document) = made else { info["error"] = "It couldn't be saved."; finish(info); return }
                let copyStep = { (info: [String: Any]) in
                    guard copy else { finish(info); return }
                    self.copyToClipboard(document) { error in
                        var info = info
                        info["copied_to_clipboard"] = error == nil
                        finish(info)
                    }
                }
                guard save else { copyStep(info); return }
                store.save(document) { [self] error in
                    if let error {
                        info["error"] = "It couldn't be saved to history: \(error.localizedDescription)"
                    } else {
                        info["saved_to_history"] = true
                        info["capture_id"] = document.id.uuidString
                        info["path"] = store.imageURL(document.id).path
                    }
                    copyStep(info)
                }
            }
        }
    }

    // MARK: Captures the user finishes

    /// The first capture to reach history from now on that `accepts`; see `.captureCompleted`.
    private final class CaptureWaiter {
        private(set) var id: UUID?
        private var observer: NSObjectProtocol?
        init(store: CaptureStore, accepts: @escaping (CaptureEntry) -> Bool) {
            observer = NotificationCenter.default.addObserver(forName: .captureCompleted, object: nil, queue: .main) { [weak self] note in
                guard let self, self.id == nil, let id = note.object as? UUID, let entry = store.entry(id), accepts(entry) else { return }
                self.id = id
            }
        }
        func stop() { observer.map(NotificationCenter.default.removeObserver); observer = nil }
        deinit { stop() }
    }

    /// Answers with a capture in history, as its full-size image.
    private func answer(capture id: UUID, info extra: [String: Any] = [:], output: MCPOutput, completion: @escaping (MCPToolResult) -> Void) {
        loadImage(id) { [self] result in
            switch result {
            case .failure(let failure): completion(.error(failure.message, kind: failure.kind))
            case .success(let loaded):
                guard let image = loaded.image else { completion(.error("The capture's image couldn't be read.")); return }
                let info = entryJSON(loaded.entry, snippet: nil).merging(extra) { _, new in new }.merging(["capture_id": id.uuidString]) { _, new in new }
                answer(image: image, info: info, output: output, completion: completion)
            }
        }
    }

    private func captureArea(output: MCPOutput, timeout: Int, delay: Int, copy: Bool, completion: @escaping (MCPToolResult) -> Void) {
        guard interactive.beginArea(delay: TimeInterval(delay), copy: copy) else {
            completion(.error("NeatShot is busy with another capture or recording. Try again when it's done."))
            return
        }
        let waiter = CaptureWaiter(store: store) { !$0.isRecording }
        // The overlay opens after the screen is captured, and a finished capture is saved after it closes.
        let openBy = Date(timeIntervalSinceNow: TimeInterval(delay) + 2)
        poll(timeout: TimeInterval(timeout + delay), until: { [self, interactive] in
            !settings.allowMCP || waiter.id != nil || (!interactive.isSelectingArea && Date() > openBy)
        }) { [self] _ in
            if !settings.allowMCP, waiter.id == nil {
                waiter.stop()
                if interactive.isSelectingArea { interactive.cancelArea() }
                completion(.error(MCPMessages.disabled, kind: .disabled))
                return
            }
            // Saved just after the overlay closed.
            poll(timeout: settleTime, until: { waiter.id != nil || self.interactive.isSelectingArea }) { [self] _ in
                waiter.stop()
                if let id = waiter.id {
                    answer(capture: id, output: output, completion: completion)
                } else if !settings.allowMCP {
                    if interactive.isSelectingArea { interactive.cancelArea() }
                    completion(.error(MCPMessages.disabled, kind: .disabled))
                } else if interactive.isSelectingArea {
                    interactive.cancelArea()
                    completion(.error("The user didn't select an area within \(timeout) seconds, so the capture was cancelled.", kind: .cancelled))
                } else {
                    completion(.error("The user cancelled the capture.", kind: .cancelled))
                }
            }
        }
    }

    private func scrollingCapture(_ target: MCPTarget?, output: MCPOutput, maxSeconds: Int, completion: @escaping (MCPToolResult) -> Void) {
        guard source.hasEventControlPermission else { completion(.error(MCPMessages.noEventControl, kind: .permission)); return }
        let window: MCPWindow
        if case .window(let id, let app, let title)? = target {
            switch resolveWindow(id: id, app: app, title: title) {
            case .failure(let failure): completion(.error(failure.message, kind: failure.kind)); return
            case .success(let value): window = value
            }
        } else {
            let pointer = source.pointerLocation
            guard let under = source.windows().first(where: { $0.frame.contains(pointer) }) else {
                completion(.error("There's no window under the pointer. Give window_id or app."))
                return
            }
            window = under
        }
        guard let (display, visible) = displayContaining(window.frame), visible.width >= 60, visible.height >= 60 else {
            completion(.error("Window \(window.id) isn't visible enough on a display to scroll."))
            return
        }
        source.capture(display: display, showsCursor: false) { [self] result in
            guard case .success(let image) = result, let first = crop(image, display: display, to: visible) else {
                completion(.error("The window couldn't be captured. Try again."))
                return
            }
            let waiter = CaptureWaiter(store: store) { $0.kind == .scrolling }
            guard interactive.beginScrolling(display: display, region: visible, first: first) else {
                completion(.error("NeatShot is busy with another capture. Try again when it's done."))
                return
            }
            var finishedHere = false
            // Automatic scrolling stops at the end of the page, at a frame it can't match, or when the user pauses it.
            poll(timeout: TimeInterval(maxSeconds), until: { [interactive] in !interactive.isScrolling || !interactive.isScrollingAutomatically }) { [self] _ in
                // Automatic scrolling pauses when Accessibility is taken away; what was scrolled is kept.
                let lostControl = !source.hasEventControlPermission
                if interactive.isScrolling, waiter.id == nil {
                    finishedHere = true
                    interactive.finishScrolling()
                }
                // A long capture takes a while to stitch and save.
                poll(timeout: finishedHere ? 120 : 10, until: { waiter.id != nil }) { [self] _ in
                    waiter.stop()
                    guard let id = waiter.id else {
                        completion(.error("The scrolling capture was cancelled.", kind: .cancelled))
                        return
                    }
                    var info: [String: Any] = ["app": window.app, "window_id": Int(window.id)]
                    if lostControl { info["note"] = "Scrolling stopped early: NeatShot lost Accessibility permission. The capture holds what was scrolled so far." }
                    answer(capture: id, info: info, output: output, completion: completion)
                }
            }
        }
    }

    // MARK: Files

    /// The largest image file read: what NeatShot's own captures can reach.
    static let maxFilePixels = 100_000_000

    /// Reads an image file in the background; calls back on the main thread.
    private func loadFile(_ path: String, completion: @escaping (Result<CGImage, MCPFailure>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.readImage(path)
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func readImage(_ path: String) -> Result<CGImage, MCPFailure> {
        let url = URL(fileURLWithPath: path)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            return .failure(MCPFailure(message: "There's no file at \(path).", kind: .usage))
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return .failure(MCPFailure(message: "\(url.lastPathComponent) isn't an image NeatShot can read."))
        }
        // Checked before decoding: a small file can claim billions of pixels.
        guard width > 0, height > 0, width * height <= maxFilePixels,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            return .failure(MCPFailure(message: "\(url.lastPathComponent) is too large or can't be decoded."))
        }
        return .success(image)
    }

    /// A document for an image file, not in history.
    private func document(forFile path: String, completion: @escaping (Result<CaptureDocument, MCPFailure>) -> Void) {
        loadFile(path) { result in
            switch result {
            case .failure(let failure): completion(.failure(failure))
            case .success(let image):
                let title = (URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
                CaptureDocument.make(image: image, logicalSize: NSSize(width: image.width, height: image.height), title: title.isEmpty ? L("Screenshot") : title,
                                     kind: .imported) { made in
                    completion(made.mapError { _ in MCPFailure(message: "The image couldn't be prepared.") })
                }
            }
        }
    }

    // MARK: Recognition

    struct Recognized {
        var result: CaptureRecognitionResult
        var width: Int
        var height: Int
        /// Where the image was on screen, when it was read from the screen.
        var screenRect: CGRect?
        var primaryHeight: CGFloat
    }

    private static let recognitionQueue = DispatchQueue(label: "com.lionheart.enshort.mcp.recognition", qos: .userInitiated)

    private func recognize(_ source: MCPImageSource, completion: @escaping (Result<Recognized, MCPFailure>) -> Void) {
        let languages = L10n.recognitionLanguages
        let primaryHeight = self.primaryHeight
        let read = { (image: CGImage, screenRect: CGRect?) in
            Self.recognitionQueue.async {
                let result = Result { try CaptureRecognition.recognize(image, languages: languages) }
                completion(result.map { Recognized(result: $0, width: image.width, height: image.height, screenRect: screenRect, primaryHeight: primaryHeight) }
                    .mapError { MCPFailure(message: "Text recognition failed: \($0.localizedDescription)") })
            }
        }
        switch source {
        case .target(let target):
            capture(target, showsCursor: false) { result in
                switch result {
                case .failure(let failure): completion(.failure(failure))
                case .success(let captured): read(captured.image, captured.screenRect)
                }
            }
        case .file(let path):
            loadFile(path) { result in
                switch result {
                case .failure(let failure): completion(.failure(failure))
                case .success(let image): read(image, nil)
                }
            }
        case .capture(let id):
            loadImage(id) { result in
                switch result {
                case .failure(let failure): completion(.failure(failure))
                case .success(let loaded):
                    guard !loaded.entry.isRecording else {
                        completion(.failure(MCPFailure(message: "Capture \(id.uuidString) is a screen recording; text and QR codes are read from screenshots.", kind: .usage)))
                        return
                    }
                    guard let image = loaded.image else { completion(.failure(MCPFailure(message: "The image of capture \(id.uuidString) couldn't be read."))); return }
                    read(image, nil)
                }
            }
        }
    }

    /// Vision's normalized box (origin bottom-left) in image pixels (origin top-left), and on screen when known.
    private static func boxes(_ box: CGRect, in recognized: Recognized) -> [String: Any] {
        let width = CGFloat(recognized.width), height = CGFloat(recognized.height)
        let pixels = CGRect(x: box.minX * width, y: (1 - box.maxY) * height, width: box.width * width, height: box.height * height)
        var result: [String: Any] = ["box": rectJSON(pixels)]
        if let screen = recognized.screenRect, width > 0, height > 0 {
            let topLeft = ScreenGeometry.flipped(screen, primaryHeight: recognized.primaryHeight)
            let sx = screen.width / width, sy = screen.height / height
            result["screen_box"] = rectJSON(CGRect(x: topLeft.minX + pixels.minX * sx, y: topLeft.minY + pixels.minY * sy,
                                                   width: pixels.width * sx, height: pixels.height * sy))
        }
        return result
    }

    static func textResult(_ result: Result<Recognized, MCPFailure>, includeBoxes: Bool) -> MCPToolResult {
        switch result {
        case .failure(let failure): return .error(failure.message, kind: failure.kind)
        case .success(let recognized):
            let text = recognized.result.text
            guard includeBoxes else { return .text(text.isEmpty ? "No text found." : text) }
            let blocks = recognized.result.blocks.map { block -> [String: Any] in
                ["text": block.text, "lines": block.lines].merging(boxes(block.box, in: recognized)) { a, _ in a }
            }
            return .json(["text": text, "blocks": blocks, "image_width": recognized.width, "image_height": recognized.height])
        }
    }

    static func codesResult(_ result: Result<Recognized, MCPFailure>) -> MCPToolResult {
        switch result {
        case .failure(let failure): return .error(failure.message, kind: failure.kind)
        case .success(let recognized):
            let codes = recognized.result.codes.map { code -> [String: Any] in
                ["text": code.payload].merging(boxes(code.box, in: recognized)) { a, _ in a }
            }
            return .json(["count": codes.count, "codes": codes])
        }
    }

    // MARK: History

    struct Loaded {
        var entry: CaptureEntry
        var image: CGImage?
    }

    /// Reads a capture's metadata and image in the background; calls back on the main thread.
    private func loadImage(_ id: UUID, completion: @escaping (Result<Loaded, MCPFailure>) -> Void) {
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<Loaded, MCPFailure>
            if let entry = store.indexedEntry(id) {
                let url = entry.isRecording ? store.thumbnailURL(id) : store.imageURL(id)
                let image = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                result = .success(Loaded(entry: entry, image: image))
            } else {
                result = .failure(MCPFailure(message: "There's no capture with id \(id.uuidString) in NeatShot's history. Call list_recent_captures.", kind: .usage))
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private func entryJSON(_ entry: CaptureEntry, snippet: Int?) -> [String: Any] {
        var json: [String: Any] = ["id": entry.id.uuidString, "title": entry.title, "date": Self.dateFormatter.string(from: entry.createdAt),
                                   "kind": (entry.kind ?? .area).rawValue, "pixel_width": entry.pixelWidth, "pixel_height": entry.pixelHeight,
                                   "path": store.fileURL(entry.id).path]
        if let app = entry.sourceApp { json["app"] = app }
        if let duration = entry.duration { json["duration_seconds"] = (duration * 10).rounded() / 10 }
        if let bytes = entry.byteCount { json["bytes"] = bytes }
        let text = entry.recognizedText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let snippet {
            if !text.isEmpty, snippet > 0 { json["text_snippet"] = text.count > snippet ? String(text.prefix(snippet)) + "…" : text }
        } else {
            json["recognized_text"] = entry.recognizedText
        }
        return json
    }

    private func listRecent(limit: Int, query: String?, completion: @escaping (MCPToolResult) -> Void) {
        let index = CaptureIndex.of(store)
        index.load { [self] result in
            guard case .success = result else { completion(.error("NeatShot's history couldn't be read.")); return }
            let answer = { (entries: [CaptureEntry]) in
                completion(.json(["captures": entries.prefix(limit).map { self.entryJSON($0, snippet: 200) }, "total_matching": entries.count]))
            }
            if let query { index.search(query, completion: answer) } else { answer(index.entries()) }
        }
    }

    private func getCapture(_ id: UUID, output: MCPOutput, completion: @escaping (MCPToolResult) -> Void) {
        loadImage(id) { [self] result in
            switch result {
            case .failure(let failure): completion(.error(failure.message, kind: failure.kind))
            case .success(let loaded):
                let info = entryJSON(loaded.entry, snippet: nil)
                guard let image = loaded.image else { completion(.json(info)); return }
                answer(image: image, info: info, output: output, completion: completion)
            }
        }
    }

    // MARK: Pins, the editor and the clipboard

    private func pin(_ source: MCPImageSource?, completion: @escaping (MCPToolResult) -> Void) {
        let pinned = { [self] (document: CaptureDocument, info: [String: Any]) in
            pinDocument(document) { error in
                if let error { completion(.error("It couldn't be pinned: \(error.localizedDescription)")) } else { completion(.json(info.merging(["pinned": true]) { a, _ in a })) }
            }
        }
        switch source {
        case nil:
            guard pinClipboard() else { completion(.error("There's no image on the clipboard.", kind: .usage)); return }
            completion(.json(["pinned": true, "source": "clipboard"]))
        case .capture(let id)?:
            guard let entry = store.entry(id) else { completion(.error(Self.unknownCapture(id), kind: .usage)); return }
            guard !entry.isRecording else { completion(.error("A screen recording can't be pinned; pin a screenshot.", kind: .usage)); return }
            store.load(id) { result in
                switch result {
                case .success(let document): pinned(document, ["capture_id": id.uuidString])
                case .failure(let error): completion(.error("The capture couldn't be read: \(error.localizedDescription)"))
                }
            }
        case .file(let path)?:
            document(forFile: path) { result in
                switch result {
                case .success(let document): pinned(document, ["file_path": path])
                case .failure(let failure): completion(.error(failure.message, kind: failure.kind))
                }
            }
        case .target?:
            completion(.error("Pin a capture, a file or the clipboard.", kind: .usage))
        }
    }

    private static func unknownCapture(_ id: UUID) -> String {
        "There's no capture with id \(id.uuidString) in NeatShot's history. Call list_recent_captures."
    }

    private func edit(_ source: MCPImageSource, completion: @escaping (MCPToolResult) -> Void) {
        switch source {
        case .capture(let id):
            guard let entry = store.entry(id) else { completion(.error(Self.unknownCapture(id), kind: .usage)); return }
            if entry.isRecording {
                openRecording(id)
                completion(.json(["opened": "video editor", "capture_id": id.uuidString]))
                return
            }
            store.load(id) { [self] result in
                switch result {
                case .success(let document):
                    openEditor(document)
                    completion(.json(["opened": "editor", "capture_id": id.uuidString]))
                case .failure(let error): completion(.error("The capture couldn't be read: \(error.localizedDescription)"))
                }
            }
        case .file(let path) where OpenImage.isProject(URL(fileURLWithPath: path)):
            // A NeatShot project keeps its annotations.
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let read = Result { try CaptureDocument.read(from: URL(fileURLWithPath: path)) }
                DispatchQueue.main.async { [self] in
                    guard case .success(var document) = read else { completion(.error("\(path) isn't a NeatShot project that can be opened.", kind: .usage)); return }
                    document.id = UUID()
                    if document.kind == nil { document.kind = .imported }
                    saveAndOpen(document, completion: completion)
                }
            }
        case .file(let path):
            document(forFile: path) { [self] result in
                switch result {
                case .success(let document): saveAndOpen(document, completion: completion)
                case .failure(let failure): completion(.error(failure.message, kind: failure.kind))
                }
            }
        case .target:
            completion(.error("Open a capture or a file.", kind: .usage))
        }
    }

    private func saveAndOpen(_ document: CaptureDocument, completion: @escaping (MCPToolResult) -> Void) {
        store.save(document) { [self] error in
            if let error { completion(.error("It couldn't be added to history: \(error.localizedDescription)")); return }
            openEditor(document)
            completion(.json(["opened": "editor", "capture_id": document.id.uuidString, "path": store.imageURL(document.id).path]))
        }
    }

    private func copy(_ id: UUID, completion: @escaping (MCPToolResult) -> Void) {
        guard store.entry(id) != nil else { completion(.error(Self.unknownCapture(id), kind: .usage)); return }
        copyCapture(id, store) { error in
            if let error { completion(.error("It couldn't be copied: \(error.localizedDescription)")) } else { completion(.json(["copied": true, "capture_id": id.uuidString])) }
        }
    }

    // MARK: Recording

    /// The recording an assistant or the command line started: kept until stop_screen_recording returns its file.
    private final class RecordingSession {
        let operationID: UUID?
        let maxDuration: Int
        var entryID: UUID?
        var stoppedByLimit = false
        var isStopping = false
        var recorderFinished = false
        var startCompletion: ((MCPToolResult) -> Void)?
        var startWatch: Timer?
        var observer: NSObjectProtocol?
        var limit: Timer?

        init(operationID: UUID?, maxDuration: Int) {
            self.operationID = operationID
            self.maxDuration = maxDuration
        }

        func answerStart(_ result: MCPToolResult) {
            startWatch?.invalidate()
            startWatch = nil
            guard let completion = startCompletion else { return }
            startCompletion = nil
            completion(result)
        }
    }
    private var recording: RecordingSession?

    /// Whether `session` still owns the currently active recording on `recorder`.
    /// False once `recorder` goes idle or starts a different, newer recording (different `operationID`).
    private func ownsLiveRecorder(_ session: RecordingSession) -> Bool {
        guard !session.recorderFinished, recorder.state != .idle else {
            session.recorderFinished = true
            return false
        }
        if let opID = session.operationID, recorder.operationID != opID {
            session.recorderFinished = true
            return false
        }
        return true
    }

    func recordingTarget(_ target: MCPTarget) -> Result<RecordingTarget, MCPFailure> {
        let rect: CGRect, windowID: CGWindowID?, title: String, app: String?
        switch target {
        case .previousArea:
            return previousArea().flatMap { recordingTarget(.region($0)) }
        case .screen(let id):
            return display(id: id).map { display in RecordingTarget(displayID: display.id, rect: display.frame, windowID: nil, title: L("Screen recording"), sourceApp: frontmostApp()) }
        case .window(let id, let appName, let titleMatch):
            switch resolveWindow(id: id, app: appName, title: titleMatch) {
            case .failure(let failure): return .failure(failure)
            case .success(let window):
                rect = window.frame; windowID = window.id; title = window.title.isEmpty ? window.app : window.title; app = window.app
            }
        case .region(let quartz):
            rect = ScreenGeometry.flipped(quartz, primaryHeight: primaryHeight); windowID = nil; title = L("Screen recording"); app = frontmostApp()
        }
        guard let (display, visible) = displayContaining(rect) else {
            return .failure(MCPFailure(message: "That area isn't on any display. Call list_displays.", kind: .usage))
        }
        return .success(RecordingTarget(displayID: display.id, rect: visible.integral.intersection(display.frame), windowID: windowID, title: title, sourceApp: app))
    }

    private func startRecording(_ target: MCPTarget, options requested: MCPRecordingOptions, completion: @escaping (MCPToolResult) -> Void) {
        if let current = recording {
            if ownsLiveRecorder(current) {
                completion(.error("A recording started by an assistant or the command line is already running. Call stop_screen_recording first."))
                return
            }
            // The prior session's recording already finished: release its observer and timer before starting a new one.
            endRecordingSession(current)
        }
        guard recorder.state == .idle else {
            completion(.error("The user is recording the screen right now; NeatShot can record one thing at a time."))
            return
        }
        let resolved: RecordingTarget
        switch recordingTarget(target) {
        case .failure(let failure): completion(.error(failure.message, kind: failure.kind)); return
        case .success(let value): resolved = value
        }
        var options = settings.recordingOptions
        options.format = requested.gif ? .gif : .video
        if let microphone = requested.microphone { options.microphoneID = microphone ? options.microphoneID ?? defaultMicrophone() : nil }
        if let systemAudio = requested.systemAudio { options.recordsSystemAudio = systemAudio }
        if let camera = requested.camera { options.showsCamera = camera }
        if let clicks = requested.clicks { options.showsClicks = clicks }
        if let keystrokes = requested.keystrokes { options.showsKeystrokes = keystrokes }
        guard recorder.start(resolved, options: options) else {
            completion(.error("NeatShot is busy with another capture. Try again in a moment."))
            return
        }
        let session = RecordingSession(operationID: recorder.operationID, maxDuration: requested.maxDuration)
        session.startCompletion = completion
        session.observer = NotificationCenter.default.addObserver(forName: .captureCompleted, object: nil, queue: .main) { [weak self, weak session] note in
            guard let self, let session, self.recording === session, session.entryID == nil,
                  let id = note.object as? UUID, self.store.entry(id)?.isRecording == true else { return }
            // Never claim a completion emitted by a different, newer recording.
            if let opID = session.operationID, let liveID = self.recorder.operationID, liveID != opID { return }
            session.entryID = id
        }
        recording = session
        let maxDuration = requested.maxDuration
        let deadline = Date(timeIntervalSinceNow: TimeInterval(max(0, options.countdown)) + recordingStartWaitMargin)
        let checkStart: () -> Void = { [weak self, weak session] in
            guard let self, let session else { return }
            guard self.recording === session else {
                session.answerStart(.error("The recording was cancelled before it started.", kind: .cancelled))
                return
            }
            if !self.ownsLiveRecorder(session) {
                self.endRecordingSession(session)
                session.answerStart(.error("The recording didn't start. NeatShot showed the user why (for example a missing permission)."))
                return
            }
            switch self.recorder.state {
            case .recording, .paused:
                self.installLimit(for: session)
                var info: [String: Any] = ["recording": true, "max_duration_seconds": maxDuration, "format": requested.gif ? "gif" : "video",
                                           "frame": self.frameJSON(resolved.rect), "microphone": options.microphoneID != nil,
                                           "system_audio": options.recordsSystemAudio, "camera": options.showsCamera, "clicks": options.showsClicks,
                                           "keystrokes": options.showsKeystrokes]
                if let app = resolved.sourceApp { info["app"] = app }
                session.answerStart(.json(info))
            case .countdown, .starting, .selecting:
                guard Date() > deadline else { return }
                // A start reported as failed must not begin recording later without a limit (A03).
                self.recorder.cancelStarting()
                if self.ownsLiveRecorder(session), self.recorder.state == .recording || self.recorder.state == .paused {
                    self.recorder.stop()
                }
                self.endRecordingSession(session)
                session.answerStart(.error("The recording didn't start in time and was cancelled."))
            case .idle, .finishing:
                self.endRecordingSession(session)
                session.answerStart(.error("The recording didn't start. NeatShot showed the user why (for example a missing permission)."))
            }
        }
        let timer = Timer(timeInterval: pollInterval, repeats: true) { _ in checkStart() }
        session.startWatch = timer
        RunLoop.main.add(timer, forMode: .common)
        checkStart()
    }

    private func installLimit(for session: RecordingSession) {
        guard session.limit == nil else { return }
        session.limit = Timer.scheduledTimer(withTimeInterval: TimeInterval(session.maxDuration), repeats: false) { [weak self, weak session] _ in
            guard let self, let session, self.recording === session, self.ownsLiveRecorder(session),
                  self.recorder.state == .recording || self.recorder.state == .paused else { return }
            session.stoppedByLimit = true
            self.recorder.stop()
        }
    }

    private func endRecordingSession(_ target: RecordingSession? = nil, startCancelMessage: String? = nil) {
        guard let current = recording, target == nil || current === target else { return }
        recording = nil
        if let observer = current.observer { NotificationCenter.default.removeObserver(observer) }
        current.observer = nil
        current.limit?.invalidate()
        current.limit = nil
        current.answerStart(.error(startCancelMessage ?? "The recording was cancelled before it started.", kind: .cancelled))
    }

    private func stopRecording(outputPath: String?, completion: @escaping (MCPToolResult) -> Void) {
        guard let session = recording else {
            completion(.error(recorder.state == .idle ? "Nothing is being recorded. Call start_screen_recording first."
                              : "The recording on screen was started by the user, so NeatShot leaves stopping it to them."))
            return
        }
        guard !session.isStopping else {
            completion(.error("Stopping this recording is already in progress."))
            return
        }
        if ownsLiveRecorder(session) {
            switch recorder.state {
            case .countdown, .selecting, .starting:
                recorder.cancelStarting()
                endRecordingSession(session, startCancelMessage: "The recording was cancelled by stop_screen_recording.")
                completion(.text("The recording was cancelled before it started."))
                return
            case .recording, .paused:
                session.isStopping = true
                recorder.stop()
            case .idle, .finishing:
                session.isStopping = true
            }
        } else {
            // The session's recording already finished; never stop a different, newer recording.
            session.isStopping = true
        }

        // Answer exactly once on every path, including when the session changes while polling.
        var answered = false
        let finishOnce: (MCPToolResult) -> Void = { result in
            guard !answered else { return }
            answered = true
            completion(result)
        }
        // The file reaches history after the engine finishes (and after the GIF conversion).
        poll(timeout: 150, until: { [weak self, weak session] in
            guard let self, let session, self.recording === session else { return true }
            return session.entryID != nil || !self.ownsLiveRecorder(session)
        }) { [weak self, weak session] _ in
            guard let self, let session, self.recording === session else {
                finishOnce(.error("The recording session ended while stopping.", kind: .cancelled))
                return
            }
            // History is told just after the coordinator goes idle (skip wait if a newer recording already took over).
            let settle: TimeInterval = (session.entryID != nil || (session.recorderFinished && self.recorder.state != .idle)) ? 0 : 2
            self.poll(timeout: settle, until: { [weak self, weak session] in
                guard let self, let session, self.recording === session else { return true }
                return session.entryID != nil
            }) { [weak self, weak session] _ in
                guard let self, let session, self.recording === session else {
                    finishOnce(.error("The recording session ended while stopping.", kind: .cancelled))
                    return
                }
                self.endRecordingSession(session)
                guard let id = session.entryID, let entry = self.store.entry(id) else {
                    finishOnce(.error("The recording ended but its file didn't reach NeatShot's history. NeatShot showed the user what happened."))
                    return
                }
                var info = self.entryJSON(entry, snippet: 0)
                info["capture_id"] = id.uuidString
                if session.stoppedByLimit { info["note"] = "It had already stopped at max_duration_seconds." }
                let master = self.store.mediaURL(id) ?? self.store.fileURL(id)
                // The pointer is recorded beside the video: `path` has it drawn in, `master_path` is the video as captured.
                RecordingActions.prepareFile(for: id, store: self.store) { prepared in
                    let file = (try? prepared.get().url) ?? master
                    info["path"] = file.path
                    if file != master { info["master_path"] = master.path }
                    if case .failure(let error) = prepared {
                        let note = "The pointer and camera recorded beside the video couldn't be drawn in (\(error.localizedDescription)); "
                            + "path is the video as captured. The editor in NeatShot can still export it."
                        info["note"] = [info["note"] as? String, note].compactMap { $0 }.joined(separator: " ")
                    }
                    guard let outputPath else {
                        finishOnce(.json(info))
                        return
                    }
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            try Self.copyRecording(from: file, to: outputPath)
                            info["output_path"] = outputPath
                            DispatchQueue.main.async { finishOnce(.json(info)) }
                        } catch {
                            let reason = (error as? MCPFailure)?.message ?? error.localizedDescription
                            let kind: MCPErrorKind = (error as? MCPFailure)?.kind ?? .failed
                            DispatchQueue.main.async {
                                finishOnce(.error("The recording is in history at \(master.path), but it couldn't be copied to \(outputPath): \(reason)", kind: kind))
                            }
                        }
                    }
                }
            }
        }
    }

    /// Copies a recording to `outputPath` safely: refuses directories, symlinks, non-regular files and the source file
    /// itself, stages onto the same volume, and publishes atomically so a failed copy never loses an existing file (A01).
    /// On filesystems where `renamex_np(..., RENAME_EXCL)` is unsupported (such as exFAT, returning `ENOTSUP`/`EINVAL`),
    /// rechecks the destination and falls back to plain `rename`.
    static func copyRecording(
        from source: URL,
        to outputPath: String,
        renameExclusive: (String, String) -> Int32 = { from, to in renamex_np(from, to, UInt32(RENAME_EXCL)) }
    ) throws {
        let destination = URL(fileURLWithPath: outputPath)
        let parent = destination.deletingLastPathComponent()
        var parentIsDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &parentIsDir), parentIsDir.boolValue else {
            throw MCPFailure(message: "The folder \(parent.path) doesn't exist.", kind: .usage)
        }
        var sourceStat = stat()
        guard stat(source.path, &sourceStat) == 0 else {
            throw MCPFailure(message: "The recording file couldn't be read.")
        }
        func validateDestination() throws -> Bool {
            var existing = stat()
            guard lstat(outputPath, &existing) == 0 else {
                let err = errno
                if err == ENOENT { return false }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
            }
            let fileType = existing.st_mode & S_IFMT
            guard fileType != S_IFDIR else { throw MCPFailure(message: "\(outputPath) is a directory.", kind: .usage) }
            guard fileType != S_IFLNK else { throw MCPFailure(message: "\(outputPath) is a symbolic link.", kind: .usage) }
            guard fileType == S_IFREG else { throw MCPFailure(message: "\(outputPath) isn't a regular file.", kind: .usage) }
            guard !(existing.st_dev == sourceStat.st_dev && existing.st_ino == sourceStat.st_ino) else {
                throw MCPFailure(message: "\(outputPath) is the recording file itself.", kind: .usage)
            }
            return true
        }
        _ = try validateDestination()
        let staged = parent.appendingPathComponent(".neatshot-recording-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: staged) }
        try FileManager.default.copyItem(at: source, to: staged)
        if try validateDestination() {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged)
        } else {
            if renameExclusive(staged.path, destination.path) != 0 {
                let err = errno
                if err == EEXIST {
                    if try validateDestination() {
                        _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged)
                    } else {
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
                    }
                } else if err == ENOTSUP || err == EINVAL {
                    _ = try validateDestination()
                    if rename(staged.path, destination.path) != 0 {
                        let renameErr = errno
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(renameErr))
                    }
                } else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
                }
            }
        }
    }

    private func recordingStatus() -> MCPToolResult {
        let state: String
        switch recorder.state {
        case .idle: state = "idle"
        case .selecting: state = "selecting"
        case .countdown: state = "countdown"
        case .starting: state = "starting"
        case .recording: state = "recording"
        case .paused: state = "paused"
        case .finishing: state = "finishing"
        }
        var info: [String: Any] = ["state": state]
        guard recorder.state != .idle else { return .json(info) }
        info["elapsed_seconds"] = (recorder.elapsed * 10).rounded() / 10
        info["started_by"] = recording.map(ownsLiveRecorder) == true ? "assistant or command line" : "user"
        if let target = recorder.target {
            info["frame"] = frameJSON(target.rect)
            if let app = target.sourceApp { info["app"] = app }
        }
        return .json(info)
    }
}

// MARK: - Phones

extension MCPToolbox {
    private static let noPhone = "No phone is connected. Plug in an iPhone or iPad with a cable, unlock it and tap Trust; Android phones need USB debugging turned on and adb installed."

    /// The phones, from the Phone window's source or a new one given time to find them. `body` keeps the source until it's done.
    private func withPhones(usingWindow: Bool = true, _ body: @escaping (PhoneSource, Bool) -> Void) {
        if usingWindow, let live = livePhone() { body(live.source, true); return }
        let source = makePhoneSource()
        // A moment more once one shows up, for the others.
        poll(timeout: phoneDiscoveryTime, until: { !source.devices.isEmpty }) { [self] found in
            guard found else { body(source, false); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + min(0.5, phoneDiscoveryTime)) { body(source, false) }
        }
    }

    /// In English, like the tools' other messages.
    static func phoneProblem(_ error: PhoneError) -> String {
        switch error {
        case .permissionDenied: return "NeatShot needs Camera access to read a phone's screen (macOS treats it as a camera). Turn it on in System Settings › Privacy & Security › Camera."
        case .lockedOrUntrusted: return "The phone sends no picture. Unlock it and tap Trust for this Mac."
        case .inUse: return "Another app (such as QuickTime Player) is showing this phone's screen. Close it there and try again."
        case .disconnected: return "The phone was disconnected."
        case .notAuthorized: return "The Android phone hasn't allowed USB debugging from this Mac. Unlock it and allow it when asked."
        case .failed(let reason): return "The phone's screen can't be read: \(reason)"
        }
    }

    private static func phoneJSON(_ device: PhoneDevice) -> [String: Any] {
        var json: [String: Any] = ["id": device.id, "name": device.name, "ready": device.isReady,
                                   "kind": device.kind == .android ? "android" : device.kind == .iPad ? "ipad" : "iphone",
                                   "connection": device.connection == .usb ? "usb" : "network"]
        if let size = device.pixelSize { json["pixel_width"] = Int(size.width); json["pixel_height"] = Int(size.height) }
        return json
    }

    fileprivate func listPhones(completion: @escaping (MCPToolResult) -> Void) {
        withPhones { source, _ in
            var json: [String: Any] = ["phones": source.devices.map(Self.phoneJSON)]
            if source.androidToolsMissing { json["note"] = "Android phones need adb (brew install android-platform-tools), which isn't installed." }
            completion(.json(json))
        }
    }

    static func matchPhone(_ query: String?, in devices: [PhoneDevice]) -> Result<PhoneDevice, MCPFailure> {
        guard !devices.isEmpty else { return .failure(MCPFailure(message: noPhone)) }
        guard let query else { return .success(devices.first { $0.isReady } ?? devices[0]) }
        if let exact = devices.first(where: { $0.id == query }) { return .success(exact) }
        let named = devices.filter { $0.name.localizedCaseInsensitiveContains(query) }
        guard let first = named.first else {
            return .failure(MCPFailure(message: "No connected phone matches \"\(query)\". Connected: \(devices.map(\.name).joined(separator: ", ")).", kind: .usage))
        }
        return .success(first)
    }

    fileprivate func capturePhone(_ query: String?, output: MCPOutput, deviceFrame: Bool?, save: Bool, copy: Bool, completion: @escaping (MCPToolResult) -> Void) {
        let framed = deviceFrame ?? settings.phoneDeviceFrame
        let color = settings.phoneFrameColor.color
        // The window's phone is already showing: its frames come from that session.
        if let live = livePhone(), query.map({ live.device.id == $0 || live.device.name.localizedCaseInsensitiveContains($0) }) ?? true {
            live.source.captureFrame { [self] frame in
                guard let frame else { completion(.error("The phone's screen couldn't be read.")); return }
                deliverPhone(frame, device: live.device, framed: framed, color: color, output: output, save: save, copy: copy, completion: completion)
            }
            return
        }
        // Another phone is opened for this call, and closed after.
        withPhones(usingWindow: false) { [self] source, _ in
            let device: PhoneDevice
            switch Self.matchPhone(query, in: source.devices) {
            case .failure(let failure): completion(.error(failure.message, kind: failure.kind)); return
            case .success(let value): device = value
            }
            source.start(device) { [self] error in
                if let error {
                    source.stop()
                    completion(.error(Self.phoneProblem(error), kind: error == .permissionDenied ? .permission : .failed))
                    return
                }
                source.captureFrame { [self] frame in
                    source.stop()
                    guard let frame else { completion(.error("The phone's screen couldn't be read.")); return }
                    deliverPhone(frame, device: device, framed: framed, color: color, output: output, save: save, copy: copy, completion: completion)
                }
            }
        }
    }

    private func deliverPhone(_ screen: CGImage, device: PhoneDevice, framed: Bool, color: NSColor, output: MCPOutput, save: Bool, copy: Bool,
                              completion: @escaping (MCPToolResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let image = PhoneScreenshot.image(screen, device: device, framed: framed, color: color)
            let document = Result { try PhoneScreenshot.document(image, device: device) }
            DispatchQueue.main.async { [self] in
                var info: [String: Any] = ["device": Self.phoneJSON(device), "pixel_width": image.width, "pixel_height": image.height,
                                           "device_frame": framed, "saved_to_history": false, "copied_to_clipboard": false]
                let finish = { (info: [String: Any]) in self.answer(image: image, info: info, output: output, completion: completion) }
                guard save || copy else { finish(info); return }
                guard case .success(let document) = document else { info["error"] = "It couldn't be saved."; finish(info); return }
                let copyStep = { (info: [String: Any]) in
                    guard copy else { finish(info); return }
                    self.copyToClipboard(document) { error in
                        var info = info
                        info["copied_to_clipboard"] = error == nil
                        finish(info)
                    }
                }
                guard save else { copyStep(info); return }
                store.save(document) { [self] error in
                    if let error {
                        info["error"] = "It couldn't be saved to history: \(error.localizedDescription)"
                    } else {
                        info["saved_to_history"] = true
                        info["capture_id"] = document.id.uuidString
                        info["path"] = store.imageURL(document.id).path
                    }
                    copyStep(info)
                }
            }
        }
    }
}
