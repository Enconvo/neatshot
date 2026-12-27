import Cocoa
import UniformTypeIdentifiers
import AVFoundation

extension Notification.Name {
    static let captureStoreChanged = Notification.Name("ENShot.CaptureStoreChanged")
    /// Posted after a new capture is delivered; `object` is the document ID.
    static let captureCompleted = Notification.Name("ENShot.CaptureCompleted")
}

struct CaptureEntry: Codable, Equatable {
    let id: UUID
    var title: String
    let createdAt: Date
    var updatedAt: Date
    var pixelWidth: Int
    var pixelHeight: Int
    var recognizedText: String
    // Added in 2.0; missing in older histories.
    var kind: CaptureKind?
    var annotationCount: Int?
    var sourceApp: String?
    var qrCount: Int?
    var byteCount: Int?
    var frameCount: Int?
    // Screen recordings (kind `.recording`); nil for screenshots.
    /// Seconds of video.
    var duration: TimeInterval?
    /// The recording's file in its folder: `CaptureStore.videoFileName` or `gifFileName`.
    var mediaFile: String?
    /// Trim and mute chosen in the video editor; nil when untouched. The file itself never changes.
    var videoEdit: VideoEdit?
    var framesPerSecond: Double?
    var hasMicrophone: Bool?
    var hasSystemAudio: Bool?

    var hasText: Bool { !recognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var isAnnotated: Bool { (annotationCount ?? 0) > 0 }
    var isRecording: Bool { kind == .recording }
    var isGIF: Bool { mediaFile == CaptureStore.gifFileName }
    /// "MP4" or "GIF", the badge on a recording's poster.
    var mediaBadge: String { isGIF ? "GIF" : "MP4" }
    /// The microphone and the system sound are separate tracks.
    var audioTrackCount: Int { (hasMicrophone == true ? 1 : 0) + (hasSystemAudio == true ? 1 : 0) }
}

/// Each capture is committed as a directory, including its editable project and PNG.
/// Metadata and thumbnails keep history browsing independent of full-resolution images.
final class CaptureStore {
    static let shared = CaptureStore()
    let directory: URL
    /// Whether saved captures have their text read (off for most test stores).
    let indexesText: Bool

    init(directory: URL? = nil, indexesText: Bool = true) {
        self.indexesText = indexesText
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ENShot/Captures", isDirectory: true)
    }

    /// Serializes commits, deletes and in-place metadata changes: two saves of one capture can't both
    /// try to create its folder, and a metadata update can't land in a folder that is being replaced.
    private let commitLock = NSLock()
    /// Guarded by `commitLock`. Saves are numbered when they are requested, and a save commits only if
    /// nothing newer was committed or deleted for that capture meanwhile, so a slow background save
    /// can never replace a newer version.
    private var lastTicket: UInt64 = 0
    private var committedTickets: [UUID: UInt64] = [:]
    /// Guarded by `commitLock`. Renames are numbered like saves, and the title comes from whichever was asked for
    /// last: a save requested before a rename still commits its image and annotations, but with the renamed title,
    /// so neither a slow editor save nor an older pending save undoes a rename in history; a save requested after
    /// it keeps its own title (an editor adopts a rename unless its title was changed there). Kept until a newer
    /// save commits.
    private var renames: [UUID: (ticket: UInt64, title: String)] = [:]

    /// History holds screenshots and the text read from them, so only the user may list or read it,
    /// also when an older version created the folder readable by everyone.
    private func createDirectory() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let mode = (try? manager.attributesOfItem(atPath: directory.path))?[.posixPermissions] as? Int, mode & 0o077 != 0 {
            try? manager.setAttributes([.posixPermissions: mode & 0o700], ofItemAtPath: directory.path)
        }
    }

    func folder(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }
    func imageURL(_ id: UUID) -> URL { folder(id).appendingPathComponent("image.png") }
    func thumbnailURL(_ id: UUID) -> URL { folder(id).appendingPathComponent("thumbnail.png") }
    func projectURL(_ id: UUID) -> URL { folder(id).appendingPathComponent("project.enshot") }
    private func metadataURL(_ id: UUID) -> URL { folder(id).appendingPathComponent("metadata.json") }
    /// A recording's pointer, clicks and keys (`RecordingEvents`), when it was recorded with them.
    func eventsURL(_ id: UUID) -> URL { folder(id).appendingPathComponent(RecordingEvents.fileName) }

    static let videoFileName = "video.mp4"
    static let gifFileName = "recording.gif"

    /// The video of a recording, nil for a screenshot or when the file is missing. Only the two known
    /// names are used, so metadata edited by hand can't point outside the capture's folder.
    func mediaURL(_ id: UUID, entry: CaptureEntry? = nil) -> URL? {
        guard let name = (entry ?? self.entry(id))?.mediaFile, name == Self.videoFileName || name == Self.gifFileName else { return nil }
        let url = folder(id).appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The file a capture leaves NeatShot as: a recording's video, otherwise the PNG.
    func fileURL(_ id: UUID) -> URL { mediaURL(id) ?? imageURL(id) }

    func entries(matching query: String = "") throws -> [CaptureEntry] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let folders = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        let entries = folders.compactMap { url -> CaptureEntry? in
            guard let id = UUID(uuidString: url.lastPathComponent) else { return nil }
            return indexedEntry(id)
        }
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return entries.filter { entry in
            let haystack = [entry.title, entry.recognizedText, entry.sourceApp ?? ""].joined(separator: " ")
            return terms.allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
        }.sorted { $0.createdAt > $1.createdAt }
    }

    func entry(_ id: UUID) -> CaptureEntry? {
        (try? Data(contentsOf: metadataURL(id))).flatMap { try? JSONDecoder().decode(CaptureEntry.self, from: $0) }
    }

    /// Uses the same metadata recovery for a changed entry as for a complete history listing.
    func indexedEntry(_ id: UUID) -> CaptureEntry? { entry(id) ?? rebuildEntry(id) }

