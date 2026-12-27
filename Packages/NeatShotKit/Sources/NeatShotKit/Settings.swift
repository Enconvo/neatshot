import Cocoa
import UniformTypeIdentifiers

extension Notification.Name {
    static let settingsChanged = Notification.Name("ENShot.SettingsChanged")
}

enum OverlayCorner: String, CaseIterable { case bottomRight, bottomLeft, topRight, topLeft
    var title: String {
        switch self {
        case .bottomRight: L("Bottom Right")
        case .bottomLeft: L("Bottom Left")
        case .topRight: L("Top Right")
        case .topLeft: L("Top Left")
        }
    }
    var isRight: Bool { self == .bottomRight || self == .topRight }
    var isTop: Bool { self == .topRight || self == .topLeft }
}

/// The quick overlay's cards: Standard, or Compact, smaller over what you're working on.
enum QuickOverlaySize: String, CaseIterable { case standard, compact
    var title: String { self == .standard ? L("Standard") : L("Compact") }
}

enum ImageFormat: String, CaseIterable {
    case png, jpeg, heic, webp
    var title: String { switch self { case .png: "PNG"; case .jpeg: "JPEG"; case .heic: "HEIC"; case .webp: "WebP" } }
    var fileExtension: String { switch self { case .png: "png"; case .jpeg: "jpg"; case .heic: "heic"; case .webp: "webp" } }
    var type: UTType { switch self { case .png: .png; case .jpeg: .jpeg; case .heic: .heic; case .webp: .webP } }
}

/// User preferences, persisted in UserDefaults. Every change posts `.settingsChanged`.
/// Values of the wrong type or out of range (an old version, `defaults write`) read as the default.
final class AppSettings {
    static let shared = AppSettings()
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    // Separate, explicit consent; existing installations keep both off when upgrading.
    var sendsUsageStatistics: Bool { get { bool("SendsUsageStatistics", false) } set { set(newValue, "SendsUsageStatistics") } }
    var sendsCrashReports: Bool { get { bool("SendsCrashReports", false) } set { set(newValue, "SendsCrashReports") } }

