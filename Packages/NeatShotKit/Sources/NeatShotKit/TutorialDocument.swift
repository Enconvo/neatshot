import Cocoa
import CoreText
import ImageIO

/// One recorded click: the screenshot of the window, where the click landed,
/// and the text the user writes for it.
struct TutorialStep: Codable {
    var id = UUID()
    var sequence: Int
    var createdAt = Date()
    var title: String
    var note = ""
    var imagePNG: Data
    var logicalSize: NSSize
    /// Click position in image coordinates (points, bottom-left origin). Moving the marker changes it.
    var clickPoint: NSPoint
    var isRightClick: Bool
    /// Modifier keys held during a left click, as glyphs ("⌘", "⌥⇧"); nil for a plain click.
    var modifiers: String?
    /// Areas covered with a solid block in the editor and in every export (image points, bottom-left origin).
    var redactions: [CGRect] = []
    /// The app and window that were clicked, when known.
    var appName: String?
    var windowTitle: String?
    /// Where the click happened on its display (points, top-left origin), for the step details.
    var screenPoint: NSPoint?

    init(id: UUID = UUID(), sequence: Int, createdAt: Date = Date(), title: String, note: String = "", imagePNG: Data, logicalSize: NSSize,
         clickPoint: NSPoint, isRightClick: Bool, modifiers: String? = nil, redactions: [CGRect] = [], appName: String? = nil,
         windowTitle: String? = nil, screenPoint: NSPoint? = nil) {
        self.id = id; self.sequence = sequence; self.createdAt = createdAt; self.title = title; self.note = note
        self.imagePNG = imagePNG; self.logicalSize = logicalSize; self.clickPoint = clickPoint; self.isRightClick = isRightClick
        self.modifiers = modifiers
        self.redactions = redactions; self.appName = appName; self.windowTitle = windowTitle; self.screenPoint = screenPoint
    }

    private enum CodingKeys: String, CodingKey {
        case id, sequence, createdAt, title, note, imagePNG, logicalSize, clickPoint, isRightClick, modifiers, redactions, appName, windowTitle, screenPoint
    }

