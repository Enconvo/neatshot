import Cocoa
import ImageIO
import UniformTypeIdentifiers

struct VideoLookPreset: Codable, Equatable {
    var name: String
    var look: VideoLook

    static func save(name: String, look: VideoLook, in settings: AppSettings = .shared) throws {
        let value = try AppearancePreset(name: name, video: look).validated()
        var saved = settings.videoLookPresets.filter { $0.name != value.name }
        guard saved.count < BeautifyPreset.limit else { throw AppearancePreset.Failure.full }
        saved.append(VideoLookPreset(name: value.name, look: value.video!))
        settings.videoLookPresets = saved
    }
}

extension AppSettings {
    var videoLookPresets: [VideoLookPreset] {
        get {
            (defaults.data(forKey: "ENShot.VideoLookPresets").flatMap { try? JSONDecoder().decode([VideoLookPreset].self, from: $0) } ?? [])
                .filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.prefix(BeautifyPreset.limit)
                .map { VideoLookPreset(name: String($0.name.prefix(60)), look: $0.look.validated()) }
        }
        set {
            defaults.set(try? JSONEncoder().encode(Array(newValue.prefix(BeautifyPreset.limit))), forKey: "ENShot.VideoLookPresets")
            NotificationCenter.default.post(name: .settingsChanged, object: self)
        }
    }
}

/// A portable style with its background image embedded. It never refers to another machine's files.
struct AppearancePreset: Codable {
    static let fileExtension = "neatshotpreset"
    static let contentType = UTType(exportedAs: "com.lionheart.enshort.preset", conformingTo: .json)
    static let maxBytes = 12_000_000
    var version = 1
    var name: String
    var screenshot: BeautifyStyle?
    var video: VideoLook?

    enum Failure: LocalizedError {
        case invalid, full
        var errorDescription: String? {
            switch self {
            case .invalid: return L("This NeatShot preset can't be opened.")
            case .full: return L("Delete a preset to save another")
            }
        }
    }

    func validated() throws -> AppearancePreset {
        var result = self
        result.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard version == 1, !result.name.isEmpty, (screenshot == nil) != (video == nil) else { throw Failure.invalid }
        if let style = screenshot {
            guard style.isValid else { throw Failure.invalid }
            if let data = style.image {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Int,
                      let height = properties[kCGImagePropertyPixelHeight] as? Int,
                      width > 0, height > 0, max(width, height) <= 2400 else { throw Failure.invalid }
            }
        }
        if let video { result.video = video.validated() }
        return result
    }

    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(validated())
        guard data.count <= Self.maxBytes else { throw Failure.invalid }
        return data
    }

    static func read(_ url: URL) throws -> AppearancePreset {
        let file = url.resolvingSymlinksInPath()
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= maxBytes else { throw Failure.invalid }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count <= maxBytes else { throw Failure.invalid }
        return try JSONDecoder().decode(Self.self, from: data).validated()
    }

    /// An imported preset receives a free name; it never silently replaces a person's saved style.
    @discardableResult
    func install(in settings: AppSettings = .shared) throws -> AppearancePreset {
        var value = try validated()
        let names = screenshot != nil ? settings.beautifyPresets.map(\.name) : settings.videoLookPresets.map(\.name)
        guard names.count < BeautifyPreset.limit else { throw Failure.full }
        let baseName = value.name
        var suffix = 2
        while names.contains(value.name) { value.name = String(baseName.prefix(52)) + " (\(suffix))"; suffix += 1 }
        if let style = value.screenshot { settings.beautifyPresets += [BeautifyPreset(name: value.name, style: style)] }
        if let look = value.video { settings.videoLookPresets += [VideoLookPreset(name: value.name, look: look)] }
        return value
    }

    static func choose(in window: NSWindow?, screenshot: Bool, completion: @escaping (AppearancePreset) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [contentType, .json]
        panel.allowsMultipleSelection = false
        let chosen: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            open(url, screenshot: screenshot, completion: completion)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: chosen) } else { panel.begin(completionHandler: chosen) }
    }

    static func open(_ url: URL, screenshot: Bool? = nil, completion: ((AppearancePreset) -> Void)? = nil) {
        CaptureWork.run(pixels: 0, title: L("Loading…"), background: true, { Result { try read(url) } }) { result in
            do {
                let value = try result.get()
                if let screenshot, (value.screenshot != nil) != screenshot { throw Failure.invalid }
                let installed = try value.install()
                completion?(installed)
                Toast.show(L("Preset imported"), detail: installed.name)
            } catch { CaptureUI.show(error) }
        }
    }

    func export(in window: NSWindow?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.contentType]
        panel.nameFieldStringValue = FileNaming.name(template: "{title}", title: name) + "." + Self.fileExtension
        let save: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            CaptureWork.run(pixels: 0, title: L("Saving…"), background: true, { Result { try data().write(to: url, options: .atomic) } }) { result in
                if case .failure(let error) = result { CaptureUI.show(error) }
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: save) } else { panel.begin(completionHandler: save) }
    }
}
