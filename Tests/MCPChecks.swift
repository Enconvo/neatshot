import Cocoa
import CoreImage

/// The MCP server: JSON-RPC framing and lifecycle, the tool schemas and their arguments, the tools against a fake
/// screen, the socket between the helper and the app, and the `--mcp` helper process itself.
func runMCPChecks() throws {
    try runMCPFramingChecks()
    try runMCPSessionChecks()
    try runMCPSchemaChecks()
    try runMCPArgumentChecks()
    try runMCPImageChecks()
    try runMCPToolboxChecks()
    try runMCPRecordingChecks()
    try runMCPVideoEditingChecks()
    try runMCPInteractiveChecks()
    try runMCPCommandLineChecks()
    try runMCPPhoneChecks()
    try runMCPSocketChecks()
    try runMCPHelperProcessChecks()
    try runMCPSettingsChecks()
}

// MARK: - Fixtures

private func mcpWait(_ timeout: TimeInterval = 10, _ condition: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while Date() < deadline, !condition() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
}

private func solidImage(width: Int, height: Int, gray: CGFloat = 0.6) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: gray, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

/// White, with black text and an optional QR code, drawn at one point per pixel.
private func textImage(_ text: String, qr: String? = nil, width: Int = 900, height: Int = 400) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(.white)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    (text as NSString).draw(at: NSPoint(x: 40, y: CGFloat(height) - 100),
                            withAttributes: [.font: NSFont.systemFont(ofSize: 48, weight: .semibold), .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    if let qr {
        let filter = CIFilter(name: "CIQRCodeGenerator")!
        filter.setValue(Data(qr.utf8), forKey: "inputMessage")
        let output = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let code = CIContext().createCGImage(output, from: output.extent)!
        context.interpolationQuality = .none
        context.draw(code, in: CGRect(x: width - code.width - 40, y: 30, width: code.width, height: code.height))
    }
    return context.makeImage()!
}

private final class FakeScreen: MCPCaptureSource {
    var hasScreenRecordingPermission = true
    var hasEventControlPermission = true
    /// Over the Safari window (AppKit coordinates).
    var pointerLocation = CGPoint(x: 400, y: 500)
    var displayList = [
        MCPDisplay(id: 1, name: "Built-in Display", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true),
        MCPDisplay(id: 2, name: "External", frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), scale: 1, isMain: false)
    ]
    var windowList = [
        MCPWindow(id: 10, app: "Safari", pid: 100, title: "Apple", frame: CGRect(x: 100, y: 100, width: 800, height: 600)),
        MCPWindow(id: 11, app: "Notes", pid: 101, title: "Shopping list", frame: CGRect(x: 200, y: 50, width: 400, height: 300))
    ]
    /// The pixels of a display; solid gray unless a check draws something.
    var displayImage: ((MCPDisplay) -> CGImage)?
    private(set) var captures: [String] = []
    /// Captures start on the main thread, as ScreenCaptureManager requires.
    private(set) var calledOffMain = false

    func displays() -> [MCPDisplay] { displayList }
    func windows() -> [MCPWindow] { windowList }
    func capture(display: MCPDisplay, showsCursor: Bool, completion: @escaping (Result<CGImage, MCPFailure>) -> Void) {
        captures.append("display \(display.id) cursor=\(showsCursor)")
        calledOffMain = calledOffMain || !Thread.isMainThread
        let image = displayImage?(display)
            ?? solidImage(width: Int(display.frame.width * display.scale), height: Int(display.frame.height * display.scale))
        DispatchQueue.main.async { completion(.success(image)) }
    }
    func capture(window: MCPWindow, showsCursor: Bool, shadow: Bool, completion: @escaping (Result<(CGImage, CGFloat), MCPFailure>) -> Void) {
        captures.append("window \(window.id) cursor=\(showsCursor)" + (shadow ? " shadow" : ""))
        calledOffMain = calledOffMain || !Thread.isMainThread
        let image = solidImage(width: Int(window.frame.width * 2), height: Int(window.frame.height * 2), gray: 0.3)
        DispatchQueue.main.async { completion(.success((image, 2))) }
    }
}

private final class FakeRecorder: MCPRecorder {
    enum StartMode { case immediate, staysCountdown, staysStarting }
    var state: RecordingCoordinator.State = .idle
    var operationID: UUID?
    var elapsed: TimeInterval = 0
    var target: RecordingTarget?
    var started: [(RecordingTarget, RecordingOptions)] = []
    var accepts = true
    var startMode: StartMode = .immediate
    var cancelStartingCalls = 0
    var stopCalls = 0
    /// What stopping produces: a history entry, as the coordinator adds one.
    var finish: (() -> UUID?)?
    func start(_ target: RecordingTarget, options: RecordingOptions) -> Bool {
        guard accepts, state == .idle else { return false }
        started.append((target, options))
        self.target = target
        let opID = UUID()
        operationID = opID
        switch startMode {
        case .immediate:
            state = .countdown(0)
            DispatchQueue.main.async {
                guard self.operationID == opID, case .countdown = self.state else { return }
                self.state = .recording
            }
        case .staysCountdown:
            state = .countdown(3)
        case .staysStarting:
            state = .starting
        }
        return true
    }
    func stop() {
        stopCalls += 1
        guard state == .recording || state == .paused else { return }
        let opID = operationID
        state = .finishing
        DispatchQueue.main.async {
            guard self.operationID == opID else { return }
            self.state = .idle
            self.operationID = nil
            if let id = self.finish?() { NotificationCenter.default.post(name: .captureCompleted, object: id) }
        }
    }
    func cancelCountdown() {
        if case .countdown = state {
            state = .idle
            operationID = nil
        }
    }
    func cancelStarting() {
        cancelStartingCalls += 1
        switch state {
        case .countdown, .starting:
            state = .idle
            operationID = nil
        default: break
        }
    }
    /// Simulates a new user-initiated recording with a distinct operation ID.
    func startAsUser() {
        operationID = UUID()
        state = .recording
    }
}

/// The overlay and the scrolling capture, with the user's part played by the checks.
private final class FakeInteractive: MCPInteractiveCapture {
    var accepts = true
    var isSelectingArea = false
    var isScrolling = false
    var isScrollingAutomatically = false
    private(set) var areas: [(delay: TimeInterval, copy: Bool)] = []
    private(set) var scrolls: [(display: UInt32, region: CGRect, first: CGSize)] = []
    private(set) var cancelled = 0
    private(set) var finished = 0
    /// What the user does once the overlay is open: the entry the capture adds to history, or nil to cancel.
    var onArea: (() -> UUID?)?
    /// What finishing produces.
    var onScrollFinish: (() -> UUID?)?

    func beginArea(delay: TimeInterval, copy: Bool) -> Bool {
        guard accepts else { return false }
        areas.append((delay, copy))
        isSelectingArea = true
        if let onArea {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
                let id = onArea()
                isSelectingArea = false
                if let id { NotificationCenter.default.post(name: .captureCompleted, object: id) }
            }
        }
        return true
    }
    func cancelArea() { cancelled += 1; isSelectingArea = false }
    func beginScrolling(display: MCPDisplay, region: CGRect, first: CGImage) -> Bool {
        guard accepts else { return false }
        scrolls.append((display.id, region, CGSize(width: first.width, height: first.height)))
        isScrolling = true
        isScrollingAutomatically = true
        return true
    }
    func finishScrolling() {
        finished += 1
        isScrollingAutomatically = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
            isScrolling = false
            if let id = onScrollFinish?() { NotificationCenter.default.post(name: .captureCompleted, object: id) }
        }
    }
    /// The page ended: automatic scrolling stops by itself, and the user presses Done.
    func reachEnd() { isScrollingAutomatically = false }
}

private func mcpSettings(allow: Bool = true, recording: Bool = false) -> AppSettings {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotMCPChecks-" + UUID().uuidString)!)
    settings.allowMCP = allow
    settings.allowMCPRecording = recording
    return settings
}

private final class Toolbox {
    let settings: AppSettings
    let store: CaptureStore
    let screen = FakeScreen()
    let recorder = FakeRecorder()
    let interactive = FakeInteractive()
    let toolbox: MCPToolbox
    var announced: [String] = []
    var permissionNotices = 0
    var copied: [UUID] = []
    var copiedCaptures: [UUID] = []
    var pinned: [UUID] = []
    var clipboardPins = 0
    var clipboardHasImage = true
    var edited: [UUID] = []
    var editedRecordings: [UUID] = []
    var opened: [String] = []
    var countdowns: [Int] = []

    init(_ name: String, allow: Bool = true, recording: Bool = false) {
        settings = mcpSettings(allow: allow, recording: recording)
        store = TestEnv.store("mcp-" + name)
        toolbox = MCPToolbox(settings: settings, store: store, source: screen, recorder: recorder, interactive: interactive)
        toolbox.pollInterval = 0.02
        toolbox.frontmostApp = { "Finder" }
        toolbox.defaultMicrophone = { "default-mic" }
        toolbox.announceClient = { [unowned self] in announced.append($0) }
        toolbox.showPermissionNeeded = { [unowned self] in permissionNotices += 1 }
        toolbox.copyToClipboard = { [unowned self] document, done in copied.append(document.id); done(nil) }
        toolbox.copyCapture = { [unowned self] id, _, done in copiedCaptures.append(id); done(nil) }
        toolbox.pinDocument = { [unowned self] document, done in pinned.append(document.id); done(nil) }
        toolbox.pinClipboard = { [unowned self] in
            guard clipboardHasImage else { return false }
            clipboardPins += 1
            return true
        }
        toolbox.openEditor = { [unowned self] in edited.append($0.id) }
        toolbox.openRecording = { [unowned self] in editedRecordings.append($0) }
        toolbox.openWindow = { [unowned self] in opened.append($0) }
        toolbox.showCountdown = { [unowned self] in countdowns.append($0) }
        toolbox.settleTime = 0.3
    }

    func call(_ name: String, _ arguments: [String: Any] = [:], client: String = "Claude", channel: MCPChannel = .mcp,
              timeout: TimeInterval = 20) -> MCPToolResult {
        var result: MCPToolResult?
        toolbox.call(name, arguments: arguments, client: client, channel: channel) { result = $0 }
        mcpWait(timeout) { result != nil }
        guard let result else { fatalError("FAIL: \(name) answered within \(timeout) s") }
        return result
    }
}

private func jsonText(_ result: MCPToolResult) -> [String: Any] {
    let text = result.content.last { $0["type"] as? String == "text" }?["text"] as? String ?? ""
    return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
}