    // Guides saved before 2.0 have no redactions, app or screen position.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        sequence = try c.decode(Int.self, forKey: .sequence)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        title = try c.decode(String.self, forKey: .title)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        imagePNG = try c.decode(Data.self, forKey: .imagePNG)
        logicalSize = try c.decode(NSSize.self, forKey: .logicalSize)
        clickPoint = try c.decode(NSPoint.self, forKey: .clickPoint)
        isRightClick = try c.decodeIfPresent(Bool.self, forKey: .isRightClick) ?? false
        modifiers = try c.decodeIfPresent(String.self, forKey: .modifiers)
        redactions = try c.decodeIfPresent([CGRect].self, forKey: .redactions) ?? []
        appName = try c.decodeIfPresent(String.self, forKey: .appName)
        windowTitle = try c.decodeIfPresent(String.self, forKey: .windowTitle)
        screenPoint = try c.decodeIfPresent(NSPoint.self, forKey: .screenPoint)
    }

    /// Guides come from other people's files too: coordinates that would trap when rounded to Int, sizes no
    /// screenshot has, and images that aren't a PNG of a size a capture can be (read from its header) are refused.
    var isValid: Bool {
        func bounded(_ point: NSPoint) -> Bool { abs(point.x) < 1e6 && abs(point.y) < 1e6 }
        guard imagePNG.count < 100 * 1024 * 1024, logicalSize.width.isFinite, logicalSize.height.isFinite,
              (1...100_000).contains(logicalSize.width), (1...100_000).contains(logicalSize.height),
              bounded(clickPoint), screenPoint.map(bounded) ?? true, redactions.count <= 500,
              redactions.allSatisfy({ [$0.minX, $0.minY, $0.width, $0.height].allSatisfy(\.isFinite) }),
              title.count < 10_000, note.count < 1_000_000, (modifiers?.count ?? 0) <= 8,
              let pixels = pngPixelSize else { return false }
        return pixels.width <= 60_000 && pixels.height <= 60_000 && Double(pixels.width) * Double(pixels.height) <= CaptureDocument.maxPixels
    }

    /// The screenshot's pixel size from its PNG header, without decoding it; nil when `imagePNG` isn't a PNG.
    var pngPixelSize: (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(imagePNG as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) as String? == "public.png",
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        return (width, height)
    }

    /// The screenshot with redactions burned in, at its original pixel size.
    func redactedImage() throws -> CGImage {
        guard let cg = NSBitmapImageRep(data: imagePNG)?.cgImage else { throw CaptureError.imageUnavailable }
        guard !redactions.isEmpty else { return cg }
        guard let context = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CaptureError.imageUnavailable }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let scale = CGFloat(cg.width) / max(1, logicalSize.width)
        context.setFillColor(TutorialStyle.redaction.cgColor)
        for rect in redactions {
            context.fill(CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale).integral)
        }
        guard let image = context.makeImage() else { throw CaptureError.imageUnavailable }
        return image
    }

    /// The screenshot with redactions and the numbered click marker.
    func render(number: Int, options: TutorialRenderOptions = TutorialRenderOptions()) throws -> NSImage {
        let base = try redactedImage()
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: base.width, pixelsHigh: base.height, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let bitmap else { throw CaptureError.imageUnavailable }
        // The size must be set before the context exists so drawing uses points, not pixels.
        bitmap.size = logicalSize
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CaptureError.imageUnavailable }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSImage(cgImage: base, size: logicalSize).draw(in: NSRect(origin: .zero, size: logicalSize))
        TutorialStyle.drawMarker(at: clickPoint, number: number, color: options.markerColor, showRing: options.showMarker,
                                 showNumber: options.showNumber, rightClick: isRightClick)
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: logicalSize)
        image.addRepresentation(bitmap)
        return image
    }

    func image(number: Int) throws -> NSImage { try render(number: number) }

    /// Pixels of the screenshot, read from the PNG header without decoding it.
    var pixelCount: Double { pngPixelSize.map { Double($0.width) * Double($0.height) } ?? 0 }

    /// Tells this step's screenshots apart without decoding or hashing them: an edited PNG differs in size or in its
    /// last bytes, which hold the checksum of its last image data chunk.
    var imageKey: String { "\(id)|\(imagePNG.count)|\(imagePNG.suffix(16).base64EncodedString())" }

    /// This step with a screenshot saved in the image editor: `png` is `edited` rendered, and `edited` started from
    /// `redactedImage()`. The redactions are in those pixels now, so they're cleared; the click marker moves with the
    /// screenshot's content (crop, background) and stays on it.
    func replacingScreenshot(with edited: CaptureDocument, png: Data) throws -> TutorialStep {
        let size = edited.exportLogicalSize, content = edited.contentRect
        var frame = NSRect(origin: .zero, size: content.size)
        if let style = edited.beautify, style.enabled {
            frame = BeautifyRenderer.contentFrame(content: content.size, canvas: size, style: style)
        }
        var step = self
        step.imagePNG = png
        step.logicalSize = size
        step.clickPoint = NSPoint(x: min(max(frame.minX, frame.minX + clickPoint.x - content.minX), frame.maxX),
                                  y: min(max(frame.minY, frame.minY + clickPoint.y - content.minY), frame.maxY))
        step.redactions = []
        // A guide with a step it can't hold could never be opened again.
        guard step.isValid else { throw TutorialScreenshotError.tooLarge }
        return step
    }

    func png(number: Int, options: TutorialRenderOptions = TutorialRenderOptions()) throws -> Data {
        guard let bitmap = try render(number: number, options: options).representations.first as? NSBitmapImageRep,
              let data = bitmap.representation(using: .png, properties: [:]) else { throw CaptureError.imageUnavailable }
        return data
    }

    /// "Left click · (1242, 155)", "⌘-click · (1242, 155)"
    var clickDescription: String {
        let kind = isRightClick ? L("Right click") : (modifiers.flatMap { $0.isEmpty ? nil : L("%@-click", $0) } ?? L("Left click"))
        guard let screenPoint else { return kind }
        return kind + " · (\(Int(screenPoint.x.rounded())), \(Int(screenPoint.y.rounded())))"
    }

    /// "Safari · Members"
    var sourceDescription: String? {
        let parts = [appName, windowTitle].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Why a screenshot saved in the image editor couldn't be put back into its step. The editor keeps the changes.
enum TutorialScreenshotError: LocalizedError {
    case stepMissing, recording, tooLarge
    var errorDescription: String? {
        switch self {
        case .stepMissing: return L("This step is no longer in its guide, so the edited screenshot can't be saved there. Copy or export it instead.")
        case .recording: return L("This guide is being recorded. Save again when the recording has finished.")
        case .tooLarge: return L("The edited screenshot is too large to keep in a guide.")
        }
    }
}

/// How markers are drawn in previews and exports.
struct TutorialRenderOptions {
    var showNumber = true
    var showMarker = true
    var markerColor = TutorialStyle.markerColors[0].color
}

enum TutorialStyle {
    static let redaction = NSColor(hex: 0x3D3D3D)
    static let markerColors: [(name: String, color: NSColor)] = [
        (L("Red"), Theme.annotationRed), (L("Blue"), Theme.annotationBlue),
        (L("Green"), Theme.annotationGreen), (L("Yellow"), Theme.annotationYellow)
    ]
    static let ringDiameter: CGFloat = 40
    static let badgeDiameter: CGFloat = 24

    /// Where the number badge sits for a marker at `point` (image points).
    static func badgeCenter(for point: NSPoint, showRing: Bool) -> NSPoint {
        showRing ? NSPoint(x: point.x + ringDiameter * 0.5, y: point.y + ringDiameter * 0.5) : point
    }

    /// A ring around the click with a numbered badge at its upper right.
    static func drawMarker(at point: NSPoint, number: Int, color: NSColor, showRing: Bool, showNumber: Bool, rightClick: Bool) {
        if showRing {
            let outer = NSBezierPath(ovalIn: NSRect(x: point.x - 29, y: point.y - 29, width: 58, height: 58))
            outer.lineWidth = 2
            color.withAlphaComponent(0.35).setStroke()
            outer.stroke()
            let ring = NSBezierPath(ovalIn: NSRect(x: point.x - ringDiameter / 2, y: point.y - ringDiameter / 2, width: ringDiameter, height: ringDiameter))
            ring.lineWidth = 3
            if rightClick { ring.setLineDash([6, 4], count: 2, phase: 0) }
            color.withAlphaComponent(0.9).setStroke()
            ring.stroke()
        }
        guard showNumber else { return }
        let center = badgeCenter(for: point, showRing: showRing)
        let label = "\(number)" as NSString
        let font = Theme.digits(13, .bold)
        let textColor: NSColor = color.perceivedBrightness > 0.65 ? Theme.ink : .white
        let size = label.size(withAttributes: [.font: font])
        let diameter = max(badgeDiameter, size.width + 12)
        let badge = NSBezierPath(ovalIn: NSRect(x: center.x - diameter / 2, y: center.y - badgeDiameter / 2, width: diameter, height: badgeDiameter))
        color.setFill(); badge.fill()
        badge.lineWidth = 2
        NSColor.white.setStroke(); badge.stroke()
        label.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: [.font: font, .foregroundColor: textColor])
    }
}

