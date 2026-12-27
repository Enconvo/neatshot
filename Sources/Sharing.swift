import Cocoa
import AVFoundation
import CryptoKit

/// The file a share link is made of.
struct SharePayload {
    var file: ShareUpload.File
    /// A copy made for this share, removed once it is done.
    var temporary: Bool
    var kind: SharedLink.Kind
    var title: String
    var captureID: UUID?
}

extension AppSettings {
    /// Set once the person agreed to the first upload, which says what leaves the Mac.
    var sharingConsented: Bool {
        get { defaults.bool(forKey: "ENShot.SharingConsented") }
        set { defaults.set(newValue, forKey: "ENShot.SharingConsented") }
    }
}

/// Share actions: a NeatShot Cloud link (uploaded with progress, then copied), and the system share popover (AirDrop,
/// Mail, Messages…). Nothing leaves the Mac until the person chooses one of them. Main thread.
enum Sharing {
    static var client = ShareClient.shared
    static var links = SharedLinkStore.shared
    /// Whether this build has a configured share server for creating new links.
    static var isLinkSharingEnabled: Bool { client.isConfigured }
    /// Asked before the first upload; checks answer for the person.
    static var askConsent: (AppSettings) -> Bool = { ShareConsent.ask(settings: $0) }
    /// Uploads in progress.
    private(set) static var uploads: [ShareUpload] = []
    /// Shown while something is being prepared or uploaded.
    static var progress: ShareProgressReporting = ShareProgressHUD.shared
    /// How long preparing a file (an export the video editor makes, say) may take before the share gives up.
    static var preparationTimeout: TimeInterval = 900
    /// A link copied again instead of uploading again has at least this long left.
    static let reuseMargin: TimeInterval = 300
    /// Says a share had nothing to share; checks replace it.
    static var beep: () -> Void = { NSSound.beep() }
    /// Posted when a history capture's upload starts, moves on or ends; `userInfo["captureID"]` says which.
    static let progressChanged = ShareHost.progressChanged
    /// Uploads under way by job: the history capture each shows, and how far it is (0 while its file is prepared).
    private static var captureJobs: [Int: (id: UUID, fraction: Double)] = [:]
    /// An upload making the link of an unchanged history capture, and the Copy Links waiting for it: for the link as
    /// soon as it can be handed out, and for the upload's result.
    private final class Flight {
        var link: (url: URL, job: Int)?
        var linkWaiters: [(URL, Int) -> Void] = []
        var waiters: [(Result<SharedLink, Error>) -> Void] = []
    }
    /// The uploads others can join, by capture and source.
    private static var flights: [String: Flight] = [:]

    // MARK: Share links

    /// Uploads `item` to NeatShot Cloud and copies its link. The first time, it asks first.
    static func copyLink(_ item: ShareItem, store: CaptureStore = .shared, settings: AppSettings = .shared,
                         completion: ((Result<SharedLink, Error>) -> Void)? = nil) {
        copyLinks([item], store: store, settings: settings) { result in completion?(result.map { $0[0] }) }
    }

