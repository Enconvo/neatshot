import Foundation
import CoreGraphics

/// The Model Context Protocol (stdio transport, JSON-RPC 2.0, one message per line), written out by hand.
/// `NeatShot --mcp` speaks it to an AI assistant and relays tool calls to the running app (`MCPHelper`); the app
/// runs them (`MCPToolbox`). Nothing here touches AppKit or the screen, so the helper process never does.
enum MCPJSON {
    static func data(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys])) ?? Data("{}".utf8)
    }

    static func string(_ object: Any) -> String { String(decoding: data(object), as: UTF8.self) }

    static func parse(_ data: Data) throws -> Any {
        try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    /// JSON booleans arrive as NSNumber too; they are neither integers nor numbers here.
    static func isBool(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func number(_ value: Any) -> Double? {
        guard let number = value as? NSNumber, !isBool(value) else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }
}

/// JSON-RPC error codes.
enum MCPErrorCode {
    static let parseError = -32700
    static let invalidRequest = -32600
    static let methodNotFound = -32601
    static let invalidParams = -32602
    static let internalError = -32603
}

/// What a tool call returns: content blocks for the model, and whether the call failed. Failures the model can act on
/// (a bad argument, the feature turned off, no permission) are results with `isError`, not JSON-RPC errors, so the
/// model reads why.
struct MCPToolResult {
    var content: [[String: Any]]
    var isError = false
    /// Why a call failed, for the command line's exit status. Not part of what MCP clients see.
    var errorKind: MCPErrorKind?

    static func text(_ text: String) -> MCPToolResult { MCPToolResult(content: [["type": "text", "text": text]]) }
    static func error(_ message: String, kind: MCPErrorKind = .failed) -> MCPToolResult {
        MCPToolResult(content: [["type": "text", "text": message]], isError: true, errorKind: kind)
    }
    /// Pretty JSON text, which models read reliably.
    static func json(_ object: Any) -> MCPToolResult {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys, .prettyPrinted])) ?? Data()
        return .text(String(decoding: data, as: UTF8.self))
    }

    /// The MCP tools/call result.
    var json: [String: Any] { ["content": content, "isError": isError] }
    /// What the app sends the helper and the command line: the MCP result and why it failed.
    var relayJSON: [String: Any] {
        var json = self.json
        if let errorKind { json["errorKind"] = errorKind.rawValue }
        return json
    }

    init(content: [[String: Any]], isError: Bool = false, errorKind: MCPErrorKind? = nil) {
        self.content = content; self.isError = isError; self.errorKind = isError ? errorKind ?? .failed : nil
    }

    /// A result relayed from the app; anything malformed is a failed call.
    init(json object: Any?) {
        guard let object = object as? [String: Any], let content = object["content"] as? [[String: Any]] else {
            self = .error("NeatShot sent a response that couldn't be read. Try again.", kind: .unreachable)
            return
        }
        self.content = content
        isError = object["isError"] as? Bool ?? false
        errorKind = isError ? (object["errorKind"] as? String).flatMap(MCPErrorKind.init) ?? .failed : nil
    }

    var text: String { content.compactMap { $0["text"] as? String }.joined(separator: "\n") }
}

/// Why a call failed. The command line exits with `exitStatus`.
enum MCPErrorKind: String {
    case usage, permission, disabled, unreachable, cancelled, failed

    var exitStatus: Int32 {
        switch self {
        case .usage: return 2
        case .permission: return 3
        case .disabled: return 4
        case .unreachable: return 5
        case .cancelled, .failed: return 1
        }
    }
}

/// Messages the model reads when a call can't run. English: they are instructions for the assistant, which tells the user.
enum MCPMessages {
    static let disabled = "NeatShot isn't allowing AI assistants or the command line right now. Ask the user to open NeatShot Settings › Automation and turn on \"Allow AI assistants and the command line\", then try again."
    static let recordingDisabled = "Screen recording from AI assistants is off. Ask the user to open NeatShot Settings › Automation and turn on \"Allow screen recording from AI assistants\", then try again."
    static let noPermission = "NeatShot doesn't have Screen Recording permission, so it can't capture the screen. Ask the user to open System Settings › Privacy & Security › Screen & System Audio Recording and turn on NeatShot (NeatShot itself, not this assistant app), then quit and reopen NeatShot."
    static let notRunning = "NeatShot didn't respond. Make sure NeatShot is installed and open, and that \"Allow AI assistants and the command line\" is on in NeatShot Settings › Automation."
    static let noEventControl = "Automatic scrolling needs NeatShot to be allowed under System Settings › Privacy & Security › Accessibility (\"Device Control and Data Access\" on macOS 27). Ask the user to turn on NeatShot there, then try again."
    static let lostConnection = "The connection to NeatShot was lost before it answered. Try again."
}

// MARK: - Line framing

/// Reads newline-delimited messages from a file descriptor. A message longer than `maxBytes` is reported once as
/// `.oversize` and skipped up to its newline, without being held in memory.
final class MCPLineReader {
    enum Line: Equatable { case message(Data), oversize }

    private let fd: Int32
    private let maxBytes: Int
    private var buffer = Data()
    private var discarding = false
    private var reachedEnd = false

    init(fd: Int32, maxBytes: Int) { self.fd = fd; self.maxBytes = maxBytes }

    /// The next message, or nil at the end of input (or a read error, such as a receive timeout).
    func next() -> Line? {
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                if discarding { discarding = false; continue }
                if line.count > maxBytes { return .oversize }
                return .message(Data(line))
            }
            if buffer.count > maxBytes {
                buffer.removeAll(keepingCapacity: true)
                if !discarding { discarding = true; return .oversize }
            }
            if reachedEnd {
                // A last message without a newline still counts.
                guard !buffer.isEmpty, !discarding else { return nil }
                let line = buffer
                buffer.removeAll()
                return .message(line)
            }
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            let count = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            if count <= 0 { reachedEnd = true; continue }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }
}

enum MCPSocket {
    /// Where the app listens: in the user's own Application Support folder, which keeps NeatShot's internal name.
    static var defaultPath: String {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["ENSHOT_MCP_SOCKET"], !path.isEmpty { return path }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ENShot/mcp.sock").path
    }