/// Choices in the export popover.
struct TutorialExportOptions {
    enum Format: Int, CaseIterable { case html, markdown, pdf }
    var showNumbers = true
    var showMarkers = true
    var includeNotes = true
    /// PDF: one step per landscape page, otherwise two per portrait page.
    var onePerPage = true
    var footer = false
    /// Read where the options are made (the main thread): exports run in the background, where L() isn't safe.
    var footerText = L("Created with NeatShot")
    var language = L10n.currentCode
}

/// What the Tutorials page lists, without loading screenshots.
struct TutorialSummary: Codable, Equatable {
    let id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var stepCount: Int
}

enum TutorialLibrary {
    static func summaries(in directory: URL = TutorialDocument.directory) -> [TutorialSummary] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return files.filter { $0.pathExtension == "enshotguide" }.compactMap { url -> TutorialSummary? in
            let id = url.deletingPathExtension().lastPathComponent
            let sidecar = directory.appendingPathComponent(id + ".summary.json")
            if let data = regularFileData(sidecar, limit: 1024 * 1024), let summary = try? JSONDecoder().decode(TutorialSummary.self, from: data),
               summary.id == UUID(uuidString: id) { return summary }
            // Guides saved before 2.0 have no summary yet.
            guard let guide = try? TutorialDocument.read(url) else { return nil }
            try? guide.save(in: directory)
            return TutorialSummary(id: guide.id, title: guide.title, createdAt: guide.createdAt, updatedAt: guide.createdAt, stepCount: guide.steps.count)
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    static func url(_ id: UUID, in directory: URL = TutorialDocument.directory) -> URL {
        directory.appendingPathComponent(id.uuidString + ".enshotguide")
    }

    static func thumbnail(_ id: UUID, in directory: URL = TutorialDocument.directory) -> NSImage? {
        regularFileData(directory.appendingPathComponent(id.uuidString + ".thumbnail.png"), limit: 16 * 1024 * 1024).flatMap(NSImage.init(data:))
    }

    /// A sidecar's contents, or nil unless it is a regular file of at most `limit` bytes: reading a FIFO left in
    /// its place would block the list forever.
    static func regularFileData(_ url: URL, limit: Int) -> Data? {
        let url = url.resolvingSymlinksInPath()
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              (values.fileSize ?? 0) <= limit else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    static func load(_ id: UUID, in directory: URL = TutorialDocument.directory) throws -> TutorialDocument {
        try TutorialDocument.read(url(id, in: directory))
    }

    static func delete(_ id: UUID, in directory: URL = TutorialDocument.directory) throws {
        try FileManager.default.removeItem(at: url(id, in: directory))
        for suffix in [".summary.json", ".thumbnail.png"] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(id.uuidString + suffix))
        }
        NotificationCenter.default.post(name: .tutorialChanged, object: nil)
    }
}

