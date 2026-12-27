import Foundation

/// `neatshot`, the command line: `NeatShot --cli <command> …`, or the executable run through a link named `neatshot`
/// (Settings › Automation › Install Command Line Tool). Each command becomes a call of the same command layer the MCP
/// server uses (`MCPTools`), relayed to the running app on the `.cli` channel; this process only parses and prints.
/// Its output is English and not localized, like other command-line tools.
enum NeatShotCLI {
    static let clientName = "NeatShot command line"

    /// The command and its arguments when `argv` (CommandLine.arguments) runs the command line; nil otherwise.
    static func commandArguments(_ argv: [String]) -> [String]? {
        if argv.count > 1, argv[1] == "--cli" { return Array(argv.dropFirst(2)) }
        if let first = argv.first, (first as NSString).lastPathComponent == "neatshot" { return Array(argv.dropFirst()) }
        return nil
    }

    // MARK: Parsing

    /// What a command asks for: a call relayed to the app, or text printed here (help, version, a usage error).
    enum Parsed {
        case call(Invocation)
        case local(stdout: String, stderr: String, status: Int32)
    }

    struct Invocation {
        var command: String
        var tool: String
        var arguments: [String: Any]
        var json: Bool
    }

    struct UsageError: Error {
        var message: String
        var command: String?
    }

    /// Options a command accepts: `flags` take no value, `values` take one.
    private struct Spec {
        var flags: Set<String> = []
        var values: Set<String> = []
    }

    /// A command's arguments after scanning: options by name (without dashes) and the rest in order.
    struct Scanned {
        var flags: Set<String> = []
        var values: [String: String] = [:]
        var positionals: [String] = []
        var help = false

        func value(_ name: String) -> String? { values[name] }
        func has(_ name: String) -> Bool { flags.contains(name) }
    }

    private static let shortNames = ["o": "output", "h": "help", "n": "limit", "q": "query"]