    private func key(_ name: String) -> String { "ENShot." + name }
    private func bool(_ name: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key(name)) as? Bool ?? fallback }
    private func int(_ name: String, _ fallback: Int, in range: ClosedRange<Int>) -> Int {
        guard let value = defaults.object(forKey: key(name)) as? Int, range.contains(value) else { return fallback }
        return value
    }
    private func set(_ value: Any?, _ name: String, notifies: Bool = true) {
        if let value { defaults.set(value, forKey: key(name)) } else { defaults.removeObject(forKey: key(name)) }
        if notifies { NotificationCenter.default.post(name: .settingsChanged, object: self) }
    }

    // MARK: After capture
    var copyAfterCapture: Bool { get { bool("CopyAfterCapture", true) } set { set(newValue, "CopyAfterCapture") } }
    var showQuickOverlay: Bool { get { bool("ShowQuickOverlay", true) } set { set(newValue, "ShowQuickOverlay") } }
    var saveAfterCapture: Bool { get { bool("SaveAfterCapture", false) } set { set(newValue, "SaveAfterCapture") } }
    var openEditorAfterCapture: Bool { get { bool("OpenEditorAfterCapture", false) } set { set(newValue, "OpenEditorAfterCapture") } }
    var overlayCorner: OverlayCorner {
        get { OverlayCorner(rawValue: defaults.string(forKey: key("OverlayCorner")) ?? "") ?? .bottomRight }
        set { set(newValue.rawValue, "OverlayCorner") }
    }
    var overlaySize: QuickOverlaySize {
        get { QuickOverlaySize(rawValue: defaults.string(forKey: key("OverlaySize")) ?? "") ?? .standard }
        set { set(newValue.rawValue, "OverlaySize") }
    }
    /// Seconds until the quick overlay hides itself; 0 keeps it until closed.
    var overlayAutoHide: TimeInterval {
        get {
            guard let seconds = defaults.object(forKey: key("OverlayAutoHide")) as? Double, seconds.isFinite, (0...3_600).contains(seconds) else { return 6 }
            return seconds
        }
        set { set(newValue, "OverlayAutoHide") }
    }
    var showCursor: Bool { get { bool("ShowCursor", false) } set { set(newValue, "ShowCursor") } }
    var showCaptureHints: Bool { get { bool("ShowCaptureHints", true) } set { set(newValue, "ShowCaptureHints") } }
    /// Off: the capture overlay is transparent over the live screen, which is captured when the selection is finished.
    var freezesScreenWhileSelecting: Bool { get { bool("FreezeScreen", true) } set { set(newValue, "FreezeScreen") } }

    // MARK: Saving
    var imageFormat: ImageFormat {
        get { ImageFormat(rawValue: defaults.string(forKey: key("ImageFormat")) ?? "") ?? .png }
        set { set(newValue.rawValue, "ImageFormat") }
    }
    var saveFolder: URL {
        get {
            // Only a full path: a relative one would resolve against whatever the current directory is.
            if let path = (defaults.object(forKey: key("SaveFolder")) as? String).map({ ($0 as NSString).expandingTildeInPath }),
               path.hasPrefix("/"), !path.contains("\0") {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return Self.defaultFolder(in: FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0])
        }
        set { set(newValue.path, "SaveFolder") }
    }

    /// The "NeatShot" folder in `parent`, or the "ENShot" folder there that an earlier version already saved to:
    /// its captures stay where they are rather than being split across two folders.
    static func defaultFolder(in parent: URL) -> URL {
        let legacy = parent.appendingPathComponent("ENShot", isDirectory: true)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: legacy.path, isDirectory: &isDirectory), isDirectory.boolValue { return legacy }
        return parent.appendingPathComponent("NeatShot", isDirectory: true)
    }
    var filenameTemplate: String {
        get {
            guard let template = defaults.object(forKey: key("FilenameTemplate")) as? String, !template.isEmpty else { return FileNaming.defaultTemplate }
            return String(template.prefix(1_000))
        }
        set { set(newValue.isEmpty ? nil : newValue, "FilenameTemplate") }
    }
    /// Keep Retina pixels when exporting (otherwise export at point size).
    var saveAtFullResolution: Bool { get { bool("SaveFullResolution", true) } set { set(newValue, "SaveFullResolution") } }
    /// Saved and dragged images in sRGB rather than the display's colors (Display P3 on most Macs). Off by default.
    var convertsToSRGB: Bool { get { bool("ConvertToSRGB", false) } set { set(newValue, "ConvertToSRGB") } }

    // MARK: After recording
    /// What happens once a screen recording is finished (Settings › Recording). How to record is `recordingOptions`.
    var recordingShowsQuickOverlay: Bool { get { bool("RecordingShowsQuickOverlay", true) } set { set(newValue, "RecordingShowsQuickOverlay") } }
    /// Saves a copy into `recordingFolder`, named by `recordingFilenameTemplate`.
    var recordingSavesToFolder: Bool { get { bool("RecordingSavesToFolder", true) } set { set(newValue, "RecordingSavesToFolder") } }
    var recordingCopiesToClipboard: Bool { get { bool("RecordingCopiesToClipboard", false) } set { set(newValue, "RecordingCopiesToClipboard") } }
    var recordingOpensEditor: Bool { get { bool("RecordingOpensEditor", false) } set { set(newValue, "RecordingOpensEditor") } }
    /// File name of saved recordings, with the tokens of `FileNaming`; empty uses `FileNaming.defaultRecordingTemplate`.
    var recordingFilenameTemplate: String {
        get {
            guard let template = defaults.object(forKey: key("RecordingFilenameTemplate")) as? String, !template.isEmpty else { return FileNaming.defaultRecordingTemplate }
            return String(template.prefix(1_000))
        }
        set { set(newValue.isEmpty ? nil : newValue, "RecordingFilenameTemplate") }
    }

    // MARK: Annotation
    /// The color every tool starts with. Choosing it again in Settings is every tool's color again.
    var annotationColorIndex: Int {
        get { int("AnnotationColor", 0, in: 0...(Theme.palette.count - 1)) }
        set {
            annotationToolStyles = annotationToolStyles.mapValues { var style = $0; style.color = nil; return style }
            set(newValue, "AnnotationColor")
        }
    }
    var annotationColor: NSColor { Theme.palette[annotationColorIndex].color }
    /// The size every tool starts with; like the color, choosing it in Settings is every tool's size again.
    var annotationSize: StrokeSize {
        get { StrokeSize(rawValue: defaults.object(forKey: key("AnnotationSize")) as? Int ?? 1) ?? .medium }
        set {
            annotationToolStyles = annotationToolStyles.mapValues { var style = $0; style.size = nil; style.fontSize = nil; return style }
            set(newValue.rawValue, "AnnotationSize")
        }
    }
    /// What each tool last drew with in the editor, by `AnnotationTool.rawValue`, so the next editor starts with it.
    /// A tool without one starts from `annotationColor` and `annotationSize`. Values that don't read are left out.
    var annotationToolStyles: [Int: AnnotationToolStyle] {
        get {
            guard let data = defaults.data(forKey: key("AnnotationToolStyles")),
                  let styles = try? JSONDecoder().decode([Int: AnnotationToolStyle].self, from: data) else { return [:] }
            return styles.filter { AnnotationTool(rawValue: $0.key) != nil }.mapValues { stored in
                var style = stored
                if let hex = style.color, NSColor(hexString: hex) == nil { style.color = nil }
                if let points = style.fontSize, !(points.isFinite && AnnotationItem.fontSizes.contains(points)) { style.fontSize = nil }
                return style
            }
        }
        // Saved on every style change in the editor: no settings notification.
        set { set(newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue), "AnnotationToolStyles", notifies: false) }
    }
    /// The smart highlighter: a highlighter stroke drawn along a line of text snaps to it (`SmartHighlighter`).
    var highlighterSnapsToText: Bool { get { bool("HighlighterSnapsToText", true) } set { set(newValue, "HighlighterSnapsToText") } }
    /// Speak After Each Shape (`SpokenLabels`): the microphone listens after each shape. Only a click asks macOS for it.
    var speaksAfterEachShape: Bool { get { bool("SpeakAfterEachShape", true) } set { set(newValue, "SpeakAfterEachShape") } }
    /// Its background picture is kept in a file (`beautifyImages`), named under BeautifyImageFile.
    var defaultBeautify: BeautifyStyle {
        // A style out of range would make every capture it is applied to fail validation.
        get { defaults.data(forKey: key("Beautify")).flatMap { try? JSONDecoder().decode(BeautifyStyle.self, from: $0) }
            .map { beautifyImages.restoring($0, from: defaults.string(forKey: key("BeautifyImageFile"))) }.flatMap { $0.isValid ? $0 : nil } ?? .presets[0].style }
        set {
            let stored = beautifyImages.storing(newValue)
            set(stored.file, "BeautifyImageFile", notifies: false)
            set(try? JSONEncoder().encode(stored.style), "Beautify")
            keepBeautifyImages()
        }
    }
    var autoApplyBeautify: Bool { get { bool("AutoApplyBeautify", false) } set { set(newValue, "AutoApplyBeautify") } }
    /// With `autoApplyBeautify`: only window captures get it, so area, full-screen and scrolling captures stay plain.
    var autoBeautifiesWindowsOnly: Bool {
        get { bool("AutoApplyBeautifyWindowsOnly", false) } set { set(newValue, "AutoApplyBeautifyWindowsOnly") }
    }
    /// Whether a new capture of `kind` gets the default Beautify.
    func autoBeautifies(_ kind: CaptureKind?) -> Bool { autoApplyBeautify && (!autoBeautifiesWindowsOnly || kind == .window) }
    /// Backgrounds saved under a name in the editor, after the built-in presets. Their pictures are kept in files too.
    var beautifyPresets: [BeautifyPreset] {
        get { (defaults.data(forKey: key("BeautifyPresets")).flatMap { try? JSONDecoder().decode([BeautifyImageFiles.Preset].self, from: $0) } ?? [])
            .map { BeautifyPreset(name: $0.name, style: beautifyImages.restoring($0.style, from: $0.imageFile)) }.filter { $0.style.isValid } }
        set {
            let stored = newValue.prefix(BeautifyPreset.limit).map { preset -> BeautifyImageFiles.Preset in
                let kept = beautifyImages.storing(preset.style)
                return BeautifyImageFiles.Preset(name: preset.name, style: kept.style, imageFile: kept.file)
            }
            set(try? JSONEncoder().encode(stored), "BeautifyPresets")
            keepBeautifyImages()
        }
    }

    // MARK: History
    /// Days to keep history; 0 keeps everything.
    var retentionDays: Int { get { int("RetentionDays", 0, in: 0...36_500) } set { set(max(0, newValue), "RetentionDays") } }

    // MARK: Automation
    var allowURLAutomation: Bool { get { bool("AllowURLAutomation", false) } set { set(newValue, "AllowURLAutomation") } }
    /// Whether links that capture the full screen, record steps, pin the clipboard or open history ask first.
    var confirmUnattendedURLActions: Bool {
        get { bool("ConfirmUnattendedURLActions", true) } set { set(newValue, "ConfirmUnattendedURLActions") }
    }

    // MARK: AI assistants (MCP)
    /// Whether AI assistants may use NeatShot's tools through `NeatShot --mcp`; NeatShot listens only while this is on.
    var allowMCP: Bool { get { bool("AllowMCP", false) } set { set(newValue, "AllowMCP") } }
    /// Whether they may also start screen recordings.
    var allowMCPRecording: Bool { get { bool("AllowMCPRecording", false) } set { set(newValue, "AllowMCPRecording") } }
    /// The assistants (by the name they give) the user was already told about.
    var mcpKnownClients: [String] {
        get { Array((defaults.stringArray(forKey: key("MCPKnownClients")) ?? []).prefix(100)) }
        set { set(Array(newValue.prefix(100)), "MCPKnownClients", notifies: false) }
    }

    // MARK: Misc
    var onboardingCompleted: Bool { get { bool("OnboardingCompleted", false) } set { set(newValue, "OnboardingCompleted") } }
    var permissionBannerDismissed: Bool { get { bool("PermissionBannerDismissed", false) } set { set(newValue, "PermissionBannerDismissed") } }
    /// Most recent first, "#RRGGBB".
    var recentColors: [String] {
        get { Array((defaults.stringArray(forKey: key("RecentColors")) ?? []).filter { NSColor(hexString: $0) != nil }.prefix(16)) }
        set { set(Array(newValue.prefix(16)), "RecentColors") }
    }
    func rememberColor(_ hex: String) { recentColors = [hex] + recentColors.filter { $0 != hex } }
    /// Colors pinned beside the recents, in the order they were pinned, "#RRGGBB".
    var favoriteColors: [String] {
        get { Array((defaults.stringArray(forKey: key("FavoriteColors")) ?? []).filter { NSColor(hexString: $0) != nil }.prefix(Self.maxFavoriteColors)) }
        set { set(Array(newValue.prefix(Self.maxFavoriteColors)), "FavoriteColors") }
    }
    static let maxFavoriteColors = 8

    /// Preferred color notation for the color picker: 0 HEX, 1 RGB, 2 HSL.
    var colorFormat: Int { get { int("ColorFormat", 0, in: 0...2) } set { set((newValue % 3 + 3) % 3, "ColorFormat") } }

    // MARK: Shortcuts
    /// A stored shortcut that can't be read, or that the recorder would never accept (a plain letter would
    /// steal typing in every app), falls back to the default; one that was removed stays removed.
    func shortcut(for action: AppAction) -> KeyCombo? {
        guard let data = defaults.data(forKey: key("Shortcut." + action.rawValue)),
              let stored = try? JSONDecoder().decode(OptionalCombo.self, from: data) else { return action.defaultShortcut }
        guard let combo = stored.combo else { return nil }
        return combo.isValid ? combo : action.defaultShortcut
    }
    /// `notifies: false` while observers can't run yet (HotKeyManager's own init: they would read `HotKeyManager.shared`).
    func setShortcut(_ combo: KeyCombo?, for action: AppAction, notifies: Bool = true) {
        set(try? JSONEncoder().encode(OptionalCombo(combo: combo)), "Shortcut." + action.rawValue, notifies: notifies)
    }
    func resetShortcuts() {
        for action in AppAction.allCases { defaults.removeObject(forKey: key("Shortcut." + action.rawValue)) }
        NotificationCenter.default.post(name: .settingsChanged, object: self)
    }
    /// Distinguishes "never customized" from "explicitly removed".
    private struct OptionalCombo: Codable { var combo: KeyCombo? }
}

