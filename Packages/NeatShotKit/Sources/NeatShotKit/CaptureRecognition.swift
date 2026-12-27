import Cocoa
import Vision

/// A recognized region. `box` is normalized with a bottom-left origin (Vision coordinates).
struct RecognizedBlock: Codable {
    var text: String
    var box: CGRect
    /// Lines in reading order, so "keep line breaks" can be honored.
    var lines: [String]
}

struct RecognizedCode: Codable {
    var payload: String
    var box: CGRect
    /// Only plain web links can be opened. Links with a user name ("https://bank.com@evil.example")
    /// hide their real host, and invisible or direction-changing characters can make the shown
    /// text differ from the address, so those are offered as text to copy instead. So are host names
    /// written in other scripts: "аpple.com" with a Cyrillic "а" reads as apple.com but isn't.
    var url: URL? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= Self.maxLinkBytes, !trimmed.unicodeScalars.contains(where: Self.isDeceptive),
              let separator = trimmed.range(of: "://") else { return nil }
        let authority = trimmed[separator.upperBound...].prefix { !"/?#".contains($0) }
        guard !authority.isEmpty, authority.unicodeScalars.allSatisfy({ $0.isASCII && $0 != "\\" }),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, host.unicodeScalars.allSatisfy(\.isASCII),
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    /// Longer payloads are offered as text: no QR link is that long, and the address would be hard to check.
    static let maxLinkBytes = 4_096

    private static func isDeceptive(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }
}

struct CaptureRecognitionResult: Codable {
    var blocks: [RecognizedBlock] = []
    var codes: [RecognizedCode] = []

    /// All recognized lines, one per line.
    var text: String { blocks.flatMap(\.lines).joined(separator: "\n") }
    var qrCodes: [String] { codes.map(\.payload) }
    var characterCount: Int { blocks.reduce(0) { $0 + $1.lines.joined().filter { !$0.isWhitespace }.count } }
    var searchableText: String { ([text] + qrCodes).filter { !$0.isEmpty }.joined(separator: "\n") }
    var displayText: String {
        [text, qrCodes.isEmpty ? "" : L("QR Code") + "\n" + qrCodes.joined(separator: "\n")].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
    var isEmpty: Bool { blocks.isEmpty && codes.isEmpty }

    /// Text of all blocks, either with the original line breaks or one paragraph per block.
    func joinedText(keepLineBreaks: Bool) -> String {
        blocks.map { keepLineBreaks ? $0.lines.joined(separator: "\n") : $0.text }.joined(separator: keepLineBreaks ? "\n\n" : "\n")
    }
}

/// Stops a recognition that is no longer needed. It is checked before each tile, and cancelling
/// also stops the Vision requests that are running.
final class RecognitionCancellation {
    private let lock = NSLock()
    private var cancelled = false
    private var running: [VNRequest] = []
    private let condition: (() -> Bool)?

    /// `condition` is asked before each tile, e.g. whether the image being indexed was replaced.
    init(stopWhen condition: (() -> Bool)? = nil) { self.condition = condition }

    var isCancelled: Bool { lock.withLock { cancelled } || condition?() == true }

    func cancel() {
        let requests = lock.withLock { () -> [VNRequest] in
            cancelled = true
            return running
        }
        requests.forEach { $0.cancel() }
    }

    /// Runs `requests` on `image`, guarded (see `VisionGuard`). Once a reading has stalled, fails at once.
    fileprivate func perform(_ requests: [VNRequest], on image: CGImage) throws {
        guard !VisionGuard.hasStalled else { throw RecognitionError.stalled }
        let started = !isCancelled && lock.withLock { () -> Bool in
            if !cancelled { running = requests }
            return !cancelled
        }
        guard started else { throw CancellationError() }
        defer { lock.withLock { running = [] } }
        let outcome = VisionGuard.perform(requests, on: image)
        if isCancelled { throw CancellationError() }
        switch outcome {
        case .done(let error): if let error { throw error }
        case .stalled: throw RecognitionError.stalled
        }
    }
}

enum RecognitionError: LocalizedError {
    /// In this process: nothing can be read until NeatShot quits.
    case stalled
    /// In a helper, and again in a new one (`RecognitionHelper`).
    case notResponding
    /// Vision's error in a helper.
    case failed(String)
    var errorDescription: String? {
        switch self {
        case .stalled: L("Text recognition stopped responding. Quit and reopen NeatShot to read text again.")
        case .notResponding: L("Text recognition stopped responding. Try again.")
        case .failed(let message): message
        }
    }
    /// What to tell someone when it's more than "try again": Vision stopped responding. nil for Vision's own errors.
    var advice: String? { if case .failed = self { nil } else { errorDescription } }
}

/// The languages a reading looks for. Automatic gives Vision every language it reads, the user's own first, and has it
/// tell from the text which one it is. A language picked in the text window is read as a fixed list, in its order.
struct RecognitionLanguages: Codable, Equatable {
    /// Vision's codes, in the order it tries them.
    var codes: [String]
    /// Whether Vision picks among `codes` from the text it sees (`automaticallyDetectsLanguage`).
    var detects: Bool