    /// nil when the path doesn't fit a socket address (104 bytes).
    static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
        }
        return address
    }

    static func makeSocket() -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd >= 0 {
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        return fd
    }

    /// A connected socket, or nil when nothing listens there.
    static func connect(to path: String) -> Int32? {
        guard var address = address(path) else { return nil }
        let fd = makeSocket()
        guard fd >= 0 else { return nil }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else { close(fd); return nil }
        return fd
    }

    static func setReceiveTimeout(_ fd: Int32, seconds: TimeInterval) {
        var value = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    }

    @discardableResult
    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard var pointer = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                let written = write(fd, pointer, left)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return false }
                pointer += written
                left -= written
            }
            return true
        }
    }

    /// Whether the process at the other end runs as this user.
    static func peerIsCurrentUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == getuid()
    }
}

// MARK: - Session

/// One MCP conversation: the lifecycle (initialize, version negotiation, initialized, ping) and tools/list here, and
/// tools/call handed to `callTool`, which may answer later on any thread. `send` gets each response line and must be
/// thread-safe.
final class MCPSession {
    static let latestVersion = "2025-06-18"
    static let supportedVersions: Set<String> = ["2025-06-18", "2025-03-26", "2024-11-05"]
    /// Requests are small; a longer line is rejected rather than parsed.
    static let maxMessageBytes = 4 * 1024 * 1024

    typealias ToolHandler = (_ name: String, _ arguments: [String: Any], _ client: String, _ completion: @escaping (MCPToolResult) -> Void) -> Void

    let serverVersion: String
    private let send: (Data) -> Void
    private let callTool: ToolHandler
    private let lock = NSLock()
    private let pending = DispatchGroup()
    private(set) var negotiatedVersion: String?
    private(set) var clientName = "AI assistant"
    private(set) var clientReady = false

    init(serverVersion: String, send: @escaping (Data) -> Void, callTool: @escaping ToolHandler) {
        self.serverVersion = serverVersion
        self.send = send
        self.callTool = callTool
    }

    /// Waits for tool calls still running (end of input).
    func waitForPendingCalls(timeout: TimeInterval) {
        _ = pending.wait(timeout: .now() + timeout)
    }

    func receiveOversize() {
        reply(error: MCPErrorCode.invalidRequest, "Message too large (the limit is \(Self.maxMessageBytes) bytes)", id: NSNull())
    }

    func receive(_ line: Data) {
        guard line.contains(where: { !($0 == 0x20 || $0 == 0x09 || $0 == 0x0D) }) else { return }
        guard let message = try? MCPJSON.parse(line) else {
            reply(error: MCPErrorCode.parseError, "Parse error: not valid JSON", id: NSNull())
            return
        }
        if message is [Any] {
            reply(error: MCPErrorCode.invalidRequest, "Batches aren't supported; send one message per line", id: NSNull())
            return
        }
        guard let object = message as? [String: Any], object["jsonrpc"] as? String == "2.0" else {
            reply(error: MCPErrorCode.invalidRequest, "Invalid request: expected a JSON-RPC 2.0 object", id: NSNull())
            return
        }
        guard let method = object["method"] as? String else {
            // A response to a request of ours; this server sends none, so there's nothing to match it with.
            if object["result"] != nil || object["error"] != nil { return }
            reply(error: MCPErrorCode.invalidRequest, "Invalid request: missing method", id: validID(object["id"]) ?? NSNull())
            return
        }
        guard let rawID = object["id"] else {
            if method == "notifications/initialized" { lock.withLock { clientReady = true } }
            return
        }
        guard let id = validID(rawID) else {
            reply(error: MCPErrorCode.invalidRequest, "Invalid request: id must be a string or an integer", id: NSNull())
            return
        }
        let params: [String: Any]
        switch object["params"] {
        case nil: params = [:]
        case let value as [String: Any]: params = value
        default:
            reply(error: MCPErrorCode.invalidParams, "Invalid params: expected an object", id: id)
            return
        }
        handle(method, params: params, id: id)
    }

    private func validID(_ value: Any?) -> Any? {
        if let string = value as? String { return string }
        if let value, let number = MCPJSON.number(value), number == number.rounded() { return value }
        return nil
    }

    private func handle(_ method: String, params: [String: Any], id: Any) {
        switch method {
        case "initialize":
            guard let requested = params["protocolVersion"] as? String else {
                reply(error: MCPErrorCode.invalidParams, "Invalid params: protocolVersion is required", id: id)
                return
            }
            // A version we know is answered as is; any other (a newer one) gets ours, and the client decides.
            let version = Self.supportedVersions.contains(requested) ? requested : Self.latestVersion
            let name = ((params["clientInfo"] as? [String: Any])?["name"] as? String).map(Self.sanitizedClientName) ?? ""
            lock.withLock {
                negotiatedVersion = version
                if !name.isEmpty { clientName = name }
            }
            reply(result: [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "neatshot", "title": "NeatShot", "version": serverVersion],
                "instructions": MCPTools.instructions
            ], id: id)
        case "ping":
            reply(result: [:], id: id)
        case _ where lock.withLock({ negotiatedVersion == nil }):
            reply(error: MCPErrorCode.invalidRequest, "Send initialize before \(method)", id: id)
        case "tools/list":
            reply(result: ["tools": MCPTools.definitions], id: id)
        case "tools/call":
            guard let name = params["name"] as? String else {
                reply(error: MCPErrorCode.invalidParams, "Invalid params: name is required", id: id)
                return
            }
            guard MCPTools.names.contains(name) else {
                reply(error: MCPErrorCode.invalidParams, "Unknown tool: \(name). Call tools/list for the available tools.", id: id)
                return
            }
            let arguments: [String: Any]
            switch params["arguments"] {
            case nil, is NSNull: arguments = [:]
            case let value as [String: Any]: arguments = value
            default:
                reply(error: MCPErrorCode.invalidParams, "Invalid params: arguments must be an object", id: id)
                return
            }
            let client = lock.withLock { clientName }
            pending.enter()
            callTool(name, arguments, client) { [self] result in
                reply(result: result.json, id: id)
                pending.leave()
            }
        default:
            reply(error: MCPErrorCode.methodNotFound, "Method not found: \(method)", id: id)
        }
    }

    /// Shown to the user in a notice: one line, no control or direction-changing characters, at most 60 characters.
    static func sanitizedClientName(_ name: String) -> String {
        let scalars = name.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: return false
            default: return true
            }
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.count > 60 ? String(cleaned.prefix(60)) : cleaned
    }

    private func reply(result: [String: Any], id: Any) {
        send(MCPJSON.data(["jsonrpc": "2.0", "id": id, "result": result]))
    }

    private func reply(error code: Int, _ message: String, id: Any) {
        send(MCPJSON.data(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]))
    }
}

