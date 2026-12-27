import Cocoa
import CryptoKit

/// Partial edits are checked against the model's actual encoded values: its tolerant persistence decoder must not
/// turn a misspelled field, a wrong type or an out-of-range value into a successful automation write.
enum VideoEditJSON {
    static func data(_ edit: VideoEdit) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return try encoder.encode(edit)
    }

    static func object(_ edit: VideoEdit) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: data(edit)) as! [String: Any]
    }

    static func revision(_ edit: VideoEdit) throws -> String {
        try SHA256.hash(data: data(edit)).map { String(format: "%02x", $0) }.joined()
    }

    static func applying(_ data: Data, to current: VideoEdit, duration: Double) throws -> VideoEdit {
        guard let patch = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MCPArgumentError(message: "\"edit\" must be an object.")
        }
        func merge(_ base: [String: Any], _ patch: [String: Any]) -> [String: Any] {
            var merged = base
            for (key, value) in patch {
                if let nested = value as? [String: Any] { merged[key] = merge(base[key] as? [String: Any] ?? [:], nested) }
                else { merged[key] = value }
            }
            return merged
        }
        let merged = merge(try object(current), patch)
        let decoded = try JSONDecoder().decode(VideoEdit.self, from: JSONSerialization.data(withJSONObject: merged))
        let normalized = decoded.clamped(duration: duration)
        var canonical = try object(normalized)
        // An explicit end at the video's end is stored as nil by the editor.
        if let end = patch["end"].flatMap(MCPJSON.number), abs(end - duration) < 0.0005 { canonical["end"] = end }
        try check(patch, against: canonical, model: normalized, path: "edit")
        return normalized
    }

    private static func unwrapped(_ value: Any?) -> Any? {
        guard let value else { return nil }
        let mirror = Mirror(reflecting: value)
        return mirror.displayStyle == .optional ? mirror.children.first.flatMap { unwrapped($0.value) } : value
    }

    private static func check(_ requested: Any, against actual: Any?, model: Any?, path: String) throws {
        func invalid() -> MCPArgumentError { MCPArgumentError(message: "Invalid or unsupported value at \(path). Get the current edit and use its field names, types and supported ranges.") }
        if requested is NSNull { guard actual == nil || actual is NSNull else { throw invalid() }; return }
        guard let actual else { throw invalid() }
        if let fields = requested as? [String: Any] {
            guard let values = actual as? [String: Any], let model = unwrapped(model) else { throw invalid() }
            let children = Dictionary(uniqueKeysWithValues: Mirror(reflecting: model).children.compactMap { child in child.label.map { ($0, child.value) } })
            for (key, value) in fields {
                guard values[key] != nil || children[key] != nil else { throw MCPArgumentError(message: "Unknown edit field: \(path).\(key)") }
                try check(value, against: values[key], model: children[key], path: path + "." + key)
            }
        } else if let items = requested as? [Any] {
            guard let values = actual as? [Any], items.count == values.count else { throw invalid() }
            let children = unwrapped(model).map { Array(Mirror(reflecting: $0).children.map(\.value)) } ?? []
            for index in items.indices {
                try check(items[index], against: values[index], model: children.indices.contains(index) ? children[index] : nil, path: path + "[\(index)]")
            }
        } else if MCPJSON.isBool(requested) || MCPJSON.isBool(actual) {
            guard MCPJSON.isBool(requested), MCPJSON.isBool(actual), (requested as? Bool) == (actual as? Bool) else { throw invalid() }
        } else if let number = MCPJSON.number(requested) {
            guard let value = MCPJSON.number(actual), abs(number - value) < 0.000001 else { throw invalid() }
        } else {
            if let id = unwrapped(model) as? UUID, let text = requested as? String, UUID(uuidString: text) == id { return }
            guard let text = requested as? String, text == actual as? String else { throw invalid() }
        }
    }
}