/// Builds file names from the user's template.
enum FileNaming {
    static let defaultTemplate = "NeatShot {date} {time} {app}"
    static let tokens = ["{date}", "{time}", "{app}", "{title}", "{size}", "{counter}"]
    /// Recordings aren't numbered: their template has no {counter}.
    static let recordingTokens = tokens.filter { $0 != "{counter}" }
    /// "NeatShot Recording {date} {time} {app}" in the interface language; the tokens stay as they are.
    static var defaultRecordingTemplate: String { L("NeatShot Recording %@", "{date} {time} {app}") }

    /// A single file name, never a path: titles and app names come from other apps' windows and from
    /// imported files, so separators, control and direction-changing characters are replaced, a leading
    /// dot (a hidden file, "..") is dropped, and the name fits every file system NeatShot may save to.
    /// `counter`: the number {counter} stands for (`AppSettings.nextFileCounter`); nil leaves it out, as in a dragged file's name.
    static func name(template: String, date: Date = Date(), app: String = "", title: String = "", size: NSSize = .zero,
                     counter: Int? = nil) -> String {
        let day = DateFormatter(); day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"
        let time = DateFormatter(); time.locale = Locale(identifier: "en_US_POSIX"); time.dateFormat = "HH.mm.ss"
        let pixels = size == .zero || !size.width.isFinite || !size.height.isFinite || abs(size.width) > 1e9 || abs(size.height) > 1e9
            ? "" : "\(Int(size.width))x\(Int(size.height))"
        var result = template
            .replacingOccurrences(of: "{date}", with: day.string(from: date))
            .replacingOccurrences(of: "{time}", with: time.string(from: date))
            .replacingOccurrences(of: "{app}", with: app)
            .replacingOccurrences(of: "{title}", with: title)
            .replacingOccurrences(of: "{size}", with: pixels)
            .replacingOccurrences(of: "{counter}", with: counter.map(String.init) ?? "")
        var scalars = String.UnicodeScalarView()
        for scalar in result.unicodeScalars {
            switch scalar.properties.generalCategory {
            // Line breaks, tabs, NUL (which would end the path early) and other control characters.
            case .control, .lineSeparator, .paragraphSeparator: scalars.append("-")
            // Invisible and direction-changing characters can disguise the name ("photo<RLO>gnp.app");
            // joiners stay, emoji and some scripts need them.
            case .format where scalar != "\u{200C}" && scalar != "\u{200D}": continue
            default: scalars.append(scalar == "/" || scalar == ":" || scalar == "\\" ? "-" : scalar)
            }
        }
        result = String(scalars).precomposedStringWithCanonicalMapping
        result = result.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        // File names are limited to 255 bytes (APFS) or 255 UTF-16 units in decomposed form (HFS+, exFAT, SMB), not
        // characters: leave room for " 2" and the extension. The decomposed UTF-8 length bounds both.
        // A name that fits has at most 200 scalars; cutting there first keeps a title of a few huge characters
        // (stacked accents) fast. The character cut in the middle goes too.
        var name = result
        if name.unicodeScalars.count > 200 {
            name = String(String.UnicodeScalarView(name.unicodeScalars.prefix(200)))
            if !name.isEmpty { name.removeLast() }
        }
        while name.decomposedStringWithCanonicalMapping.utf8.count > 200 { name.removeLast() }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        return name.isEmpty ? "NeatShot" : name
    }