struct TutorialDocument: Codable {
    var version = 1
    var id = UUID()
    var title = L("Step-by-Step Guide")
    var createdAt = Date()
    var steps: [TutorialStep] = []
    /// "#RRGGBB" of the click markers.
    var markerColor = Theme.annotationRed.hexString

    init() {}

    private enum CodingKeys: String, CodingKey { case version, id, title, createdAt, steps, markerColor }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? L("Step-by-Step Guide")
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        steps = try c.decode([TutorialStep].self, forKey: .steps)
        markerColor = try c.decodeIfPresent(String.self, forKey: .markerColor) ?? Theme.annotationRed.hexString
    }

    var markerNSColor: NSColor { NSColor(hexString: markerColor) ?? TutorialStyle.markerColors[0].color }

    func renderOptions(_ export: TutorialExportOptions = TutorialExportOptions()) -> TutorialRenderOptions {
        TutorialRenderOptions(showNumber: export.showNumbers, showMarker: export.showMarkers, markerColor: markerNSColor)
    }

    // MARK: Editing

    mutating func moveStep(from source: Int, to destination: Int) {
        guard steps.indices.contains(source), steps.indices.contains(destination), source != destination else { return }
        let step = steps.remove(at: source)
        steps.insert(step, at: destination)
        renumber()
    }

    /// Keeps the first step's screenshot and title; the next step's title and note become part of the note.
    mutating func mergeStep(at index: Int) {
        guard steps.indices.contains(index), steps.indices.contains(index + 1) else { return }
        let next = steps.remove(at: index + 1)
        steps[index].note = [steps[index].note, next.title, next.note].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")
        renumber()
    }

    mutating func deleteStep(at index: Int) {
        guard steps.indices.contains(index) else { return }
        steps.remove(at: index)
        renumber()
    }

    /// Recording order follows the list order after edits.
    private mutating func renumber() {
        for index in steps.indices { steps[index].sequence = index }
    }

    // MARK: Files

    static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ENShot/Guides", isDirectory: true)
    /// Background writes of guides go through this one serial queue, so an older copy never lands after a newer one.
    static let saveQueue = DispatchQueue(label: "com.lionheart.enshot.tutorial.save", qos: .utility)
    var fileURL: URL { Self.directory.appendingPathComponent(id.uuidString + ".enshotguide") }
    func save() throws {
        try save(in: Self.directory)
    }

    /// Writes the guide plus a small summary and thumbnail so lists don't decode every image.
    func save(in directory: URL) throws {
        // Guides hold screenshots of whatever was on screen: only this user may list or open them.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: directory.appendingPathComponent(id.uuidString + ".enshotguide"), options: .atomic)
        let summary = TutorialSummary(id: id, title: title, createdAt: createdAt, updatedAt: Date(), stepCount: steps.count)
        try JSONEncoder().encode(summary).write(to: directory.appendingPathComponent(id.uuidString + ".summary.json"), options: .atomic)
        let thumbnail = directory.appendingPathComponent(id.uuidString + ".thumbnail.png")
        if let first = steps.first, let bitmap = try? first.render(number: 1, options: renderOptions()).representations.first as? NSBitmapImageRep,
           let png = CaptureStore.thumbnailPNG(from: bitmap, maxSide: 480) {
            try png.write(to: thumbnail, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: thumbnail)
        }
        // Saves also run on `saveQueue`; lists reload on the main thread.
        if Thread.isMainThread { NotificationCenter.default.post(name: .tutorialChanged, object: nil) }
        else { DispatchQueue.main.async { NotificationCenter.default.post(name: .tutorialChanged, object: nil) } }
    }

    static func read(_ url: URL) throws -> TutorialDocument {
        // A FIFO or device named *.enshotguide would block the read forever: only regular files are opened.
        let url = url.resolvingSymlinksInPath()
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? 0) < 512 * 1024 * 1024 else { throw CaptureError.invalidProject }
        let document = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url, options: .mappedIfSafe))
        guard document.version == 1, document.steps.count <= 200, document.title.count < 10_000,
              NSColor(hexString: document.markerColor) != nil, document.steps.allSatisfy(\.isValid) else { throw CaptureError.invalidProject }
        return document
    }

    // MARK: Export

    static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    func heading(_ index: Int, _ step: TutorialStep, options: TutorialExportOptions) -> String {
        let title = step.title.components(separatedBy: .newlines).joined(separator: " ")
        return options.showNumbers ? "\(index + 1). \(title)" : title
    }

    /// Plain text for Markdown: punctuation that would format text or open raw HTML is escaped, and
    /// every line break is kept. In a paragraph (`block`), a line can't start a list, a quote, a heading
    /// (also not by underlining the line before with "=" or "-") or a code block either.
    static func escapeMarkdown(_ text: String, block: Bool = true) -> String {
        let special: Set<Character> = ["\\", "`", "*", "_", "[", "]", "<", ">", "|", "#", "~", "&"]
        return text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines).map { line -> String in
            var line = Substring(line)
            var indent = ""
            if block {
                // Four spaces or a tab start a code block: the indent is kept as no-break spaces, which Markdown
                // doesn't count, and what follows is checked as the start of the line.
                while let first = line.first, first == " " || first == "\t" {
                    indent += first == "\t" ? "\u{00A0}\u{00A0}\u{00A0}\u{00A0}" : "\u{00A0}"
                    line = line.dropFirst()
                }
            }
            var escaped = ""
            for character in line { if special.contains(character) { escaped.append("\\") }; escaped.append(character) }
            guard block, let first = escaped.first else { return indent + escaped }
            if first == "-" || first == "+" || first == "=" {
                // "-" and "+" begin lists; a line of "=" or "-" makes the line before it a heading.
                escaped.insert("\\", at: escaped.startIndex)
            } else if let marker = escaped.firstIndex(where: { $0 == "." || $0 == ")" }), marker != escaped.startIndex,
                      escaped[..<marker].allSatisfy({ $0.isASCII && $0.isNumber }) {
                // "1." and "1)" begin numbered lists.
                escaped.insert("\\", at: marker)
            }
            return indent + escaped
        }.joined(separator: "  \n")
    }

    func html(options: TutorialExportOptions = TutorialExportOptions()) throws -> String {
        let render = renderOptions(options)
        let sections = try steps.enumerated().map { i, step in
            let note = options.includeNotes && !step.note.isEmpty ? "<p>\(Self.escapeHTML(step.note))</p>" : ""
            // The image is described by its step, so a screen reader hears what it shows.
            let alt = Self.escapeHTML(heading(i, step, options: options))
            return "<section><h2>\(Self.escapeHTML(heading(i, step, options: options)))</h2>\(note)<img alt=\"\(alt)\" src=\"data:image/png;base64,\(try step.png(number: i + 1, options: render).base64EncodedString())\"></section>"
        }.joined(separator: "\n")
        let footer = options.footer ? "<footer>\(Self.escapeHTML(options.footerText))</footer>" : ""
        return """
        <!doctype html><html lang="\(options.language)"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(Self.escapeHTML(title))</title><style>body{max-width:960px;margin:40px auto;padding:0 24px;font:16px/1.6 system-ui;color:#171A19}section{margin:32px 0;break-inside:avoid}img{max-width:100%;height:auto;border:1px solid #E2E5E3;border-radius:8px}p{white-space:pre-wrap}footer{color:#646A67;font-size:13px}</style>
        <h1>\(Self.escapeHTML(title))</h1>\(sections)\(footer)</html>
        """
    }

    /// Writes README.md and an images folder into `directory`. The export is assembled beside it first, so a
    /// failure leaves nothing half-written and a folder being replaced (the save panel asked) leaves no stale
    /// images in the new export. An earlier export there is replaced; any other folder goes to the Trash.
    func exportMarkdown(to directory: URL, options: TutorialExportOptions = TutorialExportOptions()) throws {
        let manager = FileManager.default
        let staging = directory.deletingLastPathComponent().appendingPathComponent(".enshot-" + UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: staging) }
        let images = staging.appendingPathComponent("images", isDirectory: true)
        try manager.createDirectory(at: images, withIntermediateDirectories: true)
        let render = renderOptions(options)
        var markdown = "# \(Self.escapeMarkdown(title.components(separatedBy: .newlines).joined(separator: " "), block: false))\n\n"
        for (i, step) in steps.enumerated() {
            let name = String(format: "step-%03d.png", i + 1)
            try step.png(number: i + 1, options: render).write(to: images.appendingPathComponent(name), options: .atomic)
            let heading = Self.escapeMarkdown(heading(i, step, options: options), block: false)
            markdown += "## \(heading)\n\n"
            if options.includeNotes && !step.note.isEmpty { markdown += Self.escapeMarkdown(step.note) + "\n\n" }
            markdown += "![\(heading)](images/\(name))\n\n"
        }
        if options.footer { markdown += "---\n\n" + Self.escapeMarkdown(options.footerText) + "\n" }
        try markdown.write(to: staging.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        if manager.fileExists(atPath: directory.path) {
            if !Self.isMarkdownExport(directory) {
                try manager.trashItem(at: directory, resultingItemURL: nil)
            } else {
                _ = try manager.replaceItemAt(directory, withItemAt: staging)
                return
            }
        }
        try manager.moveItem(at: staging, to: directory)
    }

    /// A folder holding only what `exportMarkdown` writes.
    static func isMarkdownExport(_ directory: URL) -> Bool {
        let manager = FileManager.default
        let ignored: Set<String> = [".DS_Store"]
        guard let top = try? manager.contentsOfDirectory(atPath: directory.path).filter({ !ignored.contains($0) }),
              Set(top).isSubset(of: ["README.md", "images"]), top.contains("README.md") else { return false }
        guard let images = try? manager.contentsOfDirectory(atPath: directory.appendingPathComponent("images").path) else { return !top.contains("images") }
        return images.allSatisfy { ignored.contains($0) || $0.range(of: #"^step-\d{3,}\.png$"#, options: .regularExpression) != nil }
    }

    /// Pages the PDF will have, ignoring notes that continue onto extra pages.
    func estimatedPageCount(options: TutorialExportOptions) -> Int {
        options.onePerPage ? steps.count : (steps.count + 1) / 2
    }

    /// Rough output size: embedded screenshots dominate.
    func estimatedSize(format: TutorialExportOptions.Format, options: TutorialExportOptions) -> Int {
        let images = steps.reduce(0) { $0 + $1.imagePNG.count }
        switch format {
        case .html: return images * 4 / 3 + 4_096
        case .markdown: return images + 1_024
        case .pdf: return images + estimatedPageCount(options: options) * 12_000
        }
    }

    func exportPDF(to url: URL, options: TutorialExportOptions = TutorialExportOptions()) throws {
        let landscape = CGRect(x: 0, y: 0, width: 842, height: 595)
        let portrait = CGRect(x: 0, y: 0, width: 595, height: 842)
        var page = options.onePerPage ? landscape : portrait
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".enshot-" + UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let ctx = CGContext(temporary as CFURL, mediaBox: &page, nil) else { throw CaptureError.imageUnavailable }
        let render = renderOptions(options)
        let margin: CGFloat = 32
        var pageNumber = 0
        var pageOpen = false

        func beginPage() {
            pageNumber += 1
            pageOpen = true
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSColor.white.setFill(); page.fill()
            let header = "\(title.replacingOccurrences(of: "\n", with: " ")) · \(pageNumber)" as NSString
            header.draw(with: NSRect(x: margin, y: page.height - 34, width: page.width - margin * 2, height: 16), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin],
                        attributes: [.font: Theme.font(10), .foregroundColor: NSColor(hex: 0x696969)])
            if options.footer {
                let footer = options.footerText as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(9), .foregroundColor: NSColor(hex: 0x9F9F9F)]
                let size = footer.size(withAttributes: attributes)
                footer.draw(at: NSPoint(x: (page.width - size.width) / 2, y: 12), withAttributes: attributes)
            }
        }
        func endPage() {
            guard pageOpen else { return }
            pageOpen = false
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        /// Draws as much of `text` as fits and returns the rest.
        func flow(_ text: String, in rect: CGRect, size: CGFloat, bold: Bool = false) throws -> String {
            if text.isEmpty || rect.height < size { return text }
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.09, alpha: 1)
            ]
            let setter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil)
            // AppKit text drawing (the page header) can leave a text matrix behind; Core Text draws through it.
            ctx.textMatrix = .identity
            CTFrameDraw(frame, ctx)
            let consumed = CTFrameGetVisibleStringRange(frame).length
            guard consumed > 0 else { throw CaptureError.imageUnavailable }
            return (text as NSString).substring(from: consumed)
        }
        /// One step inside `slot`; returns heading and note text that didn't fit.
        func drawStep(_ index: Int, in slot: CGRect) throws -> String {
            let step = steps[index]
            let headingSize: CGFloat = options.onePerPage ? 18 : 14
            let headingHeight = headingSize * 3.2
            let notesHeight: CGFloat = options.includeNotes && !step.note.isEmpty ? (options.onePerPage ? 80 : 64) : 0
            let overflow = try flow(heading(index, step, options: options), in: CGRect(x: slot.minX, y: slot.maxY - headingHeight, width: slot.width, height: headingHeight),
                                    size: headingSize, bold: true)
            let image = try step.render(number: index + 1, options: render)
            let imageArea = CGRect(x: slot.minX, y: slot.minY + notesHeight + 8, width: slot.width, height: slot.height - headingHeight - notesHeight - 16)
            let ratio = min(imageArea.width / image.size.width, imageArea.height / image.size.height)
            let size = NSSize(width: image.size.width * ratio, height: image.size.height * ratio)
            let imageRect = NSRect(x: imageArea.midX - size.width / 2, y: imageArea.maxY - size.height, width: size.width, height: size.height)
            image.draw(in: imageRect)
            // A hairline edge, like the HTML export: a white screenshot doesn't dissolve into the page.
            let edge = NSBezierPath(rect: imageRect.insetBy(dx: 0.25, dy: 0.25))
            edge.lineWidth = 0.5
            NSColor(hex: 0xE4E4E4).setStroke(); edge.stroke()
            let note = options.includeNotes ? step.note : ""
            return try flow([overflow, note].filter { !$0.isEmpty }.joined(separator: "\n"),
                            in: CGRect(x: slot.minX, y: slot.minY, width: slot.width, height: notesHeight), size: 12)
        }
        func continueText(_ text: String) throws {
            var remaining = text
            while !remaining.isEmpty {
                beginPage()
                defer { endPage() }
                remaining = try flow(remaining, in: CGRect(x: margin, y: margin, width: page.width - margin * 2, height: page.height - margin - 48), size: 12)
            }
        }
        do {
            var index = 0
            while index < steps.count {
                let body = CGRect(x: margin, y: margin, width: page.width - margin * 2, height: page.height - margin - 48)
                if options.onePerPage {
                    beginPage()
                    let remaining = try drawStep(index, in: body)
                    endPage()
                    try continueText(remaining)
                    index += 1
                } else {
                    let half = (body.height - 20) / 2
                    beginPage()
                    let first = try drawStep(index, in: CGRect(x: body.minX, y: body.minY + half + 20, width: body.width, height: half))
                    var second = ""
                    if first.isEmpty, index + 1 < steps.count {
                        second = try drawStep(index + 1, in: CGRect(x: body.minX, y: body.minY, width: body.width, height: half))
                        index += 2
                    } else {
                        index += 1
                    }
                    endPage()
                    try continueText(first + second)
                }
            }
            ctx.closePDF()
        } catch {
            // Exports run on a worker thread: leave no PDF context current there.
            endPage()
            ctx.closePDF(); throw error
        }
        try Data(contentsOf: temporary).write(to: url, options: .atomic)
    }
}