extension MCPToolbox {
    func videoEdit(_ id: UUID, patch: Data? = nil, expectedRevision: String? = nil, completion: @escaping (MCPToolResult) -> Void) {
        withVideo(id, completion: completion) { [self] url, info in
            do {
                var edit = store.videoEdit(for: id)
                if let expectedRevision, expectedRevision != (try VideoEditJSON.revision(edit)) {
                    throw MCPArgumentError(message: "The edit changed since it was read. Call get_video_edit again, then apply the change to that revision.")
                }
                if let patch {
                    edit = try VideoEditJSON.applying(patch, to: edit, duration: info.duration)
                    try store.setVideoEdit(edit, for: id)
                }
                completion(.json(["capture_id": id.uuidString, "edit": try VideoEditJSON.object(edit), "revision": try VideoEditJSON.revision(edit),
                                  "duration": info.duration, "pixel_width": Int(info.pixelSize.width), "pixel_height": Int(info.pixelSize.height)]))
            } catch { completion(.error((error as? MCPArgumentError)?.message ?? error.localizedDescription, kind: .usage)) }
        }
    }

    private func withVideo(_ id: UUID, completion: @escaping (MCPToolResult) -> Void, body: @escaping (URL, VideoFileInfo) -> Void) {
        guard store.entry(id)?.kind == .recording, let url = store.videoURL(for: id),
              (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            completion(.error("This capture isn't an available recording.")); return
        }
        VideoExport.info(of: url) { [self] result in
            do {
                let info = try result.get()
                guard store.entry(id)?.kind == .recording else { throw CocoaError(.fileNoSuchFile) }
                body(url, info)
            } catch { completion(.error(error.localizedDescription)) }
        }
    }

    func exportRecording(_ id: UUID, options: MCPVideoExportOptions, completion: @escaping (MCPToolResult) -> Void) {
        withVideo(id, completion: completion) { [self] url, info in
            do {
                if options.fps == 120, info.framesPerSecond < 90 { throw MCPArgumentError(message: "120 fps export needs a recording made at 120 fps.") }
                let edit = store.videoEdit(for: id).clamped(duration: info.duration)
                let revision = try VideoEditJSON.revision(edit)
                let events = edit.usesEvents ? store.recordingEvents(for: id) : nil
                let moves = VideoSceneRenderer(edit: edit, sourceSize: info.pixelSize, duration: info.duration, events: events).movesBetweenFrames
                var settings = VideoExportSettings()
                settings.format = options.format == "gif" ? .gif : .video
                let resolutions: [String: VideoResolution] = ["1080p": .hd1080, "720p": .hd720, "480p": .sd480]
                settings.resolution = resolutions[options.resolution] ?? .original
                settings.framesPerSecond = options.fps ?? (options.format == "gif" ? 15 : VideoExportSettings.frameRate(recorded: info.framesPerSecond, moves: moves))
                settings.codec = options.codec == "hevc" ? .hevc : .h264
                settings.quality = VideoQuality(rawValue: options.quality) ?? .standard
                if let path = options.outputPath, FileManager.default.fileExists(atPath: path) {
                    throw MCPArgumentError(message: "The output file already exists. Choose another path; existing files are never overwritten.")
                }
                let output = VideoExport.temporaryURL(name: store.entry(id)?.title ?? "Recording", extension: options.format)
                let release = CaptureWork.hold()
                VideoExport.export(from: url, edit: edit, events: events, settings: settings, to: output) { result in
                    switch result {
                    case .failure(let error): release(); completion(.error(error.localizedDescription))
                    case .success(let exported):
                        DispatchQueue.global(qos: .userInitiated).async {
                            let copied = Result { () throws -> URL in
                                guard let path = options.outputPath else { return exported }
                                let target = URL(fileURLWithPath: path)
                                // copyItem refuses an existing path, including the source recording; no file is overwritten.
                                try FileManager.default.copyItem(at: exported, to: target)
                                return target
                            }
                            DispatchQueue.main.async {
                                release()
                                do { completion(.json(["capture_id": id.uuidString, "path": try copied.get().path, "format": options.format,
                                                       "duration": VideoTimeMap(edit: edit, duration: info.duration).duration, "revision": revision])) }
                                catch { completion(.error(error.localizedDescription)) }
                            }
                        }
                    }
                }
            } catch { completion(.error((error as? MCPArgumentError)?.message ?? error.localizedDescription, kind: .usage)) }
        }
    }
}