    static func usesCounter(_ template: String) -> Bool { template.contains("{counter}") }

    /// `name` still has `number` on its own, not inside a longer one ("Shot 12 login" has 12, "2012" doesn't): a name
    /// typed over the suggested one uses up its number only then.
    static func contains(_ number: Int, in name: String) -> Bool {
        name.range(of: "(?<![0-9])\(number)(?![0-9])", options: .regularExpression) != nil
    }

    /// A URL in `folder` that does not overwrite an existing file.
    static func uniqueURL(in folder: URL, base: String, extension ext: String) -> URL {
        var candidate = folder.appendingPathComponent(base).appendingPathExtension(ext)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(counter)").appendingPathExtension(ext)
            counter += 1
        }
        return candidate
    }

    /// Writes `data` as `base.ext` (or `base 2.ext`, …) without replacing a file, even one another
    /// save creates meanwhile: picking a free name first and writing a large file later can't
    /// guarantee that, and neither can FileManager's move. The file is written under a hidden name,
    /// then a free name is claimed atomically (O_EXCL) and the finished file renamed over the claim.
    @discardableResult
    static func writeUnique(_ data: Data, in folder: URL, base: String, extension ext: String) throws -> URL {
        let temporary = folder.appendingPathComponent(".ENShot-" + UUID().uuidString + ".tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary)
        var counter = 1
        while true {
            let candidate = folder.appendingPathComponent(counter == 1 ? base : "\(base) \(counter)").appendingPathExtension(ext)
            let claim = open(candidate.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            if claim < 0 {
                let code = errno
                if code == EEXIST, counter < 10_000 { counter += 1; continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
            close(claim)
            // Replaces only the empty placeholder this save just created.
            guard rename(temporary.path, candidate.path) == 0 else {
                let code = errno
                unlink(candidate.path)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
            return candidate
        }
    }
}

/// Encodes rendered captures in the formats offered in Settings.
enum ImageEncoder {
    /// `sRGB` converts the colors first (Settings › Saving › Convert to sRGB); a WebP is always converted.
    static func data(from image: CGImage, format: ImageFormat, quality: CGFloat = 0.9, sRGB: Bool = false) throws -> Data {
        if format == .webp { return try WebPEncoder.data(from: image) }
        let image = sRGB ? Self.sRGB(image) : image
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, format.type.identifier as CFString, 1, nil) else { throw CaptureError.imageUnavailable }
        var options: [CFString: Any] = [:]
        if format != .png { options[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CaptureError.imageUnavailable }
        return output as Data
    }

    /// Downscales to point size when full resolution is off. `rendered` reuses the document's
    /// rendering when the caller already has it. Safe on any thread.
    static func exportImage(_ document: CaptureDocument, fullResolution: Bool, rendered: CGImage? = nil) throws -> CGImage {
        let rendered = try rendered ?? document.renderedCGImage()
        let target = document.exportLogicalSize
        guard !fullResolution, CGFloat(rendered.width) > target.width + 0.5 else { return rendered }
        let width = Int(target.width.rounded()), height = Int(target.height.rounded())
        guard width > 0, height > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return rendered }
        context.interpolationQuality = .high
        context.draw(rendered, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? rendered
    }
}
