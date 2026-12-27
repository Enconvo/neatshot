import Foundation
#if DEBUG
import AppKit
#endif

/// The modes in which this executable doesn't start the app: `--mcp` (an AI assistant's MCP server) and the command
/// line (`NeatShot --cli …`, or run through a link named `neatshot`). Both relay their calls to the running app over
/// `MCPSocket.defaultPath` and never set up AppKit or capture anything themselves: a process another app launches
/// counts as that app's for Screen Recording permission.
enum ProcessMode {
    /// The exit status when `arguments` (CommandLine.arguments) asks for a mode without the app; nil to start the app.
    static func runIfRequested(_ arguments: [String]) -> Int32? {
        if arguments.dropFirst().first == "--mcp" { return MCPHelper.run() }
        if arguments.dropFirst().first == "--recognize" { return RecognitionHelper.run(arguments) }
        if let command = NeatShotCLI.commandArguments(arguments) { return NeatShotCLI.run(command) }
        return nil
    }

    /// Checks run this mode in a child process and read back that it never set up AppKit.
    static func reportSelfCheck() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["ENSHOT_MCP_SELFCHECK"] == "1" {
            // Reading NSApp doesn't create the application; NSApplication.shared would.
            FileHandle.standardError.write(Data("mcp-selfcheck nsapp=\(NSApp == nil ? 0 : 1)\n".utf8))
        }
        #endif
    }
}

/// `NeatShot --mcp`: the stdio MCP server an AI assistant launches. It answers the protocol and relays each tool call
/// to the running NeatShot, opening it in the background when it isn't running.
enum MCPHelper {
    /// The largest tool result accepted from the app (an image is a few megabytes of base64).
    static let maxResponseBytes = 96 * 1024 * 1024

    /// Runs until the assistant closes stdin; returns the exit status.
    static func run() -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        let outputLock = NSLock()
        let relay = MCPRelay(socketPath: MCPSocket.defaultPath)
        let session = MCPSession(serverVersion: MCPRelay.appVersion, send: { data in
            outputLock.withLock { _ = MCPSocket.writeAll(STDOUT_FILENO, data + Data([0x0A])) }
        }, callTool: { name, arguments, client, completion in relay.call(name, arguments, client, completion) })
        let reader = MCPLineReader(fd: STDIN_FILENO, maxBytes: MCPSession.maxMessageBytes)
        while let line = reader.next() {
            switch line {
            case .message(let data): session.receive(data)
            case .oversize: session.receiveOversize()
            }
        }
        // Answers still on their way are written before exiting; a recording the app is still finishing isn't waited for forever.
        session.waitForPendingCalls(timeout: 30)
        ProcessMode.reportSelfCheck()
        return 0
    }
}

/// Sends calls to the app, one connection per call. Used by the MCP helper and the command line. Thread-safe.
final class MCPRelay {
    let socketPath: String
    /// The Settings switch, read from NeatShot's preferences.
    var isEnabled: () -> Bool = { MCPRelay.readSwitch() }
    /// Opens NeatShot in the background. Replaced by checks.
    var launchApp: () -> Void = MCPRelay.openApp
    /// How long to wait for NeatShot to start listening after opening it.
    var launchTimeout: TimeInterval = 15

    init(socketPath: String) {
        self.socketPath = socketPath
        #if DEBUG
        // Checks point the helper at a temporary socket; it must not open the installed app then.
        if ProcessInfo.processInfo.environment["ENSHOT_MCP_SOCKET"] != nil { launchApp = {}; launchTimeout = 0 }
        #endif
    }

    func call(_ name: String, _ arguments: [String: Any], _ client: String, channel: MCPChannel = .mcp,
              _ completion: @escaping (MCPToolResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            completion(callNow(name, arguments, client, channel: channel))
        }
    }

    /// Blocking.
    func callNow(_ name: String, _ arguments: [String: Any], _ client: String, channel: MCPChannel = .mcp) -> MCPToolResult {
        // Bad arguments are answered here, without opening NeatShot.
        let call: MCPToolCall
        do { call = try MCPTools.parse(name: name, arguments: arguments, channel: channel) } catch {
            return .error((error as? MCPArgumentError)?.message ?? "\(error)", kind: .usage)
        }
        guard let fd = connectOrLaunch() else {
            return isEnabled() ? .error(MCPMessages.notRunning, kind: .unreachable) : .error(MCPMessages.disabled, kind: .disabled)
        }
        defer { close(fd) }
        MCPSocket.setReceiveTimeout(fd, seconds: call.answerTimeout)
        let request = MCPJSON.data(["tool": name, "arguments": arguments, "client": client, "channel": channel.rawValue])
        guard MCPSocket.writeAll(fd, request + Data([0x0A])) else { return .error(MCPMessages.lostConnection, kind: .unreachable) }
        let reader = MCPLineReader(fd: fd, maxBytes: MCPHelper.maxResponseBytes)
        guard case .message(let line)? = reader.next() else { return .error(MCPMessages.lostConnection, kind: .unreachable) }
        return MCPToolResult(json: try? MCPJSON.parse(line))
    }

    private func connectOrLaunch() -> Int32? {
        if let fd = MCPSocket.connect(to: socketPath) { return fd }
        // Not listening: NeatShot isn't running, or the switch is off (it then doesn't listen at all).
        guard isEnabled() else { return nil }
        launchApp()
        let deadline = Date(timeIntervalSinceNow: launchTimeout)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            if let fd = MCPSocket.connect(to: socketPath) { return fd }
        }
        return nil
    }

    /// The app this executable belongs to. Run through a link (`/usr/local/bin/neatshot`), the link is resolved first.
    static var appBundle: Bundle? {
        let executable = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath()
        let bundle = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return bundle.pathExtension == "app" ? Bundle(url: bundle) : nil
    }

    static var appVersion: String { (appBundle ?? .main).object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// The Settings switch, from the app's own preferences domain even when run through a link (whose main bundle
    /// may not be the app).
    static func readSwitch() -> Bool {
        guard let identifier = appBundle?.bundleIdentifier else { return AppSettings.shared.allowMCP }
        CFPreferencesAppSynchronize(identifier as CFString)
        return CFPreferencesCopyAppValue("ENShot.AllowMCP" as CFString, identifier as CFString) as? Bool ?? false
    }

    /// The app this executable belongs to, in the background and without its main window. LaunchServices starts it,
    /// so it is its own responsible process for permissions, not the assistant or the terminal.
    static func openApp() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = appBundle.map { ["-g", "-a", $0.bundlePath, "--args", "--mcp-launch"] }
            ?? ["-g", "-b", "com.lionheart.enshort", "--args", "--mcp-launch"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}