    static func fixed(_ codes: [String]) -> RecognitionLanguages { RecognitionLanguages(codes: codes, detects: false) }

    /// Every language Vision reads: the user's (`preferred`, language identifiers) first, then the rest in Vision's
    /// order, detected from the text. Safe on any thread.
    static func automatic(preferring preferred: [String] = Locale.preferredLanguages) -> RecognitionLanguages {
        RecognitionLanguages(codes: ordered(supported, preferring: preferred), detects: true)
    }

    /// The languages read before Vision's detection was used, in Vision's codes. A fallback, should Vision list none.
    static let chineseJapaneseEnglish = ["zh-Hans", "zh-Hant", "en-US", "ja-JP"]

    /// What Vision reads at the accurate level, in its own order: about 30 languages on macOS 26 and later.
    static let supported: [String] = {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let codes = (try? request.supportedRecognitionLanguages()) ?? []
        return codes.isEmpty ? chineseJapaneseEnglish : codes
    }()

    /// Lists `supported` off the main thread. The first listing in a process loads Vision (about 40 ms on the mini),
    /// which the first reading asked for on the main thread, such as a highlighter stroke, would otherwise wait for.
    static func prepare() { DispatchQueue.global(qos: .utility).async { _ = supported } }

    /// Vision's codes for `preferred` (language identifiers) that it reads, then `codes`, each once.
    static func ordered(_ codes: [String], preferring preferred: [String]) -> [String] {
        var seen = Set<String>()
        return (preferred.compactMap { code(for: $0, in: supported) } + codes).filter { seen.insert($0).inserted }
    }

    /// The one of `codes` for a language identifier: the same language, written in the same script when there are
    /// several ("zh-TW" is zh-Hant, "en-GB" is en-US). nil when Vision doesn't read it.
    static func code(for identifier: String, in codes: [String]) -> String? {
        func full(_ identifier: String) -> Locale.Language { Locale.Language(identifier: Locale.Language(identifier: identifier).maximalIdentifier) }
        let wanted = full(identifier)
        guard let language = wanted.languageCode else { return nil }
        let same = codes.filter { full($0).languageCode == language }
        return same.first { full($0).script == wanted.script } ?? same.first
    }
}

/// Vision on macOS 27 sometimes never returns from a text reading: it waits inside Vision at 0% CPU, and cancelling
/// doesn't end it (seen on the mini with macOS 27.0.1, about once in 600 readings at background priority, also one
/// reading at a time). Every reading after it in the same process stalls too, on the CPU as well, until NeatShot quits.
/// So each reading runs on a thread of its own and is waited for at most `timeout(for:)`. One that stalls is left
/// behind with its thread, holding nothing a later reading needs (no lock, not the indexing queue), and later
/// readings fail at once instead of each waiting out the timeout.
enum VisionGuard {
    enum Outcome { case done(Error?), stalled }

    private static let lock = NSLock()
    private static var stalled = false, finished = 0
    /// Whether a reading has stalled in this process: text can't be read again until NeatShot quits.
    static var hasStalled: Bool { lock.withLock { stalled } }

    /// About 20 s for a screenshot, longer for more pixels. Until a reading has finished in this process, the models
    /// may still be compiling for the Neural Engine, which takes a minute or more once per version of macOS.
    static func timeout(for image: CGImage) -> TimeInterval {
        #if DEBUG
        if let timeoutForTesting { return timeoutForTesting }
        #endif
        let usual = usualTimeout(width: image.width, height: image.height)
        return lock.withLock { finished == 0 } ? max(usual, coldTimeout) : usual
    }

    static func usualTimeout(width: Int, height: Int) -> TimeInterval { min(120, 20 * max(1, Double(width) * Double(height) / 6_000_000)) }
    static let coldTimeout: TimeInterval = 180

    /// The models are known to be ready (a helper's first reading, after one has finished in another helper).
    static func markWarm() { lock.withLock { finished = max(finished, 1) } }
    /// Called after each reading that finished, on its thread: a helper reports progress with it.
    static var afterReading: (() -> Void)?

    private final class Box { var error: Error? }

    static func perform(_ requests: [VNRequest], on image: CGImage, timeout: TimeInterval? = nil) -> Outcome {
        let done = DispatchSemaphore(value: 0), box = Box()
        // Never below utility: at background priority, readings stalled far more often on the mini.
        let qos = DispatchQoS.QoSClass(rawValue: qos_class_t(max(qos_class_self().rawValue, QOS_CLASS_UTILITY.rawValue))) ?? .utility
        DispatchQueue.global(qos: qos).async {
            autoreleasepool {
                do { try performer(requests, image) } catch { box.error = error }
            }
            done.signal()
        }
        guard done.wait(timeout: .now() + (timeout ?? self.timeout(for: image))) == .success else {
            if lock.withLock({ () -> Bool in defer { stalled = true }; return !stalled }) {
                NSLog("Text recognition stalled on a %d × %d image; text can't be read until NeatShot quits", image.width, image.height)
            }
            return .stalled
        }
        lock.withLock { finished += 1 }
        afterReading?()
        return .done(box.error)
    }