    /// Uploads each item and copies the links, one per line, in order. A history capture that already has a live link
    /// and hasn't changed since gets that link again at once, and one that is uploading gets the link that upload makes.
    /// A recording, or an image big enough to have a poster, has its link copied as soon as the share is made, while
    /// the file still uploads (its page says so meanwhile); the toast at the end says the upload finished. A link
    /// that couldn't be made is left out and said in a notice that offers to try those again; one copied already
    /// whose upload then failed is said to be copied but not working. `completion` gets the links made, or the first
    /// error.
    static func copyLinks(_ items: [ShareItem], store: CaptureStore = .shared, settings: AppSettings = .shared,
                          completion: ((Result<[SharedLink], Error>) -> Void)? = nil) {
        guard isLinkSharingEnabled else { completion?(.failure(ShareError.unconfigured)); return }
        guard !items.isEmpty else { completion?(.failure(ShareError.fileUnavailable)); return }
        let clipboard = ClipboardRequest()
        var made: [Int: SharedLink] = [:], failed: [(index: Int, error: Error)] = []
        var pending: [(index: Int, item: ShareItem, source: String?)] = []
        for (index, item) in items.enumerated() {
            let source: String? = { if case .capture(let id) = item { return fingerprint(of: id, store: store) }; return nil }()
            if let source, let id = item.captureID, let link = liveLink(for: id, source: source) { made[index] = link }
            else { pending.append((index, item, source)) }
        }
        if !pending.isEmpty {
            guard settings.sharingConsented || askConsent(settings) else { completion?(.failure(ShareError.cancelled)); return }
            settings.sharingConsented = true
        }
        // Links that can be handed out while their files upload, with the job showing each upload.
        var early: [Int: (url: URL, job: Int)] = [:]
        // The items whose links were copied while they uploaded, and when.
        var waitedFor: Set<Int> = [], handedOut: Date?
        let known = DispatchGroup(), group = DispatchGroup()
        for (index, item, source) in pending {
            group.enter()
            known.enter()
            var isKnown = false
            let know = { if !isKnown { isKnown = true; known.leave() } }
            let linked: (URL, Int) -> Void = { url, job in early[index] = (url, job); know() }
            let done: (Result<SharedLink, Error>) -> Void = { result in
                switch result {
                case .success(let link): made[index] = link
                case .failure(let error): failed.append((index, error))
                }
                know()
                group.leave()
            }
            guard let source, let id = item.captureID else {
                makeLink(item, source: nil, store: store, settings: settings, linked: linked, completion: done)
                continue
            }
            let key = id.uuidString + "|" + source
            if let flight = flights[key] {
                if let link = flight.link { linked(link.url, link.job) } else { flight.linkWaiters.append(linked) }
                flight.waiters.append(done)
                continue
            }
            let flight = Flight()
            flight.linkWaiters = [linked]
            flight.waiters = [done]
            flights[key] = flight
            makeLink(item, source: source, store: store, settings: settings, linked: { url, job in
                flight.link = (url, job)
                let waiting = flight.linkWaiters
                flight.linkWaiters = []
                waiting.forEach { $0(url, job) }
            }) { result in
                if flights[key] === flight { flights[key] = nil }
                flight.waiters.forEach { $0(result) }
            }
        }
        known.notify(queue: .main) {
            // Every item has its link now, or failed: while some still upload, the links are copied now, not at the end.
            let uploading = Set(early.keys).subtracting(made.keys).subtracting(failed.map(\.index))
            guard !uploading.isEmpty else { return }
            let urls = items.indices.compactMap { made[$0]?.url ?? early[$0]?.url }
            guard (try? clipboard.perform({ copyToClipboard(urls) })) != nil else { return }
            waitedFor = uploading
            handedOut = Date()
            uploading.compactMap { early[$0]?.job }.forEach { progress.linkCopied($0) }
        }
        group.notify(queue: .main) {
            let madeLinks = made.keys.sorted().compactMap { made[$0] }
            let errors = failed.sorted { $0.index < $1.index }.filter { !isCancellation($0.error) }
            if let handedOut {
                // Copied already: the toast says the uploads are done, or that cancelling left a link that won't work.
                let finished = waitedFor.filter { made[$0] != nil }.count
                let cancelled = failed.contains { waitedFor.contains($0.index) && isCancellation($0.error) }
                if finished > 0, let first = madeLinks.first {
                    // Done before the pill could say the link was copied: the toast says it.
                    let quick = Date().timeIntervalSince(handedOut) < 1
                    let title = quick ? (madeLinks.count == 1 ? L("Link Copied") : L("%d Links Copied", madeLinks.count))
                        : (finished == 1 ? L("Upload Finished") : L("%d Uploads Finished", finished))
                    Toast.show(title, detail: expiryDescription(first.expiresAt), symbol: "link")
                } else if cancelled, errors.isEmpty {
                    Toast.show(L("Upload Cancelled"), detail: L("The link you copied won't work"), symbol: "link")
                }
            } else if !madeLinks.isEmpty {
                deliver(madeLinks, clipboard: clipboard)
            }
            if let first = errors.first?.error {
                // Only what trying again may make: a file too big now is too big then.
                let retry = errors.filter { canTryAgain($0.error) }.map { items[$0.index] }
                let lost = errors.filter { waitedFor.contains($0.index) }.count
                var message = items.count == 1 ? first.localizedDescription
                    : L("%d of %d links couldn't be made. %@", errors.count, items.count, first.localizedDescription)
                if lost > 0 { message = lost == 1 ? L("Its file didn't finish uploading. %@", message) : L("Their files didn't finish uploading. %@", message) }
                let title = lost == 0 ? L("Couldn't make a link") : lost == 1 ? L("The link you copied won't work") : L("%d links you copied won't work", lost)
                var actions = [NoticeAction(title: L("Close"), handler: {})]
                if !retry.isEmpty {
                    actions.append(NoticeAction(title: L("Try Again"), isPrimary: true, handler: { copyLinks(retry, store: store, settings: settings) }))
                }
                NoticeCenter.shared.show(Notice(style: .error, title: title, message: message, actions: actions, key: "share.failed"))
            }
            if madeLinks.isEmpty { completion?(.failure(failed.first?.error ?? ShareError.cancelled)) } else { completion?(.success(madeLinks)) }
        }
    }

    /// Prepares and uploads one item, with progress, and lists its link. `linked` gets the link and the job showing
    /// its upload as soon as the link can be handed out, before the upload is done (`ShareUpload.onLink`).
    private static func makeLink(_ item: ShareItem, source: String?, store: CaptureStore, settings: AppSettings,
                                 linked: ((URL, Int) -> Void)? = nil, completion: @escaping (Result<SharedLink, Error>) -> Void) {
        // Settled once the file is ready, the preparation failed or timed out, or it was cancelled meanwhile.
        var settled = false
        var job = 0
        let fail: (Error) -> Void = { error in
            progress.end(job)
            track(job, nil)
            completion(.failure(error))
        }
        job = progress.begin(cancel: {
            guard !settled else { return }
            settled = true
            fail(ShareError.cancelled)
        })
        track(job, item.captureID.map { ($0, 0) })
        DispatchQueue.main.asyncAfter(deadline: .now() + preparationTimeout) {
            guard !settled else { return }
            settled = true
            fail(ShareError.timedOut)
        }
        prepare(item, store: store, settings: settings) { prepared in
            let payload: SharePayload
            switch prepared {
            case .failure(let error):
                guard !settled else { return }
                settled = true
                return fail(error)
            case .success(let value): payload = value
            }
            guard !settled else {
                // Cancelled or timed out meanwhile: what came too late is dropped.
                if payload.temporary { try? FileManager.default.removeItem(at: payload.file.url) }
                return
            }
            settled = true
            var upload: ShareUpload?
            upload = ShareUpload(client: client, file: payload.file, expiresIn: SharedLink.lifetimeDays) { result in
                uploads.removeAll { $0 === upload }
                if payload.temporary { try? FileManager.default.removeItem(at: payload.file.url) }
                switch result {
                case .failure(let error): fail(error)
                case .success(let shared):
                    progress.end(job)
                    track(job, nil)
                    let link = SharedLink(id: shared.id, url: shared.url, createdAt: Date(), expiresAt: shared.expiresAt, kind: payload.kind,
                                          title: payload.title, byteCount: shared.byteCount, captureID: payload.captureID, source: source)
                    links.add(link, token: shared.token)
                    completion(.success(link))
                }
            }
            guard let upload else { return }
            upload.onProgress = { fraction in
                progress.update(job, fraction: fraction)
                if let id = captureJobs[job]?.id { track(job, (id, fraction)) }
            }
            upload.onStall = { progress.stall(job, $0) }
            upload.onLink = { url in linked?(url, job) }
            progress.setCancel(job) { upload.cancel() }
            uploads.append(upload)
            upload.start()
        }
    }