    /// Captures whose text was never read (reading sets `qrCount`), newest first. Unreadable metadata is left to
    /// `entries()`, which rebuilds and reads it. Thread-safe.
    func unrecognizedIDs() -> [UUID] {
        guard let folders = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                          options: .skipsHiddenFiles) else { return [] }
        return folders.compactMap { UUID(uuidString: $0.lastPathComponent).flatMap(entry) }
            .filter { $0.qrCount == nil && !$0.isRecording }.sorted { $0.createdAt > $1.createdAt }.map(\.id)
    }

    /// Recreates unreadable or missing metadata from the project, so a capture whose
    /// metadata.json was damaged stays visible (and subject to retention) instead of
    /// silently disappearing from history.
    private func rebuildEntry(_ id: UUID) -> CaptureEntry? {
        guard FileManager.default.fileExists(atPath: projectURL(id).path) else { return rebuildRecording(id) }
        guard let document = try? load(id) else { return nil }
        var width = Int(document.exportPixelSize.width), height = Int(document.exportPixelSize.height)
        if let source = CGImageSourceCreateWithURL(imageURL(id) as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            width = w; height = h
        }
        let bytes = try? imageURL(id).resourceValues(forKeys: [.fileSizeKey]).fileSize
        let entry = CaptureEntry(id: id, title: document.title, createdAt: document.createdAt, updatedAt: Date(),
            pixelWidth: width, pixelHeight: height, recognizedText: "", kind: document.kind,
            annotationCount: document.annotations.count, sourceApp: document.sourceApp, qrCount: nil, byteCount: bytes,
            frameCount: document.frameCount)
        // Written under the lock and only while still unreadable: a save may have committed newer metadata meanwhile.
        let repaired = commitLock.withLock { () -> Bool in
            guard self.entry(id) == nil else { return false }
            return (try? JSONEncoder().encode(entry).write(to: metadataURL(id), options: .atomic)) != nil
        }
        // Index once the repaired metadata is on disk; if it can't be written, don't re-run OCR on every listing.
        if repaired, indexesText {
            // Metadata repair also runs during a background history scan; recognition reads UI language state.
            if Thread.isMainThread { CaptureRecognition.index(id, in: self) }
            else { DispatchQueue.main.async { CaptureRecognition.index(id, in: self) } }
        }
        return entry
    }

    func thumbnail(_ id: UUID) -> NSImage? { NSImage(contentsOf: thumbnailURL(id)) }

    func load(_ id: UUID) throws -> CaptureDocument {
        try CaptureDocument.read(from: projectURL(id))
    }

    /// History actions must not read and base64-decode a large project on the UI thread.
    /// The serialized work queue also waits for any save already replacing this project.
    func load(_ id: UUID, completion: @escaping (Result<CaptureDocument, Error>) -> Void) {
        CaptureWork.run(pixels: 0, title: L("Loading…"), background: true,
                        { Result { try self.load(id) } }, done: completion)
    }

    /// Saves on the calling (main) thread. A capture that may be large belongs in `save(_:completion:)`.
    func save(_ document: CaptureDocument) throws {
        let ticket = reserveTicket()
        didSave(try write(document, ticket: ticket))
    }

    /// Saves like `save(_:)`, but renders, encodes and writes a large capture in the background (see
    /// `CaptureWork`). `completion` runs on the main thread once history changed and `.captureStoreChanged`
    /// was posted, or with the error; for a small capture before this returns.
    func save(_ document: CaptureDocument, completion: @escaping (Error?) -> Void) {
        let ticket = reserveTicket()
        CaptureWork.run(document, title: L("Saving screenshot…"), { Result { try self.write(document, ticket: ticket) } }) { result in
            switch result {
            case .success(let saved): self.didSave(saved); completion(nil)
            case .failure(let error): completion(error)
            }
        }
    }

    /// What `write` did, announced on the main thread by `didSave`.
    struct Saved {
        let id: UUID
        /// The image changed, so its text has to be recognized again.
        let needsRecognition: Bool
    }

    /// Numbers a save in the order saves are requested; see `committedTickets`.
    func reserveTicket() -> UInt64 {
        commitLock.lock()
        defer { commitLock.unlock() }
        lastTicket += 1
        return lastTicket
    }

    /// Renders, encodes and commits a capture. Touches no UI and posts nothing, so it may run on any thread.
    func write(_ document: CaptureDocument, ticket: UInt64) throws -> Saved {
        try document.validate()
        // Render once: the PNG and the thumbnail come from the same pixels, without decoding the PNG again.
        let rendered = try document.renderedCGImage()
        return try write(document, rendered: rendered, png: CaptureDocument.png(from: rendered), ticket: ticket)
    }

    /// Commits a capture rendered by the caller: `png` must be `CaptureDocument.png(from: rendered)`.
    func write(_ document: CaptureDocument, rendered: CGImage, png: Data, ticket: UInt64) throws -> Saved {
        try document.validate()
        try createDirectory()
        // The project keeps the original pixels beside the PNG and its thumbnail: about three times the PNG.
        try DiskSpace.ensureRoom(for: Int64(png.count) * 3, at: directory)
        let stage = directory.appendingPathComponent(".pending-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stage) }
        var document = document
        // Renamed in history after this save was asked for: the rename's title wins (see `renames`).
        if let renamed = commitLock.withLock({ renames[document.id].flatMap { $0.ticket > ticket ? $0.title : nil } }) {
            document.title = renamed
        }
        let previous = entry(document.id)
        // Recognition depends only on pixels; keep it while the rendered image is unchanged.
        let unchanged = imageMatches(png, at: imageURL(document.id))
        var entry = CaptureEntry(id: document.id, title: document.title, createdAt: document.createdAt, updatedAt: Date(),
            pixelWidth: rendered.width, pixelHeight: rendered.height,
            recognizedText: unchanged ? previous?.recognizedText ?? "" : "",
            kind: document.kind, annotationCount: document.annotations.count, sourceApp: document.sourceApp,
            qrCount: unchanged ? previous?.qrCount : nil, byteCount: png.count, frameCount: document.frameCount)
        let projectURL = stage.appendingPathComponent("project.enshot"), metadataURL = stage.appendingPathComponent("metadata.json")
        try document.write(to: projectURL)
        try png.write(to: stage.appendingPathComponent("image.png"))
        try JSONEncoder().encode(entry).write(to: metadataURL)
        if let thumbnail = Self.thumbnailPNG(from: rendered, maxSide: 480) {
            try thumbnail.write(to: stage.appendingPathComponent("thumbnail.png"))
        }
        let committed = try commit(stage, to: folder(document.id), id: document.id, ticket: ticket) { renamed in
            // Renamed while this save was being written (rare): only the title changes.
            guard renamed != document.title else { return }
            document.title = renamed
            entry.title = renamed
            try document.write(to: projectURL)
            try JSONEncoder().encode(entry).write(to: metadataURL)
        }
        // Unchanged pixels keep their text only once it was read (OCR sets qrCount). A reading still running
        // reads the image.png this save just replaced, so it is dropped as stale and has to start again.
        return Saved(id: document.id, needsRecognition: committed && entry.qrCount == nil)
    }

    /// Announces a save. Main thread: observers update UI, and recognition reads app state.
    func didSave(_ saved: Saved) {
        NotificationCenter.default.post(name: .captureStoreChanged, object: self, userInfo: ["changedIDs": [saved.id]])
        if indexesText && saved.needsRecognition { CaptureRecognition.index(saved.id, in: self) }
    }

    /// Returns false when a newer save or a delete of this capture got there first; history keeps that one.
    /// `retitle` gives the staged capture the title of a rename asked for after this save.
    private func commit(_ stage: URL, to destination: URL, id: UUID, ticket: UInt64, retitle: (String) throws -> Void) throws -> Bool {
        commitLock.lock()
        defer { commitLock.unlock() }
        if let newer = committedTickets[id], newer > ticket { return false }
        let rename = renames[id]
        if let rename, rename.ticket > ticket { try retitle(rename.title) }
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: stage)
        } else {
            try FileManager.default.moveItem(at: stage, to: destination)
        }
        committedTickets[id] = ticket
        // A save still pending is either older than this one, and refused, or newer than the rename too: it's done.
        if let rename, rename.ticket < ticket { renames[id] = nil }
        return true
    }

    /// Compares sizes first, so saving an edited capture doesn't read the previous full-size PNG.
    private func imageMatches(_ png: Data, at url: URL) -> Bool {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == png.count else { return false }
        return (try? Data(contentsOf: url)) == png
    }

    static func thumbnailPNG(from bitmap: NSBitmapImageRep, maxSide: CGFloat) -> Data? {
        bitmap.cgImage.flatMap { thumbnailPNG(from: $0, maxSide: maxSide) }
    }

    static func thumbnailPNG(from cg: CGImage, maxSide: CGFloat) -> Data? {
        let ratio = min(1, maxSide / CGFloat(max(cg.width, cg.height)))
        let width = max(1, Int(CGFloat(cg.width) * ratio)), height = max(1, Int(CGFloat(cg.height) * ratio))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    /// Stores text read from a capture's image. `when` is checked under the lock, so text read from an image
    /// that a background save replaced meanwhile can't land in the newer capture's metadata. Returns whether it was stored.
    @discardableResult
    func updateRecognizedText(_ text: String, qrCount: Int? = nil, for id: UUID, when current: () -> Bool = { true }) throws -> Bool {
        let url = metadataURL(id)
        // Under the lock, so a save committing meanwhile can't be overwritten with this older metadata.
        let updated = try commitLock.withLock { () throws -> Bool in
            guard current() else { return false }
            var entry = try JSONDecoder().decode(CaptureEntry.self, from: Data(contentsOf: url))
            entry.recognizedText = text
            if let qrCount { entry.qrCount = qrCount }
            try JSONEncoder().encode(entry).write(to: url, options: .atomic)
            return true
        }
        if updated { NotificationCenter.default.post(name: .captureStoreChanged, object: self, userInfo: ["changedIDs": [id]]) }
        return updated
    }

    /// Changes the title in the project and the metadata. The image doesn't change, so nothing is
    /// rendered or encoded again (that took seconds for a long capture). A save of this capture asked for
    /// earlier and still being written commits with this title (see `renames`).
    func rename(_ id: UUID, to title: String) throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let changed = try commitLock.withLock { () throws -> Bool in
            var entry = self.entry(id)
            // Checked against the metadata first: loading the project decodes the whole image. Read under
            // the lock, so a save committed meanwhile isn't reverted to older annotations.
            // A recording has no project: its title lives in the metadata only.
            if var recording = entry, recording.isRecording {
                guard recording.title != trimmed else { return false }
                recording.title = trimmed
                recording.updatedAt = Date()
                try JSONEncoder().encode(recording).write(to: metadataURL(id), options: .atomic)
                return true
            }
            let loaded = entry?.title == trimmed ? nil : try load(id)
            // Numbered like a save, also when history already has this title: an earlier save may be writing another.
            lastTicket += 1
            renames[id] = (lastTicket, trimmed)
            guard var document = loaded, trimmed != document.title || (entry.map { $0.title != trimmed } ?? false) else { return false }
            document.title = trimmed
            try document.write(to: projectURL(id))
            entry?.title = trimmed
            entry?.updatedAt = Date()
            // Missing metadata is rebuilt from the project on the next listing.
            if let entry { try JSONEncoder().encode(entry).write(to: metadataURL(id), options: .atomic) }
            return true
        }
        if changed { NotificationCenter.default.post(name: .captureStoreChanged, object: self, userInfo: ["changedIDs": [id]]) }
    }

    func delete(_ id: UUID) throws {
        try remove(id)
        NotificationCenter.default.post(name: .captureStoreChanged, object: self, userInfo: ["changedIDs": [id]])
    }

    /// Deletes as many as possible; one failure doesn't keep the rest, and history is refreshed either way.
    func delete(_ ids: [UUID]) throws {
        var firstError: Error?
        for id in Set(ids) {
            do { try remove(id) } catch { firstError = firstError ?? error }
        }
        NotificationCenter.default.post(name: .captureStoreChanged, object: self, userInfo: ["changedIDs": ids])
        if let firstError { throw firstError }
    }

    /// Takes the folder out of history with one rename before deleting it, so an interrupted
    /// delete can't leave a half-deleted capture behind.
    private func remove(_ id: UUID) throws {
        let trash = directory.appendingPathComponent(".deleting-" + UUID().uuidString, isDirectory: true)
        try commitLock.withLock {
            // A save requested before the delete and still running must not bring the capture back, also
            // when it is the capture's first save and there is no folder to move yet.
            lastTicket += 1
            committedTickets[id] = lastTicket
            renames[id] = nil
            try FileManager.default.moveItem(at: folder(id), to: trash)
        }
        try? FileManager.default.removeItem(at: trash)
    }

    /// Removes staging and deletion folders left behind by a crash or a failed delete.
    func removeLeftovers(now: Date = Date()) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for url in items {
            let name = url.lastPathComponent
            // A staging folder younger than an hour may belong to a save in progress.
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if name.hasPrefix(".deleting-") || (name.hasPrefix(".pending-") && now.timeIntervalSince(modified) > 3600) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        RecordingShareCache.purge(in: directory, now: now)
    }

    /// Bytes used by the whole history.
    func usage() -> Int {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]) else { return 0 }
        var total = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            total += values?.totalFileAllocatedSize ?? values?.fileSize ?? 0
        }
        return total
    }

    /// Deletes captures older than `days` (0 keeps everything). Returns the number removed.
    @discardableResult
    func applyRetention(days: Int, now: Date = Date()) -> Int {
        removeLeftovers(now: now)
        guard days > 0, let all = try? entries() else { return 0 }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        let expired = all.filter { $0.createdAt < cutoff }.map(\.id)
        guard !expired.isEmpty else { return 0 }
        let removed = expired.filter { (try? remove($0)) != nil }.count
        NotificationCenter.default.post(name: .captureStoreChanged, object: self, userInfo: ["changedIDs": expired])
        return removed
    }
}