// MARK: - Tools

/// Where a capture comes from. Frames and regions are in global points with the origin at the top-left corner of
/// the main display and y going down (the coordinates `list_displays` and `list_windows` report).
enum MCPTarget: Equatable {
    case screen(displayID: UInt32?)
    case window(id: UInt32?, app: String?, title: String?)
    case region(CGRect)
    /// The area the user selected last in the capture overlay, as Capture Previous Area captures it.
    case previousArea
}

enum MCPImageFormat: String { case png, jpeg }

struct MCPImageOptions: Equatable {
    var format: MCPImageFormat = .png
    var maxDimension = MCPTools.defaultMaxDimension
}

/// What OCR, QR reading, pinning and the editor read: something on screen now, a capture in history, or an image file.
enum MCPImageSource: Equatable {
    case target(MCPTarget)
    case capture(UUID)
    case file(String)
}

/// Who sent a call. The command line may also write files (`output_path`) and leave the image out of the answer;
/// assistants get neither, and don't see the command-line-only tools.
enum MCPChannel: String { case mcp, cli }

/// How a call that produces an image answers: the image for the model (unless `includeImage` is off), and a copy
/// written to `outputPath` (command line only).
struct MCPOutput: Equatable {
    var image = MCPImageOptions()
    var includeImage = true
    var outputPath: String?
}

/// What a screen recording should show and hear; nil follows the user's settings.
struct MCPRecordingOptions: Equatable {
    var microphone: Bool?
    var systemAudio: Bool?
    var camera: Bool?
    var clicks: Bool?
    var keystrokes: Bool?
    var gif = false
    var maxDuration = 300
}

struct MCPVideoExportOptions: Equatable {
    var format = "mp4"
    var resolution = "original"
    var fps: Int?
    var codec = "h264"
    var quality = "standard"
    var outputPath: String?
}

/// A validated call: the command layer the MCP helper and the command line share. The app runs it (`MCPToolbox`).
enum MCPToolCall: Equatable {
    case listDisplays
    case listWindows(app: String?)
    case captureScreenshot(MCPTarget, output: MCPOutput, includeCursor: Bool, shadow: Bool, delay: Int, saveToHistory: Bool, copyToClipboard: Bool)
    case captureAreaInteractive(output: MCPOutput, timeout: Int, delay: Int, copyToClipboard: Bool)
    case scrollingCapture(window: MCPTarget?, output: MCPOutput, maxSeconds: Int)
    case recognizeText(MCPImageSource, includeBoxes: Bool)
    case readQRCodes(MCPImageSource)
    case listRecentCaptures(limit: Int, query: String?)
    case getCapture(UUID, output: MCPOutput)
    case pinImage(MCPImageSource?)
    case openInEditor(MCPImageSource)
    case copyToClipboard(UUID)
    case startScreenRecording(MCPTarget, MCPRecordingOptions)
    case stopScreenRecording(outputPath: String?)
    case getRecordingStatus
    case getVideoEdit(UUID)
    case setVideoEdit(UUID, patch: Data, expectedRevision: String?)
    case exportRecording(UUID, MCPVideoExportOptions)
    case openWindow(page: String)
    case listPhones
    /// `device` is a phone's id or part of its name; nil takes the only (or first) phone.
    case capturePhoneScreenshot(device: String?, output: MCPOutput, deviceFrame: Bool?, saveToHistory: Bool, copyToClipboard: Bool)

    var capturesScreen: Bool {
        switch self {
        case .captureScreenshot, .captureAreaInteractive, .scrollingCapture, .startScreenRecording,
             .recognizeText(.target, _), .readQRCodes(.target): return true
        default: return false
        }
    }

    var isRecording: Bool {
        switch self {
        case .startScreenRecording, .stopScreenRecording, .getRecordingStatus: return true
        default: return false
        }
    }

    /// How long the caller waits for the answer, in seconds: some calls wait for the user or for a long capture.
    var answerTimeout: TimeInterval {
        switch self {
        case .captureAreaInteractive(_, let timeout, let delay, _): return TimeInterval(timeout + delay + 60)
        case .scrollingCapture(_, _, let seconds): return TimeInterval(seconds + 120)
        case .startScreenRecording, .stopScreenRecording: return 200
        case .exportRecording: return 3600
        case .captureScreenshot(_, _, _, _, let delay, _, _): return TimeInterval(delay + 90)
        default: return 90
        }
    }
}

struct MCPArgumentError: Error, Equatable { let message: String }

enum MCPTools {
    static let defaultMaxDimension = 1568
    static let maxDimensionRange = 64...8192

    static let instructions = """
        NeatShot captures the user's Mac screen. Coordinates are global points with the origin at the top-left of the \
        main display and y going down; list_displays and list_windows report frames in the same space. Prefer a window \
        or region capture over a whole screen when you only need part of it, and keep max_dimension low to save tokens. \
        Every capture is visible to the user in NeatShot's history unless save_to_history is false.
        """

    private static let targetProperties: [String: Any] = [
        "target": ["type": "string", "enum": ["screen", "window", "region", "previous"],
                   "description": "What to capture: \"screen\" (a whole display; display_id optional, default the main display), \"window\" (one window, by window_id from list_windows, or by app plus optional title), \"region\" (x, y, width, height in global points), or \"previous\" (the area the user selected last in NeatShot's capture overlay, as Capture Previous Area)."],
        "display_id": ["type": "integer", "description": "For target \"screen\": a display id from list_displays. Omit for the main display."],
        "window_id": ["type": "integer", "description": "For target \"window\": a window id from list_windows."],
        "app": ["type": "string", "description": "For target \"window\" without window_id: the application name (case-insensitive substring, e.g. \"Safari\"). The frontmost matching window is used."],
        "title": ["type": "string", "description": "For target \"window\": only windows whose title contains this text (case-insensitive)."],
        "x": ["type": "number", "description": "For target \"region\": left edge in global points (origin top-left of the main display)."],
        "y": ["type": "number", "description": "For target \"region\": top edge in global points (y goes down)."],
        "width": ["type": "number", "exclusiveMinimum": 0, "description": "For target \"region\": width in points."],
        "height": ["type": "number", "exclusiveMinimum": 0, "description": "For target \"region\": height in points."]
    ]

