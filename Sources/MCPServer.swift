import Cocoa
import AVFoundation

// The app's side of the command layer: `MCPHelper` (the `--mcp` process an assistant launches) and the command line
// (`NeatShotCLI`) relay each call here over a Unix socket, and NeatShot runs it (`MCPToolbox`), with its own Screen
// Recording permission and capture exclusions.

/// A display, with its frame in AppKit global coordinates.
struct MCPDisplay: Equatable {
    var id: UInt32
    var name: String
    var frame: CGRect
    var scale: CGFloat
    var isMain: Bool
}

/// An on-screen window of another app, with its frame in AppKit global coordinates.
struct MCPWindow: Equatable {
    var id: UInt32
    var app: String
    var pid: Int32
    var title: String
    var frame: CGRect
}

struct MCPFailure: Error, Equatable {
    let message: String
    var kind: MCPErrorKind = .failed
}

/// The screen as the tools see it. Checks pass a fake, so the tools are verified without screen access.
protocol MCPCaptureSource: AnyObject {
    var hasScreenRecordingPermission: Bool { get }
    /// Posting scroll events, which automatic scrolling needs.
    var hasEventControlPermission: Bool { get }
    /// The pointer, in AppKit global coordinates.
    var pointerLocation: CGPoint { get }
    func displays() -> [MCPDisplay]
    /// Frontmost first, without NeatShot's own.
    func windows() -> [MCPWindow]
    /// Main thread; calls back on the main thread.
    func capture(display: MCPDisplay, showsCursor: Bool, completion: @escaping (Result<CGImage, MCPFailure>) -> Void)
    /// The image and its pixels per point. Main thread; calls back on the main thread.
    func capture(window: MCPWindow, showsCursor: Bool, shadow: Bool, completion: @escaping (Result<(CGImage, CGFloat), MCPFailure>) -> Void)
}

/// Screen recording as the tools drive it (`RecordingCoordinator` in the app).
protocol MCPRecorder: AnyObject {
    var state: RecordingCoordinator.State { get }
    var elapsed: TimeInterval { get }
    var target: RecordingTarget? { get }
    var operationID: UUID? { get }
    func start(_ target: RecordingTarget, options: RecordingOptions) -> Bool
    func stop()
    func cancelCountdown()
    func cancelStarting()
}

extension MCPRecorder {
    func cancelStarting() { cancelCountdown() }
}

extension RecordingCoordinator: MCPRecorder {}

/// Captures the user takes part in: the capture overlay, and the scrolling capture. Each ends with
/// `.captureCompleted` once its capture is in history. Main thread.
protocol MCPInteractiveCapture: AnyObject {
    /// Opens the capture overlay for the user to select an area. False when another capture is underway.
    func beginArea(delay: TimeInterval, copy: Bool) -> Bool
    /// The overlay or its countdown is open, or the capture is still being saved.
    var isSelectingArea: Bool { get }
    func cancelArea()
    /// Starts a scrolling capture of `region` (AppKit global coordinates, on `display`) from `first`, scrolling by itself.
    func beginScrolling(display: MCPDisplay, region: CGRect, first: CGImage) -> Bool
    var isScrolling: Bool { get }
    var isScrollingAutomatically: Bool { get }
    /// Keeps what was captured so far.
    func finishScrolling()
}

// MARK: - Live screen

final class MCPLiveCaptureSource: MCPCaptureSource {
    var hasScreenRecordingPermission: Bool { CGPreflightScreenCaptureAccess() }
    var hasEventControlPermission: Bool { Permissions.eventControl }
    var pointerLocation: CGPoint { NSEvent.mouseLocation }

    static func displayID(_ screen: NSScreen) -> UInt32? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    func displays() -> [MCPDisplay] {
        NSScreen.screens.compactMap { screen in
            Self.displayID(screen).map { MCPDisplay(id: $0, name: screen.localizedName, frame: screen.frame, scale: screen.backingScaleFactor,
                                                    isMain: screen.frame.origin == .zero) }
        }
    }

    func windows() -> [MCPWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let primaryHeight = ScreenGeometry.primaryHeight
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { info -> MCPWindow? in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  (info[kCGWindowAlpha as String] as? CGFloat ?? 1) >= 0.05,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"],
                  width >= 24, height >= 24,
                  ScreenCaptureManager.isSelectableWindow(layer: info[kCGWindowLayer as String] as? Int ?? 0,
                                                          owner: info[kCGWindowOwnerName as String] as? String ?? "",
                                                          size: CGSize(width: width, height: height)) else { return nil }
            return MCPWindow(id: id, app: info[kCGWindowOwnerName as String] as? String ?? "", pid: pid,
                             title: info[kCGWindowName as String] as? String ?? "",
                             frame: ScreenGeometry.flipped(CGRect(x: x, y: y, width: width, height: height), primaryHeight: primaryHeight))
        }
    }