    private static var performer: ([VNRequest], CGImage) throws -> Void {
        #if DEBUG
        if let performerForTesting { return performerForTesting }
        #endif
        return { requests, image in try VNImageRequestHandler(cgImage: image, options: [:]).perform(requests) }
    }

    #if DEBUG
    /// Tests stand in for Vision, e.g. to stall, and wait less.
    static var performerForTesting: (([VNRequest], CGImage) throws -> Void)?
    static var timeoutForTesting: TimeInterval?
    /// Back to a process where nothing has stalled.
    static func resetForTesting() { lock.withLock { stalled = false } }
    #endif
}

/// How an image is split for recognition. Vision scales every image down to one working size,
/// so text in a very tall or very wide capture becomes too small to read. Such an image is cut
/// across its long side into overlapping tiles; the overlap is taller than a line of text, so
/// every line is whole in at least one tile. Other images are read in one pass.
struct RecognitionTiling {
    let width: Int
    let height: Int
    /// Tiles are stacked top to bottom (a tall image) or left to right (a wide one).
    let vertical: Bool
    /// Each tile's span along the long side, in pixels from the top or the left edge.
    let spans: [Range<Int>]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        let tall = height > 4096 && Double(height) >= Double(width) * 2.5
        // Lines crossing a seam between columns have to be stitched back together, so a wide
        // image is only split when it is far wider than an ultrawide screen.
        let wide = !tall && width > 4096 && Double(width) >= Double(height) * 4
        vertical = !wide
        let long = wide ? width : height, short = wide ? height : width
        guard tall || wide else {
            spans = [0..<long]
            return
        }
        // About one and a half times as long as the image is wide, like an ordinary screenshot.
        let length = max(2048, short * 3 / 2)
        let overlap = max(256, length * 15 / 100)
        let count = Int((Double(long - overlap) / Double(length - overlap)).rounded(.up))
        spans = (0..<count).map { index in
            let start = Int((Double(index) * Double(long - length) / Double(count - 1)).rounded())
            return start..<(start + length)
        }
    }

    var isTiled: Bool { spans.count > 1 }
    private var long: Int { vertical ? height : width }

    /// The tile's crop rectangle in pixels, top-left origin (`CGImage.cropping(to:)`).
    func rect(_ index: Int) -> CGRect { rect(spans[index]) }

    private func rect(_ span: Range<Int>) -> CGRect {
        vertical ? CGRect(x: 0, y: span.lowerBound, width: width, height: span.count)
                 : CGRect(x: span.lowerBound, y: 0, width: span.count, height: height)
    }

    /// The part of the long side tile `index` answers for: up to the middle of each overlap.
    func core(_ index: Int) -> (lower: CGFloat, upper: CGFloat) {
        let lower = index == 0 ? 0 : CGFloat(spans[index].lowerBound + spans[index - 1].upperBound) / 2
        let upper = index == spans.count - 1 ? CGFloat(long) : CGFloat(spans[index].upperBound + spans[index + 1].lowerBound) / 2
        return (lower, upper)
    }

    /// Extra tiles centred on each seam: a QR code cut by a seam is whole in one, and shifted
    /// row tiles offer another reading of text Vision may have missed in the primary context.
    var seamRects: [CGRect] {
        guard isTiled else { return [] }
        let length = spans[0].count
        return (1..<spans.count).map { index in
            let middle = (spans[index].lowerBound + spans[index - 1].upperBound) / 2
            let start = min(max(0, middle - length / 2), long - length)
            return rect(start..<(start + length))
        }
    }

    /// A box Vision found in a tile (normalized, bottom-left origin) in whole-image pixels, top-left origin.
    func pixelRect(_ box: CGRect, in tile: CGRect) -> CGRect {
        CGRect(x: tile.minX + box.minX * tile.width, y: tile.minY + (1 - box.maxY) * tile.height,
               width: box.width * tile.width, height: box.height * tile.height)
    }

    /// Whole-image pixels, top-left origin, back to Vision's normalized bottom-left convention.
    func normalized(_ rect: CGRect) -> CGRect {
        let w = CGFloat(width), h = CGFloat(height)
        return CGRect(x: rect.minX / w, y: 1 - rect.maxY / h, width: rect.width / w, height: rect.height / h)
    }
}

enum CaptureRecognition {
    private static let queue = DispatchQueue(label: "com.lionheart.enshort.recognition", qos: .utility, autoreleaseFrequency: .workItem)