    private static let imageProperties: [String: Any] = [
        "format": ["type": "string", "enum": ["png", "jpeg"], "default": "png",
                   "description": "Encoding of the returned image. jpeg is smaller for photos and busy screens."],
        "max_dimension": ["type": "integer", "minimum": maxDimensionRange.lowerBound, "maximum": maxDimensionRange.upperBound,
                          "default": defaultMaxDimension,
                          "description": "The returned image is scaled down so its longer side is at most this many pixels, to limit image tokens. The copy saved in history keeps full resolution."]
    ]

    private static let captureIDProperty: [String: Any] = ["type": "string", "description": "A capture id from capture_screenshot or list_recent_captures."]
    private static let fileProperty: [String: Any] = ["type": "string", "description": "An absolute path to an image file (PNG, JPEG, HEIC, TIFF…)."]
    private static let delayProperty: [String: Any] = ["type": "integer", "minimum": 0, "maximum": 10, "default": 0,
                                                       "description": "Seconds to wait before capturing, so a menu or hover state can be opened."]

    private static func schema(_ properties: [String: Any], required: [String] = []) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
        if !required.isEmpty { schema["required"] = required }
        return schema
    }

    private static func tool(_ name: String, _ title: String, _ description: String, _ inputSchema: [String: Any], readOnly: Bool) -> [String: Any] {
        ["name": name, "title": title, "description": description, "inputSchema": inputSchema,
         "annotations": ["title": title, "readOnlyHint": readOnly, "destructiveHint": false, "openWorldHint": false]]
    }

    private static func merged(_ parts: [String: Any]...) -> [String: Any] { parts.reduce([:]) { $0.merging($1) { a, _ in a } } }

    /// The tools MCP clients see, in tools/list order.
    static let definitions: [[String: Any]] = [
        tool("list_displays", "List Displays",
             "Lists the connected displays: id, name, frame (global points, origin top-left of the main display), scale (pixels per point) and whether it is the main display. Use an id as display_id.",
             schema([:]), readOnly: true),
        tool("list_windows", "List Windows",
             "Lists the windows on screen, frontmost first: id, app, title and frame in global points. NeatShot's own windows are left out. Use an id as window_id.",
             schema(["app": ["type": "string", "description": "Only windows of applications whose name contains this text (case-insensitive)."]]),
             readOnly: true),
        tool("capture_screenshot", "Capture Screenshot",
             "Takes a screenshot of a display, a window or a region and returns it as an image, plus a text block with its capture id, size and the file saved in NeatShot's history. NeatShot's own interface is never in the shot.",
             schema(merged(targetProperties, imageProperties, [
                "include_cursor": ["type": "boolean", "default": false, "description": "Draw the mouse pointer into the screenshot."],
                "shadow": ["type": "boolean", "default": false, "description": "For target \"window\": keep the window's shadow (on a transparent background)."],
                "delay_seconds": delayProperty,
                "save_to_history": ["type": "boolean", "default": true, "description": "Keep the screenshot in NeatShot's history, where the user can see, edit and delete it."],
                "copy_to_clipboard": ["type": "boolean", "default": false, "description": "Also put the screenshot on the clipboard. This replaces what the user copied."]
             ]), required: ["target"]), readOnly: false),
        tool("capture_area_interactive", "Ask the User to Select an Area",
             "Opens NeatShot's capture overlay so the user selects (and may annotate) an area themselves, then returns that screenshot, saved in history. Returns an error if the user cancels or doesn't finish within timeout_seconds.",
             schema(merged(imageProperties, [
                "timeout_seconds": ["type": "integer", "minimum": 5, "maximum": 600, "default": 120, "description": "How long to wait for the user."],
                "delay_seconds": delayProperty,
                "copy_to_clipboard": ["type": "boolean", "default": false, "description": "Also put the screenshot on the clipboard."]
             ])), readOnly: false),
        tool("scrolling_capture", "Scrolling Capture",
             "Captures a long page by scrolling a window automatically and stitching the frames, then returns the stitched image (scaled down to max_dimension) and the path of the full-size file in history. Without window_id or app, uses the window under the pointer. Needs Accessibility permission for NeatShot.",
             schema(merged(imageProperties, [
                "window_id": ["type": "integer", "description": "The window to scroll, from list_windows."],
                "app": ["type": "string", "description": "The application whose frontmost window to scroll (case-insensitive substring)."],
                "title": ["type": "string", "description": "Only a window whose title contains this text."],
                "max_seconds": ["type": "integer", "minimum": 5, "maximum": 600, "default": 90, "description": "Stop scrolling and keep what was captured after this many seconds."]
             ])), readOnly: false),
        tool("recognize_text", "Recognize Text",
             "Reads the text in a display, window or region (on device, with Apple's Vision), in an earlier capture (capture_id), or in an image file (file_path). Returns the text in reading order; with include_boxes, also each text block's bounding box.",
             schema(merged(targetProperties, [
                "capture_id": ["type": "string", "description": "Read an earlier capture instead of the screen: an id from capture_screenshot or list_recent_captures."],
                "file_path": fileProperty,
                "include_boxes": ["type": "boolean", "default": false, "description": "Also return the text blocks with their lines and bounding boxes: box in image pixels (origin top-left), and screen_box in global points when the text was read from the screen."]
             ])), readOnly: true),
        tool("read_qr_codes", "Read QR Codes",
             "Finds and decodes the QR codes in a display, window or region, in an earlier capture (capture_id), or in an image file (file_path). Returns each code's text and bounding box.",
             schema(merged(targetProperties, ["capture_id": captureIDProperty, "file_path": fileProperty])), readOnly: true),
        tool("list_recent_captures", "List Recent Captures",
             "Lists captures in NeatShot's history, newest first: id, date, kind, pixel size, file path and the start of the text recognized in it.",
             schema([
                "limit": ["type": "integer", "minimum": 1, "maximum": 100, "default": 20, "description": "How many captures to return."],
                "query": ["type": "string", "description": "Only captures whose title, app or recognized text contains every word of this text, as History search in NeatShot does."]
             ]), readOnly: true),
        tool("get_capture", "Get Capture",
             "Returns an earlier capture from NeatShot's history as an image (scaled down to max_dimension), with its metadata. For a screen recording, returns its poster frame and the video's path.",
             schema(merged(["capture_id": captureIDProperty], imageProperties), required: ["capture_id"]), readOnly: true),
        tool("pin_image", "Pin Image",
             "Pins an image on top of all windows so the user can keep it in view: a capture (capture_id), an image file (file_path), or the image on the clipboard (clipboard: true). Give exactly one.",
             schema(["capture_id": captureIDProperty, "file_path": fileProperty,
                     "clipboard": ["type": "boolean", "description": "Pin the image on the clipboard."]]), readOnly: false),
        tool("open_in_editor", "Open in Editor",
             "Opens a capture (capture_id) or an image file (file_path) in NeatShot's editor for the user to annotate. A file is added to history first.",
             schema(["capture_id": captureIDProperty, "file_path": fileProperty]), readOnly: false),
        tool("copy_to_clipboard", "Copy Capture to Clipboard",
             "Puts a capture from history on the clipboard (a screenshot as an image, a recording as its file). This replaces what the user copied.",
             schema(["capture_id": captureIDProperty], required: ["capture_id"]), readOnly: false),
        tool("start_screen_recording", "Start Screen Recording",
             "Starts recording a display, window or region to a video. The user sees NeatShot's recording frame and controls the whole time and can stop it. Needs \"Allow screen recording from AI assistants\" in NeatShot Settings. Call stop_screen_recording to finish and get the file.",
             schema(merged(targetProperties, [
                "microphone": ["type": "boolean", "description": "Record the microphone chosen in NeatShot Settings (or the default one). Omit to follow the user's settings."],
                "system_audio": ["type": "boolean", "description": "Record the sound the Mac plays. Omit to follow the user's settings."],
                "camera": ["type": "boolean", "description": "Show the camera in a bubble. Omit to follow the user's settings."],
                "clicks": ["type": "boolean", "description": "Highlight mouse clicks. Omit to follow the user's settings."],
                "keystrokes": ["type": "boolean", "description": "Show the keys pressed (needs Input Monitoring). Omit to follow the user's settings."],
                "format": ["type": "string", "enum": ["video", "gif"], "default": "video", "description": "video (MP4) or an animated GIF (at most 30 seconds)."],
                "max_duration_seconds": ["type": "integer", "minimum": 1, "maximum": 3600, "default": 300, "description": "Recording stops by itself after this many seconds."]
             ]), required: ["target"]), readOnly: false),
        tool("stop_screen_recording", "Stop Screen Recording",
             "Stops the recording started with start_screen_recording and returns the saved video's path, duration and capture id once it is in NeatShot's history. The video at path has the pointer drawn in; master_path, when given, is the video as captured, with the pointer kept beside it for NeatShot's editor.",
             schema([:]), readOnly: false),
        tool("get_recording_status", "Get Recording Status",
             "Tells whether a screen recording is running: its state, elapsed seconds, the recorded frame, and whether an assistant or the user started it.",
             schema([:]), readOnly: true),
        tool("get_video_edit", "Get Video Edit",
             "Reads a recording's saved edit, duration, source size and revision. Use the returned Codable edit keys with set_video_edit. Does not capture or start recording.",
             schema(["capture_id": captureIDProperty], required: ["capture_id"]), readOnly: true),
        tool("set_video_edit", "Set Video Edit",
             "Applies a partial JSON edit to a recording. Omitted fields stay unchanged, arrays are replaced and null clears optional fields. Get the edit first; pass its revision to reject stale writes. Trim uses start/end seconds; cuts and zooms use start/end; look supports aspect and framing (fit, fill, followPointer). The source video is kept.",
             schema(["capture_id": captureIDProperty,
                     "edit": ["type": "object", "description": "Partial Codable VideoEdit: start, end, cuts, zooms, speeds, look, cursor, clicks, keys, masks, crop, captions, bubble, mutesMicrophone, mutesSystemAudio, microphoneVolume, systemVolume, evensOutVoice, reducesNoise, motionBlur, pointerHides, hiddenKeys, zoomMotion or clickSounds. Unknown keys and invalid values are rejected.", "additionalProperties": true],
                     "expected_revision": ["type": "string", "description": "Revision returned by get_video_edit; fails without writing if the edit changed meanwhile."]],
                    required: ["capture_id", "edit"]), readOnly: false),
        tool("export_recording", "Export Recording",
             "Exports a recording with its latest saved edit applied, including trim, zooms, masks, sound and captions. Returns a local MP4 or GIF path; never changes the recording or uploads it. May take several minutes.",
             schema(["capture_id": captureIDProperty,
                     "format": ["type": "string", "enum": ["mp4", "gif"], "description": "Output format; mp4 by default."],
                     "resolution": ["type": "string", "enum": ["original", "1080p", "720p", "480p"], "description": "Output resolution, never larger than the recording; original by default."],
                     "fps": ["type": "integer", "description": "Frame rate: 15, 30, 60 or 120. GIF is limited to 30; 120 requires a 120 fps recording."],
                     "codec": ["type": "string", "enum": ["h264", "hevc"], "description": "MP4 codec; h264 by default."],
                     "quality": ["type": "string", "enum": ["high", "standard", "small"], "description": "Encoding quality; standard by default."]], required: ["capture_id"]), readOnly: false),
        tool("list_phones", "List Phones",
             "Lists the phones connected to the Mac whose screen NeatShot can capture: iPhones and iPads over USB (unlocked and trusting this Mac), and Android phones with USB debugging when adb is installed. Each has an id, name, kind and screen size.",
             schema([:]), readOnly: true),
        tool("capture_phone_screenshot", "Capture Phone Screenshot",
             "Takes a screenshot of a connected phone's screen at its full resolution and returns it as an image, plus a text block with its capture id and size. Use a device id or name from list_phones; without one, the only (or first) phone is used.",
             schema(merged(imageProperties, [
                "device": ["type": "string", "description": "A phone's id from list_phones, or part of its name (case-insensitive)."],
                "device_frame": ["type": "boolean", "description": "Draw a device frame around the screen (with transparent corners). Omit to follow the user's setting in the Phone window."],
                "save_to_history": ["type": "boolean", "default": true, "description": "Keep the screenshot in NeatShot's history, where the user can see, edit and delete it."],
                "copy_to_clipboard": ["type": "boolean", "default": false, "description": "Also put the screenshot on the clipboard. This replaces what the user copied."]
             ])), readOnly: false)
    ]

    /// The tools MCP clients may call.
    static let names = Set(definitions.compactMap { $0["name"] as? String })
    /// Tools only the command line calls.
    static let commandLineOnly: Set<String> = ["open_window"]

    // MARK: Arguments

    private struct Arguments {
        let values: [String: Any]
        let allowed: Set<String>

        init(_ values: [String: Any], allowed: Set<String>) throws {
            self.values = values
            self.allowed = allowed
            if let unknown = values.keys.sorted().first(where: { !allowed.contains($0) }) {
                let list = allowed.sorted().joined(separator: ", ")
                throw MCPArgumentError(message: "Unknown argument \"\(unknown)\"." + (list.isEmpty ? " This tool takes no arguments." : " Allowed: \(list)."))
            }
        }

        func has(_ name: String) -> Bool { values[name] != nil && !(values[name] is NSNull) }

        func string(_ name: String) throws -> String? {
            guard has(name) else { return nil }
            guard let value = values[name] as? String else { throw MCPArgumentError(message: "\"\(name)\" must be a string.") }
            return value
        }

        func bool(_ name: String) throws -> Bool? {
            guard has(name) else { return nil }
            guard let value = values[name], MCPJSON.isBool(value) else { throw MCPArgumentError(message: "\"\(name)\" must be true or false.") }
            return (value as? Bool) ?? false
        }

        func number(_ name: String) throws -> Double? {
            guard has(name) else { return nil }
            guard let value = values[name].flatMap(MCPJSON.number) else { throw MCPArgumentError(message: "\"\(name)\" must be a number.") }
            return value
        }

        func integer(_ name: String, in range: ClosedRange<Int>) throws -> Int? {
            guard let value = try number(name) else { return nil }
            guard value == value.rounded(), value >= Double(range.lowerBound), value <= Double(range.upperBound) else {
                throw MCPArgumentError(message: "\"\(name)\" must be a whole number from \(range.lowerBound) to \(range.upperBound).")
            }
            return Int(value)
        }

        func choice<T: RawRepresentable>(_ name: String, _ type: T.Type) throws -> T? where T.RawValue == String {
            guard let raw = try string(name) else { return nil }
            guard let value = T(rawValue: raw.lowercased()) else { throw MCPArgumentError(message: "\"\(name)\" can't be \"\(raw)\".") }
            return value
        }
    }

    private static let targetKeys: Set<String> = ["target", "display_id", "window_id", "app", "title", "x", "y", "width", "height"]
    private static let imageKeys: Set<String> = ["format", "max_dimension"]
    /// Arguments only the command line sends.
    private static let outputKeys: Set<String> = ["output_path", "include_image"]

    private enum TargetKind: String { case screen, window, region, previous }

    /// nil when no target argument was given (allowed only where something else can stand in).
    private static func target(_ arguments: Arguments) throws -> MCPTarget? {
        let given = targetKeys.filter(arguments.has)
        guard let raw = try arguments.string("target") else {
            if let stray = given.sorted().first { throw MCPArgumentError(message: "\"\(stray)\" needs \"target\" (screen, window or region).") }
            return nil
        }
        guard let kind = TargetKind(rawValue: raw.lowercased()) else {
            throw MCPArgumentError(message: "\"target\" must be \"screen\", \"window\" or \"region\" (or \"previous\", the area the user selected last), not \"\(raw)\".")
        }
        let applicable: Set<String>
        switch kind {
        case .screen: applicable = ["target", "display_id"]
        case .window: applicable = ["target", "window_id", "app", "title"]
        case .region: applicable = ["target", "x", "y", "width", "height"]
        case .previous: applicable = ["target"]
        }
        if let stray = given.subtracting(applicable).sorted().first {
            throw MCPArgumentError(message: "\"\(stray)\" doesn't apply to target \"\(kind.rawValue)\".")
        }
        switch kind {
        case .previous:
            return .previousArea
        case .screen:
            return .screen(displayID: try arguments.integer("display_id", in: 0...Int(UInt32.max)).map(UInt32.init))
        case .window:
            return try window(arguments, required: true)
        case .region:
            var values: [Double] = []
            for name in ["x", "y", "width", "height"] {
                guard let value = try arguments.number(name) else {
                    throw MCPArgumentError(message: "Target \"region\" needs \"x\", \"y\", \"width\" and \"height\" in points; \"\(name)\" is missing.")
                }
                guard abs(value) <= 100_000 else { throw MCPArgumentError(message: "\"\(name)\" is out of range.") }
                values.append(value)
            }
            guard values[2] >= 1, values[3] >= 1 else { throw MCPArgumentError(message: "\"width\" and \"height\" must be at least 1 point.") }
            return .region(CGRect(x: values[0], y: values[1], width: values[2], height: values[3]))
        }
    }

    /// A window by window_id, or by app and title; nil when none of them was given and `required` is off.
    private static func window(_ arguments: Arguments, required: Bool) throws -> MCPTarget? {
        let id = try arguments.integer("window_id", in: 1...Int(UInt32.max)).map(UInt32.init)
        let app = try arguments.string("app").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let title = try arguments.string("title").flatMap { $0.isEmpty ? nil : $0 }
        if id != nil, app != nil || title != nil {
            throw MCPArgumentError(message: "Give either \"window_id\" or \"app\"/\"title\" for a window, not both.")
        }
        guard id != nil || app != nil || title != nil else {
            if required { throw MCPArgumentError(message: "Target \"window\" needs \"window_id\" (from list_windows) or \"app\".") }
            return nil
        }
        return .window(id: id, app: app, title: title)
    }

    private static func output(_ arguments: Arguments) throws -> MCPOutput {
        var output = MCPOutput(image: MCPImageOptions(format: try arguments.choice("format", MCPImageFormat.self) ?? .png,
                                                      maxDimension: try arguments.integer("max_dimension", in: maxDimensionRange) ?? defaultMaxDimension))
        output.includeImage = try arguments.bool("include_image") ?? true
        output.outputPath = try outputPath(arguments)
        return output
    }

    private static func outputPath(_ arguments: Arguments) throws -> String? {
        guard let path = try arguments.string("output_path") else { return nil }
        guard path.hasPrefix("/"), !path.hasSuffix("/"), !path.contains("\0") else {
            throw MCPArgumentError(message: "\"output_path\" must be an absolute path to a file.")
        }
        return path
    }

    private static func captureID(_ arguments: Arguments) throws -> UUID? {
        guard let raw = try arguments.string("capture_id") else { return nil }
        guard let id = UUID(uuidString: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw MCPArgumentError(message: "\"capture_id\" must be a capture id such as the ones list_recent_captures returns.")
        }
        return id
    }

    private static func file(_ arguments: Arguments) throws -> String? {
        guard let path = try arguments.string("file_path") else { return nil }
        guard path.hasPrefix("/"), !path.contains("\0") else { throw MCPArgumentError(message: "\"file_path\" must be an absolute path.") }
        return path
    }

    /// Exactly one of a target (when `targets`), a capture id and a file.
    private static func source(_ arguments: Arguments, targets: Bool = true) throws -> MCPImageSource? {
        var sources: [MCPImageSource] = []
        if targets, let target = try target(arguments) { sources.append(.target(target)) }
        if let id = try captureID(arguments) { sources.append(.capture(id)) }
        if let path = try file(arguments) { sources.append(.file(path)) }
        guard sources.count <= 1 else {
            throw MCPArgumentError(message: targets ? "Give only one of \"target\", \"capture_id\" and \"file_path\"." : "Give only one of \"capture_id\" and \"file_path\".")
        }
        return sources.first
    }

    private static func requiredSource(_ arguments: Arguments, targets: Bool = true) throws -> MCPImageSource {
        guard let source = try source(arguments, targets: targets) else {
            throw MCPArgumentError(message: targets ? "Give \"target\" (screen, window or region), \"capture_id\" or \"file_path\"." : "Give \"capture_id\" or \"file_path\".")
        }
        return source
    }

    /// Validates a call's arguments against its schema. Throws with a message the model can act on. The command line
    /// may also send `output_path` and `include_image`, and call the command-line-only tools.
    static func parse(name: String, arguments values: [String: Any], channel: MCPChannel = .mcp) throws -> MCPToolCall {
        guard names.contains(name) || (channel == .cli && commandLineOnly.contains(name)) else {
            throw MCPArgumentError(message: "Unknown tool: \(name).")
        }
        let extra = channel == .cli ? outputKeys : []
        switch name {
        case "list_displays":
            _ = try Arguments(values, allowed: [])
            return .listDisplays
        case "list_windows":
            let arguments = try Arguments(values, allowed: ["app"])
            return .listWindows(app: try arguments.string("app").flatMap { $0.isEmpty ? nil : $0 })
        case "capture_screenshot":
            let arguments = try Arguments(values, allowed: targetKeys.union(imageKeys).union(extra)
                .union(["include_cursor", "shadow", "delay_seconds", "save_to_history", "copy_to_clipboard"]))
            guard let target = try target(arguments) else { throw MCPArgumentError(message: "\"target\" is required: screen, window or region.") }
            let shadow = try arguments.bool("shadow") ?? false
            if shadow, case .window = target {} else if shadow { throw MCPArgumentError(message: "\"shadow\" applies only to target \"window\".") }
            return .captureScreenshot(target, output: try output(arguments), includeCursor: try arguments.bool("include_cursor") ?? false, shadow: shadow,
                                      delay: try arguments.integer("delay_seconds", in: 0...10) ?? 0,
                                      saveToHistory: try arguments.bool("save_to_history") ?? true,
                                      copyToClipboard: try arguments.bool("copy_to_clipboard") ?? false)
        case "capture_area_interactive":
            let arguments = try Arguments(values, allowed: imageKeys.union(extra).union(["timeout_seconds", "delay_seconds", "copy_to_clipboard"]))
            return .captureAreaInteractive(output: try output(arguments), timeout: try arguments.integer("timeout_seconds", in: 5...600) ?? 120,
                                           delay: try arguments.integer("delay_seconds", in: 0...10) ?? 0,
                                           copyToClipboard: try arguments.bool("copy_to_clipboard") ?? false)
        case "scrolling_capture":
            let arguments = try Arguments(values, allowed: imageKeys.union(extra).union(["window_id", "app", "title", "max_seconds"]))
            return .scrollingCapture(window: try window(arguments, required: false), output: try output(arguments),
                                     maxSeconds: try arguments.integer("max_seconds", in: 5...600) ?? 90)
        case "recognize_text":
            let arguments = try Arguments(values, allowed: targetKeys.union(["capture_id", "file_path", "include_boxes"]))
            return .recognizeText(try requiredSource(arguments), includeBoxes: try arguments.bool("include_boxes") ?? false)
        case "read_qr_codes":
            let arguments = try Arguments(values, allowed: targetKeys.union(["capture_id", "file_path"]))
            return .readQRCodes(try requiredSource(arguments))
        case "list_recent_captures":
            let arguments = try Arguments(values, allowed: ["limit", "query"])
            let query = try arguments.string("query")?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .listRecentCaptures(limit: try arguments.integer("limit", in: 1...100) ?? 20, query: query?.isEmpty == false ? query : nil)
        case "get_capture":
            let arguments = try Arguments(values, allowed: imageKeys.union(extra).union(["capture_id"]))
            guard let id = try captureID(arguments) else { throw MCPArgumentError(message: "\"capture_id\" is required.") }
            return .getCapture(id, output: try output(arguments))
        case "pin_image":
            let arguments = try Arguments(values, allowed: ["capture_id", "file_path", "clipboard"])
            let source = try source(arguments, targets: false)
            let clipboard = try arguments.bool("clipboard") ?? false
            guard (source != nil) != clipboard else {
                throw MCPArgumentError(message: "Give exactly one of \"capture_id\", \"file_path\" and \"clipboard\": true.")
            }
            return .pinImage(source)
        case "open_in_editor":
            let arguments = try Arguments(values, allowed: ["capture_id", "file_path"])
            return .openInEditor(try requiredSource(arguments, targets: false))
        case "copy_to_clipboard":
            let arguments = try Arguments(values, allowed: ["capture_id"])
            guard let id = try captureID(arguments) else { throw MCPArgumentError(message: "\"capture_id\" is required.") }
            return .copyToClipboard(id)
        case "start_screen_recording":
            let arguments = try Arguments(values, allowed: targetKeys.union(["microphone", "system_audio", "camera", "clicks", "keystrokes",
                                                                             "format", "max_duration_seconds"]))
            guard let target = try target(arguments) else { throw MCPArgumentError(message: "\"target\" is required: screen, window or region.") }
            let format = try arguments.string("format")?.lowercased()
            guard format == nil || format == "video" || format == "gif" else { throw MCPArgumentError(message: "\"format\" must be \"video\" or \"gif\".") }
            return .startScreenRecording(target, MCPRecordingOptions(
                microphone: try arguments.bool("microphone"), systemAudio: try arguments.bool("system_audio"), camera: try arguments.bool("camera"),
                clicks: try arguments.bool("clicks"), keystrokes: try arguments.bool("keystrokes"), gif: format == "gif",
                maxDuration: try arguments.integer("max_duration_seconds", in: 1...3600) ?? 300))
        case "stop_screen_recording":
            let arguments = try Arguments(values, allowed: channel == .cli ? ["output_path"] : [])
            return .stopScreenRecording(outputPath: try outputPath(arguments))
        case "get_recording_status":
            _ = try Arguments(values, allowed: [])
            return .getRecordingStatus
        case "get_video_edit":
            let arguments = try Arguments(values, allowed: ["capture_id"])
            guard let id = try captureID(arguments) else { throw MCPArgumentError(message: "\"capture_id\" is required.") }
            return .getVideoEdit(id)
        case "set_video_edit":
            let arguments = try Arguments(values, allowed: ["capture_id", "edit", "expected_revision"])
            guard let id = try captureID(arguments), let patch = values["edit"] as? [String: Any], JSONSerialization.isValidJSONObject(patch) else {
                throw MCPArgumentError(message: "Give \"capture_id\" and an \"edit\" JSON object.")
            }
            let data = MCPJSON.data(patch)
            guard data.count <= 1_000_000 else { throw MCPArgumentError(message: "The edit is larger than 1 MB.") }
            return .setVideoEdit(id, patch: data, expectedRevision: try arguments.string("expected_revision"))
        case "export_recording":
            let arguments = try Arguments(values, allowed: Set(["capture_id", "format", "resolution", "fps", "codec", "quality"]).union(channel == .cli ? ["output_path"] : []))
            guard let id = try captureID(arguments) else { throw MCPArgumentError(message: "\"capture_id\" is required.") }
            let format = try arguments.string("format") ?? "mp4", resolution = try arguments.string("resolution") ?? "original"
            let codec = try arguments.string("codec") ?? "h264", quality = try arguments.string("quality") ?? "standard"
            let fps = try arguments.integer("fps", in: 15...120)
            guard ["mp4", "gif"].contains(format), ["original", "1080p", "720p", "480p"].contains(resolution),
                  ["h264", "hevc"].contains(codec), ["high", "standard", "small"].contains(quality),
                  fps.map({ [15, 30, 60, 120].contains($0) && (format != "gif" || $0 <= 30) }) ?? true else {
                throw MCPArgumentError(message: "Invalid recording export settings. Use the format, resolution, fps, codec and quality values in the tool schema.")
            }
            return .exportRecording(id, MCPVideoExportOptions(format: format, resolution: resolution, fps: fps, codec: codec, quality: quality, outputPath: try outputPath(arguments)))
        case "list_phones":
            _ = try Arguments(values, allowed: [])
            return .listPhones
        case "capture_phone_screenshot":
            let arguments = try Arguments(values, allowed: imageKeys.union(extra).union(["device", "device_frame", "save_to_history", "copy_to_clipboard"]))
            let device = try arguments.string("device")?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .capturePhoneScreenshot(device: device?.isEmpty == false ? device : nil, output: try output(arguments),
                                           deviceFrame: try arguments.bool("device_frame"),
                                           saveToHistory: try arguments.bool("save_to_history") ?? true,
                                           copyToClipboard: try arguments.bool("copy_to_clipboard") ?? false)
        case "open_window":
            let arguments = try Arguments(values, allowed: ["page"])
            let page = try arguments.string("page")?.lowercased() ?? "home"
            guard ["home", "history", "settings"].contains(page) else { throw MCPArgumentError(message: "\"page\" must be home, history or settings.") }
            return .openWindow(page: page)
        default:
            throw MCPArgumentError(message: "Unknown tool: \(name).")
        }
    }
}