// MARK: - Recordings

/// Screen recordings in history. A recording's folder holds its video (`video.mp4` or `recording.gif`), a poster
/// thumbnail and the metadata; there is no project or PNG. Title, search, retention and delete work as for screenshots.
extension CaptureStore: RecordingLibrary {
    /// Moves the file into history (it is moved back if that fails, so a recording is never lost) and returns its
    /// entry. Main thread. The poster, frame rate and missing details are read in the background afterwards, and
    /// `.captureStoreChanged` is posted again when they are stored.
    func addRecording(_ result: RecordingResult, title: String, sourceApp: String?) throws -> CaptureEntry {
        let source = result.fileURL
        guard FileManager.default.fileExists(atPath: source.path) else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: source.path]) }
        let name = source.pathExtension.lowercased() == "gif" ? Self.gifFileName : Self.videoFileName
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        let now = Date()
        let entry = CaptureEntry(id: UUID(), title: trimmed.isEmpty ? L("Recording") : trimmed, createdAt: now, updatedAt: now,
            pixelWidth: Int(result.pixelSize.width.rounded()), pixelHeight: Int(result.pixelSize.height.rounded()), recognizedText: "",
            kind: .recording, annotationCount: 0, sourceApp: sourceApp, qrCount: 0, byteCount: bytes, frameCount: nil,
            duration: result.duration.isFinite ? max(0, result.duration) : nil, mediaFile: name,
            videoEdit: name == Self.gifFileName ? nil : result.edit, framesPerSecond: nil,
            hasMicrophone: result.hasMicrophone, hasSystemAudio: result.hasSystemAudio)
        try createDirectory()
        let stage = directory.appendingPathComponent(".pending-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stage) }
        try JSONEncoder().encode(entry).write(to: stage.appendingPathComponent("metadata.json"))
        let media = stage.appendingPathComponent(name)
        try FileManager.default.moveItem(at: source, to: media)
        // The events go along when they can; the recording doesn't depend on them.
        let events = stage.appendingPathComponent(RecordingEvents.fileName)
        let movedEvents = result.eventsURL.map { (try? FileManager.default.moveItem(at: $0, to: events)) != nil } ?? false
        // So does the camera, which events.json names.
        let camera = stage.appendingPathComponent(RecordingCameraWriter.fileName)
        let movedCamera = result.cameraURL.map { (try? FileManager.default.moveItem(at: $0, to: camera)) != nil } ?? false
        do {
            _ = try commit(stage, to: folder(entry.id), id: entry.id, ticket: reserveTicket()) { _ in }
        } catch {
            try? FileManager.default.moveItem(at: media, to: source)
            if movedEvents, let eventsURL = result.eventsURL { try? FileManager.default.moveItem(at: events, to: eventsURL) }
            if movedCamera, let cameraURL = result.cameraURL { try? FileManager.default.moveItem(at: camera, to: cameraURL) }
            throw error
        }
        NotificationCenter.default.post(name: .captureStoreChanged, object: self, userInfo: ["changedIDs": [entry.id]])
        preparePoster(entry.id)
        return entry
    }

    func videoURL(for id: UUID) -> URL? { mediaURL(id) }

    func recordingEvents(for id: UUID) -> RecordingEvents? { RecordingEvents.load(from: eventsURL(id)) }

    /// The camera recorded beside a recording (`RecordingEvents.camera`); nil without one.
    func cameraURL(_ id: UUID) -> URL? {
        let url = folder(id).appendingPathComponent(RecordingCameraWriter.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func videoEdit(for id: UUID) -> VideoEdit { entry(id)?.videoEdit ?? VideoEdit() }

    /// Main thread. An edit that changes nothing is stored as none.
    func setVideoEdit(_ edit: VideoEdit, for id: UUID) throws {
        let stored = edit == VideoEdit() ? nil : edit
        var changed = false
        guard try updateEntry(id, { changed = $0.videoEdit != stored; $0.videoEdit = stored }) else { throw CocoaError(.fileNoSuchFile) }
        // The copy kept for sharing shows the old edit.
        if changed { RecordingShareCache.remove(in: folder(id)) }
        NotificationCenter.default.post(name: .captureStoreChanged, object: self, userInfo: ["changedIDs": [id]])
    }

    /// Changes a capture's metadata under the commit lock. Returns false when the capture has no metadata. Thread-safe.
    @discardableResult
    func updateEntry(_ id: UUID, _ change: (inout CaptureEntry) -> Void) throws -> Bool {
        try commitLock.withLock { () throws -> Bool in
            guard var entry = self.entry(id) else { return false }
            change(&entry)
            try JSONEncoder().encode(entry).write(to: metadataURL(id), options: .atomic)
            return true
        }
    }

    /// Writes the poster thumbnail and fills in frame rate, duration and size from the file, in the background.
    /// `completion` runs on the main thread after `.captureStoreChanged` was posted.
    func preparePoster(_ id: UUID, completion: (() -> Void)? = nil) {
        guard let url = mediaURL(id) else { completion?(); return }
        let thumbnail = thumbnailURL(id)
        RecordingMedia.inspect(url) { info in
            if let poster = info.poster, let png = Self.thumbnailPNG(from: poster, maxSide: RecordingMedia.posterSide) {
                // Fails harmlessly when the recording was deleted meanwhile.
                try? png.write(to: thumbnail, options: .atomic)
            }
            let updated = (try? self.updateEntry(id) { entry in
                entry.updatedAt = Date()
                if let fps = info.framesPerSecond { entry.framesPerSecond = fps }
                if (entry.duration ?? 0) <= 0, let duration = info.duration { entry.duration = duration }
                if entry.pixelWidth <= 0 || entry.pixelHeight <= 0, let size = info.pixelSize {
                    entry.pixelWidth = Int(size.width.rounded()); entry.pixelHeight = Int(size.height.rounded())
                }
            }) ?? false
            DispatchQueue.main.async {
                if updated { NotificationCenter.default.post(name: .captureStoreChanged, object: self, userInfo: ["changedIDs": [id]]) }
                completion?()
            }
        }
    }

    /// Recreates missing or damaged metadata of a recording from its file, so it stays in history.
    fileprivate func rebuildRecording(_ id: UUID) -> CaptureEntry? {
        guard let name = [Self.videoFileName, Self.gifFileName].first(where: {
            FileManager.default.fileExists(atPath: folder(id).appendingPathComponent($0).path)
        }) else { return nil }
        let url = folder(id).appendingPathComponent(name)
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
        let created = values?.creationDate ?? Date()
        // History recovery may run on its metadata queue; localization belongs to the main thread.
        let title = Thread.isMainThread ? L("Recording") : DispatchQueue.main.sync { L("Recording") }
        let entry = CaptureEntry(id: id, title: title, createdAt: created, updatedAt: Date(), pixelWidth: 0, pixelHeight: 0,
            recognizedText: "", kind: .recording, annotationCount: 0, sourceApp: nil, qrCount: 0, byteCount: values?.fileSize,
            frameCount: nil, mediaFile: name)
        let repaired = commitLock.withLock { () -> Bool in
            guard self.entry(id) == nil else { return false }
            return (try? JSONEncoder().encode(entry).write(to: metadataURL(id), options: .atomic)) != nil
        }
        if repaired { preparePoster(id) }
        return entry
    }
}

/// Reads recordings: details, the poster and frames for scrubbing. Everything runs off the main thread.
enum RecordingMedia {
    /// The poster thumbnail's longest side, in pixels: sharp on the quick overlay's 320 pt card.
    static let posterSide: CGFloat = 640

    struct Info {
        var duration: TimeInterval?
        var pixelSize: CGSize?
        var framesPerSecond: Double?
        var poster: CGImage?
    }

    static func isGIF(_ url: URL) -> Bool { url.pathExtension.lowercased() == "gif" }

    /// Calls `completion` on a background thread.
    static func inspect(_ url: URL, completion: @escaping (Info) -> Void) {
        guard !isGIF(url) else {
            DispatchQueue.global(qos: .utility).async { completion(gifInfo(url)) }
            return
        }
        Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: url)
            var info = Info()
            if let duration = try? await asset.load(.duration), duration.isNumeric { info.duration = duration.seconds }
            if let track = try? await asset.loadTracks(withMediaType: .video).first {
                if let rate = try? await track.load(.nominalFrameRate), rate > 0 { info.framesPerSecond = Double(rate) }
                if let size = try? await track.load(.naturalSize), size.width > 0 { info.pixelSize = size }
            }
            info.poster = await frame(of: asset, at: 0, maxSide: posterSide)
            completion(info)
        }
    }

    private static func frame(of asset: AVAsset, at seconds: TimeInterval, maxSide: CGFloat) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        return try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    private static func gifInfo(_ url: URL) -> Info {
        var info = Info()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return info }
        let count = CGImageSourceGetCount(source)
        var total: TimeInterval = 0
        for index in 0..<count { total += gifDelay(source, index) }
        info.duration = total
        if total > 0, count > 1 { info.framesPerSecond = (Double(count) / total * 10).rounded() / 10 }
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int {
            info.pixelSize = CGSize(width: width, height: height)
        }
        info.poster = gifFrame(source, index: 0, maxSide: posterSide)
        return info
    }

    private static func gifDelay(_ source: CGImageSource, _ index: Int) -> TimeInterval {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        // Browsers play delays under 20 ms as 100 ms.
        return delay < 0.02 ? 0.1 : delay
    }

    private static func gifFrame(_ source: CGImageSource, index: Int, maxSide: CGFloat) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxSide),
            kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }

    /// `count` frames spread evenly over the recording (the first at the start), for scrubbing a preview.
    /// `completion` runs on the main thread; a frame that can't be read is nil.
    static func frames(of url: URL, duration: TimeInterval, count: Int, maxSide: CGFloat = posterSide,
                       completion: @escaping ([CGImage?]) -> Void) {
        let count = max(1, count)
        let times = (0..<count).map { duration * Double($0) / Double(count) }
        func finish(_ frames: [CGImage?]) { DispatchQueue.main.async { completion(frames) } }
        guard !isGIF(url) else {
            DispatchQueue.global(qos: .userInitiated).async {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return finish(Array(repeating: nil, count: count)) }
                let frameCount = CGImageSourceGetCount(source)
                finish((0..<count).map { frameCount > 0 ? gifFrame(source, index: min(frameCount - 1, $0 * frameCount / count), maxSide: maxSide) : nil })
            }
            return
        }
        Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: url)
            var frames: [CGImage?] = []
            for time in times { frames.append(await frame(of: asset, at: time, maxSide: maxSide)) }
            finish(frames)
        }
    }
}