    /// Recognizes text and QR codes locally, in a helper process (`RecognitionHelper`) or, when none can run, here.
    /// `languages` nil is `L10n.recognitionLanguages`, every language Vision reads. Very tall or wide images are read
    /// tile by tile, one at a time; `cancellation` stops between tiles. Blocks.
    static func recognize(_ image: CGImage, languages: RecognitionLanguages? = nil,
                          cancellation: RecognitionCancellation? = nil) throws -> CaptureRecognitionResult {
        let languages = languages ?? L10n.recognitionLanguages
        let worker = cancellation ?? RecognitionCancellation()
        if let result = try RecognitionHelper.recognize(image, languages: languages, cancellation: worker) { return result }
        return try recognizeHere(image, languages: languages, cancellation: worker)
    }

    /// `recognize` in exactly these languages, in this order.
    static func recognize(_ image: CGImage, languages: [String], cancellation: RecognitionCancellation? = nil) throws -> CaptureRecognitionResult {
        try recognize(image, languages: .fixed(languages), cancellation: cancellation)
    }

    static func recognizeHere(_ image: CGImage, languages: [String], cancellation worker: RecognitionCancellation) throws -> CaptureRecognitionResult {
        try recognizeHere(image, languages: .fixed(languages), cancellation: worker)
    }

    /// `recognize` in this process. A helper reads with it.
    static func recognizeHere(_ image: CGImage, languages: RecognitionLanguages, cancellation worker: RecognitionCancellation) throws -> CaptureRecognitionResult {
        let tiling = RecognitionTiling(width: image.width, height: image.height)
        if tiling.isTiled { return try recognizeTiles(image, tiling: tiling, languages: languages, cancellation: worker) }

        let text = textRequest(languages)
        let qr = qrRequest()
        try worker.perform([text, qr], on: image)
        let lines = (text.results ?? []).compactMap { observation -> (String, CGRect)? in
            guard let string = observation.topCandidates(1).first?.string else { return nil }
            return (string, observation.boundingBox)
        }
        var seen = Set<String>()
        let codes = (qr.results ?? []).compactMap { observation -> RecognizedCode? in
            guard let payload = observation.payloadStringValue, seen.insert(payload).inserted else { return nil }
            return RecognizedCode(payload: payload, box: observation.boundingBox)
        }
        return CaptureRecognitionResult(blocks: group(lines), codes: codes)
    }

    /// Runs Vision `requests` read elsewhere (the smart highlighter's) with the same guard: a reading that stalls
    /// throws `RecognitionError.stalled` instead of hanging, and so does every one after it.
    static func perform(_ requests: [VNRequest], on image: CGImage) throws {
        try RecognitionCancellation().perform(requests, on: image)
    }