// MARK: - Images

enum MCPImage {
    /// `image` scaled down so its longer side is at most `maxDimension` pixels; smaller images are returned as they are.
    static func scaled(_ image: CGImage, maxDimension: Int, opaque: Bool = false) -> CGImage {
        let longer = max(image.width, image.height)
        let ratio = longer > maxDimension ? CGFloat(maxDimension) / CGFloat(longer) : 1
        guard ratio < 1 || opaque else { return image }
        let width = max(1, Int((CGFloat(image.width) * ratio).rounded())), height = max(1, Int((CGFloat(image.height) * ratio).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast).rawValue) else { return image }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if opaque {
            // JPEG has no transparency: a window's rounded corners become white rather than black.
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(rect)
        }
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    struct Encoded {
        let data: Data
        let mimeType: String
        let width: Int
        let height: Int

        /// An MCP image content block.
        var content: [String: Any] { ["type": "image", "data": data.base64EncodedString(), "mimeType": mimeType] }
    }

    /// Thread-safe.
    static func encode(_ image: CGImage, options: MCPImageOptions) throws -> Encoded {
        let jpeg = options.format == .jpeg
        let output = scaled(image, maxDimension: options.maxDimension, opaque: jpeg)
        let data = try ImageEncoder.data(from: output, format: jpeg ? .jpeg : .png, quality: 0.85)
        return Encoded(data: data, mimeType: jpeg ? "image/jpeg" : "image/png", width: output.width, height: output.height)
    }
}