    func capture(display: MCPDisplay, showsCursor: Bool, completion: @escaping (Result<CGImage, MCPFailure>) -> Void) {
        guard let screen = NSScreen.screens.first(where: { Self.displayID($0) == display.id }) else {
            completion(.failure(MCPFailure(message: "Display \(display.id) is no longer connected. Call list_displays.")))
            return
        }
        // The capture shortcut's path: NeatShot's interface is left out (see CaptureExclusion).
        ScreenCaptureManager.shared.captureDisplay(screen, showsCursor: showsCursor) { result in
            switch result {
            case .success(let image): completion(.success(image))
            case .failure(.ownWindowsOnScreen):
                completion(.failure(MCPFailure(message: "The screen couldn't be captured without NeatShot's own windows in it. Try again in a moment.")))
            case .failure(.unavailable):
                completion(.failure(MCPFailure(message: "The screen couldn't be captured. Try again.")))
            }
        }
    }

    func capture(window: MCPWindow, showsCursor: Bool, shadow: Bool, completion: @escaping (Result<(CGImage, CGFloat), MCPFailure>) -> Void) {
        ScreenCaptureManager.shared.captureWindow(window.id, showsCursor: showsCursor, includesShadow: shadow) { image, scale in
            guard let image else {
                completion(.failure(MCPFailure(message: "Window \(window.id) couldn't be captured; it may have closed, been minimized or moved to another Space. Call list_windows.")))
                return
            }
            completion(.success((image, scale)))
        }
    }
}

final class MCPLiveInteractiveCapture: MCPInteractiveCapture {
    func beginArea(delay: TimeInterval, copy: Bool) -> Bool {
        let coordinator = ScreenshotCoordinator.shared
        guard !coordinator.isCapturing, !coordinator.isCountingDown, !ScrollCaptureController.shared.isActive,
              RecordingCoordinator.shared.state == .idle else { return false }
        coordinator.start(.area, delay: delay, then: copy ? .copy : nil)
        return true
    }

    var isSelectingArea: Bool {
        let coordinator = ScreenshotCoordinator.shared
        // Switching to a scrolling capture in the overlay continues the selection there.
        return coordinator.isCapturing || coordinator.isCountingDown || ScrollCaptureController.shared.isActive || CaptureWork.pendingCount > 0
    }

    func cancelArea() {
        ScreenshotCoordinator.shared.cancelDelay()
        if ScreenshotCoordinator.shared.isShowingOverlay { ScreenshotCoordinator.shared.canvasDidCancel() }
    }

    func beginScrolling(display: MCPDisplay, region: CGRect, first: CGImage) -> Bool {
        let scroll = ScrollCaptureController.shared
        guard !scroll.isActive, !ScreenshotCoordinator.shared.isCapturing,
              let screen = NSScreen.screens.first(where: { MCPLiveCaptureSource.displayID($0) == display.id }) else { return false }
        scroll.start(screen: screen, region: region.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY), first: first)
        scroll.startAutomaticScrolling()
        return true
    }

    var isScrolling: Bool { ScrollCaptureController.shared.isActive || CaptureWork.pendingCount > 0 }
    var isScrollingAutomatically: Bool { ScrollCaptureController.shared.isScrollingAutomatically }
    func finishScrolling() { ScrollCaptureController.shared.finishNow() }
}

// MARK: - Listener

/// Listens on the Unix socket for the helper's requests, one JSON line each, and answers each with one line. Only
/// processes of the same user are served. Thread-safe; `handler` is called on a background thread.
final class MCPListener {
    let path: String
    static let maxRequestBytes = 1024 * 1024
    private let handler: (Data, @escaping (Data) -> Void) -> Void
    private let queue = DispatchQueue(label: "com.lionheart.enshort.mcp.listener")
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var connections = Set<Int32>()
    private var socketInode: ino_t = 0

    init(path: String, handler: @escaping (Data, @escaping (Data) -> Void) -> Void) {
        self.path = path
        self.handler = handler
    }

    var isListening: Bool { lock.withLock { source != nil } }