    /// Reads `--name value`, `--name=value`, `-o value` and flags; `--` ends the options.
    private static func scan(_ arguments: [String], _ spec: Spec, command: String) throws -> Scanned {
        var scanned = Scanned()
        var index = 0
        var optionsEnded = false
        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            if optionsEnded || argument == "-" || !argument.hasPrefix("-") || Double(argument) != nil {
                scanned.positionals.append(argument)
                continue
            }
            if argument == "--" { optionsEnded = true; continue }
            var name = argument.hasPrefix("--") ? String(argument.dropFirst(2)) : String(argument.dropFirst())
            var inline: String?
            if let equals = name.firstIndex(of: "=") {
                inline = String(name[name.index(after: equals)...])
                name = String(name[..<equals])
            }
            if !argument.hasPrefix("--") { name = shortNames[name] ?? name }
            if name == "help" { scanned.help = true; continue }
            if spec.flags.contains(name) {
                guard inline == nil else { throw UsageError(message: "--\(name) doesn't take a value.", command: command) }
                scanned.flags.insert(name)
            } else if spec.values.contains(name) {
                if let inline { scanned.values[name] = inline; continue }
                guard index < arguments.count else { throw UsageError(message: "--\(name) needs a value.", command: command) }
                scanned.values[name] = arguments[index]
                index += 1
            } else {
                throw UsageError(message: "Unknown option \(argument).", command: command)
            }
        }
        return scanned
    }

    static func parse(_ arguments: [String], cwd: String = FileManager.default.currentDirectoryPath) -> Parsed {
        do { return try parseOrThrow(arguments, cwd: cwd) } catch let error as UsageError {
            let hint = error.command.map { "Run 'neatshot \($0) --help' for its options." } ?? "Run 'neatshot help' for the commands."
            return .local(stdout: "", stderr: "neatshot: \(error.message)\n\(hint)\n", status: MCPErrorKind.usage.exitStatus)
        } catch {
            return .local(stdout: "", stderr: "neatshot: \(error)\n", status: MCPErrorKind.usage.exitStatus)
        }
    }

    private static let targetValues: Set<String> = ["display", "app", "title", "id", "rect"]
    private static let imageValues: Set<String> = ["output", "format"]

    private static func parseOrThrow(_ arguments: [String], cwd: String) throws -> Parsed {
        guard let command = arguments.first else { return .local(stdout: usage, stderr: "", status: 0) }
        let rest = Array(arguments.dropFirst())
        switch command {
        case "help", "--help", "-h":
            if let topic = rest.first {
                guard let text = help[topic] else { throw UsageError(message: "There's no command \"\(topic)\".", command: nil) }
                return .local(stdout: text, stderr: "", status: 0)
            }
            return .local(stdout: usage, stderr: "", status: 0)
        case "version", "--version":
            let scanned = try scan(rest, Spec(flags: ["json"]), command: command)
            if scanned.help { return helpOutput("version") }
            try noPositionals(scanned, command: "version")
            let version = MCPRelay.appVersion
            return .local(stdout: scanned.has("json") ? MCPJSON.string(["version": version]) + "\n" : "NeatShot \(version)\n", stderr: "", status: 0)
        case "capture": return try parseCapture(rest, cwd: cwd)
        case "ocr", "qr": return try parseRecognition(command, rest, cwd: cwd)
        case "record": return try parseRecord(rest, cwd: cwd)
        case "scroll":
            let scanned = try scan(rest, Spec(flags: ["json"], values: imageValues.union(["app", "title", "id", "max-seconds"])), command: command)
            if scanned.help { return helpOutput(command) }
            try noPositionals(scanned, command: command)
            var arguments = try windowArguments(scanned, command: command, required: false)
            try integer(scanned, "max-seconds", into: &arguments, as: "max_seconds", command: command)
            try imageOutput(scanned, into: &arguments, cwd: cwd, command: command)
            return call(command, "scrolling_capture", arguments, scanned)
        case "pin":
            let scanned = try scan(rest, Spec(flags: ["json", "clipboard"], values: ["capture"]), command: command)
            if scanned.help { return helpOutput(command) }
            var arguments = try imageSource(scanned, cwd: cwd, command: command, required: false)
            if scanned.has("clipboard") { arguments["clipboard"] = true }
            guard arguments.count == 1 else { throw UsageError(message: "Give one of FILE, --capture ID and --clipboard.", command: command) }
            return call(command, "pin_image", arguments, scanned)
        case "edit":
            let scanned = try scan(rest, Spec(flags: ["json"], values: ["capture"]), command: command)
            if scanned.help { return helpOutput(command) }
            return call(command, "open_in_editor", try imageSource(scanned, cwd: cwd, command: command, required: true), scanned)
        case "copy":
            let scanned = try scan(rest, Spec(flags: ["json"]), command: command)
            if scanned.help { return helpOutput(command) }
            guard scanned.positionals.count == 1 else { throw UsageError(message: "Give the capture id to copy.", command: command) }
            return call(command, "copy_to_clipboard", ["capture_id": scanned.positionals[0]], scanned)
        case "history":
            let scanned = try scan(rest, Spec(flags: ["json"], values: ["limit", "query"]), command: command)
            if scanned.help { return helpOutput(command) }
            try noPositionals(scanned, command: command)
            var arguments: [String: Any] = [:]
            try integer(scanned, "limit", into: &arguments, as: "limit", command: command)
            if let query = scanned.value("query") { arguments["query"] = query }
            return call(command, "list_recent_captures", arguments, scanned)
        case "displays":
            let scanned = try scan(rest, Spec(flags: ["json"]), command: command)
            if scanned.help { return helpOutput(command) }
            try noPositionals(scanned, command: command)
            return call(command, "list_displays", [:], scanned)
        case "phones":
            let scanned = try scan(rest, Spec(flags: ["json"]), command: command)
            if scanned.help { return helpOutput(command) }
            try noPositionals(scanned, command: command)
            return call(command, "list_phones", [:], scanned)
        case "windows":
            let scanned = try scan(rest, Spec(flags: ["json"], values: ["app"]), command: command)
            if scanned.help { return helpOutput(command) }
            try noPositionals(scanned, command: command)
            return call(command, "list_windows", scanned.value("app").map { ["app": $0] } ?? [:], scanned)
        case "open":
            let scanned = try scan(rest, Spec(flags: ["json"]), command: command)
            if scanned.help { return helpOutput(command) }
            guard scanned.positionals.count <= 1 else { throw UsageError(message: "Give one page: home, history or settings.", command: command) }
            let page = scanned.positionals.first ?? "home"
            guard ["home", "history", "settings"].contains(page) else { throw UsageError(message: "There's no page \"\(page)\"; use home, history or settings.", command: command) }
            return call(command, "open_window", ["page": page], scanned)
        default:
            throw UsageError(message: "There's no command \"\(command)\".", command: nil)
        }
    }

    private static func call(_ command: String, _ tool: String, _ arguments: [String: Any], _ scanned: Scanned) -> Parsed {
        .call(Invocation(command: command, tool: tool, arguments: arguments, json: scanned.has("json")))
    }

    private static func helpOutput(_ command: String) -> Parsed { .local(stdout: help[command] ?? usage, stderr: "", status: 0) }

    private static func noPositionals(_ scanned: Scanned, command: String) throws {
        if let extra = scanned.positionals.first { throw UsageError(message: "Unexpected argument \"\(extra)\".", command: command) }
    }

    private static func integer(_ scanned: Scanned, _ option: String, into arguments: inout [String: Any], as key: String, command: String) throws {
        guard let raw = scanned.value(option) else { return }
        guard let value = Int(raw) else { throw UsageError(message: "--\(option) needs a whole number, not \"\(raw)\".", command: command) }
        arguments[key] = value
    }

    /// An absolute, standardized path for one given on the command line.
    static func absolutePath(_ path: String, cwd: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded : (cwd as NSString).appendingPathComponent(expanded)
        return (absolute as NSString).standardizingPath
    }

    /// `-o FILE` and `--format`; with a file and no format, the format follows the file's extension.
    private static func imageOutput(_ scanned: Scanned, into arguments: inout [String: Any], cwd: String, command: String) throws {
        arguments["include_image"] = false
        var format = try scanned.value("format").map { raw -> String in
            switch raw.lowercased() {
            case "png": return "png"
            case "jpg", "jpeg": return "jpeg"
            default: throw UsageError(message: "--format must be png or jpg, not \"\(raw)\".", command: command)
            }
        }
        if let output = scanned.value("output") {
            guard !output.isEmpty, !output.hasSuffix("/") else { throw UsageError(message: "-o needs a file name.", command: command) }
            let path = absolutePath(output, cwd: cwd)
            arguments["output_path"] = path
            if format == nil, ["jpg", "jpeg"].contains((path as NSString).pathExtension.lowercased()) { format = "jpeg" }
        }
        if let format { arguments["format"] = format }
    }

    private static func windowArguments(_ scanned: Scanned, command: String, required: Bool) throws -> [String: Any] {
        var arguments: [String: Any] = [:]
        if let app = scanned.value("app") { arguments["app"] = app }
        if let title = scanned.value("title") { arguments["title"] = title }
        if let raw = scanned.value("id") {
            guard let id = Int(raw), id > 0 else { throw UsageError(message: "--id needs a window number from 'neatshot windows'.", command: command) }
            arguments["window_id"] = id
        }
        if required, arguments.isEmpty { throw UsageError(message: "Give --app NAME (with --title TEXT) or --id N for the window.", command: command) }
        return arguments
    }

    /// `screen`, `window` or `region` and the options that pick it, as the tools' target arguments.
    private static func targetArguments(_ kind: String, _ scanned: Scanned, command: String) throws -> [String: Any] {
        let allowed: Set<String>
        var arguments: [String: Any] = ["target": kind]
        switch kind {
        case "screen":
            allowed = ["display"]
            if let raw = scanned.value("display") {
                guard let id = Int(raw), id >= 0 else { throw UsageError(message: "--display needs a display id from 'neatshot displays'.", command: command) }
                arguments["display_id"] = id
            }
        case "window":
            allowed = ["app", "title", "id"]
            arguments.merge(try windowArguments(scanned, command: command, required: true)) { a, _ in a }
        case "region":
            allowed = ["rect"]
            guard let raw = scanned.value("rect") else { throw UsageError(message: "A region needs --rect x,y,width,height (points, from the top-left).", command: command) }
            let values = raw.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard values.count == 4, values.allSatisfy({ $0 != nil }) else {
                throw UsageError(message: "--rect needs four numbers: x,y,width,height.", command: command)
            }
            for (key, value) in zip(["x", "y", "width", "height"], values) { arguments[key] = value! }
        default:
            throw UsageError(message: "The target is screen, window or region, not \"\(kind)\".", command: command)
        }
        if let stray = targetValues.subtracting(allowed).sorted().first(where: { scanned.value($0) != nil }) {
            throw UsageError(message: "--\(stray) doesn't apply to \(kind).", command: command)
        }
        return arguments
    }

    /// FILE or `--capture ID`.
    private static func imageSource(_ scanned: Scanned, cwd: String, command: String, required: Bool) throws -> [String: Any] {
        var arguments: [String: Any] = [:]
        if scanned.positionals.count > 1 { throw UsageError(message: "Give one file.", command: command) }
        if let file = scanned.positionals.first { arguments["file_path"] = absolutePath(file, cwd: cwd) }
        if let id = scanned.value("capture") { arguments["capture_id"] = id }
        if arguments.count > 1 { throw UsageError(message: "Give a file or --capture ID, not both.", command: command) }
        if required, arguments.isEmpty { throw UsageError(message: "Give a file or --capture ID.", command: command) }
        return arguments
    }

    private static func parseCapture(_ rest: [String], cwd: String) throws -> Parsed {
        guard let mode = rest.first, !mode.hasPrefix("-") else {
            if rest.contains(where: { $0 == "--help" || $0 == "-h" }) { return helpOutput("capture") }
            throw UsageError(message: "Say what to capture: screen, window, region, area or phone.", command: "capture")
        }
        let options = Array(rest.dropFirst())
        let command = "capture"
        if mode == "area" {
            let scanned = try scan(options, Spec(flags: ["json", "clipboard"], values: imageValues.union(["delay", "timeout"])), command: command)
            if scanned.help { return helpOutput(command) }
            try noPositionals(scanned, command: command)
            var arguments: [String: Any] = [:]
            try integer(scanned, "delay", into: &arguments, as: "delay_seconds", command: command)
            try integer(scanned, "timeout", into: &arguments, as: "timeout_seconds", command: command)
            if scanned.has("clipboard") { arguments["copy_to_clipboard"] = true }
            try imageOutput(scanned, into: &arguments, cwd: cwd, command: command)
            return call(command, "capture_area_interactive", arguments, scanned)
        }
        if mode == "phone" {
            let scanned = try scan(options, Spec(flags: ["json", "clipboard", "no-history", "frame", "no-frame"], values: imageValues.union(["device"])),
                                   command: command)
            if scanned.help { return helpOutput(command) }
            try noPositionals(scanned, command: command)
            var arguments: [String: Any] = [:]
            if let device = scanned.value("device") { arguments["device"] = device }
            if scanned.has("frame") || scanned.has("no-frame") {
                guard !(scanned.has("frame") && scanned.has("no-frame")) else { throw UsageError(message: "Give --frame or --no-frame, not both.", command: command) }
                arguments["device_frame"] = scanned.has("frame")
            }
            if scanned.has("clipboard") { arguments["copy_to_clipboard"] = true }
            if scanned.has("no-history") {
                guard scanned.value("output") != nil || scanned.has("clipboard") else {
                    throw UsageError(message: "With --no-history, give -o FILE or --clipboard so the capture goes somewhere.", command: command)
                }
                arguments["save_to_history"] = false
            }
            try imageOutput(scanned, into: &arguments, cwd: cwd, command: command)
            return call(command, "capture_phone_screenshot", arguments, scanned)
        }
        let scanned = try scan(options, Spec(flags: ["json", "clipboard", "no-history", "cursor", "shadow", "no-shadow"],
                                             values: imageValues.union(targetValues).union(["delay"])), command: command)
        if scanned.help { return helpOutput(command) }
        try noPositionals(scanned, command: command)
        var arguments = try targetArguments(mode, scanned, command: command)
        if scanned.has("shadow") || scanned.has("no-shadow") {
            guard mode == "window" else { throw UsageError(message: "--shadow applies only to window captures.", command: command) }
            guard !(scanned.has("shadow") && scanned.has("no-shadow")) else { throw UsageError(message: "Give --shadow or --no-shadow, not both.", command: command) }
            arguments["shadow"] = scanned.has("shadow")
        }
        try integer(scanned, "delay", into: &arguments, as: "delay_seconds", command: command)
        if scanned.has("cursor") { arguments["include_cursor"] = true }
        if scanned.has("clipboard") { arguments["copy_to_clipboard"] = true }
        if scanned.has("no-history") {
            guard scanned.value("output") != nil || scanned.has("clipboard") else {
                throw UsageError(message: "With --no-history, give -o FILE or --clipboard so the capture goes somewhere.", command: command)
            }
            arguments["save_to_history"] = false
        }
        try imageOutput(scanned, into: &arguments, cwd: cwd, command: command)
        return call(command, "capture_screenshot", arguments, scanned)
    }

    private static func parseRecognition(_ command: String, _ rest: [String], cwd: String) throws -> Parsed {
        let scanned = try scan(rest, Spec(flags: ["json"], values: targetValues.union(["capture"])), command: command)
        if scanned.help { return helpOutput(command) }
        var arguments: [String: Any]
        if let first = scanned.positionals.first, ["screen", "window", "region"].contains(first), !FileManager.default.fileExists(atPath: absolutePath(first, cwd: cwd)) {
            guard scanned.positionals.count == 1, scanned.value("capture") == nil else {
                throw UsageError(message: "Give one of a target, a file and --capture ID.", command: command)
            }
            arguments = try targetArguments(first, scanned, command: command)
        } else {
            if let stray = targetValues.sorted().first(where: { scanned.value($0) != nil }) {
                throw UsageError(message: "--\(stray) needs a target: screen, window or region.", command: command)
            }
            arguments = try imageSource(scanned, cwd: cwd, command: command, required: true)
        }
        if command == "ocr" {
            if scanned.has("json") { arguments["include_boxes"] = true }
            return call(command, "recognize_text", arguments, scanned)
        }
        return call(command, "read_qr_codes", arguments, scanned)
    }

    private static func parseRecord(_ rest: [String], cwd: String) throws -> Parsed {
        let command = "record"
        guard let action = rest.first, !action.hasPrefix("-") else {
            if rest.contains(where: { $0 == "--help" || $0 == "-h" }) { return helpOutput(command) }
            throw UsageError(message: "Say start, stop, status, edit or export.", command: command)
        }
        let options = Array(rest.dropFirst())
        switch action {
        case "edit", "export":
            let values: Set<String> = action == "edit" ? ["capture", "set", "if-revision"] : ["capture", "output", "format", "resolution", "fps", "codec", "quality"]
            let scanned = try scan(options, Spec(flags: ["json"], values: values), command: command)
            if scanned.help { return helpOutput(command) }
            try noPositionals(scanned, command: command)
            guard let id = scanned.value("capture") else { throw UsageError(message: "Give --capture ID from 'neatshot history'.", command: command) }
            var arguments: [String: Any] = ["capture_id": id]
            if action == "edit" {
                if let file = scanned.value("set") {
                    let url = URL(fileURLWithPath: absolutePath(file, cwd: cwd)).resolvingSymlinksInPath()
                    let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard properties.isRegularFile == true, (properties.fileSize ?? Int.max) <= 1_000_000,
                          let edit = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
                        throw UsageError(message: "--set needs an edit JSON object in a regular file no larger than 1 MB.", command: command)
                    }
                    arguments["edit"] = edit
                    if let revision = scanned.value("if-revision") { arguments["expected_revision"] = revision }
                    return call(command, "set_video_edit", arguments, scanned)
                }
                guard scanned.value("if-revision") == nil else { throw UsageError(message: "--if-revision needs --set FILE.", command: command) }
                return call(command, "get_video_edit", arguments, scanned)
            }
            for key in ["format", "resolution", "codec", "quality"] { if let value = scanned.value(key) { arguments[key] = value } }
            try integer(scanned, "fps", into: &arguments, as: "fps", command: command)
            if let path = scanned.value("output") { arguments["output_path"] = absolutePath(path, cwd: cwd) }
            return call(command, "export_recording", arguments, scanned)
        case "start":
            let flags: Set<String> = ["json", "audio", "mic", "camera", "clicks", "keys", "gif"]
            let scanned = try scan(options, Spec(flags: flags, values: targetValues.union(["max-duration"])), command: command)
            if scanned.help { return helpOutput(command) }
            guard scanned.positionals.count <= 1 else { throw UsageError(message: "Give one target: screen, window or region.", command: command) }
            var arguments = try targetArguments(scanned.positionals.first ?? "screen", scanned, command: command)
            // Opt-in: what isn't asked for isn't recorded, whatever the app's own recording settings are.
            for (flag, key) in [("audio", "system_audio"), ("mic", "microphone"), ("camera", "camera"), ("clicks", "clicks"), ("keys", "keystrokes")] {
                arguments[key] = scanned.has(flag)
            }
            if scanned.has("gif") { arguments["format"] = "gif" }
            try integer(scanned, "max-duration", into: &arguments, as: "max_duration_seconds", command: command)
            return call(command, "start_screen_recording", arguments, scanned)
        case "stop":
            let scanned = try scan(options, Spec(flags: ["json"], values: ["output"]), command: command)
            if scanned.help { return helpOutput(command) }
            try noPositionals(scanned, command: command)
            var arguments: [String: Any] = [:]
            if let output = scanned.value("output") {
                guard !output.isEmpty, !output.hasSuffix("/") else { throw UsageError(message: "-o needs a file name.", command: command) }
                arguments["output_path"] = absolutePath(output, cwd: cwd)
            }
            return call(command, "stop_screen_recording", arguments, scanned)
        case "status":
            let scanned = try scan(options, Spec(flags: ["json"]), command: command)
            if scanned.help { return helpOutput(command) }
            try noPositionals(scanned, command: command)
            return call(command, "get_recording_status", [:], scanned)
        default:
            throw UsageError(message: "There's no 'record \(action)'; say start, stop, status, edit or export.", command: command)
        }
    }

    // MARK: Output

    struct Rendered: Equatable {
        var stdout: String
        var stderr: String
        var status: Int32
    }

    /// What the command prints for the app's answer.
    static func render(_ result: MCPToolResult, for invocation: Invocation) -> Rendered {
        if result.isError {
            return Rendered(stdout: "", stderr: "neatshot: \(result.text)\n", status: (result.errorKind ?? .failed).exitStatus)
        }
        let text = result.text
        let json = (try? MCPJSON.parse(Data(text.utf8))) as? [String: Any]
        if invocation.json { return Rendered(stdout: text + "\n", stderr: "", status: 0) }
        guard let json else {
            // Plain text: the recognized text.
            if text == "No text found." { return Rendered(stdout: "", stderr: "No text found.\n", status: 0) }
            return Rendered(stdout: text.hasSuffix("\n") ? text : text + "\n", stderr: "", status: 0)
        }
        var note = (json["note"] as? String).map { $0 + "\n" } ?? ""
        if let error = json["error"] as? String { note += error + "\n" }
        let lines: [String]
        switch invocation.tool {
        case "capture_screenshot", "capture_area_interactive", "scrolling_capture", "get_capture", "stop_screen_recording", "capture_phone_screenshot":
            if let path = json["output_path"] as? String ?? json["path"] as? String {
                lines = [path]
            } else {
                lines = []
                if json["copied_to_clipboard"] as? Bool == true { note += "Copied to the clipboard.\n" }
            }
        case "read_qr_codes":
            let codes = (json["codes"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
            if codes.isEmpty { note += "No QR codes found.\n" }
            lines = codes
        case "list_recent_captures":
            let captures = json["captures"] as? [[String: Any]] ?? []
            if captures.isEmpty { note += "No captures found.\n" }
            lines = captures.map { capture in
                [capture["id"] as? String ?? "", capture["date"] as? String ?? "", capture["kind"] as? String ?? "",
                 capture["title"] as? String ?? "", capture["path"] as? String ?? ""].joined(separator: "\t")
            }
        case "list_displays":
            lines = (json["displays"] as? [[String: Any]] ?? []).map { display in
                let frame = display["frame"] as? [String: Any] ?? [:]
                let scale = (display["scale"] as? Double).map { String(format: "%gx", $0) } ?? ""
                return ["\(display["id"] as? Int ?? 0)", display["name"] as? String ?? "", Self.frameText(frame), scale,
                        display["main"] as? Bool == true ? "main" : ""].joined(separator: "\t")
                    .trimmingCharacters(in: .whitespaces)
            }
        case "list_windows":
            let windows = json["windows"] as? [[String: Any]] ?? []
            if windows.isEmpty { note += "No windows found.\n" }
            lines = windows.map { window in
                ["\(window["id"] as? Int ?? 0)", window["app"] as? String ?? "", window["title"] as? String ?? "",
                 Self.frameText(window["frame"] as? [String: Any] ?? [:])].joined(separator: "\t")
            }
        case "list_phones":
            let phones = json["phones"] as? [[String: Any]] ?? []
            if phones.isEmpty { note += "No phones connected.\n" }
            lines = phones.map { phone in
                let size = (phone["pixel_width"] as? Int).map { "\($0)x\(phone["pixel_height"] as? Int ?? 0)" } ?? ""
                return [phone["id"] as? String ?? "", phone["name"] as? String ?? "", phone["kind"] as? String ?? "",
                        phone["connection"] as? String ?? "", size, phone["ready"] as? Bool == false ? "not allowed yet" : ""]
                    .joined(separator: "\t").trimmingCharacters(in: .whitespaces)
            }
        case "pin_image": lines = ["Pinned."]
        case "open_in_editor": lines = [json["capture_id"] as? String].compactMap { $0 }
        case "copy_to_clipboard": lines = ["Copied to the clipboard."]
        case "start_screen_recording": lines = ["Recording. Stop it with: neatshot record stop"]
        case "get_video_edit", "set_video_edit": lines = [MCPJSON.string(json["edit"] ?? [:])]
        case "export_recording": lines = [json["path"] as? String].compactMap { $0 }
        case "get_recording_status":
            var status = json["state"] as? String ?? "idle"
            if let elapsed = json["elapsed_seconds"] as? Double { status += String(format: "\t%.1f s", elapsed) }
            if let by = json["started_by"] as? String { status += "\tstarted by \(by)" }
            lines = [status]
        case "open_window": lines = []
        default: lines = [text]
        }
        return Rendered(stdout: lines.map { $0 + "\n" }.joined(), stderr: note, status: 0)
    }

    /// "1440x900 at 0,0" from a frame.
    private static func frameText(_ frame: [String: Any]) -> String {
        func value(_ key: String) -> String { (frame[key] as? Double).map { String(format: "%g", $0) } ?? "?" }
        return "\(value("width"))x\(value("height")) at \(value("x")),\(value("y"))"
    }

    // MARK: Running

    static func run(_ arguments: [String], relay: MCPRelay = MCPRelay(socketPath: MCPSocket.defaultPath),
                    cwd: String = FileManager.default.currentDirectoryPath) -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        let rendered: Rendered
        switch parse(arguments, cwd: cwd) {
        case .local(let stdout, let stderr, let status): rendered = Rendered(stdout: stdout, stderr: stderr, status: status)
        case .call(let invocation):
            rendered = render(relay.callNow(invocation.tool, invocation.arguments, clientName, channel: .cli), for: invocation)
        }
        if !rendered.stdout.isEmpty { FileHandle.standardOutput.write(Data(rendered.stdout.utf8)) }
        if !rendered.stderr.isEmpty { FileHandle.standardError.write(Data(rendered.stderr.utf8)) }
        ProcessMode.reportSelfCheck()
        return rendered.status
    }

    // MARK: Help

    static let commands = ["capture", "ocr", "qr", "record", "scroll", "pin", "edit", "copy", "history", "displays", "windows", "phones", "open", "version"]

    static let usage = """
    neatshot: NeatShot from the command line. NeatShot must be running, or it is opened in the background,
    with Settings › Automation › "Allow AI assistants and the command line" turned on.

    Usage: neatshot <command> [options]

    Commands:
      capture screen|window|region|area|phone  Take a screenshot of the Mac or a connected phone
      ocr <target|FILE|--capture ID>      Read the text in a screenshot, image file or capture
      qr <target|FILE|--capture ID>       Read QR codes and barcodes
      record start|stop|status|edit|export Record and edit videos
      scroll                              Scrolling capture of a window
      pin FILE|--capture ID|--clipboard   Pin an image on screen
      edit FILE|--capture ID              Open an image or capture in the editor
      copy ID                             Copy a capture to the clipboard
      history                             List recent captures
      displays                            List displays
      windows                             List windows on screen
      phones                              List connected phones
      open [home|history|settings]        Open a NeatShot window
      version                             Print the version
      help [command]                      Show help

    Most commands take --json for machine-readable output. Coordinates are points from the top-left of the main display.
    Exit status: 0 ok, 1 error, 2 usage, 3 permission missing, 4 turned off in Settings, 5 NeatShot not reachable.

    """

    static let help: [String: String] = [
        "capture": """
        Usage: neatshot capture screen [--display ID]
               neatshot capture window --app NAME [--title TEXT] | --id N [--shadow | --no-shadow]
               neatshot capture region --rect x,y,width,height
               neatshot capture area [--timeout S]
               neatshot capture phone [--device ID|NAME] [--frame | --no-frame]

        Takes a screenshot, saves it to history and prints its path. "area" lets you select the area on screen
        and waits until you finish (or cancel, exit status 1).

        Options:
          -o, --output FILE   Also write the image to FILE (the format follows its extension)
          --format png|jpg    Image format for -o (default png)
          --delay S           Wait S seconds first (0-10)
          --clipboard         Also copy it to the clipboard
          --no-history        Don't save it to history (needs -o or --clipboard; not for area)
          --cursor            Include the pointer (not for area)
          --shadow            Keep the window's shadow (window only; default off)
          --timeout S         For area: how long to wait for the selection (5-600, default 120)
          --device ID|NAME    For phone: a phone from 'neatshot phones' (default the only or first one)
          --frame, --no-frame For phone: draw a device frame or not (default: the Phone window's setting)
          --json              Print the capture's details as JSON

        """,
        "ocr": """
        Usage: neatshot ocr screen|window|region [target options] [--json]
               neatshot ocr FILE [--json]
               neatshot ocr --capture ID [--json]

        Prints the text in the screen, a window, a region, an image file or a capture from history.
        Target options are those of 'neatshot capture': --display ID, --app NAME, --title TEXT, --id N, --rect x,y,w,h.

        Options:
          --capture ID   A capture from 'neatshot history'
          --json         Print text blocks with their positions as JSON

        """,
        "qr": """
        Usage: neatshot qr screen|window|region [target options] [--json]
               neatshot qr FILE [--json]
               neatshot qr --capture ID [--json]

        Prints the QR codes and barcodes found, one per line.
        Target options are those of 'neatshot capture': --display ID, --app NAME, --title TEXT, --id N, --rect x,y,w,h.

        Options:
          --capture ID   A capture from 'neatshot history'
          --json         Print the codes with their positions as JSON

        """,
        "record": """
        Usage: neatshot record start [screen|window|region] [target options] [--audio] [--mic] [--camera] [--clicks] [--keys]
               neatshot record stop [-o FILE]
               neatshot record edit --capture ID [--set edit.json] [--if-revision REVISION] [--json]
               neatshot record export --capture ID [-o FILE] [--format mp4|gif] [--resolution original|1080p|720p|480p]
                                      [--fps 15|30|60|120] [--codec h264|hevc] [--quality high|standard|small]
               neatshot record status [--json]

        Records the screen (default the main display) until 'neatshot record stop', which prints the recording's path.
        Needs "Allow screen recording from AI assistants" in Settings › Automation as well.
        Target options are those of 'neatshot capture': --display ID, --app NAME, --title TEXT, --id N, --rect x,y,w,h.

        Options for start (each is off unless given):
          --audio            Record system audio
          --mic              Record the microphone
          --camera           Show the camera
          --clicks           Show clicks
          --keys             Show keystrokes
          --gif              Make a GIF instead of a video
          --max-duration S   Stop after S seconds (1-3600, default 300)
        Options for stop:
          -o, --output FILE  Also copy the recording to FILE

        """,
        "scroll": """
        Usage: neatshot scroll [--app NAME [--title TEXT] | --id N] [--max-seconds S] [-o FILE]

        Scrolls the window under the pointer (or the given window) by itself, stitches the frames, saves the
        capture to history and prints its path when done. Needs Accessibility permission for NeatShot.

        Options:
          --max-seconds S     Stop scrolling after S seconds (5-600, default 90)
          -o, --output FILE   Also write the image to FILE
          --format png|jpg    Image format for -o
          --json              Print the capture's details as JSON

        """,
        "pin": """
        Usage: neatshot pin FILE | --capture ID | --clipboard

        Pins an image file, a capture from history or the clipboard's image on screen.

        """,
        "edit": """
        Usage: neatshot edit FILE | --capture ID

        Opens an image file (added to history) or a capture in NeatShot's editor.

        """,
        "copy": """
        Usage: neatshot copy ID

        Copies a capture from 'neatshot history' to the clipboard.

        """,
        "history": """
        Usage: neatshot history [--limit N] [--query TEXT] [--json]

        Lists recent captures, newest first: id, date, kind, title and path, separated by tabs.

        Options:
          -n, --limit N       How many (1-100, default 20)
          -q, --query TEXT    Only captures whose title, app or recognized text matches
          --json              Print them as JSON

        """,
        "displays": """
        Usage: neatshot displays [--json]

        Lists displays: id, name, size and position in points, scale, and which one is the main display.

        """,
        "windows": """
        Usage: neatshot windows [--app NAME] [--json]

        Lists windows on screen, front to back: id, app, title, size and position in points.

        """,
        "phones": """
        Usage: neatshot phones [--json]

        Lists connected phones: id, name, kind, connection and screen size, separated by tabs. iPhones and iPads
        need a cable and Trust; Android phones need USB debugging and adb.

        """,
        "open": """
        Usage: neatshot open [home|history|settings]

        Opens a NeatShot window.

        """,
        "version": """
        Usage: neatshot version [--json]

        Prints NeatShot's version.

        """,
    ]
}