    /// The person stopped it: the share, or the export it waited for. Nothing to say about it.
    static func isCancellation(_ error: Error) -> Bool {
        (error as? ShareError) == .cancelled || (error as? VideoExportError) == .cancelled
    }

    /// Whether trying again may make the link: not when the server refused the file itself (too big, a kind it doesn't
    /// take) or today's limit is used up, nor when the capture is gone. A limit for the hour, or a busy server, passes.
    static func canTryAgain(_ error: Error) -> Bool {
        switch error as? ShareError {
        case .cancelled, .unconfigured: return false
        case .refused(let status, let code, _, _): return status >= 500 || code == "rate_limited" || code == "upload_expired"
        case .offline, .invalidResponse, .fileUnavailable, .keychainUnavailable, .timedOut: return true
        case nil:
            let error = error as NSError
            return !(error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code))
        }
    }

    /// How far the upload of a history capture is (0 while its file is prepared), or nil when none is under way.
    static func uploadProgress(for id: UUID) -> Double? {
        captureJobs.values.filter { $0.id == id }.map(\.fraction).min()
    }

    #if DEBUG
    /// Shows `id` uploading `fraction` of the way (0 while prepared), or nothing with nil, as an upload would: for
    /// checks of cards and rows, with no server.
    static func setUploadProgressForTesting(_ fraction: Double?, for id: UUID) {
        let job = -1 - abs(id.hashValue % 1_000_000)
        track(job, fraction.map { (id, $0) })
    }
    #endif

    private static func track(_ job: Int, _ capture: (id: UUID, fraction: Double)?) {
        let id = capture?.id ?? captureJobs[job]?.id
        // Progress moves in small steps: cards and rows are told about whole percents.
        if let capture, let old = captureJobs[job], (old.fraction * 100).rounded() == (capture.fraction * 100).rounded() { return }
        captureJobs[job] = capture
        if let id { NotificationCenter.default.post(name: progressChanged, object: nil, userInfo: ["captureID": id]) }
    }

    /// What a history capture is made of now, to tell whether a link made from it still shows it: the file's size and
    /// modification date, and a recording's edit. Nil when it's gone.
    static func fingerprint(of id: UUID, store: CaptureStore) -> String? {
        guard let entry = store.entry(id),
              let values = try? store.fileURL(id).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
        var source = "\(size)-\(Int((modified.timeIntervalSince1970 * 1_000).rounded()))"
        if entry.isRecording, let edit = entry.videoEdit {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            if let data = try? encoder.encode(edit) { source += "-" + SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined() }
        }
        return source
    }

    /// The newest link made from this capture as it is now (`source`), with `reuseMargin` left at least.
    static func liveLink(for id: UUID, source: String, now: Date = Date()) -> SharedLink? {
        links.links.filter { $0.captureID == id && $0.source == source && $0.expiresAt.timeIntervalSince(now) > reuseMargin }
            .max { $0.createdAt < $1.createdAt }
    }

    /// The links go on the clipboard, unless something else was copied while they uploaded: then a notice offers them.
    static func deliver(_ made: [SharedLink], clipboard: ClipboardRequest) {
        guard let first = made.first else { return }
        let expiry = expiryDescription(first.expiresAt)
        do {
            try clipboard.perform { copyToClipboard(made.map(\.url)) }
            Toast.show(made.count == 1 ? L("Link Copied") : L("%d Links Copied", made.count), detail: expiry, symbol: "link")
        } catch {
            NoticeCenter.shared.show(Notice(style: .info, title: made.count == 1 ? L("Your link is ready") : L("Your links are ready"),
                message: L("It wasn't copied, so it doesn't replace what you copied meanwhile. %@", expiry),
                actions: [NoticeAction(title: L("Open"), handler: { made.forEach { openInBrowser($0.url) } }),
                          NoticeAction(title: L("Copy Link"), isPrimary: true, handler: { copyLinksAgain(made) })],
                key: "share.ready"))
        }
    }

    static func copyLinkAgain(_ link: SharedLink) { copyLinksAgain([link]) }

    private static func copyLinksAgain(_ made: [SharedLink]) {
        guard let first = made.first else { return }
        copyToClipboard(made.map(\.url))
        Toast.show(made.count == 1 ? L("Link Copied") : L("%d Links Copied", made.count), detail: expiryDescription(first.expiresAt), symbol: "link")
    }

    /// One link as text and as a URL; several as lines of text.
    private static func copyToClipboard(_ urls: [URL]) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(urls.map(\.absoluteString).joined(separator: "\n"), forType: .string)
        if urls.count == 1 { board.setString(urls[0].absoluteString, forType: .URL) }
    }

    /// Opens a saved or newly returned share link only if its URL uses an approved browser scheme (C02/SEC-03).
    @discardableResult
    static func openInBrowser(_ url: URL) -> Bool {
        guard ShareClient.isSafeBrowserURL(url) else { return false }
        return NSWorkspace.shared.open(url)
    }

    /// Deletes a link on the server that created it (its own URL origin), then here. `completion` gets the error when
    /// the server or Keychain couldn't be reached.
    static func delete(_ link: SharedLink, completion: ((Error?) -> Void)? = nil) {
        switch links.tokenStatus(for: link.id) {
        case .value(let token):
            client.delete(link.id, at: link.url, token: token) { error in
                if error == nil { links.remove(link.id) }
                completion?(error)
            }
        case .notFound:
            // Without its token only the server's expiry removes it; it is forgotten here.
            links.remove(link.id)
            completion?(nil)
        case .failed:
            // Keychain locked or denied: do not treat as "no token" — report error and keep the record (C01).
            completion?(ShareError.keychainUnavailable)
        }
    }

    /// "Expires in 23 hours".
    static func expiryDescription(_ date: Date, now: Date = Date()) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds < 3_600 { return L("Expires in less than an hour") }
        let hours = Int((seconds / 3_600).rounded(.up))
        if hours < 48 { return hours == 1 ? L("Expires in 1 hour") : L("Expires in %d hours", hours) }
        return L("Expires in %d days", Int((seconds / 86_400).rounded(.up)))
    }

    // MARK: Preparing the file

    /// The file to upload: the image (compressed when automatic compression is on), or the recording with its edit.
    /// A history capture is uploaded from the same named copy the share popover gets.
    /// `completion` runs on the main thread.
    static func prepare(_ item: ShareItem, store: CaptureStore, settings: AppSettings,
                        completion: @escaping (Result<SharePayload, Error>) -> Void) {
        let compression = settings.imageCompression
        switch item {
        case .capture(let id):
            guard let entry = store.entry(id) else { return completion(.failure(CocoaError(.fileNoSuchFile))) }
            fileResults(for: [id], store: store, settings: settings, compressed: true) { results in
                let url: URL
                switch results[id] ?? .failure(CocoaError(.fileNoSuchFile)) {
                case .failure(let error): return completion(.failure(error))
                case .success(let file): url = file
                }
                if entry.isRecording { return describeMedia(url, temporary: false, title: entry.title, captureID: id, completion: completion) }
                // History keeps no point size; a capture is nearly always of a screen like this one.
                let density = Double(NSScreen.main?.backingScaleFactor ?? 1)
                queue.async {
                    let result = Result { try imagePayload(url, data: Data(contentsOf: url), temporary: false, title: entry.title, captureID: id, density: density) }
                    DispatchQueue.main.async { completion(result) }
                }
            }
        case .document(let document):
            let density = Double(document.exportPixelSize.width / max(1, document.exportLogicalSize.width))
            let captureID = store.entry(document.id) != nil ? document.id : nil
            // Rendered where the editor's own copies are, so a share sees the same pixels as a copy made at that moment.
            CaptureWork.run(document, title: L("Preparing screenshot…"), { Result { try document.renderedPNG() } }) { rendered in
                switch rendered {
                case .failure(let error): completion(.failure(error))
                case .success(let png):
                    encode(title: document.title, captureID: captureID, density: density, compression: compression, completion: completion) { png }
                }
            }
        case .image(let image, let title, let captureID):
            guard let cg = image.cgImageValue else { return completion(.failure(CaptureError.imageUnavailable)) }
            let density = Double(cg.width) / Double(max(1, image.size.width))
            encode(title: title, captureID: captureID, density: density, compression: compression, completion: completion) { try CaptureDocument.png(from: cg) }
        case .exported(let title, let captureID, let make):
            make { made in
                switch made {
                case .failure(let error): completion(.failure(error))
                case .success(let url): describeMedia(url, temporary: true, title: title, captureID: captureID, completion: completion)
                }
            }
        }
    }

    private static let queue = DispatchQueue(label: "com.lionheart.enshort.share", qos: .userInitiated)

    static var temporaryFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("ENShot-Share", isDirectory: true) }

    private static func temporaryFile(_ ext: String) throws -> URL {
        try FileManager.default.createDirectory(at: temporaryFolder, withIntermediateDirectories: true)
        return temporaryFolder.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    /// Encodes and compresses an image in the background into a temporary file.
    private static func encode(title: String, captureID: UUID?, density: Double, compression: ImageCompression?,
                               completion: @escaping (Result<SharePayload, Error>) -> Void, png: @escaping () throws -> Data) {
        queue.async {
            let result = Result { () throws -> SharePayload in
                var data = try png()
                if let compression { data = ImageCompressor.compress(data, with: compression).data }
                let url = try temporaryFile(data.starts(with: [0xFF, 0xD8, 0xFF]) ? "jpg" : "png")
                try data.write(to: url)
                return imagePayload(url, data: data, temporary: true, title: title, captureID: captureID, density: density)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// An image file with its pixel size, and a poster when a chat preview would be too big. Any thread.
    private static func imagePayload(_ url: URL, data: Data, temporary: Bool, title: String, captureID: UUID?, density: Double) -> SharePayload {
        let isJPEG = data.starts(with: [0xFF, 0xD8, 0xFF])
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        let width = properties?[kCGImagePropertyPixelWidth] as? Int, height = properties?[kCGImagePropertyPixelHeight] as? Int
        // Chat apps fetch the preview image themselves, and some give up on big ones.
        let poster = data.count > 1_500_000 || max(width ?? 0, height ?? 0) > 2_400 ? source.flatMap { posterJPEG(from: $0) } : nil
        return SharePayload(file: ShareUpload.File(url: url, type: isJPEG ? "image/jpeg" : "image/png", width: width, height: height,
                                                   density: density >= 1 && density <= 4 ? density : nil, duration: nil, poster: poster),
                            temporary: temporary, kind: .image, title: title, captureID: captureID)
    }

    /// A video or GIF, with its size, length and poster.
    private static func describeMedia(_ url: URL, temporary: Bool, title: String, captureID: UUID?,
                                      completion: @escaping (Result<SharePayload, Error>) -> Void) {
        let ext = url.pathExtension.lowercased()
        let type = ext == "gif" ? "image/gif" : (ext == "mov" ? "video/quicktime" : "video/mp4")
        Task { @MainActor in
            let details = await mediaDetails(url, isGIF: type == "image/gif")
            completion(.success(SharePayload(
                file: ShareUpload.File(url: url, type: type, width: details.width, height: details.height, density: nil,
                                       duration: details.duration, poster: details.poster),
                temporary: temporary, kind: .recording, title: title, captureID: captureID)))
        }
    }

    /// The size, length and a poster (the first frame) of a video or GIF.
    @MainActor
    static func mediaDetails(_ url: URL, isGIF: Bool) async -> (width: Int?, height: Int?, duration: Double?, poster: Data?) {
        if isGIF {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return (nil, nil, nil, nil) }
            return (properties[kCGImagePropertyPixelWidth] as? Int, properties[kCGImagePropertyPixelHeight] as? Int, nil, posterJPEG(from: source))
        }
        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        var size: CGSize?
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let loaded = try? await track.load(.naturalSize, .preferredTransform) {
            let turned = loaded.0.applying(loaded.1)
            size = CGSize(width: abs(turned.width), height: abs(turned.height))
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1_600, height: 1_600)
        let frame = try? await generator.image(at: .zero).image
        return (size.map { Int($0.width) }, size.map { Int($0.height) }, duration, frame.flatMap { jpeg($0) })
    }

    private static func posterJPEG(from source: CGImageSource) -> Data? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                        kCGImageSourceThumbnailMaxPixelSize: 1_600,
                                                        kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary).flatMap { jpeg($0) }
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        autoreleasepool { NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) }
    }

    // MARK: Files other apps get

    /// Named copies (the file name template) of history captures in `ids` order, each in its own folder under
    /// `QuickDrag.folder`, as a drag delivers them. An edited recording is exported first, once. Captures that can't be
    /// prepared, such as deleted ones, are left out. With `compressed`, an image is compressed before it is handed
    /// over rather than replaced by a smaller file shortly after; uploads need the final file.
    /// `completion` runs on the main thread.
    static func files(for ids: [UUID], store: CaptureStore, settings: AppSettings, compressed: Bool = false,
                      completion: @escaping ([URL]) -> Void) {
        fileResults(for: ids, store: store, settings: settings, compressed: compressed) { results in
            completion(ids.compactMap { try? results[$0]?.get() })
        }
    }

    /// `files(for:)`, with why each capture that couldn't be prepared couldn't: an edited recording's export that
    /// failed or was cancelled says so.
    static func fileResults(for ids: [UUID], store: CaptureStore, settings: AppSettings, compressed: Bool = false,
                            completion: @escaping ([UUID: Result<URL, Error>]) -> Void) {
        var files: [UUID: Result<URL, Error>] = [:]
        let group = DispatchGroup()
        for id in ids {
            guard let entry = store.entry(id) else { files[id] = .failure(CocoaError(.fileNoSuchFile)); continue }
            if entry.isRecording, !entry.isGIF, let edit = entry.videoEdit, !edit.isIdentity {
                group.enter()
                RecordingActions.prepareFile(for: id, store: store) { result in
                    defer { group.leave() }
                    files[id] = result.map { file in
                        let named = QuickDrag.namedCopy(of: file.url, for: id, base: RecordingActions.baseName(entry, settings: settings),
                                                        extension: file.url.pathExtension)
                        if file.temporary, named != nil { try? FileManager.default.removeItem(at: file.url) }
                        return named ?? file.url
                    }
                }
            } else if compressed, !entry.isRecording, let options = settings.imageCompression {
                let source = store.fileURL(id)
                guard let named = QuickDrag.namedCopy(of: source, for: id, base: RecordingActions.baseName(entry, settings: settings),
                                                      extension: source.pathExtension) else { files[id] = .failure(CocoaError(.fileNoSuchFile)); continue }
                group.enter()
                ImageCompressor.compressFile(at: named, with: options) { _ in
                    files[id] = .success(named)
                    group.leave()
                }
            } else {
                files[id] = .success(QuickDrag.deliverableURL(for: id, store: store, settings: settings))
            }
        }
        group.notify(queue: .main) { completion(files) }
    }

    /// The files other apps get for `items`, in order, named as a saved capture is. Items that can't be prepared are
    /// left out. `completion` runs on the main thread.
    static func shareableFiles(_ items: [ShareItem], store: CaptureStore, settings: AppSettings, compressed: Bool = false,
                               completion: @escaping ([URL]) -> Void) {
        shareableResults(items, store: store, settings: settings, compressed: compressed) { completion($0.compactMap { try? $0.get() }) }
    }

    /// `shareableFiles`, with why each item that couldn't be prepared couldn't, in order.
    private static func shareableResults(_ items: [ShareItem], store: CaptureStore, settings: AppSettings, compressed: Bool,
                                         completion: @escaping ([Result<URL, Error>]) -> Void) {
        var made: [Int: Result<URL, Error>] = [:]
        let group = DispatchGroup()
        for (index, item) in items.enumerated() {
            group.enter()
            shareableFile(item, store: store, settings: settings, compressed: compressed) { result in
                made[index] = result
                group.leave()
            }
        }
        group.notify(queue: .main) { completion(made.keys.sorted().compactMap { made[$0] }) }
    }

    private static func shareableFile(_ item: ShareItem, store: CaptureStore, settings: AppSettings, compressed: Bool,
                                      completion: @escaping (Result<URL, Error>) -> Void) {
        switch item {
        case .capture(let id):
            fileResults(for: [id], store: store, settings: settings, compressed: compressed) { results in
                completion(results[id] ?? .failure(CocoaError(.fileNoSuchFile)))
            }
        case .exported(_, _, let make):
            // Named by the editor's export.
            make(completion)
        case .document, .image:
            let title: String, date: Date, app: String
            switch item {
            case .document(let document): title = document.title; date = document.createdAt; app = document.sourceApp ?? ""
            case .image(_, let name, _): title = name; date = Date(); app = ""
            case .capture, .exported: return
            }
            prepare(item, store: store, settings: settings) { prepared in
                completion(prepared.map { payload in
                    let base = FileNaming.name(template: settings.filenameTemplate, date: date, app: app, title: title,
                                               size: NSSize(width: payload.file.width ?? 0, height: payload.file.height ?? 0))
                    let named = QuickDrag.namedCopy(of: payload.file.url, for: payload.captureID ?? UUID(), base: base,
                                                    extension: payload.file.url.pathExtension) ?? payload.file.url
                    if named != payload.file.url { try? FileManager.default.removeItem(at: payload.file.url) }
                    return named
                })
            }
        }
    }

    // MARK: The system share popover

    #if DEBUG
    /// Set by checks, which mustn't put the real popover on screen: gets the files, and a closure to close it with.
    static var pickerForTesting: (([URL], @escaping (NSSharingService?) -> Void) -> Void)?
    #endif

    /// Shows the system share popover (AirDrop, Mail, Messages…) for `items` beside `rect` in `view`, with Copy NeatShot
    /// Link at the top, once the files are ready (named with the file name template, an edited recording exported).
    /// `onClose` runs when it goes away, with the service chosen: nil when dismissed or when there was nothing to share.
    static func showPicker(_ items: [ShareItem], relativeTo rect: NSRect, of view: NSView, preferredEdge: NSRectEdge = .minY,
                           store: CaptureStore = .shared, settings: AppSettings = .shared, onClose: ((NSSharingService?) -> Void)? = nil) {
        shareableResults(items, store: store, settings: settings, compressed: false) { [weak view] results in
            let files = results.compactMap { try? $0.get() }
            guard !files.isEmpty, let view, view.window != nil else {
                // Quiet when the person cancelled what was being prepared (an export's pill): that isn't an error.
                let cancelled = !results.isEmpty && results.allSatisfy { if case .failure(let error) = $0 { return isCancellation(error) }; return false }
                if !cancelled { beep() }
                onClose?(nil)
                return
            }
            present(files, items: items, relativeTo: rect, of: view, preferredEdge: preferredEdge, store: store, settings: settings, onClose: onClose)
        }
    }

    private static func present(_ files: [URL], items: [ShareItem], relativeTo rect: NSRect, of view: NSView, preferredEdge: NSRectEdge = .minY,
                                store: CaptureStore, settings: AppSettings, onClose: ((NSSharingService?) -> Void)?) {
        #if DEBUG
        if let pickerForTesting { pickerForTesting(files) { onClose?($0) }; return }
        #endif
        let picker = NSSharingServicePicker(items: files)
        let delegate = SharePickerDelegate(items: items, store: store, settings: settings, onClose: onClose)
        picker.delegate = delegate
        delegate.picker = picker
        SharePickerDelegate.current = delegate
        picker.show(relativeTo: rect, of: view, preferredEdge: preferredEdge)
    }

    /// Copy NeatShot Link as an entry of the system share popover.
    static func linkService(for items: [ShareItem], store: CaptureStore = .shared, settings: AppSettings = .shared) -> NSSharingService {
        NSSharingService(title: items.count == 1 ? L("Copy NeatShot Link") : L("Copy NeatShot Links"),
                         image: NSImage.symbol("link", size: 18) ?? NSImage(), alternateImage: nil) {
            copyLinks(items, store: store, settings: settings)
        }
    }

    // MARK: Menus

    /// The share actions of a menu, as first-level items: Copy Link and Share…. `items` is read when one is chosen.
    /// `anchor` is where the popover points (the view the menu was opened from, and a rect in it); only Share… reads
    /// it, once, right before the popover shows. `onClose` runs when the popover goes away, or at once after Copy Link.
    /// `prepare`, when given, runs first and calls back once the items are final (the editor finishing a spoken label);
    /// `items` and `anchor` are read only after that.
    static func menuItems(for items: @escaping () -> [ShareItem], anchor: @escaping () -> (view: NSView, rect: NSRect)?,
                          store: CaptureStore = .shared, settings: AppSettings = .shared,
                          prepare: ((@escaping () -> Void) -> Void)? = nil,
                          onClose: ((NSSharingService?) -> Void)? = nil) -> [NSMenuItem] {
        var result: [NSMenuItem] = []
        if isLinkSharingEnabled {
            result.append(copyLinkMenuItem(for: items, store: store, settings: settings, prepare: prepare, onClose: onClose))
        }
        result.append(shareMenuItem(for: items, anchor: anchor, store: store, settings: settings, prepare: prepare, onClose: onClose))
        return result
    }

    /// "Copy Link" ("Copy Links" for several): uploads to NeatShot Cloud and copies the links.
    static func copyLinkMenuItem(for items: @escaping () -> [ShareItem], store: CaptureStore = .shared, settings: AppSettings = .shared,
                                 prepare: ((@escaping () -> Void) -> Void)? = nil,
                                 onClose: ((NSSharingService?) -> Void)? = nil) -> NSMenuItem {
        actionItem(items().count > 1 ? L("Copy Links") : L("Copy Link"), symbol: "link", identifier: "share.link",
                   items: items, prepare: prepare, onClose: onClose) { chosen in
            copyLinks(chosen, store: store, settings: settings)
            onClose?(nil)
        }
    }

    /// "Share…": the system share popover, pointing at `anchor`.
    static func shareMenuItem(for items: @escaping () -> [ShareItem], anchor: @escaping () -> (view: NSView, rect: NSRect)?,
                              store: CaptureStore = .shared, settings: AppSettings = .shared,
                              prepare: ((@escaping () -> Void) -> Void)? = nil,
                              onClose: ((NSSharingService?) -> Void)? = nil) -> NSMenuItem {
        actionItem(L("Share…"), symbol: "square.and.arrow.up", identifier: "share.picker", items: items, prepare: prepare,
                   onClose: onClose) { chosen in
            guard let place = anchor() else { onClose?(nil); return }
            showPicker(chosen, relativeTo: place.rect, of: place.view, store: store, settings: settings, onClose: onClose)
        }
    }

    private static func actionItem(_ title: String, symbol: String, identifier: String, items: @escaping () -> [ShareItem],
                                   prepare: ((@escaping () -> Void) -> Void)?, onClose: ((NSSharingService?) -> Void)?,
                                   _ handler: @escaping ([ShareItem]) -> Void) -> NSMenuItem {
        let target = ClosureTarget {
            let run = {
                let chosen = items()
                guard !chosen.isEmpty else { onClose?(nil); return }
                handler(chosen)
            }
            if let prepare { prepare(run) } else { run() }
        }
        let menuItem = NSMenuItem(title: title, action: #selector(ClosureTarget.invoke(_:)), keyEquivalent: "")
        menuItem.target = target
        // The item keeps its target alive: menu items hold their target weakly.
        menuItem.representedObject = target
        menuItem.image = NSImage.symbol(symbol, size: 13)
        menuItem.identifier = NSUserInterfaceItemIdentifier(identifier)
        return menuItem
    }

    /// A toolbar Share button: the system share popover, under the button.
    static func showPicker(_ items: [ShareItem], from button: NSView, onClose: ((NSSharingService?) -> Void)? = nil) {
        showPicker(items, relativeTo: button.bounds, of: button, onClose: onClose)
    }
}