/// How history and the quick overlay reach the video editor and video export; tests replace them with fakes.
/// While a hook is nil its actions are disabled, and copies deliver the original file.
enum RecordingHooks {
    typealias Export = (_ source: URL, _ edit: VideoEdit, _ completion: @escaping (Result<URL, Error>) -> Void) -> Void
    /// Opens a recording in the video editor.
    static var openEditor: ((UUID) -> Void)? = { VideoEditorWindowController.show(entryID: $0) }
    /// false hides every way into the video editor (`EmbeddedCapture.allowsVideoEditing`): opening a recording plays it.
    static var videoEditing = true
    /// Converts a recording (with its edit) to a GIF in a temporary file. `completion` runs on the main thread.
    static var exportGIF: Export? = { source, edit, completion in
        VideoExport.gif(from: source, edit: edit, to: VideoExport.temporaryURL(extension: "gif"), completion: completion)
    }
    /// Exports a recording with its edit applied (trimmed, muted) to an MP4 in a temporary file (`shareSettings`),
    /// reporting how far it is to the hand-off waiting for it (`RecordingShareCache.starting`, or one of its own), whose
    /// Cancel stops it. `completion` runs on the main thread.
    static var exportEdited: Export? = { source, edit, completion in
        let (job, done) = RecordingShareCache.starting.map { (job: $0, completion: completion) } ?? RecordingShareCache.track(completion)
        let task = VideoExport.mp4(from: source, edit: edit, settings: shareSettings(for: source), to: VideoExport.temporaryURL(extension: "mp4"),
                                   progress: { job.report($0) }, completion: done)
        job.onCancel(task.cancel)
    }

    /// How a recording handed out with its edit is encoded: at the frame rate it was recorded at, in the quality and
    /// codec chosen in Settings › Recording. Main thread.
    static func shareSettings(for source: URL, options: RecordingOptions = AppSettings.shared.recordingOptions) -> VideoExportSettings {
        var settings = VideoExportSettings()
        let events = source.deletingLastPathComponent().appendingPathComponent(RecordingEvents.fileName)
        if let fps = RecordingEvents.framesPerSecond(at: events), VideoExportSettings.frameRates.contains(fps) { settings.framesPerSecond = fps }
        settings.quality = options.quality
        settings.codec = options.codec
        return settings
    }
}

/// How a recording leaves NeatShot: copied, saved, dragged or converted.
enum RecordingActions {
    /// Puts the recording on the clipboard as a file named with the file name template: with its edit (the pointer,
    /// a trim) drawn in when it has one (`prepareFile`, so `completion` may run later), otherwise the original at once.
    /// Main thread.
    static func copy(_ id: UUID, store: CaptureStore = .shared, settings: AppSettings = .shared, completion: @escaping (Error?) -> Void) {
        guard let source = store.mediaURL(id), let entry = store.entry(id) else { completion(CocoaError(.fileNoSuchFile)); return }
        let clipboard = ClipboardRequest()
        let finished = MediaWork.begin()
        let done: (Error?) -> Void = { error in defer { finished() }; completion(error) }
        if let edit = entry.videoEdit, !entry.isGIF, !edit.isIdentity {
            prepareFile(for: id, store: store) { prepared in
                switch prepared {
                case .failure(let error): done(error)
                case .success(let file):
                    do {
                        try clipboard.perform {
                            let named = QuickDrag.namedCopy(of: file.url, for: id, base: baseName(entry, settings: settings),
                                                            extension: file.url.pathExtension) ?? file.url
                            if file.temporary, named != file.url { removeExportedFile(file.url, source: source) }
                            if let error = putOnClipboard(named) { throw error }
                        }
                        done(nil)
                    } catch {
                        if file.temporary { removeExportedFile(file.url, source: source) }
                        done(error)
                    }
                }
            }
            return
        }
        do {
            try clipboard.perform {
                if let error = putOnClipboard(QuickDrag.deliverableURL(for: id, store: store, settings: settings)) { throw error }
            }
            done(nil)
        } catch { done(error) }
    }

    private static func putOnClipboard(_ url: URL) -> Error? {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.writeObjects([url as NSURL]) ? nil : CaptureError.imageUnavailable
    }

    /// Moves an exported temporary file to the recording's drag folder, named with the file name template.
    private static func namedCopy(of exported: URL, entry: CaptureEntry, settings: AppSettings) -> URL {
        guard let named = QuickDrag.namedCopy(of: exported, for: entry.id, base: baseName(entry, settings: settings), extension: exported.pathExtension) else {
            return exported
        }
        try? FileManager.default.removeItem(at: exported)
        return named
    }

    /// The name a saved or delivered recording gets.
    static func baseName(_ entry: CaptureEntry, settings: AppSettings) -> String {
        FileNaming.name(template: entry.isRecording ? settings.recordingFilenameTemplate : settings.filenameTemplate, date: entry.createdAt, app: entry.sourceApp ?? "", title: entry.title,
                        size: NSSize(width: entry.pixelWidth, height: entry.pixelHeight))
    }

    /// Prepares the recording with its saved edit applied: the pointer recorded as data drawn in, the trim and mutes.
    /// GIFs and unchanged recordings are returned directly; an edited video is exported first, once, and kept
    /// (`RecordingShareCache`, whose pill shows how far it is, with Cancel). When only the pointer couldn't be drawn
    /// in, the recording as captured is returned and a notice says so; a cancelled export fails with
    /// `VideoExportError.cancelled`. The caller owns a `temporary` file, never the source or a kept copy.
    static func prepareFile(for id: UUID, store: CaptureStore = .shared,
                            completion: @escaping (Result<(url: URL, temporary: Bool), Error>) -> Void) {
        guard let source = store.mediaURL(id), let entry = store.entry(id) else { completion(.failure(CocoaError(.fileNoSuchFile))); return }
        guard !entry.isGIF, let edit = entry.videoEdit, !edit.isIdentity else { completion(.success((source, false))); return }
        func fallBack(_ error: Error) -> Bool {
            // Cancelled by the user: nothing goes out.
            guard edit.onlyDrawsRecordedData, (error as? VideoExportError) != .cancelled else { return false }
            NoticeCenter.shared.show(Notice(style: .warning, title: L("The pointer couldn't be drawn in"),
                message: L("The recording was shared as it was captured, without the pointer. %@", error.localizedDescription),
                autoDismiss: 8, key: "recording.share.failed"))
            completion(.success((source, false)))
            return true
        }
        guard let export = RecordingHooks.exportEdited else {
            if !fallBack(RecordingError.unavailable) { completion(.failure(RecordingError.unavailable)) }
            return
        }
        let settings = RecordingHooks.shareSettings(for: source)
        let variant = "\(settings.codec.rawValue) \(settings.quality.rawValue) \(settings.framesPerSecond)"
        RecordingShareCache.file(for: id, edit: edit, variant: variant, store: store, export: export) { result in
            switch result {
            case .success(let file): completion(.success((file, false)))
            case .failure(let error): if !fallBack(error) { completion(.failure(error)) }
            }
        }
    }