    func start() throws {
        guard !isListening else { return }
        func failure(_ what: String) -> NSError {
            NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "\(what): \(String(cString: strerror(errno)))"])
        }
        guard var address = MCPSocket.address(path) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENAMETOOLONG), userInfo: [NSLocalizedDescriptionKey: "The socket path is too long: \(path)"])
        }
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // A socket left by an earlier run is replaced; anything else with that name is left alone.
        var existing = stat()
        if lstat(path, &existing) == 0 {
            guard existing.st_mode & S_IFMT == S_IFSOCK else { throw failure("Something else is at \(path)") }
            unlink(path)
        }
        let fd = MCPSocket.makeSocket()
        guard fd >= 0 else { throw failure("socket") }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else { let error = failure("bind"); close(fd); throw error }
        // Only this user may connect; the peer's user is checked again on every connection.
        chmod(path, 0o600)
        var created = stat()
        if lstat(path, &created) == 0 { lock.withLock { socketInode = created.st_ino } }
        guard listen(fd, 8) == 0 else { let error = failure("listen"); close(fd); unlink(path); throw error }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptAll(fd) }
        source.setCancelHandler { close(fd) }
        lock.withLock { self.source = source }
        source.resume()
    }

    func stop() {
        let (source, open, inode) = lock.withLock { () -> (DispatchSourceRead?, Set<Int32>, ino_t) in
            defer { self.source = nil; socketInode = 0 }
            return (self.source, connections, socketInode)
        }
        guard let source else { return }
        source.cancel()
        // Blocked reads return, and their connections close.
        for fd in open { shutdown(fd, SHUT_RDWR) }
        var current = stat()
        if lstat(path, &current) == 0, current.st_ino == inode { unlink(path) }
    }

    private func acceptAll(_ listener: Int32) {
        while true {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            guard MCPSocket.peerIsCurrentUser(fd) else { close(fd); continue }
            lock.withLock { _ = connections.insert(fd) }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.serve(fd) }
        }
    }

    private func serve(_ fd: Int32) {
        defer {
            lock.withLock { _ = connections.remove(fd) }
            close(fd)
        }
        let reader = MCPLineReader(fd: fd, maxBytes: Self.maxRequestBytes)
        while let line = reader.next() {
            guard case .message(let request) = line else {
                MCPSocket.writeAll(fd, MCPJSON.data(MCPToolResult.error("The request was too large.").json) + Data([0x0A]))
                return
            }
            let answered = DispatchSemaphore(value: 0)
            var response = Data()
            handler(request) { data in response = data; answered.signal() }
            answered.wait()
            guard MCPSocket.writeAll(fd, response + Data([0x0A])) else { return }
        }
    }
}

// MARK: - Service

/// Starts and stops the listener with the Settings switch, and the configuration Settings copies. Main thread.
enum MCPService {
    static let toolbox = MCPToolbox()
    private static var listener: MCPListener?
    private static var observer: NSObjectProtocol?

    /// At launch.
    static func install(settings: AppSettings = .shared) {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: .settingsChanged, object: settings, queue: .main) { _ in update(settings: settings) }
        update(settings: settings)
    }

    static func update(settings: AppSettings = .shared) {
        if settings.allowMCP {
            guard listener?.isListening != true else { return }
            let listener = MCPListener(path: MCPSocket.defaultPath) { request, reply in
                DispatchQueue.main.async { toolbox.handle(request) { reply(MCPJSON.data($0.relayJSON)) } }
            }
            do {
                try listener.start()
                self.listener = listener
            } catch {
                NoticeCenter.shared.show(Notice(style: .warning, title: L("AI assistants can't connect to NeatShot"),
                    message: L("NeatShot couldn't open its connection for AI assistants: %@", error.localizedDescription),
                    autoDismiss: 10, key: "mcp.listen"))
            }
        } else {
            listener?.stop()
            listener = nil
        }
    }

    /// The command an assistant runs: this app's own executable, wherever it is installed.
    static var executablePath: String { Bundle.main.executableURL?.path ?? "/Applications/NeatShot.app/Contents/MacOS/NeatShot" }

    /// What Settings › Automation copies, for Claude Desktop, Cursor and others.
    static func configuration(command: String = executablePath) -> String {
        let quoted = MCPJSON.string([command]).dropFirst().dropLast()
        return "{\"mcpServers\":{\"neatshot\":{\"command\":\(quoted),\"args\":[\"--mcp\"]}}}"
    }
}

/// Settings › Automation › Install Command Line Tool: a `neatshot` link to this executable, in /usr/local/bin with
/// the administrator's permission, or in ~/.local/bin when that is declined.
enum CommandLineInstaller {
    static let systemPath = "/usr/local/bin/neatshot"
    static var userPath: String { NSHomeDirectory() + "/.local/bin/neatshot" }

    enum Outcome: Equatable {
        case system
        /// In ~/.local/bin, which the shell may not search yet.
        case user
        case failed(String)
    }

    static func shellQuoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// What the user can run in Terminal instead.
    static func command(executable: String = MCPService.executablePath) -> String {
        "sudo mkdir -p /usr/local/bin && sudo ln -sf \(shellQuoted(executable)) \(systemPath)"
    }

    /// The line that adds ~/.local/bin to the shell's search path.
    static let pathLine = "export PATH=\"$HOME/.local/bin:$PATH\""

    /// Asks for the administrator's password in the background; `completion` runs on the main thread.
    static func install(executable: String = MCPService.executablePath, completion: @escaping (Outcome) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome: Outcome = installSystemWide(executable) ? .system : installForUser(executable, at: userPath)
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    private static func installSystemWide(_ executable: String) -> Bool {
        let shell = "/bin/mkdir -p /usr/local/bin && /bin/ln -sf \(shellQuoted(executable)) \(systemPath)"
        let literal = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "do shell script \"\(literal)\" with administrator privileges"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// A link at `path`, replacing an earlier link but never another file.
    static func installForUser(_ executable: String, at path: String) -> Outcome {
        let manager = FileManager.default
        let url = URL(fileURLWithPath: path)
        do {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? manager.destinationOfSymbolicLink(atPath: path)) != nil {
                try manager.removeItem(at: url)
            } else if manager.fileExists(atPath: path) {
                return .failed(L("%@ already exists and isn't a link to NeatShot.", path))
            }
            try manager.createSymbolicLink(atPath: path, withDestinationPath: executable)
            return .user
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