/// Adds Copy NeatShot Link to the system share popover, says when it closes, and keeps the popover (which doesn't keep
/// its delegate) until then.
final class SharePickerDelegate: NSObject, NSSharingServicePickerDelegate {
    static var current: SharePickerDelegate?
    var picker: NSSharingServicePicker?
    let items: [ShareItem]
    let store: CaptureStore
    let settings: AppSettings
    let onClose: ((NSSharingService?) -> Void)?

    init(items: [ShareItem], store: CaptureStore, settings: AppSettings, onClose: ((NSSharingService?) -> Void)?) {
        self.items = items
        self.store = store
        self.settings = settings
        self.onClose = onClose
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, sharingServicesForItems items: [Any],
                              proposedSharingServices proposedServices: [NSSharingService]) -> [NSSharingService] {
        guard Sharing.isLinkSharingEnabled, !self.items.isEmpty else { return proposedServices }
        return [Sharing.linkService(for: self.items, store: store, settings: settings)] + proposedServices
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        if Self.current === self { Self.current = nil }
        onClose?(service)
    }
}

/// The first upload says what leaves the Mac, and asks.
enum ShareConsent {
    static func ask(settings: AppSettings) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("Share with a link?")
        alert.informativeText = L("NeatShot uploads the image or video to NeatShot Cloud and copies a link to it. Anyone with the link can open it for 1 day. Then the file is deleted, or sooner if you delete the link in Settings › Sharing.")
            + "\n\n" + L("Only the file is sent, with a still for link previews and a random ID for this Mac that limits how much can be shared. No account, name or file name. Your network address is used only to limit uploads.")
        alert.addButton(withTitle: L("Upload and Copy Link"))
        alert.addButton(withTitle: L("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}

// MARK: - Progress

/// Shows shares being prepared and uploaded; checks use their own.
protocol ShareProgressReporting: AnyObject {
    func begin(cancel: @escaping () -> Void) -> Int
    func update(_ job: Int, fraction: Double)
    /// The upload stands still for now, until its next `update`.
    func stall(_ job: Int, _ stall: ShareUpload.Stall)
    /// The upload's link was copied while it uploads.
    func linkCopied(_ job: Int)
    func setCancel(_ job: Int, _ cancel: @escaping () -> Void)
    func end(_ job: Int)
}

/// A pill near the bottom of the screen, where the "Link Copied" toast then appears: what is uploading, whether its
/// link was copied already, how far it is, about how long it has left, and a button that cancels it. Several uploads share it. A share done within `showDelay` shows
/// only the toast, and while an edited recording is being drawn for it, that pill says how far it is instead.
final class ShareProgressHUD: ShareProgressReporting {
    static let shared = ShareProgressHUD()
    private struct Job {
        var fraction: Double
        var cancel: () -> Void
        /// Why it stands still, until it moves again.
        var stall: ShareUpload.Stall?
        /// When it began to send (again, after a stall) and how far it was then: what the time left is reckoned from.
        var sending: (at: Date, fraction: Double)?
        /// Its link was copied while it uploads.
        var copied = false
    }
    private var jobs: [Int: Job] = [:]
    private var nextJob = 0
    /// When the first of the jobs on show began.
    private var began: Date?
    private var recheck: DispatchWorkItem?
    private var panel: HUDPanel?
    private let label = makeLabel("", size: 13, weight: .medium, color: Theme.hudText)
    private let remaining = makeLabel("", size: 12, color: Theme.hudSecondaryText)
    private let percent = makeLabel("", size: 12, color: Theme.hudSecondaryText)
    private let bar = ProgressLine()
    /// How long the pill waits before it shows; a little longer than an export's pill waits.
    var showDelay: TimeInterval = 0.4
    /// The clock; checks set it.
    var now: () -> Date = Date.init

    #if DEBUG
    var isVisibleForTesting: Bool { panel?.isVisible == true }
    var titleForTesting: String { label.stringValue }
    var remainingForTesting: String? { remaining.isHidden ? nil : remaining.stringValue }
    var widthForTesting: CGFloat? { panel?.frame.width }
    #endif

    func begin(cancel: @escaping () -> Void) -> Int {
        nextJob += 1
        if jobs.isEmpty { began = now() }
        jobs[nextJob] = Job(fraction: 0, cancel: cancel)
        refresh()
        return nextJob
    }

    func update(_ job: Int, fraction: Double) {
        guard var state = jobs[job] else { return }
        state.fraction = fraction
        state.stall = nil
        if state.sending == nil, fraction > 0 { state.sending = (now(), fraction) }
        jobs[job] = state
        refresh()
    }

    func stall(_ job: Int, _ stall: ShareUpload.Stall) {
        guard jobs[job] != nil, jobs[job]?.stall != stall else { return }
        jobs[job]?.stall = stall
        jobs[job]?.sending = nil
        refresh()
    }

    func linkCopied(_ job: Int) {
        guard jobs[job]?.copied == false else { return }
        jobs[job]?.copied = true
        refresh()
        if let panel, panel.isVisible { announce(panel) }
    }

    func setCancel(_ job: Int, _ cancel: @escaping () -> Void) { jobs[job]?.cancel = cancel }

    func end(_ job: Int) {
        jobs[job] = nil
        refresh()
    }

    private func refresh() {
        recheck?.cancel()
        recheck = nil
        guard !jobs.isEmpty, let began else {
            began = nil
            panel?.orderOut(nil)
            return
        }
        let uploading = jobs.values.contains { $0.fraction > 0 }
        let wait = showDelay - now().timeIntervalSince(began)
        if wait > 0 || (!uploading && RecordingShareCache.pillWindow != nil) {
            panel?.orderOut(nil)
            let work = DispatchWorkItem { [weak self] in self?.refresh() }
            recheck = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(wait, 0.25), execute: work)
            return
        }
        let panel = self.panel ?? makePanel()
        let stalls = jobs.values.compactMap(\.stall)
        let copied = jobs.values.allSatisfy(\.copied)
        let title = stalls.contains(.offline) ? L("Waiting for the network…") : !stalls.isEmpty ? L("Trying again…")
            : !uploading ? L("Preparing to share…")
            : copied ? (jobs.count == 1 ? L("Link copied, uploading…") : L("Links copied, uploading %d items…", jobs.count))
            : (jobs.count == 1 ? L("Uploading…") : L("Uploading %d items…", jobs.count))
        let announces = title != label.stringValue && !stalls.isEmpty
        label.stringValue = title
        let left = stalls.isEmpty ? timeLeft() : nil
        remaining.stringValue = left ?? ""
        remaining.isHidden = left == nil
        let fraction = jobs.values.map(\.fraction).reduce(0, +) / Double(jobs.count)
        percent.stringValue = uploading ? "\(Int((fraction * 100).rounded(.down)))%" : ""
        bar.fraction = CGFloat(fraction)
        // As wide as what it says, within bounds, and kept centered where it is.
        panel.contentView?.layoutSubtreeIfNeeded()
        let width = min(480, max(340, (panel.contentView?.fittingSize.width ?? 340).rounded(.up)))
        guard !panel.isVisible else {
            if panel.frame.width != width {
                panel.setFrame(NSRect(x: (panel.frame.midX - width / 2).rounded(), y: panel.frame.minY, width: width, height: 44), display: true)
            }
            if announces { announce(panel) }
            return
        }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrame(NSRect(x: (frame.midX - width / 2).rounded(), y: frame.minY + 72, width: width, height: 44), display: true)
        }
        panel.orderFrontRegardless()
        announce(panel)
    }

    private func announce(_ panel: HUDPanel) {
        NSAccessibility.post(element: panel.contentView ?? panel, notification: .announcementRequested,
                             userInfo: [.announcement: label.stringValue, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// "About 2 min left", for the slowest upload, once each has sent for a few seconds and while there's enough left
    /// to say. In steps of 5 seconds, so it doesn't flicker.
    private func timeLeft() -> String? {
        let estimates = jobs.values.compactMap { job -> TimeInterval? in
            guard let sending = job.sending else { return nil }
            let elapsed = now().timeIntervalSince(sending.at), sent = job.fraction - sending.fraction
            guard elapsed >= 3, sent > 0.005 else { return nil }
            return elapsed / sent * (1 - job.fraction)
        }
        guard estimates.count == jobs.count, let left = estimates.max(), left >= 5 else { return nil }
        return left < 57.5 ? L("About %d s left", Int((left / 5).rounded()) * 5) : L("About %d min left", Int((left / 60).rounded()))
    }

    /// Cancels every share in progress; the pill goes at once.
    @objc private func cancelAll() {
        let cancels = jobs.values.map(\.cancel)
        jobs.removeAll()
        refresh()
        cancels.forEach { $0() }
    }

    private func makePanel() -> HUDPanel {
        let panel = HUDPanel(size: NSSize(width: 340, height: 44), level: .statusBar)
        let background = HUDView()
        background.cornerRadius = 22
        background.identifier = NSUserInterfaceItemIdentifier("share.progress")
        panel.contentView = background
        let icon = NSImageView(image: NSImage.symbol("link", size: 12, weight: .bold) ?? NSImage())
        icon.contentTintColor = Theme.hudText
        icon.setAccessibilityElement(false)
        remaining.font = Theme.digits(12)
        remaining.setContentHuggingPriority(.required, for: .horizontal)
        percent.font = Theme.digits(12)
        percent.alignment = .right
        percent.widthAnchor.constraint(equalToConstant: 36).isActive = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 4).isActive = true
        bar.widthAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
        bar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let cancel = SymbolButton(symbol: "xmark", label: L("Cancel Upload"), style: .hud, side: 22, target: self, action: #selector(cancelAll))
        cancel.pointSize = 10
        cancel.identifier = NSUserInterfaceItemIdentifier("share.progress.cancel")
        label.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView.horizontal([icon, label, remaining, bar, percent, cancel], spacing: 10)
        background.addSubview(row)
        row.pinEdges(to: background, insets: NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 10))
        panel.title = L("Uploading…")
        self.panel = panel
        return panel
    }
}