    private static func textRequest(_ languages: RecognitionLanguages) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate; request.usesLanguageCorrection = true
        request.recognitionLanguages = languages.codes
        request.automaticallyDetectsLanguage = languages.detects
        return request
    }

    private static func qrRequest() -> VNDetectBarcodesRequest {
        let request = VNDetectBarcodesRequest(); request.symbologies = [.qr]
        return request
    }

    /// A line read in one tile, in whole-image pixels (top-left origin).
    struct TileLine {
        var text: String
        var rect: CGRect
        var tile: Int
        /// Distance from the line's centre to the nearest seam-side edge of its tile.
        var depth: CGFloat
        /// Column tiles only: characters past the core were left to the neighbouring tile,
        /// and where the kept characters start and end.
        var cutBefore = false, cutAfter = false
        var textMinX: CGFloat = 0, textMaxX: CGFloat = 0
    }

    private static func recognizeTiles(_ image: CGImage, tiling: RecognitionTiling, languages: RecognitionLanguages,
                                       cancellation: RecognitionCancellation) throws -> CaptureRecognitionResult {
        var lines: [TileLine] = []
        var recovery: [TileLine] = []
        var emptyEndTiles = Set<Int>(), readableSeams = Set<Int>()
        var codes: [RecognizedCode] = []
        var payloads = Set<String>()
        func collectCodes(_ request: VNDetectBarcodesRequest, in tile: CGRect) {
            for observation in request.results ?? [] {
                guard let payload = observation.payloadStringValue, payloads.insert(payload).inserted else { continue }
                codes.append(RecognizedCode(payload: payload, box: tiling.normalized(tiling.pixelRect(observation.boundingBox, in: tile))))
            }
        }
        func collectRecovery(_ request: VNRecognizeTextRequest, tile: Int, in tileRect: CGRect) -> Bool {
            let before = recovery.count
            for observation in request.results ?? [] {
                guard let candidate = observation.topCandidates(1).first,
                      !candidate.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let line = recoveryRowLine(candidate.string, observation.boundingBox, tile: tile,
                                                 tileRect: tileRect, tiling: tiling) else { continue }
                recovery.append(line)
            }
            return recovery.count > before
        }

        // One tile at a time: each crop shares the image's pixels, and Vision's working copy is tile-sized.
        for index in tiling.spans.indices {
            try autoreleasepool {
                let tileRect = tiling.rect(index)
                guard let tile = image.cropping(to: tileRect) else { throw CaptureError.imageUnavailable }
                let text = textRequest(languages), qr = qrRequest()
                try cancellation.perform([text, qr], on: tile)
                collectCodes(qr, in: tileRect)
                if tiling.vertical, index == 0 || index == tiling.spans.count - 1, text.results?.isEmpty != false {
                    emptyEndTiles.insert(index)
                }
                for observation in text.results ?? [] {
                    guard let candidate = observation.topCandidates(1).first else { continue }
                    let line = tiling.vertical
                        ? rowLine(candidate, observation.boundingBox, tile: index, tileRect: tileRect, tiling: tiling)
                        : columnLine(candidate, observation.boundingBox, tile: index, tileRect: tileRect, tiling: tiling)
                    if let line { lines.append(line) }
                }
            }
        }
        for (index, tileRect) in tiling.seamRects.enumerated() {
            try autoreleasepool {
                guard let tile = image.cropping(to: tileRect) else { return }
                let qr = qrRequest()
                // Vision can miss an intact line in one strip but read it in a shifted context. These crops
                // already protect QR codes at seams; for row tiles, read text too and keep only whole lines.
                let text = tiling.vertical ? textRequest(languages) : nil
                try cancellation.perform(text.map { [$0, qr] } ?? [qr], on: tile)
                collectCodes(qr, in: tileRect)
                if let text, collectRecovery(text, tile: index, in: tileRect) { readableSeams.insert(index) }
            }
        }

        if tiling.vertical {
            // A sparse page can yield no observations in an end tile even though the shifted seam reads it.
            // Seams cannot cover the outer ends: retry only those empty end tiles, in a smaller context, once.
            for index in [0, tiling.spans.count - 1] where emptyEndTiles.contains(index) {
                let seam = index == 0 ? 0 : tiling.spans.count - 2
                guard readableSeams.contains(seam) else { continue }
                let full = tiling.rect(index), height = (full.height / 2).rounded(.down)
                let tileRect = CGRect(x: full.minX, y: index == 0 ? full.minY : full.maxY - height,
                                      width: full.width, height: height)
                try autoreleasepool {
                    guard let tile = image.cropping(to: tileRect) else { return }
                    let text = textRequest(languages)
                    try cancellation.perform([text], on: tile)
                    _ = collectRecovery(text, tile: index, in: tileRect)
                }
            }
            lines = try mergingRowRecovery(primary: removingSeamDuplicates(lines), recovery: recovery, cancellation: cancellation)
        } else { lines = joiningSeamPieces(lines) }
        let found = lines.compactMap { line -> (String, CGRect)? in
            let text = line.text.trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : (text, tiling.normalized(line.rect))
        }
        // Grouping thresholds are fractions of the image height; measure them against one tile
        // so paragraphs and reading order come out as they do for an ordinary screenshot.
        let yScale = tiling.vertical ? CGFloat(tiling.height) / CGFloat(tiling.spans[0].count) : 1
        return CaptureRecognitionResult(blocks: group(found, yScale: yScale), codes: codes)
    }

    /// Row tiles: a line belongs to the tile whose core holds its centre. A line cut by the tile
    /// edge has its centre outside the core, so only whole lines are kept. A little slack keeps a
    /// line sitting on the boundary from being dropped by both tiles; the copy is removed later.
    private static func rowLine(_ candidate: VNRecognizedText, _ box: CGRect, tile: Int, tileRect: CGRect,
                                tiling: RecognitionTiling) -> TileLine? {
        let rect = tiling.pixelRect(box, in: tileRect)
        let core = tiling.core(tile)
        let slack = min(rect.height / 2, (tileRect.height * 0.15) / 4)
        guard rect.midY >= core.lower - slack, rect.midY < core.upper + slack else { return nil }
        let top = tile == 0 ? CGFloat.greatestFiniteMagnitude : rect.midY - tileRect.minY
        let bottom = tile == tiling.spans.count - 1 ? CGFloat.greatestFiniteMagnitude : tileRect.maxY - rect.midY
        return TileLine(text: candidate.string, rect: rect, tile: tile, depth: min(top, bottom))
    }

    /// Recovery strips do not own a core: they fill holes in the primary pass. Exclude text touching their crop
    /// edges rather than offering clipped letters as a new line, and prefer reads further inside a strip.
    static func recoveryRowLine(_ text: String, _ box: CGRect, tile: Int, tileRect: CGRect,
                                tiling: RecognitionTiling) -> TileLine? {
        let rect = tiling.pixelRect(box, in: tileRect)
        let margin = max(2, rect.height / 4)
        guard rect.minY >= tileRect.minY + margin, rect.maxY <= tileRect.maxY - margin else { return nil }
        return TileLine(text: text, rect: rect, tile: tile, depth: min(rect.midY - tileRect.minY, tileRect.maxY - rect.midY))
    }

    /// Retain primary reads when both passes saw the same line. A longer, whole recovery read can replace primary
    /// fragments, including several horizontal pieces of one line. Geometry, not text equality, distinguishes a
    /// repeated heading elsewhere on the page from another observation of the very same pixels.
    static func mergingRowRecovery(primary: [TileLine], recovery: [TileLine],
                                   cancellation: RecognitionCancellation? = nil) throws -> [TileLine] {
        if cancellation?.isCancelled == true { throw CancellationError() }
        var kept = primary
        func characterCount(_ text: String) -> Int { text.filter { !$0.isWhitespace }.count }
        for line in recovery.sorted(by: { $0.depth > $1.depth }) {
            if cancellation?.isCancelled == true { throw CancellationError() }
            let matches = kept.indices.filter { sameLine(kept[$0].rect, line.rect) }
            guard !matches.isEmpty else { kept.append(line); continue }
            let covered = matches.map { kept[$0].rect }.reduce(CGRect.null) { $0.union($1) }
            let margin = min(covered.height, line.rect.height) * 0.3
            let contains = line.rect.minX <= covered.minX + margin && line.rect.maxX >= covered.maxX - margin
            let oldCharacters = matches.reduce(0) { $0 + characterCount(kept[$1].text) }
            let newCharacters = characterCount(line.text)
            let wholeLine = contains && (matches.count > 1
                ? newCharacters >= max(1, oldCharacters * 9 / 10)
                : line.rect.width > covered.width + max(4, margin) && newCharacters > oldCharacters)
            guard wholeLine else { continue }
            let replaced = Set(matches)
            kept = kept.enumerated().filter { !replaced.contains($0.offset) }.map(\.element)
            kept.append(line)
        }
        return kept.sorted { $0.rect.minY != $1.rect.minY ? $0.rect.minY < $1.rect.minY : $0.rect.minX < $1.rect.minX }
    }

    /// Column tiles: a line crossing a seam is cut at the middle of the overlap, character by
    /// character, and the pieces from both sides are joined afterwards.
    private static func columnLine(_ candidate: VNRecognizedText, _ box: CGRect, tile: Int, tileRect: CGRect,
                                   tiling: RecognitionTiling) -> TileLine? {
        let string = candidate.string
        let rect = tiling.pixelRect(box, in: tileRect)
        let core = tiling.core(tile)
        if rect.minX >= core.lower && rect.maxX <= core.upper {
            return TileLine(text: string, rect: rect, tile: tile, depth: 0)
        }
        let step = rect.width / CGFloat(max(string.count, 1))
        var kept = "", cutBefore = false, cutAfter = false, offset: CGFloat = 0
        var textMinX = CGFloat.greatestFiniteMagnitude, textMaxX = -CGFloat.greatestFiniteMagnitude
        for index in string.indices {
            let next = string.index(after: index)
            // Vision's own character box; if it has none, estimate from the position in the line.
            let span = (try? candidate.boundingBox(for: index..<next)).map {
                (tileRect.minX + $0.boundingBox.minX * tileRect.width, tileRect.minX + $0.boundingBox.maxX * tileRect.width)
            } ?? (rect.minX + offset * step, rect.minX + (offset + 1) * step)
            offset += 1
            let x = (span.0 + span.1) / 2
            if x < core.lower { cutBefore = true; continue }
            if x >= core.upper { cutAfter = true; continue }
            kept.append(contentsOf: string[index..<next])
            if !string[index].isWhitespace { textMinX = min(textMinX, span.0); textMaxX = max(textMaxX, span.1) }
        }
        guard !kept.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let minX = max(rect.minX, core.lower), maxX = min(rect.maxX, core.upper)
        return TileLine(text: kept, rect: CGRect(x: minX, y: rect.minY, width: max(maxX - minX, 1), height: rect.height),
                        tile: tile, depth: 0, cutBefore: cutBefore, cutAfter: cutAfter, textMinX: textMinX, textMaxX: textMaxX)
    }

    /// Two reads of one line from neighbouring row tiles: keep the one read further from a tile edge.
    private static func removingSeamDuplicates(_ lines: [TileLine]) -> [TileLine] {
        var kept: [TileLine] = []
        for line in lines {
            var duplicate: Int?
            for index in kept.indices.reversed() {
                if kept[index].tile < line.tile - 1 { break }
                if kept[index].tile == line.tile - 1 && sameLine(kept[index].rect, line.rect) { duplicate = index; break }
            }
            if let duplicate {
                if line.depth > kept[duplicate].depth { kept[duplicate] = line }
            } else {
                kept.append(line)
            }
        }
        return kept
    }

    private static func sameLine(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = a.intersection(b)
        return !overlap.isNull && overlap.height >= min(a.height, b.height) * 0.5 && overlap.width >= min(a.width, b.width) * 0.5
    }

    /// Joins the pieces of a line that a column seam cut in two (or more).
    private static func joiningSeamPieces(_ lines: [TileLine]) -> [TileLine] {
        var joined: [TileLine] = []
        for line in lines {
            if line.cutBefore, let index = joined.lastIndex(where: { left in
                guard left.cutAfter, left.tile == line.tile - 1 else { return false }
                let overlap = min(left.rect.maxY, line.rect.maxY) - max(left.rect.minY, line.rect.minY)
                return overlap >= min(left.rect.height, line.rect.height) * 0.5
            }) {
                var left = joined[index], right = line.text
                // The seam may fall on a space: keep exactly one where the words are apart.
                let leftSpace = left.text.last?.isWhitespace == true, rightSpace = right.first?.isWhitespace == true
                if leftSpace && rightSpace {
                    right.removeFirst()
                } else if !leftSpace && !rightSpace && line.textMinX - left.textMaxX > min(left.rect.height, line.rect.height) * 0.2 {
                    right = " " + right
                }
                left.text += right
                left.rect = left.rect.union(line.rect)
                left.tile = line.tile
                left.cutAfter = line.cutAfter
                left.textMaxX = line.textMaxX
                joined[index] = left
            } else {
                joined.append(line)
            }
        }
        return joined
    }

    /// Joins lines into paragraphs: a line belongs to the block above when it
    /// starts close below it and overlaps it horizontally. Distances are measured in image
    /// heights times `yScale`, so a tiled image can be measured against one tile.
    static func group(_ lines: [(String, CGRect)], yScale: CGFloat = 1) -> [RecognizedBlock] {
        func scaled(_ box: CGRect, _ factor: CGFloat) -> CGRect {
            factor == 1 ? box : CGRect(x: box.minX, y: box.minY * factor, width: box.width, height: box.height * factor)
        }
        let sorted = lines.map { ($0.0, scaled($0.1, yScale)) }.sorted { $0.1.maxY > $1.1.maxY }
        var blocks: [RecognizedBlock] = []
        for (string, box) in sorted {
            if let index = blocks.lastIndex(where: { block in
                let gap = block.box.minY - box.maxY
                let lineHeight = max(box.height, 0.001)
                let overlap = min(block.box.maxX, box.maxX) - max(block.box.minX, box.minX)
                return gap > -lineHeight * 0.5 && gap < lineHeight * 0.9 && overlap > min(block.box.width, box.width) * 0.3
            }) {
                blocks[index].lines.append(string)
                blocks[index].box = blocks[index].box.union(box)
                let joiner = string.first.map { $0.isASCII } == true && blocks[index].text.last.map { $0.isASCII } == true ? " " : ""
                blocks[index].text += joiner + string
            } else {
                blocks.append(RecognizedBlock(text: string, box: box, lines: [string]))
            }
        }
        return blocks.sorted { a, b in
            abs(a.box.maxY - b.box.maxY) > 0.01 ? a.box.maxY > b.box.maxY : a.box.minX < b.box.minX
        }.map { block in
            var block = block
            block.box = scaled(block.box, 1 / yScale)
            return block
        }
    }

    /// File modification date, read fresh each time (URL resource values are cached per URL).
    private static func revision(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Whether readings keep stalling: History then stops reading, quietly, and the captures it didn't read are read
    /// at the next launch. In this process that's after one stall; with helpers, after a reading stalled in two.
    static var readingsStall: Bool { RecognitionHelper.isAvailable ? RecognitionHelper.keepsStalling : VisionGuard.hasStalled }

    static func index(_ id: UUID, in store: CaptureStore = .shared) {
        guard !readingsStall, let revision = revision(of: store.imageURL(id)) else { return }
        let languages = L10n.recognitionLanguages
        queue.async { read(id, in: store, revision: revision, languages: languages) }
    }

    /// Reads the image as it was at `revision` and stores its text. Runs on `queue`. The PNG is decoded here, not
    /// on the main thread, and only while its turn runs, so a burst of captures doesn't hold every image in
    /// memory. If the image is replaced or deleted meanwhile (or, with `unreadOnly`, its text is stored by another
    /// reading), this stops at the next tile and stores nothing; a newer save queued its own reading.
    /// Returns whether the image was read.
    @discardableResult
    private static func read(_ id: UUID, in store: CaptureStore, revision: Date, languages: RecognitionLanguages, unreadOnly: Bool = false) -> Bool {
        let imageURL = store.imageURL(id)
        let current = { Self.revision(of: imageURL) == revision && (!unreadOnly || store.entry(id)?.qrCount == nil) }
        let superseded = RecognitionCancellation(stopWhen: { !current() })
        guard !readingsStall, !superseded.isCancelled,
              let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              let result = try? recognize(cg, languages: languages, cancellation: superseded) else { return false }
        DispatchQueue.main.async {
            // Checked again under the store's lock: a background save can replace the image between a check here and the write.
            _ = try? store.updateRecognizedText(result.searchableText, qrCount: result.codes.count, for: id, when: current)
        }
        return true
    }

    private static var lastPrewarm = Date.distantPast

    /// Loads the text and QR models while the selection is still being made (text mode), so the first reading in a
    /// process doesn't wait about 200 ms for them: in the helper the next reading uses, which this starts, or here.
    /// Reads nothing, or with `readingText` a line in each of the Mac's languages (`warmUpImages`). Main thread; at
    /// most once a minute. `done` runs on the main thread once the models are loaded (not when skipped).
    static func prewarm(readingText: Bool = false, done: (() -> Void)? = nil) {
        guard Date().timeIntervalSince(lastPrewarm) > 60 else { return }
        lastPrewarm = Date()
        let languages = L10n.recognitionLanguages
        queue.async {
            // A first compile can be long.
            let images = readingText ? warmUpImages(preferring: languages.codes) : [blankImage()].compactMap { $0 }
            for image in images {
                guard !readingsStall else { return }
                if RecognitionHelper.isAvailable {
                    guard (try? RecognitionHelper.recognize(image, languages: languages, cancellation: RecognitionCancellation())) != nil else { return }
                } else {
                    guard case .done = VisionGuard.perform([textRequest(languages), qrRequest()], on: image, timeout: 300) else { return }
                }
            }
            if let done { DispatchQueue.main.async(execute: done) }
        }
    }

    private static func blankImage() -> CGImage? {
        guard let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        return context.makeImage()
    }

    /// A line of English, of Simplified Chinese and of each of the first two of `codes` (Vision's) there's a line for,
    /// each its own image at 15 points on white, two pixels to the point: Vision tells one language for a whole image.
    /// Vision prepares some text once per version, in the reading that first meets it (about 28 s for a screen with
    /// Chinese on a busy mini): read after an update, the user's own languages are ready before their first capture.
    static func warmUpImages(preferring codes: [String]) -> [CGImage] {
        let samples = ["en": "Screenshots, arrows and text", "zh-Hans": "截图后可以添加箭头和文字", "zh-Hant": "截圖後可以加入箭頭和文字",
                       "ja": "スクリーンショットに文字を追加", "ko": "스크린샷에 텍스트를 추가", "ru": "Снимок экрана и текст",
                       "uk": "Знімок екрана і текст", "ar": "لقطة الشاشة والنص", "th": "ภาพหน้าจอและข้อความ"]
        func sample(_ code: String) -> String? { samples[code] ?? samples[String(code.prefix { $0 != "-" })] }
        var lines = [samples["en"]!, samples["zh-Hans"]!]
        for line in codes.prefix(2).compactMap(sample) where !lines.contains(line) { lines.append(line) }
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(15), .foregroundColor: NSColor(white: 0.1, alpha: 1)]
        return lines.compactMap { line in
            guard let context = CGContext(data: nil, width: 800, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            context.scaleBy(x: 2, y: 2)
            (line as NSString).draw(at: NSPoint(x: 12, y: 12), withAttributes: attributes)
            return context.makeImage()
        }
    }

    static let preparedVersionKey = "TextModelsPreparedVersion"

    /// The first launch of a new version compiles the models for the Neural Engine, 20–40 s once per version.
    /// Done in the background soon after launch, so neither the first capture's indexing nor the first Copy Text waits
    /// for it. Only while history text indexing is on: then the first capture loads these models anyway. The version
    /// is recorded once the models are ready, so quitting mid-compile tries again next launch. True when scheduled.
    @discardableResult
    static func prepareModelsForNewVersion(indexing: Bool, version: String?, defaults: UserDefaults = .standard,
                                           after delay: TimeInterval = 10, prewarm: @escaping (@escaping () -> Void) -> Void = { prewarm(readingText: true, done: $0) }) -> Bool {
        guard indexing, let version, !version.isEmpty, defaults.string(forKey: preparedVersionKey) != version else { return false }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            prewarm { defaults.set(version, forKey: preparedVersionKey) }
        }
        return true
    }

    #if DEBUG
    /// Waits for a prewarm to finish. The first one by a newly built binary compiles the models for the Neural
    /// Engine, about 25 s on the mini; an installed app pays that once per version.
    static func waitForPrewarmForTesting() { queue.sync {} }
    #endif

    private static let resumeQueue = DispatchQueue(label: "com.lionheart.enshort.recognition-resume", qos: .background)
    private static var isResuming = false

    /// Reads the text of captures that were saved but never read, e.g. because NeatShot quit while reading.
    /// One capture at a time at background priority, with `pause` after each, and each one waits its turn behind
    /// new captures' reading; a capture changed, read or deleted meanwhile is skipped. Call on the main thread;
    /// `completion` runs there when every capture had its turn.
    static func resumePendingIndexing(store: CaptureStore = .shared, pause: TimeInterval = 2, completion: (() -> Void)? = nil) {
        guard store.indexesText, !isResuming else { completion?(); return }
        isResuming = true
        resumeQueue.async {
            let languages = L10n.recognitionLanguages
            for id in store.unrecognizedIDs() where !readingsStall {
                // One pool per capture: the whole loop is one work item, and each reading autoreleases its image and Vision's results.
                let didRead = autoreleasepool { queue.sync { () -> Bool in
                    guard let revision = revision(of: store.imageURL(id)) else { return false }
                    return read(id, in: store, revision: revision, languages: languages, unreadOnly: true)
                } }
                if didRead { Thread.sleep(forTimeInterval: pause) }
            }
            DispatchQueue.main.async {
                isResuming = false
                completion?()
            }
        }
    }
}