private func image(of result: MCPToolResult) -> CGImage? {
    guard let block = result.content.first(where: { $0["type"] as? String == "image" }),
          let base64 = block["data"] as? String, let data = Data(base64Encoded: base64),
          let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

// MARK: - Framing

private func runMCPFramingChecks() throws {
    var fds: [Int32] = [0, 0]
    check(pipe(&fds) == 0, "a pipe for the line reader")
    let big = Data(repeating: 0x61, count: 300)
    MCPSocket.writeAll(fds[1], Data("{\"a\":1}\n".utf8) + big + Data("\n\r\n{\"b\":2}\n".utf8) + big + Data("{\"c\":3}".utf8))
    close(fds[1])
    let reader = MCPLineReader(fd: fds[0], maxBytes: 100)
    var lines: [MCPLineReader.Line] = []
    while let line = reader.next() { lines.append(line) }
    close(fds[0])
    check(lines.count == 5, "the reader returns every line, an oversize one once, and a last line without a newline (\(lines.count))")
    check(lines[0] == .message(Data("{\"a\":1}".utf8)), "a line comes back without its newline")
    check(lines[1] == .oversize, "a line longer than the limit is reported as oversize, not returned")
    check(lines[2] == .message(Data("\r".utf8)), "the reader continues after an oversize line")
    check(lines[3] == .message(Data("{\"b\":2}".utf8)), "the next message after an oversize line is intact")
    check(lines[4] == .oversize, "an oversize last line without a newline is reported, then input ends")
}

// MARK: - Session

private final class SessionProbe {
    var sent: [[String: Any]] = []
    var calls: [(String, [String: Any], String)] = []
    private let lock = NSLock()
    lazy var session = MCPSession(serverVersion: "9.9", send: { [unowned self] data in
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? ["unparseable": true]
        lock.withLock { sent.append(object) }
    }, callTool: { [unowned self] name, arguments, client, completion in
        calls.append((name, arguments, client))
        DispatchQueue.global().async { completion(.text("ran \(name)")) }
    })

    /// Sends one line and returns the response, or nil for none.
    func send(_ line: String, wait: Bool = false) -> [String: Any]? {
        let before = lock.withLock { sent.count }
        session.receive(Data(line.utf8))
        if wait { mcpWait(5) { lock.withLock { sent.count > before } } }
        return lock.withLock { sent.count > before ? sent.last : nil }
    }
}

private func errorCode(_ response: [String: Any]?) -> Int? { (response?["error"] as? [String: Any])?["code"] as? Int }

private func runMCPSessionChecks() throws {
    let probe = SessionProbe()
    var response = probe.send("this is not json")
    check(errorCode(response) == MCPErrorCode.parseError && response?["id"] is NSNull, "invalid JSON is a parse error with a null id")
    check(errorCode(probe.send("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]")) == MCPErrorCode.invalidRequest, "batches are rejected as invalid requests")
    check(errorCode(probe.send("{\"id\":1,\"method\":\"ping\"}")) == MCPErrorCode.invalidRequest, "a message without jsonrpc 2.0 is an invalid request")
    check(errorCode(probe.send("\"ping\"")) == MCPErrorCode.invalidRequest, "a JSON value that isn't an object is an invalid request")
    check(errorCode(probe.send("{\"jsonrpc\":\"2.0\",\"id\":true,\"method\":\"ping\"}")) == MCPErrorCode.invalidRequest, "a boolean id is an invalid request")
    check(probe.send("   ") == nil, "a blank line is ignored")
    check(errorCode(probe.send("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}")) == MCPErrorCode.invalidRequest,
          "tools/list before initialize is refused")
    response = probe.send("{\"jsonrpc\":\"2.0\",\"id\":\"p\",\"method\":\"ping\"}")
    check(response?["id"] as? String == "p" && (response?["result"] as? [String: Any])?.isEmpty == true, "ping answers an empty result, also before initialize, with a string id")
    check(errorCode(probe.send("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"initialize\",\"params\":{}}")) == MCPErrorCode.invalidParams,
          "initialize without protocolVersion is invalid params")

    // Version negotiation.
    for (requested, answered) in [("2025-06-18", "2025-06-18"), ("2025-03-26", "2025-03-26"), ("2024-11-05", "2024-11-05"), ("2099-01-01", "2025-06-18"), ("draft", "2025-06-18")] {
        let probe = SessionProbe()
        let reply = probe.send("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"\(requested)\",\"capabilities\":{},\"clientInfo\":{\"name\":\"Claude Desktop\",\"version\":\"1\"}}}")
        let result = reply?["result"] as? [String: Any]
        check(result?["protocolVersion"] as? String == answered, "initialize with \(requested) is answered with \(answered)")
    }
    response = probe.send("{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"Cur\\u202Esor\\nAI\",\"version\":\"1\"}}}")
    let result = response?["result"] as? [String: Any]
    let capabilities = result?["capabilities"] as? [String: Any]
    check(capabilities.map { Set($0.keys) } == ["tools"], "only the tools capability is advertised")
    check((result?["serverInfo"] as? [String: Any])?["name"] as? String == "neatshot" && (result?["serverInfo"] as? [String: Any])?["version"] as? String == "9.9",
          "serverInfo names NeatShot and its version")
    check((result?["instructions"] as? String)?.contains("top-left") == true, "instructions explain the coordinate space")
    check(probe.session.clientName == "CursorAI", "the client's name loses control and direction-changing characters")
    check(probe.send("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}") == nil && probe.session.clientReady,
          "notifications/initialized gets no response")
    check(probe.send("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1}}") == nil, "unknown notifications are ignored")
    check(probe.send("{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":{}}") == nil, "a stray response is ignored")

    response = probe.send("{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/list\"}")
    check(((response?["result"] as? [String: Any])?["tools"] as? [Any])?.count == MCPTools.definitions.count, "tools/list returns every tool")
    check(errorCode(probe.send("{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"resources/list\"}")) == MCPErrorCode.methodNotFound, "an unknown method is method not found")
    check(errorCode(probe.send("{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/list\",\"params\":[1]}")) == MCPErrorCode.invalidParams, "params that aren't an object are invalid params")
    check(errorCode(probe.send("{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"tools/call\",\"params\":{}}")) == MCPErrorCode.invalidParams, "tools/call without a name is invalid params")
    check(errorCode(probe.send("{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"rm_rf\"}}")) == MCPErrorCode.invalidParams, "an unknown tool is invalid params")
    check(errorCode(probe.send("{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{\"name\":\"list_displays\",\"arguments\":[]}}")) == MCPErrorCode.invalidParams,
          "arguments that aren't an object are invalid params")
    check(probe.calls.isEmpty, "no rejected call reached the tools")
    response = probe.send("{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"tools/call\",\"params\":{\"name\":\"list_displays\",\"arguments\":{}}}", wait: true)
    let callResult = response?["result"] as? [String: Any]
    check(response?["id"] as? Int == 11 && callResult?["isError"] as? Bool == false
          && ((callResult?["content"] as? [[String: Any]])?.first?["text"] as? String) == "ran list_displays", "tools/call answers with the tool's content")
    check(probe.calls.first?.2 == "CursorAI", "tools/call passes the client's name along")
    let before = probe.sent.count
    probe.session.receiveOversize()
    check(probe.sent.count == before + 1 && errorCode(probe.sent.last) == MCPErrorCode.invalidRequest, "an oversize message is answered as an invalid request")
    check(MCPSession.sanitizedClientName(String(repeating: "x", count: 200)).count == 60, "a long client name is shortened")
}

// MARK: - Schemas

private func runMCPSchemaChecks() throws {
    let names = MCPTools.definitions.compactMap { $0["name"] as? String }
    check(names == ["list_displays", "list_windows", "capture_screenshot", "capture_area_interactive", "scrolling_capture", "recognize_text",
                    "read_qr_codes", "list_recent_captures", "get_capture", "pin_image", "open_in_editor", "copy_to_clipboard",
                    "start_screen_recording", "stop_screen_recording", "get_recording_status", "get_video_edit", "set_video_edit", "export_recording", "list_phones", "capture_phone_screenshot"],
          "the tools are listed in a stable order")
    check(Set(names) == MCPTools.names && !MCPTools.names.contains("open_window"), "the command line's own tools aren't offered to assistants")
    check(JSONSerialization.isValidJSONObject(["tools": MCPTools.definitions]), "the tool list is valid JSON")
    let types: Set<String> = ["string", "integer", "number", "boolean", "object", "array"]
    for tool in MCPTools.definitions {
        let name = tool["name"] as? String ?? "?"
        check((tool["description"] as? String)?.count ?? 0 > 40, "\(name) has a description written for the model")
        guard let schema = tool["inputSchema"] as? [String: Any], let properties = schema["properties"] as? [String: [String: Any]] else {
            check(false, "\(name) has an object input schema"); continue
        }
        check(schema["type"] as? String == "object" && schema["additionalProperties"] as? Bool == false, "\(name)'s schema is a closed object")
        check(Set(schema["required"] as? [String] ?? []).isSubset(of: properties.keys), "\(name) requires only properties it defines")
        check(properties.values.allSatisfy { types.contains($0["type"] as? String ?? "") && ($0["description"] as? String)?.isEmpty == false },
              "every property of \(name) has a JSON Schema type and a description")
        check(properties.values.allSatisfy { ($0["enum"] as? [String]).map { !$0.isEmpty } ?? true }, "\(name)'s enums list their values")
        let annotations = tool["annotations"] as? [String: Any]
        check(annotations?["destructiveHint"] as? Bool == false && annotations?["readOnlyHint"] is Bool, "\(name) is annotated as not destructive")
    }
    let readOnly = MCPTools.definitions.filter { ($0["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true }.compactMap { $0["name"] as? String }
    check(Set(readOnly) == ["list_displays", "list_windows", "recognize_text", "read_qr_codes", "list_recent_captures", "get_capture", "get_recording_status",
                           "list_phones", "get_video_edit"],
          "tools that only read are marked read-only; capturing into history and recording aren't")
}

// MARK: - Arguments

/// Explicit diagnostic loop for the same real Vision/helper path that timed out in the broad regression.
func runMCPRecognitionProbeChecks() {
    let box = Toolbox("recognition-probe")
    let image = textImage("Invoice 4711 paid", qr: "https://neatshot.app/mcp", width: 1440, height: 900)
    RecognitionHelper.startTracingReadings()
    defer { RecognitionHelper.resetForTesting(); RecognitionHelper.stopTracingReadings() }
    let rounds = min(100, max(1, Int(ProcessInfo.processInfo.environment["ENSHOT_RECOGNITION_PROBE_ROUNDS"] ?? "3") ?? 3))
    var timings: [[String: Any]] = []
    func record(_ phase: String) {
        RecognitionHelper.writeReadingTrace(to: TestEnv.output.appendingPathComponent("recognition-probe-trace.json"))
        let summary: [String: Any] = ["phase": phase, "timings": timings]
        try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys])
            .write(to: TestEnv.output.appendingPathComponent("recognition-probe.json"), options: .atomic)
    }
    func require(_ condition: Bool, _ message: String) {
        record(message)
        // Keep timeout evidence without leaving a crash dialog over the next native acceptance fixture.
        guard condition else { fputs("FAIL: \(message); see recognition-probe-trace.json\n", stderr); exit(1) }
        check(true, message)
    }
    box.screen.displayImage = { display in
        display.id == 1 ? image : solidImage(width: 10, height: 10)
    }
    func publicRead(_ label: String) {
        let started = Date()
        var result: MCPToolResult?
        box.toolbox.call("recognize_text", arguments: ["target": "screen"], client: "RecognitionProbe") { result = $0 }
        mcpWait(60) { result != nil }
        let elapsed = Date().timeIntervalSince(started)
        timings.append(["case": label, "seconds": elapsed, "answered": result != nil])
        require(result?.isError == false && result?.text.contains("4711") == true,
                "\(label) reads Invoice 4711 within 60 s (\(String(format: "%.2f", elapsed)) s)")
    }
    // New helper processes, not a claim that the macOS model-compilation cache is cold.
    for iteration in 1...rounds {
        RecognitionHelper.resetForTesting()
        publicRead("Fresh helper \(iteration)")
    }
    // Match a common app precondition: an explicit English reading before returning to automatic detection.
    var explicit: Result<CaptureRecognitionResult, Error>?
    DispatchQueue.global(qos: .userInitiated).async {
        let result = Result { try CaptureRecognition.recognize(image, languages: ["en-US"]) }
        DispatchQueue.main.async { explicit = result }
    }
    mcpWait(60) { explicit != nil }
    require(explicit.flatMap { try? $0.get() }?.text.contains("4711") == true,
            "the explicit-English precondition recognizes the same fixture")
    for iteration in 1...max(6, rounds) {
        publicRead("Automatic after English \(iteration)")
    }
    let lock = NSLock(), group = DispatchGroup()
    var texts: [String] = []
    let started = Date()
    for index in 0..<(rounds > 3 ? 12 : 3) {
        let languages = index.isMultiple(of: 3) ? RecognitionLanguages.fixed(["en-US"]) : L10n.recognitionLanguages
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            let text = (try? CaptureRecognition.recognize(image, languages: languages).text) ?? ""
            lock.withLock { texts.append(text) }
        }
    }
    mcpWait(60) { group.wait(timeout: .now()) == .success }
    timings.append(["case": "Concurrent mixed languages", "seconds": Date().timeIntervalSince(started)])
    require(lock.withLock { texts.count == (rounds > 3 ? 12 : 3) && texts.allSatisfy { $0.contains("4711") } },
            "concurrent English and automatic readings finish within 60 s")
}

func runMCPVideoEditingChecks() throws {
    let box = Toolbox("video-editing")
    box.screen.hasScreenRecordingPermission = false
    let videoURL = try makeQuarterVideo(name: "mcp-video-editing", seconds: 2)
    let recording = RecordingResult(fileURL: videoURL, duration: 2, pixelSize: CGSize(width: 640, height: 360),
                                    hasMicrophone: false, hasSystemAudio: false, stopReason: .user)
    let entry = try box.store.addRecording(recording, title: "Automation video", sourceApp: nil)
    let id = entry.id, source = box.store.videoURL(for: id)!
    let originalBytes = try Data(contentsOf: source)
    let read = jsonText(box.call("get_video_edit", ["capture_id": id.uuidString]))
    var firstRevision = read["revision"] as? String ?? ""
    check(firstRevision.count == 64 && read["edit"] is [String: Any] && read["duration"] as? Double == 2,
          "get_video_edit reads a saved recording and revision without screen-capture or live-recording permission")
    let library = RecordingServices.library
    RecordingServices.library = box.store
    defer { RecordingServices.library = library }
    let editor = VideoEditorWindowController.show(entryID: id)!
    defer { editor.close() }
    mcpWait { editor.info != nil }
    firstRevision = jsonText(box.call("get_video_edit", ["capture_id": id.uuidString]))["revision"] as? String ?? ""
    let patch: [String: Any] = ["start": 0.2, "end": 1.5, "look": ["aspect": "vertical", "framing": "fill"]]
    let changed = box.call("set_video_edit", ["capture_id": id.uuidString, "edit": patch, "expected_revision": firstRevision])
    check(!changed.isError && box.store.videoEdit(for: id).look?.framing == .fill && editor.edit.look?.aspect == .vertical,
          "a public set_video_edit call persists the change and refreshes an already open video editor")
    let nested = box.call("set_video_edit", ["capture_id": id.uuidString, "edit": ["look": ["padding": 0.04]]])
    let saved = box.store.videoEdit(for: id)
    check(!nested.isError && saved.start == 0.2 && saved.look?.aspect == .vertical && saved.look?.framing == .fill && saved.look?.padding == 0.04,
          "partial nested edits retain unrelated trim, framing and appearance fields")
    check(box.call("set_video_edit", ["capture_id": id.uuidString, "edit": ["start": 0.4], "expected_revision": firstRevision]).isError
          && box.store.videoEdit(for: id) == saved, "a stale revision fails without changing the recording edit")
    for invalid: [String: Any] in [["mutesMicrophone": "yes"], ["start": -1], ["look": ["framinng": "fill"]],
                                   ["unknown": NSNull()], ["mutesMicrophone": NSNull()], ["look": ["framing": "unknown"]]] {
        check(box.call("set_video_edit", ["capture_id": id.uuidString, "edit": invalid]).isError && box.store.videoEdit(for: id) == saved,
              "invalid edit \(MCPJSON.string(invalid)) is rejected without a partial write")
    }
    check(!box.call("set_video_edit", ["capture_id": id.uuidString, "edit": ["look": NSNull()]]).isError && box.store.videoEdit(for: id).look == nil,
          "null explicitly clears an optional look")
    _ = box.call("set_video_edit", ["capture_id": id.uuidString, "edit": ["look": ["aspect": "vertical", "framing": "fill"]]])
    let exported = box.call("export_recording", ["capture_id": id.uuidString], timeout: 60)
    let output = jsonText(exported)["path"] as? String
    var outputInfo: VideoFileInfo?
    if let output {
        VideoExport.info(of: URL(fileURLWithPath: output)) { outputInfo = try? $0.get() }
        mcpWait { outputInfo != nil }
    }
    let portrait = outputInfo.map { $0.pixelSize.height > $0.pixelSize.width && abs($0.duration - 1.3) < 0.15 } ?? false
    let decodedFrame = output.flatMap { movieFrame(URL(fileURLWithPath: $0), at: 0.5) }
    check(!exported.isError && portrait && decodedFrame != nil,
          "export_recording encodes the latest trim and portrait Fill edit as a playable MP4")
    if let output { try? FileManager.default.removeItem(atPath: output) }
    let blocked = box.call("export_recording", ["capture_id": id.uuidString, "output_path": source.path], channel: .cli)
    let protectedBytes = try Data(contentsOf: source)
    check(blocked.isError && protectedBytes == originalBytes, "automation never overwrites the recording source or an existing output")
    check(box.call("export_recording", ["capture_id": id.uuidString, "output_path": "/tmp/not-allowed.mp4"]).isError,
          "MCP callers cannot choose arbitrary output paths")
    let still = try TestEnv.document(title: "not a recording")
    try box.store.save(still)
    check(box.call("get_video_edit", ["capture_id": still.id.uuidString]).isError, "video editing rejects a still-image capture")
    let patchFile = TestEnv.temporary.appendingPathComponent("automation-edit.json")
    try MCPJSON.data(["start": 0.4]).write(to: patchFile)
    if case .call(let command) = NeatShotCLI.parse(["record", "edit", "--capture", id.uuidString, "--set", patchFile.path, "--if-revision", firstRevision]) {
        check(command.tool == "set_video_edit" && command.arguments["expected_revision"] as? String == firstRevision
              && (try? MCPTools.parse(name: command.tool, arguments: command.arguments, channel: .cli)) != nil,
              "record edit reads a JSON patch and carries its revision through the public command layer")
    } else { check(false, "record edit parses") }
    if case .call(let command) = NeatShotCLI.parse(["record", "export", "--capture", id.uuidString, "-o", "demo.mp4"], cwd: TestEnv.temporary.path) {
        check(command.tool == "export_recording" && command.arguments["output_path"] as? String == TestEnv.temporary.appendingPathComponent("demo.mp4").path,
              "record export resolves its explicitly requested output path")
    } else { check(false, "record export parses") }
}

private func runMCPArgumentChecks() throws {
    func parse(_ name: String, _ arguments: [String: Any]) -> MCPToolCall? { try? MCPTools.parse(name: name, arguments: arguments) }
    func message(_ name: String, _ arguments: [String: Any]) -> String {
        do { _ = try MCPTools.parse(name: name, arguments: arguments); return "" } catch { return (error as? MCPArgumentError)?.message ?? "?" }
    }
    let id = UUID()
    check(parse("list_displays", [:]) == .listDisplays, "list_displays takes no arguments")
    check(message("list_displays", ["x": 1]).contains("takes no arguments"), "list_displays rejects an argument")
    check(parse("list_windows", ["app": "Safari"]) == .listWindows(app: "Safari"), "list_windows filters by app")
    check(message("list_windows", ["app": 3]).contains("must be a string"), "list_windows' app must be a string")

    func shot(_ target: MCPTarget, output: MCPOutput = MCPOutput(), cursor: Bool = false, shadow: Bool = false, delay: Int = 0,
              save: Bool = true, copy: Bool = false) -> MCPToolCall {
        .captureScreenshot(target, output: output, includeCursor: cursor, shadow: shadow, delay: delay, saveToHistory: save, copyToClipboard: copy)
    }
    check(parse("capture_screenshot", ["target": "screen"]) == shot(.screen(displayID: nil)),
          "a screenshot defaults to PNG at 1568 px, no cursor, no delay, saved to history and not copied")
    check(parse("capture_screenshot", ["target": "SCREEN", "display_id": 2, "format": "jpeg", "max_dimension": 800, "include_cursor": true,
                                       "save_to_history": false, "copy_to_clipboard": true, "delay_seconds": 3])
          == shot(.screen(displayID: 2), output: MCPOutput(image: MCPImageOptions(format: .jpeg, maxDimension: 800)), cursor: true, delay: 3, save: false, copy: true),
          "every screenshot option is read")
    check(parse("capture_screenshot", ["target": "window", "window_id": 10]) != nil, "a window by id")
    check(parse("capture_screenshot", ["target": "window", "app": " Safari ", "title": "Apple", "shadow": true])
          == shot(.window(id: nil, app: "Safari", title: "Apple"), shadow: true), "a window by app and title, with its shadow")
    check(parse("capture_screenshot", ["target": "region", "x": -10.5, "y": 20, "width": 300, "height": 200])
          == shot(.region(CGRect(x: -10.5, y: 20, width: 300, height: 200))), "a region in points, which may be at negative coordinates")
    check(message("capture_screenshot", ["target": "screen", "shadow": true]).contains("only to target \"window\""), "only a window has a shadow")
    check(parse("capture_screenshot", ["target": "previous"]) == shot(.previousArea) && parse("start_screen_recording", ["target": "Previous"]) != nil,
          "target previous is the area the user selected last, for a screenshot and a recording alike")
    check(message("capture_screenshot", ["target": "previous", "x": 10]).contains("doesn't apply to target \"previous\""), "a previous area takes no coordinates")
    check(message("capture_screenshot", ["target": "screen", "delay_seconds": 11]).contains("from 0 to 10"), "a delay is at most 10 seconds")
    check(message("capture_screenshot", ["target": "screen", "output_path": "/tmp/a.png"]).contains("Unknown argument \"output_path\""),
          "assistants can't make the app write files")
    check(message("capture_screenshot", ["target": "screen", "include_image": false]).contains("Unknown argument"), "assistants always get the image")
    let cli = try? MCPTools.parse(name: "capture_screenshot", arguments: ["target": "screen", "output_path": "/tmp/a.png", "include_image": false], channel: .cli)
    check(cli == shot(.screen(displayID: nil), output: MCPOutput(includeImage: false, outputPath: "/tmp/a.png")), "the command line names the output file and skips the image")
    check((try? MCPTools.parse(name: "capture_screenshot", arguments: ["target": "screen", "output_path": "a.png"], channel: .cli)) == nil,
          "the output file must be an absolute path")

    check(parse("capture_area_interactive", [:]) == .captureAreaInteractive(output: MCPOutput(), timeout: 120, delay: 0, copyToClipboard: false),
          "an area capture waits two minutes by default")
    check(parse("capture_area_interactive", ["timeout_seconds": 30, "delay_seconds": 2, "copy_to_clipboard": true, "format": "jpeg"])
          == .captureAreaInteractive(output: MCPOutput(image: MCPImageOptions(format: .jpeg)), timeout: 30, delay: 2, copyToClipboard: true),
          "every area option is read")
    check(message("capture_area_interactive", ["timeout_seconds": 1]).contains("from 5 to 600"), "the area timeout is between 5 and 600 seconds")
    check(message("capture_area_interactive", ["target": "screen"]).contains("Unknown argument"), "the user picks the area, not the caller")
    check(parse("scrolling_capture", [:]) == .scrollingCapture(window: nil, output: MCPOutput(), maxSeconds: 90), "a scrolling capture of the window under the pointer")
    check(parse("scrolling_capture", ["app": "Safari", "max_seconds": 20]) == .scrollingCapture(window: .window(id: nil, app: "Safari", title: nil), output: MCPOutput(), maxSeconds: 20),
          "a scrolling capture of a window by app")
    check(message("scrolling_capture", ["window_id": 3, "app": "Safari"]).contains("not both"), "a scrolling capture takes an id or an app")
    check(parse("recognize_text", ["file_path": "/tmp/a.png"]) == .recognizeText(.file("/tmp/a.png"), includeBoxes: false), "recognize_text reads an image file")
    check(message("recognize_text", ["file_path": "a.png"]).contains("absolute"), "a file path must be absolute")
    check(message("recognize_text", ["file_path": "/tmp/a.png", "capture_id": id.uuidString]).contains("Give only one"), "one image source at a time")
    check(parse("pin_image", ["clipboard": true]) == .pinImage(nil) && parse("pin_image", ["capture_id": id.uuidString]) == .pinImage(.capture(id))
          && parse("pin_image", ["file_path": "/tmp/a.png"]) == .pinImage(.file("/tmp/a.png")), "pin_image pins the clipboard, a capture or a file")
    check(message("pin_image", [:]).contains("exactly one") && message("pin_image", ["clipboard": true, "capture_id": id.uuidString]).contains("exactly one"),
          "pin_image needs exactly one source")
    check(message("pin_image", ["target": "screen"]).contains("Unknown argument"), "pin_image doesn't capture")
    check(parse("open_in_editor", ["capture_id": id.uuidString]) == .openInEditor(.capture(id)), "open_in_editor opens a capture")
    check(message("open_in_editor", [:]).contains("Give \"capture_id\" or \"file_path\""), "open_in_editor needs a capture or a file")
    check(parse("copy_to_clipboard", ["capture_id": id.uuidString]) == .copyToClipboard(id) && message("copy_to_clipboard", [:]).contains("required"),
          "copy_to_clipboard needs a capture id")
    check(parse("get_recording_status", [:]) == .getRecordingStatus, "get_recording_status takes no arguments")
    check(message("open_window", [:]).contains("Unknown tool"), "open_window is the command line's own")
    check((try? MCPTools.parse(name: "open_window", arguments: ["page": "history"], channel: .cli)) == .openWindow(page: "history"), "the command line opens windows")
    check((try? MCPTools.parse(name: "open_window", arguments: ["page": "trash"], channel: .cli)) == nil, "only home, history and settings open")
    for (arguments, expected) in [
        ([:], "\"target\" is required"),
        (["target": "desktop"], "must be \"screen\", \"window\" or \"region\""),
        (["display_id": 1], "needs \"target\""),
        (["target": "screen", "window_id": 3], "doesn't apply to target \"screen\""),
        (["target": "screen", "display_id": 1.5], "whole number"),
        (["target": "screen", "display_id": "1"], "must be a number"),
        (["target": "window"], "needs \"window_id\""),
        (["target": "window", "window_id": 10, "app": "Safari"], "not both"),
        (["target": "window", "window_id": 0], "whole number from 1"),
        (["target": "region", "x": 1, "y": 2, "width": 30], "\"height\" is missing"),
        (["target": "region", "x": 1, "y": 2, "width": 0, "height": 10], "at least 1 point"),
        (["target": "region", "x": 1e9, "y": 2, "width": 10, "height": 10], "out of range"),
        (["target": "region", "x": true, "y": 2, "width": 10, "height": 10], "must be a number"),
        (["target": "screen", "format": "gif"], "can't be \"gif\""),
        (["target": "screen", "max_dimension": 10], "from 64 to 8192"),
        (["target": "screen", "include_cursor": "yes"], "true or false"),
        (["target": "screen", "include_cursor": 1], "true or false"),
        (["target": "screen", "quality": 5], "Unknown argument \"quality\"")
    ] as [([String: Any], String)] {
        let text = message("capture_screenshot", arguments)
        check(text.contains(expected), "capture_screenshot rejects \(arguments.keys.sorted()) with \"\(expected)\" (\(text))")
    }

    check(parse("recognize_text", ["capture_id": id.uuidString]) == .recognizeText(.capture(id), includeBoxes: false), "recognize_text reads a capture by id")
    check(parse("recognize_text", ["target": "screen", "include_boxes": true]) == .recognizeText(.target(.screen(displayID: nil)), includeBoxes: true),
          "recognize_text reads the screen, with boxes")
    check(message("recognize_text", [:]).contains("Give \"target\""), "recognize_text needs a target or a capture")
    check(message("recognize_text", ["target": "screen", "capture_id": id.uuidString]).contains("Give only one"), "recognize_text takes a target or a capture, not both")
    check(message("recognize_text", ["capture_id": "../../etc/passwd"]).contains("capture id"), "a capture id must be an id, not a path")
    check(parse("read_qr_codes", ["target": "region", "x": 0, "y": 0, "width": 10, "height": 10]) != nil, "read_qr_codes reads a region")
    check(message("read_qr_codes", ["capture_id": id.uuidString, "include_boxes": true]).contains("Unknown argument"), "read_qr_codes has no include_boxes")

    check(parse("list_recent_captures", [:]) == .listRecentCaptures(limit: 20, query: nil), "list_recent_captures returns 20 by default")
    check(parse("list_recent_captures", ["limit": 5, "query": "  invoice "]) == .listRecentCaptures(limit: 5, query: "invoice"), "list_recent_captures takes a limit and a query")
    check(message("list_recent_captures", ["limit": 0]).contains("from 1 to 100") && message("list_recent_captures", ["limit": 101]).contains("from 1 to 100"),
          "the limit is between 1 and 100")
    check(parse("get_capture", ["capture_id": id.uuidString, "max_dimension": 512]) == .getCapture(id, output: MCPOutput(image: MCPImageOptions(format: .png, maxDimension: 512))),
          "get_capture takes an id and the image options")
    check(message("get_capture", [:]).contains("\"capture_id\" is required"), "get_capture needs an id")

    check(parse("start_screen_recording", ["target": "screen"]) == .startScreenRecording(.screen(displayID: nil), MCPRecordingOptions()),
          "a recording follows the user's audio settings and stops after 5 minutes by default")
    check(parse("start_screen_recording", ["target": "window", "app": "Notes", "microphone": false, "system_audio": true, "camera": true, "clicks": false,
                                           "keystrokes": true, "format": "gif", "max_duration_seconds": 20])
          == .startScreenRecording(.window(id: nil, app: "Notes", title: nil), MCPRecordingOptions(microphone: false, systemAudio: true, camera: true, clicks: false,
                                                                                               keystrokes: true, gif: true, maxDuration: 20)),
          "every recording option is read")
    check(message("start_screen_recording", ["target": "screen", "max_duration_seconds": 7200]).contains("from 1 to 3600"), "a recording lasts at most an hour")
    check(message("start_screen_recording", ["target": "screen", "format": "mov"]).contains("\"video\" or \"gif\""), "a recording is a video or a GIF")
    check(parse("stop_screen_recording", [:]) == .stopScreenRecording(outputPath: nil), "stop_screen_recording takes no arguments")
    check(message("stop_screen_recording", ["output_path": "/tmp/a.mp4"]).contains("Unknown argument"), "only the command line copies the recording somewhere")
    check(shot(.screen(displayID: nil)).capturesScreen
          && !MCPToolCall.recognizeText(.capture(id), includeBoxes: false).capturesScreen && MCPToolCall.readQRCodes(.target(.screen(displayID: nil))).capturesScreen
          && !MCPToolCall.listWindows(app: nil).capturesScreen && !MCPToolCall.recognizeText(.file("/a.png"), includeBoxes: false).capturesScreen
          && MCPToolCall.captureAreaInteractive(output: MCPOutput(), timeout: 5, delay: 0, copyToClipboard: false).capturesScreen,
          "only calls that read the screen need Screen Recording permission")
    check(MCPToolCall.getRecordingStatus.isRecording && MCPToolCall.captureAreaInteractive(output: MCPOutput(), timeout: 100, delay: 5, copyToClipboard: false).answerTimeout >= 105,
          "recording status needs the recording switch, and an area capture is waited for as long as the user may take")
}

// MARK: - Images

private func runMCPImageChecks() throws {
    let wide = solidImage(width: 3000, height: 1000)
    let png = try MCPImage.encode(wide, options: MCPImageOptions())
    check(png.width == 1568 && png.height == 523 && png.mimeType == "image/png", "a wide image is scaled to 1568 px on its longer side (\(png.width)×\(png.height))")
    let content = png.content
    let decoded = (content["data"] as? String).flatMap { Data(base64Encoded: $0) }
    check(content["type"] as? String == "image" && content["mimeType"] as? String == "image/png" && decoded == png.data, "the image block carries base64 data and its type")
    check(decoded.flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == 1568, "the encoded image decodes at the reported size")
    let tall = try MCPImage.encode(solidImage(width: 400, height: 2000), options: MCPImageOptions(format: .jpeg, maxDimension: 500))
    check(tall.width == 100 && tall.height == 500 && tall.mimeType == "image/jpeg" && tall.data.starts(with: [0xFF, 0xD8]),
          "a tall image is limited by its height and encoded as JPEG")
    let small = try MCPImage.encode(solidImage(width: 300, height: 200), options: MCPImageOptions())
    check(small.width == 300 && small.height == 200, "an image already small enough keeps its size")
    // A window's transparent corners.
    let transparent = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    let flattened = try MCPImage.encode(transparent, options: MCPImageOptions(format: .jpeg))
    let corner = NSBitmapImageRep(data: flattened.data)?.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB)
    check((corner?.redComponent ?? 0) > 0.95, "transparent pixels become white in a JPEG, not black")
}

// MARK: - Tools

private func runMCPToolboxChecks() throws {
    // The switch off: every tool explains how to turn it on.
    let off = Toolbox("off", allow: false)
    let disabled = off.call("list_displays")
    check(disabled.isError && disabled.text == MCPMessages.disabled && disabled.text.contains("Settings"), "with the switch off, a call explains where to turn it on")
    check(off.announced.isEmpty, "nothing is announced while the switch is off")

    let box = Toolbox("on")
    let displays = box.call("list_displays")
    let displayList = jsonText(displays)["displays"] as? [[String: Any]] ?? []
    check(!displays.isError && displayList.count == 2, "list_displays lists the displays")
    let external = displayList.first { $0["id"] as? Int == 2 }
    check((external?["frame"] as? [String: Any])?["x"] as? Double == 1440 && (external?["frame"] as? [String: Any])?["y"] as? Double == -180
          && external?["main"] as? Bool == false && displayList.first?["main"] as? Bool == true && displayList.first?["pixel_width"] as? Int == 2880,
          "display frames are in top-left global points, with scale and pixel size")
    check(box.announced == ["Claude"], "the first call of a new assistant is announced")
    _ = box.call("list_displays")
    check(box.announced == ["Claude"] && box.settings.mcpKnownClients == ["Claude"], "an assistant is announced only once, and remembered")
    _ = box.call("list_displays", client: "Cursor")
    check(box.announced == ["Claude", "Cursor"], "another assistant is announced too")
    let invalid = box.call("capture_screenshot", ["target": "galaxy"])
    check(invalid.isError && invalid.text.contains("\"target\""), "invalid arguments come back as a tool error the model can read")

    let windows = jsonText(box.call("list_windows", ["app": "safari"]))["windows"] as? [[String: Any]] ?? []
    check(windows.count == 1 && windows.first?["id"] as? Int == 10 && windows.first?["title"] as? String == "Apple"
          && (windows.first?["frame"] as? [String: Any])?["y"] as? Double == 200, "list_windows filters by app, case-insensitively, with top-left frames")

    // A whole display, saved to history and downscaled for the model.
    let shot = box.call("capture_screenshot", ["target": "screen"])
    let info = jsonText(shot)
    let returned = image(of: shot)
    check(!shot.isError && returned?.width == 1568 && returned?.height == 980, "a screenshot of the main display comes back at 1568 px")
    check(info["pixel_width"] as? Int == 2880 && info["returned_width"] as? Int == 1568 && info["saved_to_history"] as? Bool == true, "the text block gives the full and returned sizes")
    let savedID = (info["capture_id"] as? String).flatMap(UUID.init)
    let saved = savedID.flatMap(box.store.entry)
    check(saved?.kind == .fullscreen && saved?.pixelWidth == 2880 && saved?.sourceApp == "Finder", "the screenshot is in history at full resolution")
    check((info["path"] as? String) == savedID.map { box.store.imageURL($0).path } && FileManager.default.fileExists(atPath: info["path"] as? String ?? ""),
          "the text block gives the saved file's path")
    check(box.screen.captures.last == "display 1 cursor=false" && box.copied.isEmpty, "the pointer is left out and nothing is copied by default")

    // A window by app, JPEG, copied, not saved.
    let windowShot = box.call("capture_screenshot", ["target": "window", "app": "Notes", "format": "jpeg", "save_to_history": false,
                                                     "copy_to_clipboard": true, "include_cursor": true])
    let windowInfo = jsonText(windowShot)
    check(!windowShot.isError && windowInfo["kind"] as? String == "window" && windowInfo["app"] as? String == "Notes" && windowInfo["capture_id"] == nil
          && windowInfo["copied_to_clipboard"] as? Bool == true && box.copied.count == 1, "a window by app name is captured, copied and not saved")
    check(windowShot.content.first?["mimeType"] as? String == "image/jpeg" && box.screen.captures.last == "window 11 cursor=true", "the window is returned as JPEG, with the pointer")
    check(box.call("capture_screenshot", ["target": "window", "window_id": 999]).text.contains("list_windows"), "an unknown window id points to list_windows")
    check(box.call("capture_screenshot", ["target": "window", "app": "Xcode"]).text.contains("No on-screen window matches app \"Xcode\""), "an app without windows is explained")
    check(box.call("capture_screenshot", ["target": "screen", "display_id": 77]).text.contains("Connected displays: 1, 2"), "an unknown display lists the connected ones")

    // A region, cropped from the display it is on at that display's scale.
    let region = box.call("capture_screenshot", ["target": "region", "x": 100, "y": 100, "width": 200, "height": 100, "save_to_history": false])
    check(!region.isError && image(of: region)?.width == 400 && image(of: region)?.height == 200 && jsonText(region)["note"] == nil,
          "a region is cropped at the display's pixel scale")
    let spanning = box.call("capture_screenshot", ["target": "region", "x": 1400, "y": 0, "width": 400, "height": 100, "save_to_history": false])
    check(image(of: spanning)?.width == 360 && (jsonText(spanning)["note"] as? String)?.contains("clipped") == true,
          "a region across two displays is clipped to the one it is mostly on, and says so")
    check(box.call("capture_screenshot", ["target": "region", "x": -5000, "y": 0, "width": 10, "height": 10]).text.contains("isn't on any display"),
          "a region off every display is explained")

    // The area the user selected last (Capture Previous Area), kept in AppKit coordinates: cropped as that region.
    box.settings.lastCaptureArea = nil
    let none = box.call("capture_screenshot", ["target": "previous", "save_to_history": false])
    check(none.isError && none.text.contains("no previous area"), "target previous before the user selected an area is explained")
    box.settings.lastCaptureArea = NSRect(x: 100, y: 700, width: 200, height: 100)
    let previous = box.call("capture_screenshot", ["target": "previous", "save_to_history": false])
    check(!previous.isError && image(of: previous)?.width == 400 && image(of: previous)?.height == 200 && jsonText(previous)["note"] == nil,
          "target previous captures the area the user selected last, as the same region in top-left points does")
    box.settings.lastCaptureArea = nil

    // No Screen Recording permission: captures explain how to grant it to NeatShot; listing still works.
    box.screen.hasScreenRecordingPermission = false
    let denied = box.call("capture_screenshot", ["target": "screen"])
    check(denied.isError && denied.text == MCPMessages.noPermission && denied.text.contains("NeatShot itself, not this assistant"),
          "without permission, a capture explains how to give it to NeatShot rather than to the assistant")
    check(box.permissionNotices == 1, "the user sees NeatShot's permission notice")
    check(box.call("recognize_text", ["target": "screen"]).text == MCPMessages.noPermission, "reading text on screen needs the permission too")
    check(!box.call("list_displays").isError, "listing displays doesn't need the permission")
    check(jsonText(box.call("list_windows"))["note"] != nil, "list_windows says titles are hidden without the permission")
    box.screen.hasScreenRecordingPermission = true

    // Text and QR codes, on screen and in a saved capture.
    box.screen.displayImage = { display in
        display.id == 1 ? textImage("Invoice 4711 paid", qr: "https://neatshot.app/mcp", width: 1440, height: 900) : solidImage(width: 10, height: 10)
    }
    let text = box.call("recognize_text", ["target": "screen"], timeout: 60)
    check(!text.isError && text.text.contains("4711"), "recognize_text reads the screen (\(text.text.prefix(60)))")
    let boxed = jsonText(box.call("recognize_text", ["target": "region", "x": 0, "y": 0, "width": 720, "height": 450, "include_boxes": true], timeout: 60))
    let block = (boxed["blocks"] as? [[String: Any]])?.first { ($0["text"] as? String)?.contains("4711") == true }
    let screenBox = block?["screen_box"] as? [String: Any], pixelBox = block?["box"] as? [String: Any]
    check(boxed["image_width"] as? Int == 720 && (screenBox?["y"] as? Double ?? 999) < 120 && (pixelBox?["y"] as? Double ?? 999) < 240,
          "boxes are in image pixels and in top-left screen points")
    let qr = jsonText(box.call("read_qr_codes", ["target": "screen"], timeout: 60))
    let code = (qr["codes"] as? [[String: Any]])?.first
    check(qr["count"] as? Int == 1 && code?["text"] as? String == "https://neatshot.app/mcp" && code?["screen_box"] != nil, "read_qr_codes decodes the code on screen")
    let textShot = jsonText(box.call("capture_screenshot", ["target": "screen", "max_dimension": 256]))
    let textID = textShot["capture_id"] as? String ?? ""
    check(box.call("recognize_text", ["capture_id": textID], timeout: 60).text.contains("4711"), "recognize_text reads a capture in history")
    check(box.call("recognize_text", ["capture_id": UUID().uuidString]).text.contains("list_recent_captures"), "an unknown capture points to list_recent_captures")

    // History.
    _ = try box.store.updateRecognizedText("Invoice 4711 paid", qrCount: 1, for: UUID(uuidString: textID)!)
    let recent = jsonText(box.call("list_recent_captures"))
    let captures = recent["captures"] as? [[String: Any]] ?? []
    check(captures.count == 2 && captures.first?["id"] as? String == textID && (captures.first?["text_snippet"] as? String)?.contains("4711") == true
          && captures.first?["path"] as? String == box.store.imageURL(UUID(uuidString: textID)!).path, "list_recent_captures lists newest first, with text and path")
    let found = jsonText(box.call("list_recent_captures", ["query": "invoice PAID"]))
    check((found["captures"] as? [Any])?.count == 1 && found["total_matching"] as? Int == 1, "the query searches recognized text as History search does")
    check((jsonText(box.call("list_recent_captures", ["limit": 1]))["captures"] as? [Any])?.count == 1, "the limit is applied")
    let fetched = box.call("get_capture", ["capture_id": textID, "max_dimension": 300])
    check(image(of: fetched)?.width == 300 && jsonText(fetched)["recognized_text"] as? String == "Invoice 4711 paid", "get_capture returns the image, downscaled, with its metadata")
    check(box.call("get_capture", ["capture_id": UUID().uuidString]).isError, "get_capture of an unknown id fails")

    // Kinds of failure, which the command line turns into exit codes.
    check(off.call("list_displays").errorKind == .disabled && box.call("capture_screenshot", ["target": "galaxy"]).errorKind == .usage,
          "a call while turned off and a call with bad arguments say which they are")
    check(box.call("capture_screenshot", ["target": "window", "window_id": 999]).errorKind == .failed, "a window that's gone is a plain failure")
    box.screen.hasScreenRecordingPermission = false
    check(box.call("capture_screenshot", ["target": "screen"]).errorKind == .permission, "a missing permission says so")
    box.screen.hasScreenRecordingPermission = true
    check(box.toolbox.recordingTarget(.screen(displayID: nil)).map(\.displayID) == .success(1), "a recording of the screen is of the main display")

    // A delay is counted down where the user sees it; a window keeps its shadow when asked.
    box.screen.displayImage = nil
    let delayed = box.call("capture_screenshot", ["target": "screen", "delay_seconds": 2, "save_to_history": false])
    check(!delayed.isError && box.countdowns == [2, 1], "a delayed screenshot counts down each second first (\(box.countdowns))")
    _ = box.call("capture_screenshot", ["target": "window", "window_id": 10, "shadow": true, "save_to_history": false])
    check(box.screen.captures.last == "window 10 cursor=false shadow", "a window is captured with its shadow when asked")

    // The command line's own output: a file at full size, no image for the model.
    let folder = TestEnv.temporary.appendingPathComponent("mcp-output-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let pngPath = folder.appendingPathComponent("shot.png").path
    let written = box.call("capture_screenshot", ["target": "screen", "output_path": pngPath, "include_image": false, "save_to_history": false], channel: .cli)
    let writtenImage = NSBitmapImageRep(data: (try? Data(contentsOf: URL(fileURLWithPath: pngPath))) ?? Data())
    check(!written.isError && image(of: written) == nil && jsonText(written)["output_path"] as? String == pngPath && writtenImage?.pixelsWide == 2880,
          "the command line gets the full-size file and no image block")
    let jpegPath = folder.appendingPathComponent("shot.jpg").path
    _ = box.call("capture_screenshot", ["target": "screen", "output_path": jpegPath, "format": "jpeg", "include_image": false, "save_to_history": false], channel: .cli)
    check(((try? Data(contentsOf: URL(fileURLWithPath: jpegPath))) ?? Data()).starts(with: [0xFF, 0xD8]), "-o writes a JPEG when asked")
    let missingFolder = box.call("capture_screenshot", ["target": "screen", "output_path": folder.path + "/nope/shot.png", "save_to_history": false], channel: .cli)
    check(missingFolder.isError && missingFolder.text.contains("doesn't exist"), "a missing output folder is explained")
    check(box.call("capture_screenshot", ["target": "screen", "output_path": pngPath]).errorKind == .usage, "an assistant can't name an output file")

    // Image files.
    let textFile = folder.appendingPathComponent("invoice.png")
    try ImageEncoder.data(from: textImage("Invoice 4711 paid", qr: "https://neatshot.app/file"), format: .png).write(to: textFile)
    let fileText = box.call("recognize_text", ["file_path": textFile.path], timeout: 60)
    check(!fileText.isError && fileText.text.contains("4711"), "recognize_text reads an image file (\(fileText.text.prefix(60)))")
    let fileBoxes = jsonText(box.call("recognize_text", ["file_path": textFile.path, "include_boxes": true], timeout: 60))
    let fileBlock = (fileBoxes["blocks"] as? [[String: Any]])?.first
    check(fileBoxes["image_width"] as? Int == 900 && fileBlock?["box"] != nil && fileBlock?["screen_box"] == nil, "a file's boxes are in its pixels, with no screen position")
    let fileCodes = jsonText(box.call("read_qr_codes", ["file_path": textFile.path], timeout: 60))
    check((fileCodes["codes"] as? [[String: Any]])?.first?["text"] as? String == "https://neatshot.app/file", "read_qr_codes reads an image file")
    box.screen.hasScreenRecordingPermission = false
    check(!box.call("recognize_text", ["file_path": textFile.path], timeout: 60).isError, "reading a file doesn't need Screen Recording permission")
    box.screen.hasScreenRecordingPermission = true
    let missing = box.call("recognize_text", ["file_path": folder.path + "/missing.png"])
    check(missing.isError && missing.errorKind == .usage && missing.text.contains("There's no file"), "a missing file is explained")
    let notImage = folder.appendingPathComponent("notes.txt")
    try Data("hello".utf8).write(to: notImage)
    check(box.call("recognize_text", ["file_path": notImage.path]).text.contains("isn't an image"), "a file that isn't an image is explained")
    check(box.call("recognize_text", ["file_path": folder.path]).text.contains("There's no file"), "a folder isn't an image")

    // Pins, the editor, the clipboard and windows.
    let pinID = UUID(uuidString: textID)!
    let pinnedCapture = box.call("pin_image", ["capture_id": textID])
    check(!pinnedCapture.isError && box.pinned == [pinID], "pin_image pins a capture")
    check(!box.call("pin_image", ["file_path": textFile.path]).isError && box.pinned.count == 2 && box.store.entry(box.pinned[1]) == nil,
          "pin_image pins a file without adding it to history")
    check(!box.call("pin_image", ["clipboard": true]).isError && box.clipboardPins == 1, "pin_image pins the clipboard")
    box.clipboardHasImage = false
    check(box.call("pin_image", ["clipboard": true]).text.contains("no image on the clipboard"), "an empty clipboard is explained")
    check(box.call("pin_image", ["capture_id": UUID().uuidString]).errorKind == .usage, "pinning an unknown capture is explained")
    check(!box.call("open_in_editor", ["capture_id": textID]).isError && box.edited == [pinID], "open_in_editor opens a capture")
    let importedFile = jsonText(box.call("open_in_editor", ["file_path": textFile.path]))
    let importedID = (importedFile["capture_id"] as? String).flatMap(UUID.init)
    check(importedID != nil && box.edited.last == importedID && box.store.entry(importedID!)?.kind == .imported,
          "open_in_editor adds an image file to history and opens it")

    // BUG-04: open_in_editor accepts .neatshot project files the same way the app does (preserving annotations).
    let projectDoc = try CaptureDocument(
        image: solidImage(width: 400, height: 300), logicalSize: NSSize(width: 200, height: 150),
        annotations: [AnnotationItem(tool: .arrow, color: Theme.annotationRed, size: .medium,
                                     startPoint: NSPoint(x: 20, y: 20), endPoint: NSPoint(x: 120, y: 80))],
        title: "NeatShot Project")
    let neatshotFile = folder.appendingPathComponent("annotated.neatshot")
    try projectDoc.write(to: neatshotFile)
    let openedProject = box.call("open_in_editor", ["file_path": neatshotFile.path])
    let projectID = (jsonText(openedProject)["capture_id"] as? String).flatMap(UUID.init)
    let loadedProject = projectID.flatMap { try? box.store.load($0) }
    check(!openedProject.isError && projectID != nil && box.edited.last == projectID
          && loadedProject?.annotations.count == 1 && loadedProject?.annotations.first?.tool == .arrow,
          "BUG-04: open_in_editor accepts .neatshot project files and preserves their annotations")

    // A04: a screenshot delayed by a countdown rechecks settings.allowMCP before capturing.
    let capturesBeforeDelay = box.screen.captures.count
    var delayedResult: MCPToolResult?
    box.toolbox.call("capture_screenshot", arguments: ["target": "screen", "delay_seconds": 1, "save_to_history": false], client: "Claude") {
        delayedResult = $0
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { box.settings.allowMCP = false }
    mcpWait(5) { delayedResult != nil }
    box.settings.allowMCP = true
    check(delayedResult?.isError == true && delayedResult?.errorKind == .disabled && box.screen.captures.count == capturesBeforeDelay,
          "A04: turning off allowMCP during a screenshot countdown cancels the capture instead of running it")

    check(!box.call("copy_to_clipboard", ["capture_id": textID]).isError && box.copiedCaptures == [pinID], "copy_to_clipboard copies a capture")
    check(box.call("copy_to_clipboard", ["capture_id": UUID().uuidString]).errorKind == .usage, "copying an unknown capture is explained")
    check(!box.call("open_window", ["page": "history"], channel: .cli).isError && box.opened == ["history"], "the command line opens History")
    check(box.call("open_window", ["page": "history"]).errorKind == .usage && box.opened.count == 1, "assistants can't open windows")
}

/// A capture in history, as one finished by the user.
private func savedCapture(_ store: CaptureStore, kind: CaptureKind, width: Int = 400, height: Int = 300) throws -> UUID {
    let document = try CaptureDocument(image: solidImage(width: width, height: height), logicalSize: NSSize(width: width / 2, height: height / 2),
                                       title: "User capture", kind: kind)
    try store.save(document)
    return document.id
}

// MARK: - Captures the user finishes

private func runMCPInteractiveChecks() throws {
    let box = Toolbox("interactive")
    // The user selects an area.
    let areaID = try savedCapture(box.store, kind: .area)
    box.interactive.onArea = { areaID }
    let area = box.call("capture_area_interactive", ["delay_seconds": 1, "copy_to_clipboard": true])
    check(!area.isError && jsonText(area)["capture_id"] as? String == areaID.uuidString && image(of: area)?.width == 400,
          "capture_area_interactive returns the user's capture once it is in history")
    check(box.interactive.areas.first?.delay == 1 && box.interactive.areas.first?.copy == true, "the overlay opens with the delay and copies when asked")
    // The user cancels.
    box.interactive.onArea = { nil }
    let cancelled = box.call("capture_area_interactive")
    check(cancelled.isError && cancelled.errorKind == .cancelled && cancelled.text.contains("cancelled"), "a cancelled selection says so")
    // Nobody selects anything.
    box.interactive.onArea = nil
    let started = Date()
    let timedOut = box.call("capture_area_interactive", ["timeout_seconds": 5], timeout: 30)
    check(timedOut.errorKind == .cancelled && timedOut.text.contains("within 5 seconds") && box.interactive.cancelled == 1 && Date().timeIntervalSince(started) < 15,
          "an area nobody selects is cancelled after the timeout")
    box.interactive.isSelectingArea = false
    box.interactive.accepts = false
    check(box.call("capture_area_interactive").text.contains("busy"), "an area capture waits for one already running")
    box.interactive.accepts = true
    box.screen.hasScreenRecordingPermission = false
    check(box.call("capture_area_interactive").errorKind == .permission && box.interactive.areas.count == 3, "an area capture needs Screen Recording permission")
    box.screen.hasScreenRecordingPermission = true

    // A scrolling capture of the window under the pointer, until the page ends.
    let scrollID = try savedCapture(box.store, kind: .scrolling, width: 300, height: 2000)
    box.interactive.onScrollFinish = { scrollID }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { box.interactive.reachEnd() }
    let scrolled = box.call("scrolling_capture", ["max_dimension": 1000], timeout: 30)
    let scrolledInfo = jsonText(scrolled)
    check(!scrolled.isError && scrolledInfo["capture_id"] as? String == scrollID.uuidString && scrolledInfo["app"] as? String == "Safari"
          && image(of: scrolled)?.height == 1000, "scrolling_capture scrolls the window under the pointer and returns the stitched image, downscaled")
    let scroll = box.interactive.scrolls.first
    check(scroll?.display == 1 && scroll?.region == CGRect(x: 100, y: 100, width: 800, height: 600) && scroll?.first == CGSize(width: 1600, height: 1200),
          "it starts from a capture of the window's area on its display")
    check(box.interactive.finished == 1, "it finishes once automatic scrolling stops")
    // A given window, stopped at max_seconds.
    let limitedID = try savedCapture(box.store, kind: .scrolling)
    box.interactive.onScrollFinish = { limitedID }
    let limited = box.call("scrolling_capture", ["app": "Notes", "max_seconds": 5], timeout: 30)
    check(jsonText(limited)["capture_id"] as? String == limitedID.uuidString && box.interactive.scrolls.last?.region == CGRect(x: 200, y: 50, width: 400, height: 300)
          && box.interactive.finished == 2, "a given window is scrolled until max_seconds, then finished")
    let pausedID = try savedCapture(box.store, kind: .scrolling)
    box.interactive.onScrollFinish = { pausedID }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { box.screen.hasEventControlPermission = false; box.interactive.reachEnd() }
    let paused = jsonText(box.call("scrolling_capture", ["app": "Safari"], timeout: 30))
    check(paused["capture_id"] as? String == pausedID.uuidString && (paused["note"] as? String)?.contains("Accessibility") == true,
          "losing Accessibility mid-scroll keeps what was scrolled and says why it stopped")
    box.screen.hasEventControlPermission = true
    box.screen.pointerLocation = CGPoint(x: -3000, y: -3000)
    check(box.call("scrolling_capture").text.contains("no window under the pointer"), "with no window under the pointer it asks for one")
    box.screen.hasEventControlPermission = false
    let noControl = box.call("scrolling_capture", ["app": "Safari"])
    check(noControl.errorKind == .permission && noControl.text == MCPMessages.noEventControl, "scrolling needs Accessibility permission, and says so")
}

// MARK: - Recording

private func runMCPRecordingChecks() throws {
    let off = Toolbox("recording-off")
    let refused = off.call("start_screen_recording", ["target": "screen"])
    check(refused.isError && refused.text == MCPMessages.recordingDisabled && off.recorder.started.isEmpty, "recording needs its own switch")
    check(off.call("stop_screen_recording").text == MCPMessages.recordingDisabled, "stopping needs it too")
    check(off.call("get_recording_status").errorKind == .disabled, "so does asking about it")

    let box = Toolbox("recording", recording: true)
    var options = box.settings.recordingOptions
    options.microphoneID = nil
    options.recordsSystemAudio = false
    options.countdown = 0
    box.settings.recordingOptions = options
    check(box.call("stop_screen_recording").text.contains("Nothing is being recorded"), "stopping without a recording is explained")
    let video = try makeTestVideo(name: "mcp-recording", seconds: 1, size: CGSize(width: 320, height: 180), audio: [])
    box.recorder.finish = { [store = box.store] in
        let staged = TestEnv.temporary.appendingPathComponent("mcp-recording-\(UUID().uuidString).mp4")
        try? FileManager.default.copyItem(at: video, to: staged)
        return try? store.addRecording(RecordingResult(fileURL: staged, duration: 1, pixelSize: CGSize(width: 320, height: 180), hasMicrophone: false,
                                                       hasSystemAudio: true, stopReason: .user), title: "Notes", sourceApp: "Notes").id
    }
    let started = box.call("start_screen_recording", ["target": "window", "app": "Notes", "microphone": true, "system_audio": true])
    let target = box.recorder.started.first?.0, startedOptions = box.recorder.started.first?.1
    check(!started.isError && jsonText(started)["recording"] as? Bool == true, "a recording starts and says so once it runs")
    check(target?.windowID == 11 && target?.rect == CGRect(x: 200, y: 50, width: 400, height: 300) && target?.displayID == 1 && target?.sourceApp == "Notes",
          "the window is recorded where it is, on its display")
    check(startedOptions?.microphoneID == "default-mic" && startedOptions?.recordsSystemAudio == true && startedOptions?.format == .video,
          "the audio flags override the settings for this recording")
    check(box.call("start_screen_recording", ["target": "screen"]).text.contains("already running"), "a second recording waits for the first")
    box.recorder.elapsed = 12.34
    let status = jsonText(box.call("get_recording_status"))
    check(status["state"] as? String == "recording" && status["elapsed_seconds"] as? Double == 12.3 && status["started_by"] as? String == "assistant or command line"
          && (status["frame"] as? [String: Any])?["y"] as? Double == 550 && status["app"] as? String == "Notes",
          "get_recording_status says what is recorded, for how long and who started it")
    let copyFolder = TestEnv.temporary.appendingPathComponent("mcp-recording-copy-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: copyFolder, withIntermediateDirectories: true)
    let copyPath = copyFolder.appendingPathComponent("demo.mp4").path
    let stopped = box.call("stop_screen_recording", ["output_path": copyPath], channel: .cli)
    let stoppedInfo = jsonText(stopped)
    let entryID = (stoppedInfo["capture_id"] as? String).flatMap(UUID.init)
    check(!stopped.isError && entryID.flatMap(box.store.entry)?.isRecording == true, "stopping returns the recording once it is in history")
    check((stoppedInfo["path"] as? String).map { $0.hasSuffix("video.mp4") && FileManager.default.fileExists(atPath: $0) } == true,
          "the result gives the saved video's path")
    check(stoppedInfo["output_path"] as? String == copyPath && FileManager.default.fileExists(atPath: copyPath), "the command line gets a copy where it asked")
    check(jsonText(box.call("get_recording_status")).keys.sorted() == ["state"] && jsonText(box.call("get_recording_status"))["state"] as? String == "idle",
          "nothing is recorded afterwards")
    check(box.call("stop_screen_recording").text.contains("Nothing is being recorded"), "the recording is finished after it was returned")

    // The user's own recording is theirs to stop.
    box.recorder.state = .recording
    check(jsonText(box.call("get_recording_status"))["started_by"] as? String == "user", "the user's own recording is reported as theirs")
    check(box.call("stop_screen_recording").text.contains("started by the user"), "an assistant can't stop the user's recording")
    check(box.call("start_screen_recording", ["target": "screen"]).text.contains("user is recording"), "an assistant can't start one over the user's")
    box.recorder.state = .idle
    box.recorder.accepts = false
    check(box.call("start_screen_recording", ["target": "screen"]).text.contains("busy"), "a recording that can't start now is explained")
    box.recorder.accepts = true

    // The time limit stops it; stop_screen_recording still returns the file.
    _ = box.call("start_screen_recording", ["target": "region", "x": 10, "y": 10, "width": 300, "height": 200, "max_duration_seconds": 1, "format": "gif"])
    check(box.recorder.started.last?.1.format == .gif && box.recorder.started.last?.0.rect == CGRect(x: 10, y: 690, width: 300, height: 200),
          "a region is recorded as a GIF at its AppKit position")
    let followed = box.recorder.started.last?.1
    check(followed?.showsCamera == options.showsCamera && followed?.showsClicks == options.showsClicks && followed?.showsKeystrokes == options.showsKeystrokes,
          "what isn't asked for follows the user's recording settings")
    mcpWait(5) { box.recorder.state == .idle }
    let limited = jsonText(box.call("stop_screen_recording"))
    check(box.recorder.state == .idle && (limited["note"] as? String)?.contains("max_duration_seconds") == true && limited["capture_id"] != nil,
          "max_duration_seconds stops the recording, and stop returns it")

    _ = box.call("start_screen_recording", ["target": "screen", "camera": !options.showsCamera, "clicks": !options.showsClicks, "keystrokes": !options.showsKeystrokes])
    let shown = box.recorder.started.last?.1
    check(shown?.showsCamera == !options.showsCamera && shown?.showsClicks == !options.showsClicks && shown?.showsKeystrokes == !options.showsKeystrokes,
          "the camera, clicks and keystrokes can be turned on or off for one recording")
    _ = box.call("stop_screen_recording")

    // A01: safe atomic recording copy refuses directories, symlinks, source itself, and never loses an existing regular file.
    let safetyDir = TestEnv.temporary.appendingPathComponent("mcp-a01-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: safetyDir, withIntermediateDirectories: true)
    let nestedDir = safetyDir.appendingPathComponent("keep-me")
    try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
    let keepFile = nestedDir.appendingPathComponent("important.txt")
    try Data("precious".utf8).write(to: keepFile)
    let linkTarget = safetyDir.appendingPathComponent("symlink-target.mp4")
    try Data("target-bytes".utf8).write(to: linkTarget)
    let symlinkURL = safetyDir.appendingPathComponent("link.mp4")
    try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: linkTarget)
    let existingRegular = safetyDir.appendingPathComponent("existing.mp4")
    try Data("old-video".utf8).write(to: existingRegular)

    // Direct copyRecording checks.
    var dirThrew = false
    do { try MCPToolbox.copyRecording(from: video, to: nestedDir.path) } catch { dirThrew = true }
    check(dirThrew && (try? Data(contentsOf: keepFile)) == Data("precious".utf8),
          "A01: copyRecording refuses an existing directory without deleting it or its contents")
    var symlinkThrew = false
    do { try MCPToolbox.copyRecording(from: video, to: symlinkURL.path) } catch { symlinkThrew = true }
    var linkStat = stat()
    check(symlinkThrew && lstat(symlinkURL.path, &linkStat) == 0 && (linkStat.st_mode & S_IFMT) == S_IFLNK
          && (try? Data(contentsOf: linkTarget)) == Data("target-bytes".utf8),
          "A01: copyRecording refuses a symbolic link without modifying the link or its target")
    var sameFileThrew = false
    do { try MCPToolbox.copyRecording(from: video, to: video.path) } catch { sameFileThrew = true }
    check(sameFileThrew && FileManager.default.fileExists(atPath: video.path),
          "A01: copyRecording refuses overwriting the source file itself")
    var failedCopyThrew = false
    do { try MCPToolbox.copyRecording(from: safetyDir.appendingPathComponent("missing.mp4"), to: existingRegular.path) } catch { failedCopyThrew = true }
    check(failedCopyThrew && (try? Data(contentsOf: existingRegular)) == Data("old-video".utf8),
          "A01: a failed copy preserves an existing regular destination file")
    try MCPToolbox.copyRecording(from: video, to: existingRegular.path)
    check((try? Data(contentsOf: existingRegular)) == (try? Data(contentsOf: video)),
          "A01: copying onto an existing regular file replaces it atomically")

    // A3: filesystems without RENAME_EXCL support (e.g. exFAT returning ENOTSUP, or EINVAL) recheck destination and fall back to plain rename.
    for (name, code): (String, Int32) in [("ENOTSUP", ENOTSUP), ("EINVAL", EINVAL)] {
        let dest = safetyDir.appendingPathComponent("fallback-\(name).mp4")
        try MCPToolbox.copyRecording(from: video, to: dest.path) { _, _ in
            errno = code
            return -1
        }
        check((try? Data(contentsOf: dest)) == (try? Data(contentsOf: video)),
              "A3: copyRecording falls back to plain rename when RENAME_EXCL fails with \(name)")
    }
    let racedSymlink = safetyDir.appendingPathComponent("raced-symlink.mp4")
    var racedSymlinkThrew = false
    do {
        try MCPToolbox.copyRecording(from: video, to: racedSymlink.path) { _, _ in
            try? FileManager.default.createSymbolicLink(at: racedSymlink, withDestinationURL: linkTarget)
            errno = ENOTSUP
            return -1
        }
    } catch { racedSymlinkThrew = true }
    var racedStat = stat()
    check(racedSymlinkThrew && lstat(racedSymlink.path, &racedStat) == 0 && (racedStat.st_mode & S_IFMT) == S_IFLNK
          && (try? Data(contentsOf: linkTarget)) == Data("target-bytes".utf8),
          "A3: ENOTSUP fallback rechecks destination and still refuses a symbolic link")
    let racedDir = safetyDir.appendingPathComponent("raced-dir")
    var racedDirThrew = false
    do {
        try MCPToolbox.copyRecording(from: video, to: racedDir.path) { _, _ in
            try? FileManager.default.createDirectory(at: racedDir, withIntermediateDirectories: true)
            errno = EINVAL
            return -1
        }
    } catch { racedDirThrew = true }
    var racedDirIsDir: ObjCBool = false
    check(racedDirThrew && FileManager.default.fileExists(atPath: racedDir.path, isDirectory: &racedDirIsDir) && racedDirIsDir.boolValue,
          "A3: EINVAL fallback rechecks destination and still refuses a directory")
    let racedRegular = safetyDir.appendingPathComponent("raced-regular.mp4")
    try MCPToolbox.copyRecording(from: video, to: racedRegular.path) { _, _ in
        try? Data("raced-old".utf8).write(to: racedRegular)
        errno = ENOTSUP
        return -1
    }
    check((try? Data(contentsOf: racedRegular)) == (try? Data(contentsOf: video)),
          "A3: ENOTSUP fallback replaces a regular file that appeared before plain rename")
    let otherErrDest = safetyDir.appendingPathComponent("eacces.mp4")
    var eaccesCode: Int?
    do {
        try MCPToolbox.copyRecording(from: video, to: otherErrDest.path) { _, _ in
            errno = EACCES
            return -1
        }
    } catch let error as NSError { eaccesCode = error.code }
    check(eaccesCode == Int(EACCES) && !FileManager.default.fileExists(atPath: otherErrDest.path),
          "A3: non-ENOTSUP/EINVAL RENAME_EXCL errors are surfaced without falling back to plain rename")

    // End-to-end stop_screen_recording -o with directory target refuses and leaves directory intact.
    _ = box.call("start_screen_recording", ["target": "screen"])
    let dirStop = box.call("stop_screen_recording", ["output_path": nestedDir.path], channel: .cli)
    check(dirStop.isError && dirStop.errorKind == .usage && (try? Data(contentsOf: keepFile)) == Data("precious".utf8),
          "A01: stop_screen_recording -o refuses a directory without touching its contents")

    // A04/BUG-01 + A03: stopping while in .countdown or .starting answers BOTH start and stop exactly once and cancels cleanly.
    for (label, mode): (String, FakeRecorder.StartMode) in [("countdown", .staysCountdown), ("starting", .staysStarting)] {
        box.recorder.startMode = mode
        let cancelsBefore = box.recorder.cancelStartingCalls
        var startAnswers: [MCPToolResult] = []
        var stopAnswers: [MCPToolResult] = []
        box.toolbox.call("start_screen_recording", arguments: ["target": "screen"], client: "Claude") { startAnswers.append($0) }
        mcpWait(2) { box.recorder.state != .idle }
        box.toolbox.call("stop_screen_recording", arguments: [:], client: "Claude") { stopAnswers.append($0) }
        mcpWait(2) { !startAnswers.isEmpty && !stopAnswers.isEmpty }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        check(startAnswers.count == 1 && startAnswers[0].isError && startAnswers[0].errorKind == .cancelled
              && stopAnswers.count == 1 && !stopAnswers[0].isError
              && box.recorder.state == .idle && box.recorder.cancelStartingCalls == cancelsBefore + 1,
              "A04/BUG-01 + A03: stopping during .\(label) answers start and stop once each and cancels the pending start")
    }

    // A04/BUG-01: two concurrent stop_screen_recording calls both answer exactly once.
    box.recorder.startMode = .immediate
    _ = box.call("start_screen_recording", ["target": "screen"])
    var firstStopAnswers: [MCPToolResult] = [], secondStopAnswers: [MCPToolResult] = []
    box.toolbox.call("stop_screen_recording", arguments: [:], client: "Claude") { firstStopAnswers.append($0) }
    box.toolbox.call("stop_screen_recording", arguments: [:], client: "Claude") { secondStopAnswers.append($0) }
    mcpWait(5) { !firstStopAnswers.isEmpty && !secondStopAnswers.isEmpty }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
    check(firstStopAnswers.count == 1 && !firstStopAnswers[0].isError && secondStopAnswers.count == 1 && secondStopAnswers[0].isError,
          "A04/BUG-01: concurrent stop_screen_recording calls each answer exactly once")

    // A03: a start stuck in .starting past the deadline cancels the pending start so it can never begin later without a limit.
    let previousMargin = box.toolbox.recordingStartWaitMargin
    box.toolbox.recordingStartWaitMargin = 0.15
    box.recorder.startMode = .staysStarting
    let cancelsBeforeTimeout = box.recorder.cancelStartingCalls
    let timedOutStart = box.call("start_screen_recording", ["target": "screen"], timeout: 5)
    box.toolbox.recordingStartWaitMargin = previousMargin
    box.recorder.startMode = .immediate
    check(timedOutStart.isError && box.recorder.state == .idle && box.recorder.cancelStartingCalls == cancelsBeforeTimeout + 1,
          "A03: a recording start that times out cancels the pending start so it cannot begin later")

    // A03: after a recording finishes and the user starts a newer recording (new operationID),
    // neither the old max_duration_seconds timer nor stop_screen_recording can stop the user's newer recording.
    _ = box.call("start_screen_recording", ["target": "screen", "max_duration_seconds": 1])
    // User manually ends the assistant's recording and starts their own new one.
    box.recorder.state = .idle
    box.recorder.operationID = nil
    box.recorder.startAsUser()
    let userOp = box.recorder.operationID
    let stopsBeforeUser = box.recorder.stopCalls
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.25))
    check(box.recorder.state == .recording && box.recorder.operationID == userOp && box.recorder.stopCalls == stopsBeforeUser,
          "A03: an old max_duration_seconds timer never stops a different, newer recording")
    let staleStop = box.call("stop_screen_recording")
    check(staleStop.isError && box.recorder.state == .recording && box.recorder.operationID == userOp && box.recorder.stopCalls == stopsBeforeUser,
          "A03: stop_screen_recording after a newer user recording took over never stops the user's recording")
    box.recorder.state = .idle
    box.recorder.operationID = nil
}

// MARK: - Command line

private func runMCPCommandLineChecks() throws {
    check(NeatShotCLI.commandArguments(["/Applications/NeatShot.app/Contents/MacOS/NeatShot", "--cli", "capture", "screen"]) == ["capture", "screen"],
          "--cli runs the command line")
    check(NeatShotCLI.commandArguments(["/usr/local/bin/neatshot", "displays"]) == ["displays"] && NeatShotCLI.commandArguments(["neatshot"]) == [],
          "a link named neatshot runs the command line")
    check(NeatShotCLI.commandArguments(["/Applications/NeatShot.app/Contents/MacOS/NeatShot"]) == nil
          && NeatShotCLI.commandArguments(["/x/NeatShot", "--mcp"]) == nil && NeatShotCLI.commandArguments(["/x/neatshot-helper", "displays"]) == nil
          && NeatShotCLI.commandArguments(["/x/NeatShot", "-NSDocumentRevisionsDebugMode", "YES"]) == nil, "the app itself and other names start the app")

    let cwd = "/Users/someone/Desktop"
    func invocation(_ arguments: [String]) -> NeatShotCLI.Invocation? {
        guard case .call(let invocation) = NeatShotCLI.parse(arguments, cwd: cwd) else { return nil }
        return invocation
    }
    func local(_ arguments: [String]) -> (stdout: String, stderr: String, status: Int32)? {
        guard case .local(let stdout, let stderr, let status) = NeatShotCLI.parse(arguments, cwd: cwd) else { return nil }
        return (stdout, stderr, status)
    }
    func same(_ a: [String: Any]?, _ b: [String: Any]) -> Bool { a.map { MCPJSON.string($0) == MCPJSON.string(b) } ?? false }
    func calls(_ arguments: [String], _ tool: String, _ expected: [String: Any], json: Bool = false) {
        let call = invocation(arguments)
        check(call?.tool == tool && same(call?.arguments, expected) && call?.json == json,
              "neatshot \(arguments.joined(separator: " ")) calls \(tool) with \(MCPJSON.string(expected)) (\(call.map { MCPJSON.string($0.arguments) } ?? "no call"))")
        // Whatever the command line sends, the command layer accepts.
        check(call.map { (try? MCPTools.parse(name: $0.tool, arguments: $0.arguments, channel: .cli)) != nil } == true,
              "the command layer accepts neatshot \(arguments.joined(separator: " "))")
    }
    func usage(_ arguments: [String], _ expected: String) {
        let result = local(arguments)
        let hinted = result.map { $0.stderr.contains("--help") || $0.stderr.contains("neatshot help") } ?? false
        check(result?.status == 2 && result?.stdout == "" && result?.stderr.contains(expected) == true && hinted,
              "neatshot \(arguments.joined(separator: " ")) is a usage error mentioning \"\(expected)\" and the help (\(result?.stderr ?? "a call"))")
    }

    // Each command.
    calls(["capture", "screen"], "capture_screenshot", ["target": "screen", "include_image": false])
    calls(["capture", "screen", "--display", "2", "--delay", "3", "--cursor", "--clipboard"], "capture_screenshot",
          ["target": "screen", "display_id": 2, "delay_seconds": 3, "include_cursor": true, "copy_to_clipboard": true, "include_image": false])
    calls(["capture", "window", "--app", "Safari", "--title=Apple", "--shadow", "-o", "shots/a.JPG"], "capture_screenshot",
          ["target": "window", "app": "Safari", "title": "Apple", "shadow": true, "output_path": "/Users/someone/Desktop/shots/a.JPG", "format": "jpeg", "include_image": false])
    calls(["capture", "window", "--id", "42", "--no-shadow", "--json"], "capture_screenshot", ["target": "window", "window_id": 42, "shadow": false, "include_image": false], json: true)
    calls(["capture", "region", "--rect", "10,20.5,300,200", "--format", "jpg", "--no-history", "-o", "/tmp/r.png"], "capture_screenshot",
          ["target": "region", "x": 10, "y": 20.5, "width": 300, "height": 200, "format": "jpeg", "save_to_history": false, "output_path": "/tmp/r.png", "include_image": false])
    calls(["capture", "region", "--rect", "-100,0,50,50"], "capture_screenshot", ["target": "region", "x": -100, "y": 0, "width": 50, "height": 50, "include_image": false])
    calls(["capture", "area", "--timeout", "30", "--delay", "1", "--clipboard", "-o", "~/a.png"], "capture_area_interactive",
          ["timeout_seconds": 30, "delay_seconds": 1, "copy_to_clipboard": true, "output_path": NSHomeDirectory() + "/a.png", "include_image": false])
    calls(["ocr", "screen"], "recognize_text", ["target": "screen"])
    calls(["ocr", "window", "--app", "Notes", "--json"], "recognize_text", ["target": "window", "app": "Notes", "include_boxes": true], json: true)
    calls(["ocr", "../scan.png"], "recognize_text", ["file_path": "/Users/someone/scan.png"])
    calls(["ocr", "--capture", "8A1F0C2E-4B4C-4C47-9F55-0B4E3E0D3C11"], "recognize_text", ["capture_id": "8A1F0C2E-4B4C-4C47-9F55-0B4E3E0D3C11"])
    calls(["qr", "region", "--rect", "0,0,100,100"], "read_qr_codes", ["target": "region", "x": 0, "y": 0, "width": 100, "height": 100])
    calls(["qr", "/tmp/code.png", "--json"], "read_qr_codes", ["file_path": "/tmp/code.png"], json: true)
    calls(["record", "start"], "start_screen_recording",
          ["target": "screen", "system_audio": false, "microphone": false, "camera": false, "clicks": false, "keystrokes": false])
    calls(["record", "start", "window", "--app", "Keynote", "--audio", "--mic", "--camera", "--clicks", "--keys", "--gif", "--max-duration", "60"], "start_screen_recording",
          ["target": "window", "app": "Keynote", "system_audio": true, "microphone": true, "camera": true, "clicks": true, "keystrokes": true,
           "format": "gif", "max_duration_seconds": 60])
    calls(["record", "stop", "-o", "demo.mp4"], "stop_screen_recording", ["output_path": "/Users/someone/Desktop/demo.mp4"])
    calls(["record", "stop"], "stop_screen_recording", [:])
    calls(["record", "status", "--json"], "get_recording_status", [:], json: true)
    calls(["scroll"], "scrolling_capture", ["include_image": false])
    calls(["scroll", "--app", "Safari", "--max-seconds", "20", "-o", "/tmp/long.png"], "scrolling_capture",
          ["app": "Safari", "max_seconds": 20, "output_path": "/tmp/long.png", "include_image": false])
    calls(["pin", "a.png"], "pin_image", ["file_path": "/Users/someone/Desktop/a.png"])
    calls(["pin", "--clipboard"], "pin_image", ["clipboard": true])
    calls(["pin", "--capture", "8A1F0C2E-4B4C-4C47-9F55-0B4E3E0D3C11"], "pin_image", ["capture_id": "8A1F0C2E-4B4C-4C47-9F55-0B4E3E0D3C11"])
    calls(["edit", "/tmp/a.png"], "open_in_editor", ["file_path": "/tmp/a.png"])
    calls(["edit", "--capture", "8A1F0C2E-4B4C-4C47-9F55-0B4E3E0D3C11"], "open_in_editor", ["capture_id": "8A1F0C2E-4B4C-4C47-9F55-0B4E3E0D3C11"])
    calls(["copy", "8A1F0C2E-4B4C-4C47-9F55-0B4E3E0D3C11"], "copy_to_clipboard", ["capture_id": "8A1F0C2E-4B4C-4C47-9F55-0B4E3E0D3C11"])
    calls(["history"], "list_recent_captures", [:])
    calls(["history", "-n", "5", "--query", "invoice", "--json"], "list_recent_captures", ["limit": 5, "query": "invoice"], json: true)
    calls(["displays", "--json"], "list_displays", [:], json: true)
    calls(["windows", "--app", "Finder"], "list_windows", ["app": "Finder"])
    calls(["open"], "open_window", ["page": "home"])
    calls(["open", "settings"], "open_window", ["page": "settings"])

    // Usage errors, answered without the app.
    usage(["frobnicate"], "no command \"frobnicate\"")
    usage(["capture"], "screen, window, region, area or phone")
    usage(["capture", "moon"], "screen, window or region")
    usage(["capture", "window"], "--app NAME")
    usage(["capture", "region"], "--rect")
    usage(["capture", "region", "--rect", "1,2,3"], "four numbers")
    usage(["capture", "screen", "--app", "Safari"], "--app doesn't apply to screen")
    usage(["capture", "screen", "--shadow"], "only to window")
    usage(["capture", "window", "--app", "A", "--shadow", "--no-shadow"], "not both")
    usage(["capture", "screen", "--no-history"], "-o FILE or --clipboard")
    usage(["capture", "screen", "--delay"], "--delay needs a value")
    usage(["capture", "screen", "--delay", "soon"], "whole number")
    usage(["capture", "screen", "--format", "gif"], "png or jpg")
    usage(["capture", "screen", "--bogus"], "Unknown option --bogus")
    usage(["capture", "screen", "--cursor=yes"], "doesn't take a value")
    usage(["capture", "screen", "extra"], "Unexpected argument")
    usage(["capture", "area", "--cursor"], "Unknown option")
    usage(["ocr"], "a file or --capture ID")
    usage(["ocr", "a.png", "--capture", "X"], "not both")
    usage(["ocr", "--app", "Safari"], "needs a target")
    usage(["record"], "start, stop, status, edit or export")
    usage(["record", "pause"], "record pause")
    usage(["pin"], "FILE, --capture ID and --clipboard")
    usage(["pin", "a.png", "--clipboard"], "FILE, --capture ID and --clipboard")
    usage(["edit"], "a file or --capture ID")
    usage(["open", "trash"], "no page \"trash\"")
    usage(["history", "--limit", "many"], "whole number")
    usage(["help", "nothing"], "no command \"nothing\"")
    check(local([])?.status == 0 && local([])?.stdout.contains("Usage: neatshot") == true, "neatshot alone shows the overview")

    // Help for every command, and the overview.
    let overview = local(["help"])
    check(overview?.status == 0 && overview?.stdout.contains("Usage: neatshot <command>") == true && overview?.stdout.contains("Exit status") == true,
          "neatshot help lists the commands and exit codes")
    check(local(["--help"])?.stdout == overview?.stdout, "--help is the overview too")
    for command in NeatShotCLI.commands {
        check(overview?.stdout.contains("  \(command)") == true, "the overview lists \(command)")
        let help = local([command, "--help"])
        check(help?.status == 0 && help?.stdout.hasPrefix("Usage: neatshot \(command)") == true && help?.stderr == "", "neatshot \(command) --help shows its usage")
        check(local(["help", command])?.stdout == help?.stdout, "neatshot help \(command) is the same")
    }
    check(local(["capture", "screen", "--help"])?.stdout == local(["capture", "--help"])?.stdout && local(["record", "start", "-h"])?.status == 0,
          "--help works after a subcommand too")
    let version = local(["version"])
    check(version?.status == 0 && version?.stdout.hasPrefix("NeatShot ") == true, "neatshot version prints the version (\(version?.stdout ?? ""))")
    check(((try? MCPJSON.parse(Data((local(["version", "--json"])?.stdout ?? "").utf8))) as? [String: Any])?["version"] is String, "neatshot version --json")

    // Output, and exit codes from the app's answers.
    func render(_ result: MCPToolResult, _ arguments: [String]) -> NeatShotCLI.Rendered {
        NeatShotCLI.render(result, for: invocation(arguments)!)
    }
    for (kind, status) in [(MCPErrorKind.usage, 2), (.permission, 3), (.disabled, 4), (.unreachable, 5), (.cancelled, 1), (.failed, 1)] as [(MCPErrorKind, Int32)] {
        let rendered = render(.error("It went wrong.", kind: kind), ["displays"])
        check(rendered == NeatShotCLI.Rendered(stdout: "", stderr: "neatshot: It went wrong.\n", status: status), "a \(kind.rawValue) error exits with \(status), on stderr")
    }
    check(render(MCPToolResult(json: try? MCPJSON.parse(MCPJSON.data(MCPToolResult.error("x", kind: .permission).relayJSON))), ["displays"]).status == 3,
          "the error's kind survives the socket")
    check(render(MCPToolResult(json: nil), ["displays"]).status == 5, "an unreadable answer counts as NeatShot not reachable")
    let captured = MCPToolResult.json(["kind": "fullscreen", "path": "/history/a.png", "output_path": "/tmp/a.png", "capture_id": "ID", "note": "Clipped."])
    check(render(captured, ["capture", "screen", "-o", "/tmp/a.png"]) == NeatShotCLI.Rendered(stdout: "/tmp/a.png\n", stderr: "Clipped.\n", status: 0),
          "a capture prints the file it wrote, and notes go to stderr")
    check(render(.json(["path": "/history/a.png"]), ["capture", "screen"]).stdout == "/history/a.png\n", "without -o it prints the history file")
    check(render(.json(["copied_to_clipboard": true, "saved_to_history": false]), ["capture", "screen", "--no-history", "--clipboard"])
          == NeatShotCLI.Rendered(stdout: "", stderr: "Copied to the clipboard.\n", status: 0), "a capture only copied says so on stderr")
    let jsonOut = render(captured, ["capture", "screen", "--json"])
    let parsedOut = (try? MCPJSON.parse(Data(jsonOut.stdout.utf8))) as? [String: Any]
    check(jsonOut.status == 0 && parsedOut?["capture_id"] as? String == "ID" && parsedOut?["output_path"] as? String == "/tmp/a.png", "--json prints the details as JSON")
    check(render(.text("Hello\nWorld"), ["ocr", "screen"]).stdout == "Hello\nWorld\n", "ocr prints the text")
    check(render(.text("No text found."), ["ocr", "screen"]) == NeatShotCLI.Rendered(stdout: "", stderr: "No text found.\n", status: 0), "no text prints nothing on stdout")
    let codes = MCPToolResult.json(["count": 2, "codes": [["text": "https://a"], ["text": "WIFI:S:x;;"]]])
    check(render(codes, ["qr", "screen"]).stdout == "https://a\nWIFI:S:x;;\n", "qr prints one code per line")
    check(render(.json(["count": 0, "codes": []]), ["qr", "screen"]).stderr.contains("No QR codes"), "no codes is said on stderr")
    let displayLines = render(.json(["displays": [["id": 1, "name": "Built-in", "frame": ["x": 0.0, "y": 0.0, "width": 1440.0, "height": 900.0], "scale": 2.0, "main": true]]]),
                              ["displays"]).stdout
    check(displayLines == "1\tBuilt-in\t1440x900 at 0,0\t2x\tmain\n", "displays prints one tab-separated line each (\(displayLines))")
    let windowLines = render(.json(["windows": [["id": 7, "app": "Safari", "title": "Apple", "frame": ["x": 10.0, "y": 20.0, "width": 800.0, "height": 600.0]]]]),
                             ["windows"]).stdout
    check(windowLines == "7\tSafari\tApple\t800x600 at 10,20\n", "windows prints id, app, title and frame (\(windowLines))")
    let historyLines = render(.json(["captures": [["id": "ID", "date": "2026-10-24T10:00:00Z", "kind": "area", "title": "Shot", "path": "/h/a.png"]], "total_matching": 1]),
                              ["history"]).stdout
    check(historyLines == "ID\t2026-10-24T10:00:00Z\tarea\tShot\t/h/a.png\n", "history prints one capture per line")
    check(render(.json(["state": "recording", "elapsed_seconds": 4.25, "started_by": "user"]), ["record", "status"]).stdout == "recording\t4.2 s\tstarted by user\n"
          || render(.json(["state": "recording", "elapsed_seconds": 4.25, "started_by": "user"]), ["record", "status"]).stdout == "recording\t4.3 s\tstarted by user\n",
          "record status prints the state and time")
    check(render(.json(["recording": true]), ["record", "start"]).stdout.contains("neatshot record stop"), "record start says how to stop")
    check(render(.json(["path": "/h/video.mp4", "output_path": "/tmp/demo.mp4"]), ["record", "stop", "-o", "/tmp/demo.mp4"]).stdout == "/tmp/demo.mp4\n",
          "record stop prints the copy's path")
    check(render(.json(["pinned": true]), ["pin", "--clipboard"]).stdout == "Pinned.\n" && render(.json(["opened": "home"]), ["open"]).stdout == "",
          "pin and open print briefly")
    check(NeatShotCLI.absolutePath("~/x/../y.png", cwd: "/tmp") == NSHomeDirectory() + "/y.png" && NeatShotCLI.absolutePath("a/./b.png", cwd: "/w") == "/w/a/b.png",
          "paths are made absolute against the working folder")

    try runCommandLineProcessChecks()
}

/// Runs this executable (or a link to it) as the command line, pumping the main run loop so the app side can answer.
private func runCommandLine(_ arguments: [String], executable: URL? = nil, socket: String, cwd: URL? = nil) throws -> (status: Int32, stdout: String, stderr: String) {
    let process = Process()
    process.executableURL = executable ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    process.arguments = executable == nil ? ["--cli"] + arguments : arguments
    var environment = ProcessInfo.processInfo.environment
    environment["ENSHOT_MCP_SOCKET"] = socket
    environment["ENSHOT_MCP_SELFCHECK"] = "1"
    environment["ENSHOT_TEST_ONLY"] = nil
    process.environment = environment
    if let cwd { process.currentDirectoryURL = cwd }
    let output = Pipe(), errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    process.standardInput = FileHandle.nullDevice
    try process.run()
    mcpWait(90) { !process.isRunning }
    if process.isRunning { process.terminate(); process.waitUntilExit() }
    return (process.terminationStatus, String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
            String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
}

private func runCommandLineProcessChecks() throws {
    let missing = "/tmp/enshot-cli-missing-\(getpid()).sock"
    let version = try runCommandLine(["version"], socket: missing)
    check(version.status == 0 && version.stdout.hasPrefix("NeatShot "), "neatshot version runs without the app")
    let unreachable = try runCommandLine(["displays"], socket: missing)
    check((unreachable.status == 4 || unreachable.status == 5) && unreachable.stdout.isEmpty && unreachable.stderr.contains("neatshot: "),
          "without the app a command exits with 4 or 5 and says why (\(unreachable.status))")
    check(unreachable.stderr.contains("mcp-selfcheck nsapp=0"), "the command line never creates NSApplication")
    check(try runCommandLine(["capture", "moon"], socket: missing).status == 2, "a usage error exits with 2")

    // Run through a link named neatshot, as Install Command Line Tool makes.
    let folder = TestEnv.temporary.appendingPathComponent("cli-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let link = folder.appendingPathComponent("neatshot")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL)
    let linked = try runCommandLine(["version"], executable: link, socket: missing)
    check(linked.status == 0 && linked.stdout.hasPrefix("NeatShot "), "a link named neatshot is the command line (\(linked.stderr.prefix(200)))")
    let linkedHelp = try runCommandLine(["capture", "--help"], executable: link, socket: missing)
    check(linkedHelp.status == 0 && linkedHelp.stdout.hasPrefix("Usage: neatshot capture"), "neatshot capture --help through the link")
    check(try runCommandLine(["bogus"], executable: link, socket: missing).status == 2, "an unknown command through the link exits with 2")

    // Through the socket to a toolbox, as with the running app.
    let path = "/tmp/enshot-cli-\(getpid())-\(UInt32.random(in: 0...UInt32.max)).sock"
    defer { unlink(path) }
    let box = Toolbox("cli")
    let listener = MCPListener(path: path) { request, reply in
        DispatchQueue.main.async { box.toolbox.handle(request) { reply(MCPJSON.data($0.relayJSON)) } }
    }
    try listener.start()
    defer { listener.stop() }
    let displays = try runCommandLine(["displays", "--json"], socket: path)
    let displayList = ((try? MCPJSON.parse(Data(displays.stdout.utf8))) as? [String: Any])?["displays"] as? [[String: Any]]
    check(displays.status == 0 && displayList?.count == 2, "neatshot displays --json lists the displays through the app (\(displays.stderr.prefix(200)))")
    check(box.announced == [NeatShotCLI.clientName], "the app is told the command line is using it")
    let human = try runCommandLine(["displays"], socket: path)
    check(human.status == 0 && human.stdout.split(separator: "\n").count == 2 && human.stdout.contains("Built-in Display"), "neatshot displays prints a line each")
    let shot = try runCommandLine(["capture", "screen", "-o", "shot.png", "--no-history"], socket: path, cwd: folder)
    let written = folder.appendingPathComponent("shot.png").path
    let printed = URL(fileURLWithPath: shot.stdout.trimmingCharacters(in: .newlines)).resolvingSymlinksInPath().path
    check(shot.status == 0 && shot.stdout.hasSuffix("\n") && printed == URL(fileURLWithPath: written).resolvingSymlinksInPath().path && NSBitmapImageRep(data: (try? Data(contentsOf: URL(fileURLWithPath: written))) ?? Data())?.pixelsWide == 2880,
          "neatshot capture screen -o writes the file relative to the working folder and prints its path (\(shot.stderr.prefix(200)))")
    let textFile = folder.appendingPathComponent("invoice.png")
    try ImageEncoder.data(from: textImage("Invoice 4711 paid"), format: .png).write(to: textFile)
    let ocr = try runCommandLine(["ocr", "invoice.png"], socket: path, cwd: folder)
    check(ocr.status == 0 && ocr.stdout.contains("4711"), "neatshot ocr FILE prints the file's text (\(ocr.stdout.prefix(80)) \(ocr.stderr.prefix(200)))")
    let ocrJSON = try runCommandLine(["ocr", "invoice.png", "--json"], socket: path, cwd: folder)
    check(ocrJSON.status == 0 && (((try? MCPJSON.parse(Data(ocrJSON.stdout.utf8))) as? [String: Any])?["blocks"] as? [Any])?.isEmpty == false, "neatshot ocr --json prints blocks")
    let missingFile = try runCommandLine(["ocr", "nothing.png"], socket: path, cwd: folder)
    check(missingFile.status == 2 && missingFile.stderr.contains("There's no file"), "a missing file exits with 2")
    box.screen.hasScreenRecordingPermission = false
    let denied = try runCommandLine(["capture", "screen"], socket: path)
    check(denied.status == 3 && denied.stderr.contains("Screen Recording"), "a missing permission exits with 3")
    box.screen.hasScreenRecordingPermission = true
    check(try runCommandLine(["record", "status"], socket: path).status == 4, "recording while its switch is off exits with 4")
    box.settings.allowMCP = false
    check(try runCommandLine(["displays"], socket: path).status == 4, "with the switch turned off, a command exits with 4")
}

// MARK: - Socket

private func runMCPSocketChecks() throws {
    // Socket addresses hold 104 bytes, more than the temporary folder's path allows.
    let path = "/tmp/enshot-mcp-\(getpid())-\(UInt32.random(in: 0...UInt32.max)).sock"
    defer { unlink(path) }
    check(MCPSocket.address(String(repeating: "a", count: 200)) == nil, "a socket path that doesn't fit is refused")
    let box = Toolbox("socket")
    let listener = MCPListener(path: path) { request, reply in
        DispatchQueue.main.async { box.toolbox.handle(request) { reply(MCPJSON.data($0.relayJSON)) } }
    }
    try listener.start()
    var mode = stat()
    check(lstat(path, &mode) == 0 && mode.st_mode & S_IFMT == S_IFSOCK && mode.st_mode & 0o777 == 0o600, "the socket is only for this user (0600)")

    let relay = MCPRelay(socketPath: path)
    relay.isEnabled = { true }
    var launches = 0
    relay.launchApp = { launches += 1 }
    relay.launchTimeout = 0.5
    func relayed(_ name: String, _ arguments: [String: Any] = [:]) -> MCPToolResult {
        var result: MCPToolResult?
        relay.call(name, arguments, "Claude Code") { result = $0 }
        mcpWait(20) { result != nil }
        return result ?? .error("no answer")
    }
    let displays = relayed("list_displays")
    check(!displays.isError && (jsonText(displays)["displays"] as? [Any])?.count == 2 && launches == 0, "a call goes through the socket to the app and back")
    check(box.announced == ["Claude Code"], "the app learns the assistant's name through the socket")
    let shot = relayed("capture_screenshot", ["target": "screen", "max_dimension": 640])
    check(image(of: shot)?.width == 640 && jsonText(shot)["capture_id"] != nil && !box.screen.calledOffMain, "an image comes back through the socket, and the tools ran on the main thread")
    check(relayed("capture_screenshot", ["target": 5]).text.contains("must be a string"), "the helper rejects bad arguments itself")

    // A raw client: several requests on one connection, an oversize request, and garbage.
    let fd = MCPSocket.connect(to: path)!
    MCPSocket.setReceiveTimeout(fd, seconds: 20)
    let reader = MCPLineReader(fd: fd, maxBytes: 64 * 1024 * 1024)
    // The tools run on the main thread, so the client reads on another one.
    func onClientThread<T>(_ body: @escaping () -> T) -> T {
        var value: T?
        DispatchQueue.global().async { let result = body(); DispatchQueue.main.async { value = result } }
        mcpWait(30) { value != nil }
        return value!
    }
    func roundTrip(_ line: Data) -> MCPToolResult? {
        onClientThread { () -> MCPToolResult? in
            MCPSocket.writeAll(fd, line + Data([0x0A]))
            guard case .message(let response)? = reader.next() else { return nil }
            return MCPToolResult(json: try? MCPJSON.parse(response))
        }
    }
    check(roundTrip(MCPJSON.data(["tool": "list_windows", "arguments": [:], "client": "Raw"]))?.isError == false
          && roundTrip(MCPJSON.data(["tool": "list_displays", "client": "Raw"]))?.isError == false, "one connection serves several requests")
    check(roundTrip(Data("nonsense".utf8))?.isError == true, "an unreadable request is answered with an error")
    check(roundTrip(Data(repeating: 0x20, count: MCPListener.maxRequestBytes + 10))?.text.contains("too large") == true, "an oversize request is refused")
    check(onClientThread { reader.next() == nil }, "and its connection is closed")
    close(fd)

    // Turned off: nothing listens, and the helper explains the switch or that NeatShot didn't answer.
    listener.stop()
    check(lstat(path, &mode) != 0 && !listener.isListening, "stopping removes the socket")
    check(MCPSocket.connect(to: path) == nil, "nothing listens once stopped")
    relay.isEnabled = { false }
    check(relayed("list_displays").text == MCPMessages.disabled && launches == 0, "with the switch off the helper doesn't open NeatShot and says how to allow it")
    relay.isEnabled = { true }
    check(relayed("list_displays").text == MCPMessages.notRunning && launches == 1, "with the switch on the helper opens NeatShot and waits for it")
    try listener.start()
    check(MCPSocket.connect(to: path).map { close($0); return true } == true, "the listener starts again after being stopped")
    listener.stop()
}

// MARK: - The --mcp process

private func runMCPHelperProcessChecks() throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    process.arguments = ["--mcp"]
    var environment = ProcessInfo.processInfo.environment
    environment["ENSHOT_MCP_SOCKET"] = "/tmp/enshot-mcp-missing-\(getpid()).sock"
    environment["ENSHOT_MCP_SELFCHECK"] = "1"
    process.environment = environment
    let input = Pipe(), output = Pipe(), errors = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let lines = [
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"probe\",\"version\":\"1\"}}}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}",
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}",
        "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"list_displays\",\"arguments\":{}}}",
        "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"capture_screenshot\",\"arguments\":{\"target\":\"moon\"}}}",
        "not json"
    ]
    input.fileHandleForWriting.write(Data(lines.joined(separator: "\n").utf8 + [0x0A]))
    try input.fileHandleForWriting.close()
    let started = Date()
    while process.isRunning, Date().timeIntervalSince(started) < 30 { Thread.sleep(forTimeInterval: 0.05) }
    if process.isRunning { process.terminate() }
    let responses = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
        .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    let stderr = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    check(process.terminationStatus == 0, "the --mcp helper exits cleanly when stdin closes")
    func response(_ id: Int) -> [String: Any]? { responses.first { $0["id"] as? Int == id } }
    check(responses.count == 5, "the helper answers every request and no notification (\(responses.count))")
    check((response(1)?["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-06-18", "the helper process negotiates the protocol")
    check(((response(2)?["result"] as? [String: Any])?["tools"] as? [Any])?.count == MCPTools.definitions.count, "the helper lists the tools without the app")
    let call = response(3)?["result"] as? [String: Any]
    let callText = ((call?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    check(call?["isError"] as? Bool == true && (callText == MCPMessages.disabled || callText == MCPMessages.notRunning),
          "without the app the helper answers a call with what to do")
    check((((response(4)?["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("\"target\"") == true,
          "the helper validates arguments itself")
    check(responses.contains { errorCode($0) == MCPErrorCode.parseError }, "the helper reports a parse error")
    check(stderr.contains("mcp-selfcheck nsapp=0"), "the --mcp helper never created NSApplication (\(stderr.trimmingCharacters(in: .whitespacesAndNewlines)))")
}

// MARK: - Settings

private func runMCPSettingsChecks() throws {
    let defaults = AppSettings(defaults: UserDefaults(suiteName: "ENShotMCPDefaults-" + UUID().uuidString)!)
    check(!defaults.allowMCP && !defaults.allowMCPRecording && defaults.mcpKnownClients.isEmpty, "AI assistants and their recording are off by default")

    let configuration = MCPService.configuration(command: "/Applications/NeatShot.app/Contents/MacOS/NeatShot")
    check(configuration == "{\"mcpServers\":{\"neatshot\":{\"command\":\"/Applications/NeatShot.app/Contents/MacOS/NeatShot\",\"args\":[\"--mcp\"]}}}",
          "the copied configuration runs the app's executable with --mcp")
    let quoted = MCPService.configuration(command: "/Users/a \"b\"/NeatShot.app/Contents/MacOS/NeatShot")
    let parsed = (try? JSONSerialization.jsonObject(with: Data(quoted.utf8))) as? [String: Any]
    check((((parsed?["mcpServers"] as? [String: Any])?["neatshot"] as? [String: Any])?["command"] as? String)?.contains("\"b\"") == true,
          "a path with quotes still makes valid JSON")

    let settings = mcpSettings(allow: false)
    let controller = SettingsWindowController(settings: settings, hotKeys: HotKeyManager(settings: settings), store: TestEnv.store("mcp-settings"))
    controller.select(.automation)
    let content = controller.window!.contentView!
    let allow = content.descendant("settings.mcp", as: NSSwitch.self)
    let record = content.descendant("settings.mcp.recording", as: NSSwitch.self)
    check(allow?.state == .off && record?.isEnabled == false && content.descendant("settings.mcp.copy", as: NSView.self) != nil,
          "Settings › Automation has the assistant switches, off, and the configuration button")
    allow?.state = .on
    allow.map { _ = $0.sendAction($0.action, to: $0.target) }
    check(settings.allowMCP && record?.isEnabled == true, "turning assistants on allows the recording switch")
    try snapshot(controller, name: "settings-automation-mcp")
    controller.window?.close()
}

// MARK: - Phones

private func runMCPPhoneChecks() throws {
    // Arguments.
    func parse(_ name: String, _ arguments: [String: Any], channel: MCPChannel = .mcp) -> MCPToolCall? { try? MCPTools.parse(name: name, arguments: arguments, channel: channel) }
    check(parse("list_phones", [:]) == .listPhones && parse("list_phones", ["x": 1]) == nil, "list_phones takes no arguments")
    if case .capturePhoneScreenshot(let device, let output, let frame, let save, let copy)? = parse("capture_phone_screenshot", ["device": " Pixel ", "device_frame": false, "copy_to_clipboard": true]) {
        check(device == "Pixel" && frame == false && save && copy && output.includeImage, "capture_phone_screenshot reads device, frame, history and clipboard")
    } else { check(false, "capture_phone_screenshot parses") }
    check(parse("capture_phone_screenshot", ["output_path": "/tmp/x.png"]) == nil && parse("capture_phone_screenshot", ["output_path": "/tmp/x.png"], channel: .cli) != nil,
          "only the command line writes a phone screenshot to a file")
    check(parse("capture_phone_screenshot", ["target": "screen"]) == nil, "a phone screenshot takes no screen target")
    check(parse("capture_phone_screenshot", [:])?.capturesScreen == false, "phone screenshots don't need Screen Recording permission")

    // The command line.
    func invocation(_ arguments: [String]) -> NeatShotCLI.Invocation? {
        guard case .call(let invocation) = NeatShotCLI.parse(arguments, cwd: "/Users/someone") else { return nil }
        return invocation
    }
    check(invocation(["phones"])?.tool == "list_phones" && invocation(["phones", "--json"])?.json == true, "neatshot phones lists phones")
    let capture = invocation(["capture", "phone", "--device", "iPhone", "--no-frame", "-o", "shot.jpg", "--no-history"])
    check(capture?.tool == "capture_phone_screenshot" && capture?.arguments["device"] as? String == "iPhone" && capture?.arguments["device_frame"] as? Bool == false
          && capture?.arguments["output_path"] as? String == "/Users/someone/shot.jpg" && capture?.arguments["format"] as? String == "jpeg"
          && capture?.arguments["save_to_history"] as? Bool == false, "neatshot capture phone passes the device, frame and output")
    if case .local(_, let stderr, let status) = NeatShotCLI.parse(["capture", "phone", "--frame", "--no-frame"]) {
        check(status == 2 && stderr.contains("not both"), "--frame and --no-frame together is a usage error")
    } else { check(false, "--frame with --no-frame is rejected") }
    let rendered = NeatShotCLI.render(.json(["phones": [["id": "fake-iphone", "name": "iPhone", "kind": "iphone", "connection": "usb", "pixel_width": 1206,
                                                         "pixel_height": 2622, "ready": true]]]), for: invocation(["phones"])!)
    check(rendered.stdout == "fake-iphone\tiPhone\tiphone\tusb\t1206x2622\n", "neatshot phones prints one phone per line (\(rendered.stdout))")
    check(NeatShotCLI.render(.json(["phones": []]), for: invocation(["phones"])!).stderr.contains("No phones"), "no phones says so")

    // The tools, against a fake phone.
    let box = Toolbox("phones")
    let phone = FakePhoneSource()
    var made = 0
    box.toolbox.livePhone = { nil }
    box.toolbox.makePhoneSource = { made += 1; return phone }
    box.toolbox.phoneDiscoveryTime = 0.3
    let none = box.call("list_phones")
    check(!none.isError && (jsonText(none)["phones"] as? [Any])?.isEmpty == true, "with no phone connected, list_phones is empty")
    let missing = box.call("capture_phone_screenshot")
    check(missing.isError && missing.text.contains("No phone is connected"), "a phone screenshot without a phone explains how to connect one")
    phone.plug()
    let listed = jsonText(box.call("list_phones"))["phones"] as? [[String: Any]] ?? []
    check(listed.count == 1 && listed.first?["id"] as? String == "fake-iphone" && listed.first?["kind"] as? String == "iphone", "list_phones lists the phone")
    box.settings.phoneDeviceFrame = true
    let shot = box.call("capture_phone_screenshot")
    let info = jsonText(shot)
    check(!shot.isError && info["saved_to_history"] as? Bool == true && info["device_frame"] as? Bool == true, "a phone screenshot is saved to history, framed")
    let bezel = Int(PhoneBezel.width(CGSize(width: 1206, height: 2622)))
    check(info["pixel_width"] as? Int == 1206 + bezel * 2 && info["pixel_height"] as? Int == 2622 + bezel * 2, "the framed phone screenshot is full resolution")
    check(image(of: shot).map { max($0.width, $0.height) <= MCPTools.defaultMaxDimension } == true, "the returned image is scaled to max_dimension")
    check(phone.started == nil, "a phone opened for the call is closed after it")
    if let id = (info["capture_id"] as? String).flatMap(UUID.init), let entry = box.store.entry(id) {
        check(entry.pixelWidth == 1206 + bezel * 2 && entry.sourceApp == "iPhone", "history keeps the full-size phone screenshot")
    } else { check(false, "the phone screenshot is in history") }
    let plain = box.call("capture_phone_screenshot", ["device": "iphone", "device_frame": false, "save_to_history": false, "copy_to_clipboard": true])
    check(jsonText(plain)["pixel_width"] as? Int == 1206 && jsonText(plain)["copied_to_clipboard"] as? Bool == true && box.copied.count == 1,
          "without the frame, the phone's own pixels go to the clipboard")
    let wrong = box.call("capture_phone_screenshot", ["device": "Pixel"])
    check(wrong.isError && wrong.errorKind == .usage && wrong.text.contains("iPhone"), "an unknown device names the connected phones")
    phone.startResult = .permissionDenied
    let denied = box.call("capture_phone_screenshot")
    check(denied.isError && denied.errorKind == .permission && denied.text.contains("Camera"), "without Camera access, the answer says how to allow it")
    phone.startResult = nil

    // With the Phone window showing it, its session is used and left running.
    phone.start(FakePhoneSource.iPhone) { _ in }
    box.toolbox.livePhone = { (phone, FakePhoneSource.iPhone) }
    let before = made, starts = phone.startCount
    let live = box.call("capture_phone_screenshot", ["save_to_history": false])
    check(!live.isError && made == before && phone.startCount == starts && phone.started != nil, "the Phone window's phone is captured without opening it again")
    check(MCPToolbox.matchPhone(nil, in: [PhoneDevice(id: "a", name: "A", kind: .android, isReady: false), PhoneDevice(id: "b", name: "B", kind: .iPhone)])
          .map(\.id) == .success("b"), "without a device, the first phone that's ready is used")
}