    /// Saves the recording, with its edit, into the recordings folder without replacing a file.
    /// Encoding and copying run in the background; `completion` runs on the main thread.
    static func saveToFolder(_ id: UUID, store: CaptureStore = .shared, settings: AppSettings = .shared,
                             completion: @escaping (Result<URL, Error>) -> Void) {
        guard let source = store.mediaURL(id), let entry = store.entry(id) else { completion(.failure(CocoaError(.fileNoSuchFile))); return }
        let folder = settings.recordingFolder, base = baseName(entry, settings: settings)
        let finished = MediaWork.begin()
        prepareFile(for: id, store: store) { prepared in
            switch prepared {
            case .failure(let error): completion(.failure(error)); finished()
            case .success(let preparedFile):
                DispatchQueue.global(qos: .userInitiated).async {
                    let file = preparedFile.url
                    let result = Result { () throws -> URL in
                        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
                        catch { throw CaptureError.folderUnavailable(folder.path) }
                        return try copyUnique(file, in: folder, base: base, extension: file.pathExtension)
                    }
                    if preparedFile.temporary { removeExportedFile(file, source: source) }
                    DispatchQueue.main.async { defer { finished() }; completion(result) }
                }
            }
        }
    }

    /// Asks where to save, then exports the recording with its saved edit. Failures are shown.
    static func saveAs(_ id: UUID, store: CaptureStore = .shared, settings: AppSettings = .shared) {
        guard let source = store.mediaURL(id), let entry = store.entry(id) else { CaptureUI.show(CocoaError(.fileNoSuchFile)); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [entry.isGIF ? .gif : .mpeg4Movie]
        panel.nameFieldStringValue = baseName(entry, settings: settings) + "." + source.pathExtension
        if FileManager.default.fileExists(atPath: settings.recordingFolder.path) { panel.directoryURL = settings.recordingFolder }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        save(id, to: url, store: store) { show($0) }
    }

    /// Saves to a chosen destination atomically. An earlier file is replaced only after export and copying succeed;
    /// the original recording in history can never be replaced. The save panel handles replacement confirmation.
    static func save(_ id: UUID, to destination: URL, store: CaptureStore = .shared,
                     completion: @escaping (Result<URL, Error>) -> Void) {
        guard let source = store.mediaURL(id) else { completion(.failure(CocoaError(.fileNoSuchFile))); return }
        guard source.standardizedFileURL.resolvingSymlinksInPath() != destination.standardizedFileURL.resolvingSymlinksInPath() else {
            completion(.failure(VideoExportError.wouldOverwriteSource)); return
        }
        let finished = MediaWork.begin()
        prepareFile(for: id, store: store) { prepared in
            switch prepared {
            case .failure(let error): completion(.failure(error)); finished()
            case .success(let preparedFile):
                DispatchQueue.global(qos: .userInitiated).async {
                    let file = preparedFile.url
                    let result = Result { () throws -> URL in
                        let temporary = try temporaryCopy(of: file, near: destination)
                        defer { try? FileManager.default.removeItem(at: temporary) }
                        if FileManager.default.fileExists(atPath: destination.path) {
                            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
                        } else {
                            try FileManager.default.moveItem(at: temporary, to: destination)
                        }
                        return destination
                    }
                    if preparedFile.temporary { removeExportedFile(file, source: source) }
                    DispatchQueue.main.async { defer { finished() }; completion(result) }
                }
            }
        }
    }

    private static func removeExportedFile(_ file: URL, source: URL) {
        if file.standardizedFileURL.resolvingSymlinksInPath() != source.standardizedFileURL.resolvingSymlinksInPath() {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func temporaryCopy(of source: URL, near destination: URL) throws -> URL {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".ENShot-" + UUID().uuidString + ".tmp")
        do {
            try FileManager.default.copyItem(at: source, to: temporary)
            return temporary
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    /// Copies `source` as `base.ext` (or `base 2.ext`, …) into `folder` without replacing a file, like
    /// `FileNaming.writeUnique`: copied under a hidden name, then a free name is claimed atomically. Thread-safe.
    static func copyUnique(_ source: URL, in folder: URL, base: String, extension ext: String) throws -> URL {
        let temporary = folder.appendingPathComponent(".ENShot-" + UUID().uuidString + ".tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try FileManager.default.copyItem(at: source, to: temporary)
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
            guard rename(temporary.path, candidate.path) == 0 else {
                let code = errno
                unlink(candidate.path)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
            return candidate
        }
    }

    static var canMakeGIF: Bool { RecordingHooks.exportGIF != nil }

    /// The video editor can be opened (`RecordingHooks.videoEditing`).
    static var canEdit: Bool { RecordingHooks.videoEditing }

    /// Opens the recording in the video editor; until that is plugged in, or while editing is hidden, in the default video app.
    static func edit(_ id: UUID, store: CaptureStore = .shared) {
        if canEdit, let openEditor = RecordingHooks.openEditor { openEditor(id); return }
        guard let url = store.mediaURL(id) else { CaptureUI.show(CocoaError(.fileNoSuchFile)); return }
        NSWorkspace.shared.open(url)
    }

    /// Converts to a GIF (with the recording's edit) and puts the file on the clipboard or, with `save`, in the recordings folder.
    static func makeGIF(_ id: UUID, save: Bool, store: CaptureStore = .shared, settings: AppSettings = .shared) {
        guard let export = RecordingHooks.exportGIF, let source = store.mediaURL(id), let entry = store.entry(id) else { return }
        guard !entry.isGIF else {
            if save { saveToFolder(id, store: store, settings: settings) { show($0) } } else { copyReporting(id, store: store, settings: settings) }
            return
        }
        let folder = settings.recordingFolder, base = baseName(entry, settings: settings)
        let clipboard = save ? nil : ClipboardRequest()
        let finished = MediaWork.begin()
        export(source, store.videoEdit(for: id)) { result in
            switch result {
            case .failure(let error): CaptureUI.show(error); finished()
            case .success(let gif):
                if save {
                    DispatchQueue.global(qos: .userInitiated).async {
                        let saved = Result { () throws -> URL in
                            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            return try copyUnique(gif, in: folder, base: base, extension: "gif")
                        }
                        removeExportedFile(gif, source: source)
                        DispatchQueue.main.async { defer { finished() }; show(saved) }
                    }
                } else {
                    defer { finished() }
                    do {
                        try clipboard?.perform {
                            if let error = putOnClipboard(namedCopy(of: gif, entry: entry, settings: settings)) { throw error }
                        }
                        Toast.show(L("GIF Copied"), symbol: "doc.on.doc")
                    } catch {
                        removeExportedFile(gif, source: source)
                        CaptureUI.show(error)
                    }
                }
            }
        }
    }

    /// Copies the recording and says so. `copied` runs once it is on the clipboard.
    static func copyReporting(_ id: UUID, store: CaptureStore = .shared, settings: AppSettings = .shared, copied: (() -> Void)? = nil) {
        copy(id, store: store, settings: settings) { error in
            if let error { CaptureUI.show(error); return }
            Toast.show(L("Video Copied"), detail: store.entry(id).flatMap { $0.byteCount.map(Format.bytes) }, symbol: "doc.on.doc")
            copied?()
        }
    }

    private static func show(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url): Toast.show(L("Saved"), detail: url.lastPathComponent, symbol: "square.and.arrow.down")
        case .failure(let error): CaptureUI.show(error)
        }
    }

    /// "01:36 · 1792 × 1008 · 18.4 MB".
    static func details(_ entry: CaptureEntry, size: Bool = true) -> String {
        var parts = [Format.duration(entry.duration ?? 0)]
        if size, entry.pixelWidth > 0, entry.pixelHeight > 0 { parts.append(Format.pixels(entry.pixelWidth, entry.pixelHeight)) }
        if let bytes = entry.byteCount { parts.append(Format.bytes(bytes)) }
        return parts.joined(separator: " · ")
    }
}

/// Runs the expensive part of saving, copying and exporting: rendering, encoding and writing.
/// Small captures are handled at once on the main thread, so they feel instant and callers get the
/// result before `run` returns. Larger ones go to one background queue, one at a time: that bounds
/// memory to one big image, and keeps history, clipboard and files in the order they were requested.
enum CaptureWork {
    /// Above this many pixels (original or exported image, whichever is larger) work runs in the background.
    /// Rendering and PNG-encoding 4 MP takes about a tenth of a second; a 6K screen or a long scrolling capture, seconds.
    static var backgroundPixelThreshold: Double = 4_000_000
    private static let queue = DispatchQueue(label: "com.lionheart.enshort.capture-work", qos: .userInitiated,
                                             autoreleaseFrequency: .workItem)
    /// Jobs on the queue whose results haven't been handed back yet. Main thread only.
    private(set) static var pendingCount = 0
    private static var notice: HUDPanel?
    private static var idleWaiters: [() -> Void] = []

    /// Runs `work` and hands its result to `done` on the main thread. Call it on the main thread.
    /// `work` may run on a background thread: it must not touch UI or app state, nor call L().
    /// Returns true when it ran synchronously, so `done` has already run.
    /// `background`: runs in the background whatever the size, so the main thread stays free (the overlay's Done).
    @discardableResult
    static func run<T>(pixels: Double, title: String, background: Bool = false, _ work: @escaping () -> T,
                       done: @escaping (T) -> Void) -> Bool {
        // While older work is queued, newer work waits its turn, so a small capture's clipboard
        // or history result is never overtaken by an older large one.
        guard background || pixels > backgroundPixelThreshold || pendingCount > 0 else {
            done(autoreleasepool(invoking: work))
            return true
        }
        pendingCount += 1
        showNoticeIfStillBusy(title)
        queue.async {
            let result = work()
            DispatchQueue.main.async {
                // Counted until `done` returns, so work it starts (a document made, then delivered) queues
                // behind it without the notice flickering.
                done(result)
                finishOne()
            }
        }
        return false
    }

    /// Counts a capture that is still waiting for its image (ScreenCaptureKit), so Quit waits for it and work asked
    /// for meanwhile queues behind it. The returned closure, called once on the main thread, ends the hold; call it
    /// after the capture's own work has been handed to `run`.
    static func hold() -> () -> Void {
        pendingCount += 1
        var released = false
        return {
            guard !released else { return }
            released = true
            finishOne()
        }
    }

    private static func finishOne() {
        pendingCount -= 1
        guard pendingCount == 0 else { return }
        if let panel = notice {
            notice = nil
            NoticeCenter.shared.dismiss(panel)
        }
        let waiters = idleWaiters
        idleWaiters = []
        waiters.forEach { $0() }
    }

    /// Calls `body` on the main thread once no work is queued; at once when none is.
    /// Quitting waits for this, so a capture still being written isn't lost.
    static func whenIdle(_ body: @escaping () -> Void) {
        guard pendingCount > 0 else { body(); return }
        idleWaiters.append(body)
    }

    @discardableResult
    static func run<T>(_ document: CaptureDocument, title: String, _ work: @escaping () -> T, done: @escaping (T) -> Void) -> Bool {
        run(pixels: document.renderPixelCount, title: title, work, done: done)
    }

    /// Immediate feedback for long work; skipped when the result arrives before anyone would notice.
    private static func showNoticeIfStillBusy(_ title: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard pendingCount > 0, notice == nil else { return }
            notice = NoticeCenter.shared.show(Notice(style: .info, title: title,
                message: L("Large screenshots take a few seconds. You can keep working."), autoDismiss: 3_600, key: "capture.work"))
        }
    }
}

/// One path for every way a capture leaves NeatShot, so the overlay, quick
/// panel, history, editor and URL automation behave the same.
enum CaptureActions {
    /// Main thread only. Repeated clicks share the pending project read.
    private static var openingProjects = Set<UUID>()
    /// The save folder settings, read on the main thread for work that may run in the background.
    private struct ExportOptions {
        let folder: URL, format: ImageFormat, template: String, fullResolution: Bool
        /// Settings › Saving › Compress images automatically; nil when off.
        let compression: ImageCompression?
        /// Settings › Saving › Convert to sRGB.
        let sRGB: Bool
        /// The saved file's name, settled on the main thread (`settleName`); nil: from `template` as it's written.
        var name: String?
        init(_ settings: AppSettings) {
            folder = settings.saveFolder; format = settings.imageFormat
            template = settings.filenameTemplate; fullResolution = settings.saveAtFullResolution
            compression = settings.imageCompression; sRGB = settings.convertsToSRGB
        }
    }

    /// Settings › Ask for a name, which checks answer instead. The answer comes later, on the main thread.
    /// `discardable`: the question offers Discard.
    static var askForFileName: (_ suggested: String, _ folder: URL, _ discardable: Bool, _ answer: @escaping (FileNameAnswer) -> Void) -> Void
        = FileNamePrompt.ask

    /// Names a save of `document` before it's written, on the main thread: a template with {counter} uses up its number
    /// when the name has it. `typed`: the name Ask for a name was answered with, made a safe file name as the template is
    /// (tokens typed in are filled in too).
    private static func settleName(_ options: inout ExportOptions, for document: CaptureDocument, settings: AppSettings, typed: String? = nil,
                                   counter: Int?) {
        var template = typed ?? options.template
        // "Login.png" isn't saved as "Login.png.png".
        if typed != nil, (template as NSString).pathExtension.lowercased() == options.format.fileExtension { template = (template as NSString).deletingPathExtension }
        let name = FileNaming.name(template: template, date: document.createdAt, app: document.sourceApp ?? "", title: document.title,
                                   size: document.exportPixelSize, counter: counter)
        settings.useFileCounter(counter, savedAs: name)
        options.name = name
    }

    private static func nextCounter(_ options: ExportOptions, _ settings: AppSettings) -> Int? {
        FileNaming.usesCounter(options.template) ? settings.nextFileCounter : nil
    }

    /// Settings › Ask for a name: asks what `document`'s file is called, then writes it, with nothing waiting meanwhile.
    /// `completion` gets the file written or the error; nothing, for Cancel or Discard. `discard`: the question offers
    /// Discard, which calls it.
    private static func saveAsking(_ document: CaptureDocument, settings: AppSettings, discard: (() -> Void)? = nil,
                                   completion: @escaping (Result<URL, Error>) -> Void) {
        var options = ExportOptions(settings)
        let counter = nextCounter(options, settings)
        let suggested = FileNaming.name(template: options.template, date: document.createdAt, app: document.sourceApp ?? "", title: document.title,
                                        size: document.exportPixelSize, counter: counter)
        askForFileName(suggested, options.folder, discard != nil) { reply in
            guard case .name(let typed) = reply else {
                if reply == .discard { discard?() }
                return
            }
            settleName(&options, for: document, settings: settings, typed: typed, counter: counter)
            CaptureWork.run(document, title: L("Saving screenshot…"), { [options] in Result { try saveToFolder(document, options: options, rendered: nil) } },
                            done: completion)
        }
    }

    /// Discard in Ask for a name, which can come before the delivery has put the capture in History: it's deleted once
    /// it's there. Main thread.
    private final class PendingDiscard {
        private var delivered = false, discarded = false
        private let delete: () -> Void
        init(_ delete: @escaping () -> Void) { self.delete = delete }
        func discard() { discarded = true; if delivered { delete() } }
        func deliveryDone() { delivered = true; if discarded { delete() } }
    }

    /// What one delivery does, read from Settings once, so the background work and the steps
    /// on the main thread agree even if Settings change in between.
    private struct Plan {
        let then: AfterCapture?
        let copy, pin, openEditor, quickOverlay: Bool
        /// Copy that also shows the corner overlay: asked for explicitly (an embedded overlay's Done, with Show Quick
        /// Overlay on). NeatShot's own Copy only copies.
        let copyShowsQuickOverlay: Bool
        /// False too when Ask for a name writes the file instead.
        var save: Bool
        var export: ExportOptions
        init(then: AfterCapture?, settings: AppSettings, showsQuickOverlay: Bool? = nil) {
            self.then = then
            copy = then == .copy || (then == nil && settings.copyAfterCapture)
            save = then == .save || (then == nil && settings.saveAfterCapture)
            pin = then == .pin
            openEditor = then == nil && settings.openEditorAfterCapture
            quickOverlay = showsQuickOverlay ?? settings.showQuickOverlay
            copyShowsQuickOverlay = then == .copy && showsQuickOverlay == true
            export = ExportOptions(settings)
        }
    }

    /// The results of a delivery's expensive part, all made from one rendering.
    private struct Prepared {
        var history: Result<CaptureStore.Saved, Error>
        var png: Result<Data, Error>?
        var savedURL: Result<URL, Error>?
        var pinImage: Result<NSImage, Error>?
        /// The quick overlay's preview, scaled from the rendering, so the main thread doesn't decode the PNG again.
        var quickPreview: CGImage?
    }

    /// Called once a capture is final: saves history, then copies, saves,
    /// shows the quick overlay or opens the editor according to Settings.
    /// `then` replaces the settings for this capture (URL automation, overlay buttons).
    ///
    /// A large capture is rendered, encoded and written in the background (see `CaptureWork`) and the
    /// steps run when that is done: then this returns the document at once and `completion` (main
    /// thread) gets the outcome. Otherwise everything has happened when this returns. Either way the
    /// result is the delivered document, or nil when history and every step failed.
    /// `clipboard`: when the capture was asked for, if that was before its document was made (the overlay's Done),
    /// so something copied in between counts as newer.
    /// `autoBeautify`: false leaves this capture without the Beautify that Settings applies to every new one (⇧ held
    /// at the overlay's Done).
    @discardableResult
    static func deliver(_ document: CaptureDocument, store: CaptureStore = .shared, settings: AppSettings = .shared,
                        then: AfterCapture? = nil, clipboard: ClipboardRequest = ClipboardRequest(), autoBeautify: Bool = true,
                        showsQuickOverlay: Bool? = nil, completion: ((CaptureDocument?) -> Void)? = nil) -> CaptureDocument? {
        var document = document
        if autoBeautify, settings.autoBeautifies(document.kind), document.beautify == nil { document.beautify = settings.defaultBeautify }
        var plan = Plan(then: then, settings: settings, showsQuickOverlay: showsQuickOverlay)
        // Ask for a name: the capture is delivered now, and its file written once it's named. Discard deletes it from
        // History, which takes it off the quick overlay too.
        let asks = plan.save && settings.asksForFileName
        if asks { plan.save = false } else if plan.save { settleName(&plan.export, for: document, settings: settings, counter: nextCounter(plan.export, settings)) }
        let pending = asks ? PendingDiscard({ [id = document.id] in
            guard store.entry(id) != nil else { return }
            do { try store.delete(id) } catch { CaptureUI.show(error) }
        }) : nil
        if let pending {
            saveAsking(document, settings: settings, discard: pending.discard) { result in
                switch result {
                case .success(let url): Toast.show(L("Saved"), detail: url.lastPathComponent, symbol: "square.and.arrow.down")
                case .failure(let error): CaptureUI.show(error)
                }
            }
        }
        let ticket = store.reserveTicket()
        var result: CaptureDocument?
        let synchronous = CaptureWork.run(document, title: L("Saving screenshot…"), { [document] in
            prepare(document, store: store, ticket: ticket, plan: plan)
        }, done: { [document] prepared in
            result = finish(prepared, document: document, store: store, plan: plan, clipboard: clipboard)
            completion?(result)
            pending?.deliveryDone()
        })
        return synchronous ? result : document
    }

    /// Renders once and writes history and the save-folder file. Thread-safe: no UI, no Settings.
    private static func prepare(_ document: CaptureDocument, store: CaptureStore, ticket: UInt64, plan: Plan) -> Prepared {
        // Nothing drawn, cropped or framed, and no window shadow left out: the rendering is the original, already encoded.
        let plain = document.annotations.isEmpty && document.crop == nil && document.beautify?.enabled != true && !document.showsWindowAlone
        // The pixels it was just encoded from, unless a pin keeps them (they can be part of a whole screen's image).
        let base = plain ? (plan.pin ? document.baseCGImage : document.basePixels) : nil
        let rendered = Result { try base ?? document.renderedCGImage() }
        let png = base != nil ? .success(document.basePNG) : rendered.flatMap { image in Result { try CaptureDocument.png(from: image) } }
        var prepared = Prepared(history: Result {
            try document.validate()
            return try store.write(document, rendered: rendered.get(), png: png.get(), ticket: ticket)
        })
        // The PNG stays in memory only for the clipboard, or for the fallback copy when history failed.
        if case .failure = prepared.history { prepared.png = png } else if plan.copy { prepared.png = png }
        if plan.save {
            prepared.savedURL = rendered.flatMap { image in Result { try saveToFolder(document, options: plan.export, rendered: image) } }
        }
        if plan.pin { prepared.pinImage = rendered.map { document.image(rendered: $0) } }
        if plan.quickOverlay, plan.then == nil || plan.copyShowsQuickOverlay, document.kind != .scrolling, let image = try? rendered.get(),
           image.height < image.width * 3 {
            prepared.quickPreview = QuickDrag.previewCGImage(from: image)
        }
        return prepared
    }

    /// The visible steps, on the main thread, in the order they always had.
    /// `clipboard` is the clipboard's change count when the delivery was requested.
    private static func finish(_ prepared: Prepared, document: CaptureDocument, store: CaptureStore, plan: Plan,
                               clipboard: ClipboardRequest) -> CaptureDocument? {
        DeliveryLatency.mark("prepared")
        // History comes first. If it can't be written (disk full, unwritable folder) the capture is
        // still copied, saved, pinned or opened as asked so it isn't lost, and a failing step
        // (e.g. an unplugged save folder) doesn't cancel the steps after it. Each failure is reported.
        var delivered = false
        do {
            store.didSave(try prepared.history.get())
            delivered = true
            NotificationCenter.default.post(name: .captureCompleted, object: document.id)
            NeatShotHost.captureCompleted(document)
        } catch { CaptureUI.show(error) }
        let inHistory = delivered
        func attempt(_ step: () throws -> Void) -> Bool {
            do { try step(); delivered = true; return true } catch { CaptureUI.show(error); return false }
        }
        func result<T>(_ value: Result<T, Error>?) throws -> T { try (value ?? .failure(CaptureError.imageUnavailable)).get() }
        // Something copied after this capture was asked for (in another app, a color, recognized text) is newer:
        // a capture that took seconds to save doesn't replace it. NeatShot's copies of earlier captures don't count.
        let clipboardIsOlder = clipboard.isCurrent
        var triedCopy = false
        let copyStep = { triedCopy = true; try clipboard.perform { try putOnClipboard(result(prepared.png), compression: plan.export.compression) } }
        var savedURL: URL?
        let saveStep = { savedURL = try result(prepared.savedURL) }
        switch plan.then {
        case .copy?:
            let copied = clipboardIsOlder && attempt(copyStep)
            if plan.copyShowsQuickOverlay && inHistory {
                QuickCapturePanel.shared.present(document, copied: copied, preview: prepared.quickPreview)
            } else if copied {
                Toast.showCopied(Format.pixels(document.exportPixelSize))
            }
        case .save?:
            if plan.save, attempt(saveStep), let savedURL { Toast.show(L("Saved"), detail: savedURL.lastPathComponent, symbol: "square.and.arrow.down") }
        case .pin?:
            _ = attempt { pin(try result(prepared.pinImage), documentID: document.id) }
        case .edit?:
            if inHistory { ProjectEditorController.open(document) } else { ProjectEditorController.openUnsaved(document) }
            return document
        case nil:
            let copied = plan.copy && clipboardIsOlder && attempt(copyStep)
            if plan.save { _ = attempt(saveStep) }
            if plan.openEditor {
                if inHistory { ProjectEditorController.open(document) } else { ProjectEditorController.openUnsaved(document) }
                return document
            }
            // The quick overlay reads the capture from history.
            if plan.quickOverlay && inHistory {
                QuickCapturePanel.shared.present(document, copied: copied, preview: prepared.quickPreview)
            } else if copied {
                Toast.showCopied(Format.pixels(document.exportPixelSize))
            } else if let savedURL {
                Toast.show(L("Saved"), detail: savedURL.lastPathComponent, symbol: "square.and.arrow.down")
            }
        }
        // History and every requested step failed: keep the capture on the clipboard rather than lose it.
        if !delivered, !triedCopy, clipboardIsOlder, attempt(copyStep) { Toast.showCopied(Format.pixels(document.exportPixelSize)) }
        if !delivered, (try? document.validate()) != nil {
            // Disk failure must not force a choice between losing these pixels and replacing a newer copy.
            ProjectEditorController.openUnsaved(document)
            delivered = true
        }
        return delivered ? document : nil
    }

    /// Copies the rendered image on the calling (main) thread. A capture that may be large belongs in `copy(_:completion:)`.
    static func copy(_ document: CaptureDocument) throws {
        let clipboard = ClipboardRequest()
        let compression = AppSettings.shared.imageCompression
        try clipboard.perform { try putOnClipboard(document.renderedPNG(), compression: compression) }
    }

    /// Copies the rendered image, rendering and encoding a large capture in the background.
    /// `completion` runs on the main thread once the clipboard holds the image, or with the error.
    static func copy(_ document: CaptureDocument, completion: @escaping (Error?) -> Void) {
        let clipboard = ClipboardRequest()
        let compression = AppSettings.shared.imageCompression
        CaptureWork.run(document, title: L("Preparing screenshot…"), { Result { try document.renderedPNG() } }) { png in
            completion(error { try clipboard.perform { try putOnClipboard(png.get(), compression: compression) } })
        }
    }

    /// Copies a history capture. Its PNG is the capture's rendering, so nothing is loaded or rendered.
    /// A recording is copied as its file.
    static func copy(_ id: UUID, store: CaptureStore = .shared, completion: @escaping (Error?) -> Void) {
        if store.entry(id)?.isRecording == true { RecordingActions.copy(id, store: store, completion: completion); return }
        let url = store.imageURL(id)
        let clipboard = ClipboardRequest()
        let pixels = store.entry(id).map { Double($0.pixelWidth) * Double($0.pixelHeight) } ?? 0
        let compression = AppSettings.shared.imageCompression
        CaptureWork.run(pixels: pixels, title: L("Preparing screenshot…"), { Result { try Data(contentsOf: url) } }) { png in
            completion(error { try clipboard.perform { try putOnClipboard(png.get(), compression: compression) } })
        }
    }

    /// The PNG goes on the clipboard at once; with automatic compression on, a smaller one replaces it when ready.
    private static func putOnClipboard(_ png: Data, compression: ImageCompression?) throws {
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setData(png, forType: .png) else { throw CaptureError.imageUnavailable }
        ImageCompressor.compressClipboard(png, with: compression)
    }

    private static func error(_ body: () throws -> Void) -> Error? {
        do { try body(); return nil } catch { return error }
    }

    /// Copies the history PNG as a file, for apps that accept files but not images.
    static func copyAsFile(_ id: UUID, store: CaptureStore = .shared) {
        if store.entry(id)?.isRecording == true { RecordingActions.copyReporting(id, store: store); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([QuickDrag.deliverableURL(for: id, store: store, settings: .shared) as NSURL])
    }

    static func copyText(_ id: UUID, store: CaptureStore = .shared) -> Bool {
        guard let text = store.entry(id)?.recognizedText, !text.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        return true
    }

    static func revealInFinder(_ id: UUID, store: CaptureStore = .shared) {
        NSWorkspace.shared.activateFileViewerSelecting([store.fileURL(id)])
    }

    /// Opens a history capture: a screenshot in the editor, a recording in the video editor.
    static func open(_ id: UUID, store: CaptureStore = .shared) {
        if store.entry(id)?.isRecording == true { RecordingActions.edit(id, store: store); return }
        guard ProjectEditorController.showOpenEditor(id) == nil, openingProjects.insert(id).inserted else { return }
        store.load(id) { result in
            defer { openingProjects.remove(id) }
            switch result {
            case .success(let document): ProjectEditorController.open(document)
            case .failure(let error): CaptureUI.show(error)
            }
        }
    }

    /// Writes the image to the configured folder using the filename template, on the calling (main) thread.
    /// A capture that may be large belongs in `saveToFolder(_:settings:completion:)`.
    @discardableResult
    static func saveToFolder(_ document: CaptureDocument, settings: AppSettings = .shared) throws -> URL {
        var options = ExportOptions(settings)
        settleName(&options, for: document, settings: settings, counter: nextCounter(options, settings))
        return try saveToFolder(document, options: options, rendered: nil)
    }

    /// Like `saveToFolder(_:settings:)`, rendering, encoding and writing a large capture in the background.
    /// `completion` runs on the main thread with the file written, or the error.
    /// With Ask for a name on, once the name is given; not at all for Cancel.
    static func saveToFolder(_ document: CaptureDocument, settings: AppSettings = .shared, completion: @escaping (Result<URL, Error>) -> Void) {
        if settings.asksForFileName { saveAsking(document, settings: settings, completion: completion); return }
        var options = ExportOptions(settings)
        settleName(&options, for: document, settings: settings, counter: nextCounter(options, settings))
        CaptureWork.run(document, title: L("Saving screenshot…"), { Result { try saveToFolder(document, options: options, rendered: nil) } },
                        done: completion)
    }

    /// Thread-safe. `rendered` reuses a rendering the caller already has.
    private static func saveToFolder(_ document: CaptureDocument, options: ExportOptions, rendered: CGImage?) throws -> URL {
        let folder = options.folder
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch { throw CaptureError.folderUnavailable(folder.path) }
        let base = options.name ?? FileNaming.name(template: options.template, date: document.createdAt, app: document.sourceApp ?? "",
                                                   title: document.title, size: document.exportPixelSize)
        let data = try encode(document, options: options, rendered: rendered)
        try DiskSpace.ensureRoom(for: Int64(data.count), at: folder)
        // The name is claimed when the finished file is moved into place, so a save running at the same time can't take it too.
        let url = try FileNaming.writeUnique(data, in: folder, base: base, extension: options.format.fileExtension)
        ImageCompressor.compressWritten(url, with: options.compression)
        return url
    }

    private static func encode(_ document: CaptureDocument, options: ExportOptions, rendered: CGImage?) throws -> Data {
        try autoreleasepool {
            try ImageEncoder.data(from: ImageEncoder.exportImage(document, fullResolution: options.fullResolution, rendered: rendered),
                                  format: options.format, sRGB: options.sRGB)
        }
    }

    /// The image for a drag out of the editor, as a file another app takes: encoded as Export Image does, and named
    /// with the file-name template without {counter}, like a drag from the quick overlay. The settings are read now,
    /// on the main thread; the job returned renders, encodes and writes, on any thread.
    static func dragFileJob(_ document: CaptureDocument, settings: AppSettings = .shared) -> () throws -> URL {
        let options = ExportOptions(settings)
        let base = FileNaming.name(template: options.template, date: document.createdAt, app: document.sourceApp ?? "",
                                   title: document.title, size: document.exportPixelSize)
        return {
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(options.format.fileExtension)
            defer { try? FileManager.default.removeItem(at: scratch) }
            try encode(document, options: options, rendered: nil).write(to: scratch, options: .atomic)
            // A path of its own for each drag, kept as long as the quick overlay's (`QuickDrag.copyLifetime`).
            guard let url = QuickDrag.namedCopy(of: scratch, for: document.id, base: base, extension: options.format.fileExtension) else {
                throw CaptureError.imageUnavailable
            }
            ImageCompressor.compressWritten(url, with: options.compression)
            return url
        }
    }

    /// Asks where to save, then renders and writes the image (in the background when it is large).
    /// Failures after the panel closed are shown rather than thrown.
    static func exportImage(_ document: CaptureDocument, settings: AppSettings = .shared) throws {
        let panel = NSSavePanel()
        let format = settings.imageFormat
        panel.allowedContentTypes = [format.type]
        let counter = FileNaming.usesCounter(settings.filenameTemplate) ? settings.nextFileCounter : nil
        panel.nameFieldStringValue = FileNaming.name(template: settings.filenameTemplate, date: document.createdAt,
            app: document.sourceApp ?? "", title: document.title, size: document.exportPixelSize, counter: counter) + "." + format.fileExtension
        if FileManager.default.fileExists(atPath: settings.saveFolder.path) { panel.directoryURL = settings.saveFolder }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.useFileCounter(counter, savedAs: url.deletingPathExtension().lastPathComponent)
        let options = ExportOptions(settings)
        CaptureWork.run(document, title: L("Saving screenshot…"), {
            // The panel already asked before replacing an existing file.
            Result { () throws -> ImageCompressor.Outcome? in
                let data = try encode(document, options: options, rendered: nil)
                try DiskSpace.ensureRoom(for: Int64(data.count), at: url.deletingLastPathComponent())
                try data.write(to: url, options: .atomic)
                return ImageCompressor.compressWritten(url, with: options.compression)
            }
        }) { result in
            switch result {
            case .success(let outcome):
                Toast.show(L("Saved"), detail: [url.lastPathComponent, outcome?.savingText].compactMap { $0 }.joined(separator: " · "), symbol: "square.and.arrow.down")
            case .failure(let error): CaptureUI.show(error)
            }
        }
    }

    /// Asks where to save, then writes the project (in the background when it is large).
    /// Failures after the panel closed are shown rather than thrown.
    static func exportProject(_ document: CaptureDocument) throws {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(exportedAs: "com.lionheart.enshort.project")]
        // The title may hold path separators, control characters or thousands of characters.
        panel.nameFieldStringValue = FileNaming.name(template: "{title}", title: document.title) + ".enshot"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        CaptureWork.run(document, title: L("Saving screenshot…"), { Result { try writeProject(document, to: url) } }) { result in
            switch result {
            case .success: Toast.show(L("Saved"), detail: url.lastPathComponent, symbol: "square.and.arrow.down")
            case .failure(let error): CaptureUI.show(error)
            }
        }
    }

    /// Writes a project file once there's room for it: as large as the one History keeps for the capture, or, for one
    /// not in History, its PNG as JSON text (a third larger).
    static func writeProject(_ document: CaptureDocument, to url: URL, store: CaptureStore = .shared) throws {
        let kept = (try? store.projectURL(document.id).resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        try DiskSpace.ensureRoom(for: Int64(kept ?? document.basePNG.count * 4 / 3), at: url.deletingLastPathComponent())
        try document.write(to: url)
    }

    static func openProject() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(exportedAs: "com.lionheart.enshort.project")]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { importProject(url) }
    }

    /// Adds a project file to history and opens it in the editor. A large project is rendered and
    /// written in the background and the editor opens when it is in history; failures are shown.
    @discardableResult
    static func importProject(_ url: URL, store: CaptureStore = .shared) -> CaptureDocument? {
        do {
            var document = try CaptureDocument.read(from: url)
            // Imported files are independent from any local history record.
            document.id = UUID()
            if document.kind == nil { document.kind = .imported }
            var failed = false
            store.save(document) { [document] error in
                if let error { failed = true; CaptureUI.show(error) } else { ProjectEditorController.open(document) }
            }
            return failed ? nil : document
        } catch { CaptureUI.show(error); return nil }
    }

    /// Pins a capture at its natural size in the middle of the screen, rendering on the calling (main) thread.
    /// A capture that may be large belongs in `pin(_:completion:)`.
    static func pin(_ document: CaptureDocument) throws {
        pin(try document.renderedImage(), documentID: document.id)
    }

    /// Like `pin(_:)`, rendering a large capture in the background. `completion` runs on the main thread.
    static func pin(_ document: CaptureDocument, completion: @escaping (Error?) -> Void) {
        CaptureWork.run(document, title: L("Preparing screenshot…"), { Result { try document.renderedImage() } }) { image in
            completion(error { pin(try image.get(), documentID: document.id) })
        }
    }

    private static func pin(_ image: NSImage, documentID: UUID) {
        let frame = (NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let scale = min(1, frame.width * 0.7 / image.size.width, frame.height * 0.7 / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        PinManager.shared.pin(image: image, screenRect: NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                                                               width: size.width, height: size.height), documentID: documentID)
    }

    /// Deletes a capture after asking. `confirm` asks (title, message); checks answer without an alert.
    static func delete(_ id: UUID, store: CaptureStore = .shared,
                       confirm: (_ title: String, _ message: String) -> Bool = { CaptureUI.confirm($0, message: $1, confirmTitle: L("Delete")) }) -> Bool {
        let confirmed = store.entry(id)?.isRecording == true
            ? confirm(L("Delete this recording?"), L("The video will be deleted and can't be recovered. Files you saved or exported aren't affected."))
            : confirm(L("Delete this screenshot?"), L("The image and its editable project will be deleted and can't be recovered. Files you exported aren't affected."))
        guard confirmed else { return false }
        do { try store.delete(id); return true } catch { CaptureUI.show(error); return false }
    }
}
