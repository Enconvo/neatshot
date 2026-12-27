import Cocoa
import ApplicationServices

enum StitchError: LocalizedError {
    case noOverlap, sizeMismatch, limitReached
    var errorDescription: String? {
        switch self {
        case .noOverlap: return L("The overlap couldn't be matched reliably. Scroll less between frames, or enter the overlap in pixels.")
        case .sizeMismatch: return L("The capture area or display scaling changed. Start the scrolling capture again.")
        case .limitReached: return L("The capture reached the 60,000 px height or 100-megapixel limit. Finish to keep it.")
        }
    }
}

/// Which way a scrolling capture's page moves between frames: down, or sideways to the right.
enum ScrollAxis: Equatable {
    case vertical, horizontal

    var other: ScrollAxis { self == .vertical ? .horizontal : .vertical }

    /// The way that clearly dominates the scrolling measured (in points, both alike), or nil when neither does:
    /// a diagonal swipe, or too little to tell.
    static func dominant(horizontal: CGFloat, vertical: CGFloat) -> ScrollAxis? {
        let x = abs(horizontal), y = abs(vertical)
        if x >= 6, x > 2 * y { return .horizontal }
        if y >= 6, y > 2 * x { return .vertical }
        return nil
    }

    /// `image`'s size along the axis.
    func length(of image: CGImage) -> Int { self == .vertical ? image.height : image.width }
    /// `image`'s size across the axis.
    func breadth(of image: CGImage) -> Int { self == .vertical ? image.width : image.height }
}

/// Matches overlapping viewports, retaining fixed bars only once: a header and footer, or sideways a sticky first
/// column and a fixed right edge.
final class ScrollStitcher {
    private(set) var image: CGImage
    private var previous: CGImage
    private(set) var frameCount = 1
    private let maxLength: Int
    /// Which way the page scrolls. Until `isAxisSettled`, the way a frame is tried first.
    private(set) var axis: ScrollAxis
    /// False until a frame is matched, when the stitcher was made to find the axis.
    private(set) var isAxisSettled: Bool
    private let findsAxis: Bool
    /// Fraction of each appended frame that overlapped the one before (one entry per frame after the first).
    private(set) var overlaps: [Double] = []
    /// The image's length along the axis after each frame (its bottom, or its right edge sideways), used to mark
    /// frame boundaries in previews.
    private(set) var frameBottoms: [Int]
    /// Fixed lines at the start and end of the axis found in the last comparison: header and footer rows, or
    /// sideways a sticky first column and fixed last columns.
    private(set) var header = 0
    private(set) var footer = 0
    /// Lines of `previous` that the stitched image ends with.
    private var tail: Int
    private var undo: (length: Int, previous: CGImage, footer: Int, tail: Int)?
    /// `samples` of `previous`, kept from the last append: each frame is compared twice, as the next and then the previous.
    private var previousSamples: (frame: CGImage, axis: ScrollAxis, pixels: [UInt8])?
    /// The captured frames' color space, so stitching doesn't shift the display's colors.
    private let colorSpace: CGColorSpace

    /// `maxLength` caps the image along the axis. `axis` nil finds it from the first frame matched (see `append`).
    init(first: CGImage, maxLength: Int = 60_000, axis: ScrollAxis? = .vertical) {
        image = first; previous = first; self.maxLength = maxLength
        self.axis = axis ?? .vertical; isAxisSettled = axis != nil; findsAxis = axis == nil
        let length = self.axis.length(of: first)
        frameBottoms = [length]; tail = length
        colorSpace = first.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// A vertical capture of at most `maxHeight` rows.
    convenience init(first: CGImage, maxHeight: Int) { self.init(first: first, maxLength: maxHeight) }

    private func canvas(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static let pixelLimit = 100_000_000.0
    /// The most recent viewport, for retrying it with a manual overlap.
    var lastFrame: CGImage { previous }
    var frameHeight: Int { previous.height }
    var frameWidth: Int { previous.width }
    var lastOverlap: Double? { overlaps.last }
    /// How close the image is to the length or pixel limit, 0…1.
    var usage: Double { max(Double(axis.length(of: image)) / Double(maxLength), Double(image.width) * Double(image.height) / Self.pixelLimit) }

    /// Resolve narrow text anywhere in the selection, then keep at most 26 informative columns for matching.
    /// The denser raster is made once per frame; candidate shifts never compare all of its columns.
    private static let sampleWidth = 256
    /// Rows of `cg`, `sampleWidth` pixels each. Sideways, its columns, each turned into such a row (top to bottom), so
    /// matching compares columns as it compares rows.
    private func samples(_ cg: CGImage, along axis: ScrollAxis) -> [UInt8] {
        let width = axis == .vertical ? Self.sampleWidth : cg.width, height = axis == .vertical ? cg.height : Self.sampleWidth
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.interpolationQuality = .low
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        guard axis == .horizontal else { return pixels }
        var columns = [UInt8](repeating: 0, count: pixels.count)
        pixels.withUnsafeBytes { source in
            columns.withUnsafeMutableBytes { target in
                let from = source.bindMemory(to: UInt32.self), to = target.bindMemory(to: UInt32.self)
                for y in 0..<height { for x in 0..<width { to[x * height + y] = from[y * width + x] } }
            }
        }
        return columns
    }

    /// Fixed lines at either end and the scroll distance between two frames' samples (rows, or columns turned into
    /// rows sideways), or nil for a duplicate viewport.
    private static func match(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>, height h: Int, overlap manualOverlap: Int?,
                              header previousHeader: Int, footer previousFooter: Int) throws -> (header: Int, footer: Int, shift: Int)? {
        let rowBytes = sampleWidth * 4
        let sampled = Array(stride(from: 0, to: h, by: max(1, h / 64)))
        // Blank margins and repeated labels must not dilute a changed row number into a duplicate.
        // Rank actual between-frame information, including both edges, instead of discarding outer columns.
        var scores: [(column: Int, score: Double)] = []
        for x in 0..<sampleWidth {
            var difference = 0
            for y in sampled {
                let offset = y * rowBytes + x * 4
                for c in 0..<3 { difference += abs(Int(a[offset + c]) - Int(b[offset + c])) }
            }
            scores.append((x, Double(difference) / Double(sampled.count * 3)))
        }
        scores.sort { $0.score == $1.score ? $0.column < $1.column : $0.score > $1.score }
        // Do not concentrate one-level rounding noise from otherwise unchanged blank columns.
        let cutoff = max(1.0, (scores.first?.score ?? 0) * 0.02)
        let informative = scores.prefix { $0.score > cutoff }.prefix(26).map { $0.column }
        let columns = informative.isEmpty ? (0..<26).map { $0 * (sampleWidth - 1) / 25 } : informative
        // Called about 40 000 times per frame: plain pointers, without the array and closure overhead of a debug build.
        let offsets = UnsafeMutablePointer<Int>.allocate(capacity: columns.count), columnCount = columns.count
        defer { offsets.deallocate() }
        for (index, x) in columns.enumerated() { offsets[index] = x * 4 }
        func rowError(_ ay: Int, _ by: Int) -> Double {
            var difference = 0, index = 0
            let rowA = a + ay * rowBytes, rowB = b + by * rowBytes
            while index < columnCount {
                let offset = offsets[index]
                difference += abs(Int(rowA[offset]) - Int(rowB[offset])) + abs(Int(rowA[offset + 1]) - Int(rowB[offset + 1]))
                    + abs(Int(rowA[offset + 2]) - Int(rowB[offset + 2]))
                index += 1
            }
            return Double(difference) / Double(columnCount * 3)
        }
        let same = sampled.map { rowError($0, $0) }.reduce(0, +) / Double(sampled.count)
        if manualOverlap == nil && same < 0.5 { return nil }
        var header = 0, footer = 0
        while header < h / 4 && rowError(header, header) < 1 { header += 1 }
        while footer < h / 4 && rowError(h - 1 - footer, h - 1 - footer) < 1 { footer += 1 }
        let shift: Int
        if let manualOverlap {
            guard (1..<h).contains(manualOverlap) else { throw StitchError.noOverlap }
            // Identical repeated content provides no new evidence of fixed bars. A manual distance is authoritative;
            // retain previously established bars rather than inferring that both quarter-viewports are fixed.
            if same < 0.5 { header = previousHeader; footer = previousFooter }
            if manualOverlap < header + footer + 1 {
                // Plain article margins can match at the same screen position without being fixed chrome.
                // Only discard a wholly uniform band that shares the page's dominant background; real colored bars
                // and bars containing text retain their pixels and their overlap requirement.
                var counts: [Int: Int] = [:]
                for y in stride(from: h / 4, to: h - h / 4, by: max(1, h / 32)) {
                    for x in stride(from: 0, to: sampleWidth, by: 2) {
                        let p = y * rowBytes + x * 4
                        let key = Int(a[p] >> 3) << 10 | Int(a[p + 1] >> 3) << 5 | Int(a[p + 2] >> 3)
                        counts[key, default: 0] += 1
                    }
                }
                let background = counts.max { $0.value < $1.value }?.key
                func isBackground(_ rows: Range<Int>) -> Bool {
                    guard let background else { return false }
                    for y in rows { for x in 0..<sampleWidth {
                        let p = y * rowBytes + x * 4
                        let key = Int(a[p] >> 3) << 10 | Int(a[p + 1] >> 3) << 5 | Int(a[p + 2] >> 3)
                        if key != background { return false }
                    } }
                    return true
                }
                if isBackground(0..<header) { header = 0 }
                if isBackground((h - footer)..<h) { footer = 0 }
            }
            guard manualOverlap >= header + footer + 1, manualOverlap <= h - 1 else { throw StitchError.noOverlap }
            shift = h - manualOverlap
        } else {
            let trim = max(8, h / 30)
            var best = (error: Double.greatestFiniteMagnitude, shift: 0)
            var candidates: [(error: Double, shift: Int)] = []
            for d in 1...max(1, h - header - footer - max(40, h / 5)) {
                let start = max(header, trim), end = h - footer - trim - d
                guard end > start + 20 else { continue }
                let step = max(1, (end - start) / 40)
                var total = 0.0, count = 0, y = start
                while y < end { total += rowError(y + d, y); count += 1; y += step }
                let error = total / Double(count)
                candidates.append((error, d))
                if error < best.error { best = (error, d) }
            }
            guard best.shift > 0, best.error < 5 else { throw StitchError.noOverlap }
            if let alternative = candidates.filter({ abs($0.shift - best.shift) > max(2, h / 250) }).map(\.error).min(),
               alternative <= best.error * 1.5 + 0.2 { throw StitchError.noOverlap }
            shift = best.shift
        }
        return (header, footer, shift)
    }

    /// Returns false for a duplicate viewport. An uncertain match never changes the result.
    /// Until the axis is settled, a frame is matched the way the person scrolled to it (`scrolled`), else down, and if
    /// that fails, the other way; after scrolling down, only down. An entered overlap is taken one way only.
    @discardableResult
    func append(_ next: CGImage, overlap manualOverlap: Int? = nil, scrolled: ScrollAxis? = nil) throws -> Bool {
        guard next.width == previous.width, next.height == previous.height else { throw StitchError.sizeMismatch }
        let order: [ScrollAxis]
        if isAxisSettled { order = [axis] }
        else if manualOverlap != nil { order = [scrolled ?? axis] }
        else if scrolled == .vertical { order = [.vertical] }
        else { order = [scrolled ?? .vertical, (scrolled ?? .vertical).other] }
        // At least 80 pixels along the axis and 40 across it.
        let usable = order.filter { $0.length(of: next) >= 80 && $0.breadth(of: next) >= 40 }
        guard !usable.isEmpty else { throw StitchError.sizeMismatch }
        var failure: Error?
        for axis in usable {
            if previousSamples?.frame !== previous || previousSamples?.axis != axis { previousSamples = (previous, axis, samples(previous, along: axis)) }
            let a = previousSamples!.pixels, b = samples(next, along: axis)
            // Bars found before hold only along the axis they were found on.
            let bars = axis == self.axis ? (header: header, footer: footer) : (header: 0, footer: 0)
            let matched: (header: Int, footer: Int, shift: Int)?
            do {
                matched = try a.withUnsafeBufferPointer { a in
                    try b.withUnsafeBufferPointer { b in
                        try Self.match(a.baseAddress!, b.baseAddress!, height: axis.length(of: next), overlap: manualOverlap,
                                       header: bars.header, footer: bars.footer)
                    }
                }
            } catch {
                failure = failure ?? error
                continue
            }
            guard let matched else { return false }
            try join(next, matched, along: axis, samples: b)
            return true
        }
        throw failure ?? StitchError.noOverlap
    }

    /// Adds the `shift` new lines at the end of `next` along `axis`, with its fixed end bar.
    private func join(_ next: CGImage, _ matched: (header: Int, footer: Int, shift: Int), along axis: ScrollAxis, samples: [UInt8]) throws {
        let (header, footer, shift) = matched
        let w = next.width, h = next.height
        // The first frame is one viewport, whichever way it turns out to scroll.
        let length = axis.length(of: image), tail = frameCount == 1 ? axis.length(of: previous) : self.tail
        let newLength = length + shift
        guard newLength <= maxLength, Double(axis.breadth(of: next)) * Double(newLength) <= Self.pixelLimit else { throw StitchError.limitReached }
        let result: CGImage?
        switch axis {
        case .vertical:
            guard let old = image.cropping(to: CGRect(x: 0, y: 0, width: w, height: length - footer)),
                  let tailImage = next.cropping(to: CGRect(x: 0, y: h - footer - shift, width: w, height: footer + shift)),
                  let ctx = canvas(width: w, height: newLength) else { throw CaptureError.imageUnavailable }
            ctx.draw(old, in: CGRect(x: 0, y: shift + footer, width: w, height: old.height))
            ctx.draw(tailImage, in: CGRect(x: 0, y: 0, width: w, height: tailImage.height))
            result = ctx.makeImage()
        case .horizontal:
            guard let old = image.cropping(to: CGRect(x: 0, y: 0, width: length - footer, height: h)),
                  let tailImage = next.cropping(to: CGRect(x: w - footer - shift, y: 0, width: footer + shift, height: h)),
                  let ctx = canvas(width: newLength, height: h) else { throw CaptureError.imageUnavailable }
            ctx.draw(old, in: CGRect(x: 0, y: 0, width: old.width, height: h))
            ctx.draw(tailImage, in: CGRect(x: old.width, y: 0, width: tailImage.width, height: h))
            result = ctx.makeImage()
        }
        guard let result else { throw CaptureError.imageUnavailable }
        undo = (length, previous, footer, tail)
        if frameCount == 1 { frameBottoms = [length] }
        image = result; previous = next; previousSamples = (next, axis, samples); frameCount += 1
        self.tail = footer + shift
        self.header = header; self.footer = footer
        self.axis = axis; isAxisSettled = true
        overlaps.append(Double(axis.length(of: next) - shift) / Double(axis.length(of: next)))
        frameBottoms.append(newLength)
    }

    /// Whether the last frame can be taken back exactly.
    var canRemoveLast: Bool {
        guard let undo else { return false }
        return undo.footer <= undo.tail
    }

    /// Removes the most recently appended frame (one level).
    @discardableResult
    func removeLast() -> Bool {
        guard let undo, undo.footer <= undo.tail, frameCount > 1 else { return false }
        let w = image.width, h = image.height
        // The stitched image starts with the old image minus its footer lines, which equal the
        // last lines of the frame appended before (the old image ended with that frame's tail).
        let restored: CGImage?
        switch axis {
        case .vertical:
            guard let top = image.cropping(to: CGRect(x: 0, y: 0, width: w, height: undo.length - undo.footer)),
                  let ctx = canvas(width: w, height: undo.length) else { return false }
            ctx.draw(top, in: CGRect(x: 0, y: undo.footer, width: w, height: top.height))
            if undo.footer > 0 {
                guard let bottom = undo.previous.cropping(to: CGRect(x: 0, y: undo.previous.height - undo.footer, width: w, height: undo.footer)) else { return false }
                ctx.draw(bottom, in: CGRect(x: 0, y: 0, width: w, height: undo.footer))
            }
            restored = ctx.makeImage()
        case .horizontal:
            guard let left = image.cropping(to: CGRect(x: 0, y: 0, width: undo.length - undo.footer, height: h)),
                  let ctx = canvas(width: undo.length, height: h) else { return false }
            ctx.draw(left, in: CGRect(x: 0, y: 0, width: left.width, height: h))
            if undo.footer > 0 {
                guard let right = undo.previous.cropping(to: CGRect(x: undo.previous.width - undo.footer, y: 0, width: undo.footer, height: h)) else { return false }
                ctx.draw(right, in: CGRect(x: left.width, y: 0, width: undo.footer, height: h))
            }
            restored = ctx.makeImage()
        }
        guard let restored else { return false }
        image = restored; previous = undo.previous; tail = undo.tail
        frameCount -= 1
        overlaps.removeLast(); frameBottoms.removeLast()
        self.undo = nil
        // The frame taken back may have been matched the wrong way: the next one finds the axis again.
        if findsAxis && frameCount == 1 { isAxisSettled = false }
        return true
    }

    /// Replacing the last seam is transactional: a bad overlap must not remove captured pixels.
    /// nil means the last frame cannot be removed; false means its replacement was a duplicate.
    func restitchLast(overlap: Int) throws -> Bool? {
        let saved = (image, previous, frameCount, overlaps, frameBottoms, header, footer, tail, undo, axis, isAxisSettled)
        guard removeLast() else { return nil }
        var committed = false
        defer {
            if !committed {
                (image, previous, frameCount, overlaps, frameBottoms, header, footer, tail, undo, axis, isAxisSettled) = saved
            }
        }
        let appended = try append(saved.1, overlap: overlap)
        committed = appended
        return appended
    }
}

/// What the HUD shows of a stitcher. Immutable, so the main thread can read it while the next frame is stitched.
struct ScrollStitchState {
    let image: CGImage
    let frameCount: Int
    let overlaps: [Double]
    let frameBottoms: [Int]
    let header: Int
    let footer: Int
    let frameHeight: Int
    let usage: Double
    let canRemoveLast: Bool
    /// Which way the page scrolls; until `axisSettled`, the way the next frame is tried first.
    let axis: ScrollAxis
    let axisSettled: Bool
    let frameWidth: Int
    var lastOverlap: Double? { overlaps.last }
    /// A frame's size along `axis`.
    func frameLength(along axis: ScrollAxis) -> Int { axis == .vertical ? frameHeight : frameWidth }
}

extension ScrollStitcher {
    var state: ScrollStitchState {
        ScrollStitchState(image: image, frameCount: frameCount, overlaps: overlaps, frameBottoms: frameBottoms, header: header,
                          footer: footer, frameHeight: frameHeight, usage: usage, canRemoveLast: canRemoveLast,
                          axis: axis, axisSettled: isAxisSettled, frameWidth: frameWidth)
    }
}

/// Runs a `ScrollStitcher` on a serial background queue. Matching a frame and compositing it onto a 2400×40000 px image
/// takes over 100 ms, and the preview's downscale about as long again: on the main thread that stalls the HUD and
/// automatic scrolling. The stitcher is only used on the queue; each result comes back on the main queue, in the order
/// submitted, with an immutable `ScrollStitchState`. The stitcher lets go of its previous composite as soon as it has
/// made the next, and every session shares the one queue, so at most two composites exist at once: the one the HUD
/// shows and the one being made.
final class ScrollStitchWorker {
    enum Operation {
        /// Stitches a captured viewport, matched or with the overlap in pixels the user entered. `scrolled`: the way the
        /// person scrolled to it, for a capture still finding its axis (see `ScrollStitcher.append`).
        case append(CGImage, overlap: Int?, scrolled: ScrollAxis? = nil)
        /// Takes back the last frame (Retake This Frame).
        case removeLast
        /// Stitches the last frame again with the overlap the user entered.
        case restitchLast(overlap: Int)

        /// The overlap was entered by the user rather than matched.
        var isManual: Bool {
            switch self {
            case .append(_, let overlap, _): return overlap != nil
            case .removeLast: return false
            case .restitchLast: return true
            }
        }
    }

    enum Outcome {
        case appended, duplicate, removed
        /// The last frame couldn't be taken back exactly.
        case notRemoved
        /// Nothing was stitched; `frame` is the viewport that failed, kept for a manual overlap.
        case failed(Error, frame: CGImage?)
    }

    struct Result {
        let outcome: Outcome
        let state: ScrollStitchState
        /// `state.image` scaled down for the live preview (see `thumbnail(of:axis:)`).
        let thumbnail: CGImage?
    }

    static let thumbnailWidth = 192
    /// Sideways, the preview is a strip that fits this many pixels.
    static let stripSize = CGSize(width: 640, height: 160)
    private static let queue = DispatchQueue(label: "com.lionheart.enshort.scroll-stitch", qos: .userInitiated, autoreleaseFrequency: .workItem)
    /// Used on `queue` only.
    private let stitcher: ScrollStitcher
    private var thumbnail: CGImage?
    /// The first frame's state and preview, made on the caller's thread: the first frame is a single viewport.
    let initial: Result
    #if DEBUG
    /// Whether the last operation ran on the main thread. Written on the queue before its result is handed back.
    private(set) var lastRanOnMainThreadForDiagnostics: Bool?
    #endif

    /// `axis` nil finds it from the first frame matched.
    init(first: CGImage, maxLength: Int = 60_000, axis: ScrollAxis? = .vertical) {
        stitcher = ScrollStitcher(first: first, maxLength: maxLength, axis: axis)
        thumbnail = Self.thumbnail(of: first, axis: stitcher.axis)
        initial = Result(outcome: .appended, state: stitcher.state, thumbnail: thumbnail)
    }

    /// A vertical capture of at most `maxHeight` rows.
    convenience init(first: CGImage, maxHeight: Int) { self.init(first: first, maxLength: maxHeight) }

    /// Runs `operation` on the stitching queue and hands its result to `completion` on the main queue.
    func perform(_ operation: Operation, completion: @escaping (Result) -> Void) {
        Self.queue.async {
            let result = self.run(operation)
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func run(_ operation: Operation) -> Result {
        #if DEBUG
        lastRanOnMainThreadForDiagnostics = Thread.isMainThread
        #endif
        let before = stitcher.image
        let outcome: Outcome
        switch operation {
        case .append(let frame, let overlap, let scrolled):
            outcome = append(frame, overlap: overlap, scrolled: scrolled)
        case .removeLast:
            outcome = stitcher.removeLast() ? .removed : .notRemoved
        case .restitchLast(let overlap):
            let frame = stitcher.lastFrame
            do {
                if let appended = try stitcher.restitchLast(overlap: overlap) {
                    outcome = appended ? .appended : .duplicate
                } else { outcome = .notRemoved }
            } catch { outcome = .failed(error, frame: frame) }
        }
        if stitcher.image !== before { thumbnail = Self.thumbnail(of: stitcher.image, axis: stitcher.axis) }
        return Result(outcome: outcome, state: stitcher.state, thumbnail: thumbnail)
    }

    private func append(_ frame: CGImage, overlap: Int?, scrolled: ScrollAxis?) -> Outcome {
        do { return try stitcher.append(frame, overlap: overlap, scrolled: scrolled) ? .appended : .duplicate }
        catch { return .failed(error, frame: frame) }
    }

    /// `image` for the live preview: `thumbnailWidth` pixels wide, or sideways a strip within `stripSize`. Safe on any thread.
    static func thumbnail(of image: CGImage, axis: ScrollAxis) -> CGImage? {
        guard axis == .horizontal else { return downscale(image, width: thumbnailWidth) }
        let scale = min(stripSize.width / CGFloat(image.width), stripSize.height / CGFloat(image.height), 1)
        return downscale(image, width: max(1, Int((CGFloat(image.width) * scale).rounded())))
    }

    /// `image` scaled to `width` pixels wide, for the live preview. Safe on any thread.
    static func downscale(_ image: CGImage, width: Int) -> CGImage? {
        let height = max(1, Int(Double(image.height) * Double(width) / Double(max(1, image.width))))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}

/// The scrolling the person does over the region between two frames: which way it went, and whether the page has
/// stopped. A trackpad swipe keeps scrolling after the fingers lift (momentum), and a page still moving can show
/// parts it hasn't drawn yet, so a frame waits for it.
struct ScrollMotion {
    /// Scrolling since the last frame, in points, either way.
    private(set) var horizontal: CGFloat = 0
    private(set) var vertical: CGFloat = 0
    /// How far the page moved on since the last frame, in points: down and to the right count, back up and left take away.
    private(set) var down: CGFloat = 0
    private(set) var right: CGFloat = 0
    /// When the last scroll event came, in seconds of system uptime (as `NSEvent.timestamp`).
    private(set) var lastEvent: TimeInterval?
    /// A swipe's momentum is still scrolling the page.
    private(set) var coasting = false
    /// The page counts as stopped once no scroll event has come for this long; longer while it coasts.
    static let quiet: TimeInterval = 0.12, coastingQuiet: TimeInterval = 0.3

    mutating func record(dx: CGFloat, dy: CGFloat, phase: NSEvent.Phase = [], momentum: NSEvent.Phase = [], at time: TimeInterval) {
        horizontal += abs(dx); vertical += abs(dy)
        // A scroll delta is the way the content moves: negative scrolls on down the page, or to the right.
        down -= dy; right -= dx
        lastEvent = time
        if phase.contains(.began) || momentum.contains(.ended) || momentum.contains(.cancelled) { coasting = false }
        if momentum.contains(.began) || momentum.contains(.changed) { coasting = true }
    }

    /// The way the page was scrolled since the last frame, when one way clearly dominates.
    var axis: ScrollAxis? { ScrollAxis.dominant(horizontal: horizontal, vertical: vertical) }

    /// How far the page moved on since the last frame along `axis`, or the farther way when it's nil; scrolling back
    /// counts against it.
    func progress(along axis: ScrollAxis?) -> CGFloat {
        switch axis {
        case .vertical?: return down
        case .horizontal?: return right
        case nil: return max(down, right)
        }
    }

    /// How long a frame captured at `time` should wait for the page to stop.
    func settleDelay(at time: TimeInterval) -> TimeInterval {
        guard let lastEvent else { return 0 }
        return max(0, (coasting ? Self.coastingQuiet : Self.quiet) - (time - lastEvent))
    }

    /// A frame was captured: scrolling from now on counts for the next one.
    mutating func startFrame() { horizontal = 0; vertical = 0; down = 0; right = 0 }
}

/// Scrolling capture: a click-through mask around the region and a HUD panel
/// with a live preview, per-frame overlap and the size limit.
final class ScrollCaptureController: NSWindowController {
    static let shared = ScrollCaptureController()

    enum Problem: Equatable {
        /// Nothing was appended; the frame is kept for a manual overlap.
        case noMatch(frame: Int)
        /// Appended, but with little overlap.
        case lowOverlap(frame: Int, percent: Int)
        case limit, sizeChanged, captureFailed
    }

    /// The HUD's width and columns, from the design: the preview on the left, frames and warnings on the right.
    /// Sideways, the preview is a strip across the top, and frames and warnings take the whole width.
    private static let panelWidth: CGFloat = 340, inset: CGFloat = 16, previewWidth: CGFloat = 96, columnGap: CGFloat = 14
    private static let buttonWidth: CGFloat = 150, stripHeight: CGFloat = 80
    private static var columnWidth: CGFloat { panelWidth - 2 * inset - previewWidth - columnGap }
    /// The warning's text and buttons, inside its 10 pt padding.
    private var warningContentWidth: CGFloat { (showsStrip ? Self.panelWidth - 2 * Self.inset : Self.columnWidth) - 20 }

    private var screen: NSScreen?
    /// The display's frame and scale when the capture started. Once no display matches, the region no longer shows the page.
    private var display: (frame: NSRect, scale: CGFloat)?
    private var screenObserver: NSObjectProtocol?
    private var region = NSRect.zero
    private var worker: ScrollStitchWorker?
    /// The stitched image and its frames, as of the last stitch shown.
    private var stitched: ScrollStitchState?
    private var thumbnail: CGImage?
    /// Identifies the session. Cancel, Done, Start and a display change replace it, so a frame still being captured or
    /// stitched, or an automatic step still waiting, is ignored when it lands.
    private var generation = UUID()
    /// A frame is being captured or stitched, or one is being taken back: true until the result is shown.
    private var busy = false
    /// The frame shown as "Stitching…" while busy.
    private var busyFrame: Int?
    /// Stitches handed to the worker whose results haven't come back, including ones that will be ignored.
    private var stitchesInFlight = 0
    private var automatic = false
    /// Automatic scrolling was paused with its button, and neither resumed nor followed by a frame added by hand.
    private var paused = false
    private var reachedEnd = false
    private var duplicates = 0
    private(set) var problem: Problem?
    private var failedFrame: CGImage?
    /// The app whose window was over the region when the last frame didn't match (see `coveringApp`).
    private var coveredBy: String?
    private var editingOverlap = false
    private var note: String?
    /// What to do with the finished capture (URL automation), as for other captures.
    private var then: AfterCapture?
    /// Done was pressed while a frame was on its way; finish once it lands.
    private var finishWhenIdle = false
    /// Quit is waiting for this capture to be finished.
    private var quitWaiters: [(Bool) -> Void] = []
    /// Identifies the pending automatic capture, so pausing and resuming never leaves two.
    private var autoStep = UUID()
    /// An automatic scroll was posted and its frame hasn't been captured yet.
    private var scrolledSinceFrame = false
    /// The person's scrolling over the region, from a global monitor (see `observeScrolling`).
    private var motion = ScrollMotion()
    private var scrollMonitor: Any?
    /// The way automatic scrolling scrolls: the capture's axis once it's known.
    private var autoAxis = ScrollAxis.vertical
    /// The way the person scrolled to the frame that couldn't be matched, for an overlap entered for it.
    private var failedScrolled: ScrollAxis?
    /// The person scrolled over the region since the last frame, so following them adds one (see `followScrolling`).
    private var personScrolled = false
    /// Identifies the frame the latest scroll asked for: a newer scroll replaces it.
    private var followStep = UUID()
    /// Scrolling by hand this far (a share of the region) adds a frame even before the page stops, so frames overlap.
    static let followDistance: CGFloat = 0.5
    /// Less than this many points on is a nudge, not a scroll to a new frame.
    static let followMinimum: CGFloat = 8
    #if DEBUG
    /// Tests show automatic scrolling without posting scroll events or capturing the screen.
    private var automaticStepsSuppressedForDiagnostics = false
    /// Tests hand in the frames that would be captured from the screen.
    var frameSourceForDiagnostics: (() -> CGImage?)?
    /// Tests hand in the windows on screen.
    var windowsForDiagnostics: (() -> [ListedWindow])?
    /// The frames came from a test, not the screen: the windows on screen have nothing to do with them.
    private var framesHandedInForDiagnostics = false
    #endif

    private let maskView = ScrollMaskView()
    /// Made for each capture and released at its end: a window that is only closed keeps its display-sized drawable
    /// (8 MB at 1080p, about 56 MB on a 5K display) for as long as it exists.
    private var mask: ScrollMaskWindow?
    private let root = ScrollHUDRootView()
    private let titleLabel = makeLabel("", size: 14, weight: .bold, color: Theme.hudText)
    private let statusChip = ScrollStatusChip()
    private let preview = ScrollPreviewView()
    /// The preview of a capture scrolling sideways, across the panel; no height otherwise.
    private let strip = ScrollPreviewView()
    private var showsStrip = false
    private lazy var stripHeightConstraint = strip.heightAnchor.constraint(equalToConstant: 0)
    private lazy var previewWidthConstraint = preview.widthAnchor.constraint(equalToConstant: Self.previewWidth)
    private var columnWidthConstraint: NSLayoutConstraint!
    private var panelStack: NSStackView!
    private var headerRow: NSView!
    private var middleRow: NSStackView!
    private let frames = ScrollFrameListView()
    private let frameScroll = NSScrollView()
    /// The list is as tall as its rows, so the warning sits right below them as in the design; it scrolls once they don't fit.
    private lazy var frameListHeight = frameScroll.heightAnchor.constraint(equalToConstant: ScrollFrameListView.rowHeight)
    private let warning = RecHUDSurface(cornerRadius: 10, fill: Theme.hudWarningTint)
    private let warningText = makeLabel("", size: 12, color: NSColor(hex: 0xFFE1BA), lines: 8)
    private let warningButtons = NSStackView()
    private let retakeButton = RecPillButton("", kind: .warningOutline, height: 26)
    private let overlapButton = RecPillButton("", kind: .warningOutline, height: 26)
    private let overlapField = NSTextField()
    private let overlapApply = RecPillButton("", kind: .warningOutline, height: 26)
    private let overlapRow = NSStackView()
    private let noteLabel = makeLabel("", size: 12, color: Theme.hudSecondaryText, lines: 4)
    private let sizeLabel = makeLabel("", size: 12, color: Theme.hudText)
    private let limitLabel = makeLabel("", size: 12, color: Theme.hudSecondaryText)
    private let progress = ProgressLine()
    private let autoButton = RecPillButton("", kind: .outline, symbol: "arrow.down", height: 32)
    private let addButton = RecPillButton("", kind: .outline, height: 32)
    private let cancelButton = RecPillButton("", kind: .plain, height: 34)
    private let finishButton = RecPillButton("", kind: .primary, height: 34)

    private init() {
        let panel = ScrollHUDPanel(size: NSSize(width: Self.panelWidth, height: 560), level: .statusBar)
        panel.allowsKey = true
        panel.animationBehavior = .none
        super.init(window: panel)
        buildPanel(panel)
        applyStaticText()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    #if DEBUG
    /// Opt-in acceptance artifacts: the exact input frames let a real-device failure be replayed offline.
    var capturedFrameForDiagnostics: ((CGImage) -> Void)?
    var imageForDiagnostics: CGImage? { stitched?.image }
    var stateForDiagnostics: (frames: Int, height: Int, busy: Bool, automatic: Bool) {
        (stitched?.frameCount ?? 0, stitched?.image.height ?? 0, busy, automatic)
    }
    func cancelForDiagnostics() { teardown() }
    /// Stitches `frame` on the stitching queue as if it had just been captured. Unless `wait` is false, returns once it's shown.
    func appendForDiagnostics(_ frame: CGImage, wait: Bool = true) {
        framesHandedInForDiagnostics = true
        stitch(.append(frame, overlap: nil, scrolled: takeScrolled()))
        if wait { waitForStitchingForDiagnostics() }
    }
    /// Scrolling over the region, as the global monitor reports it, without adding frames by itself unless `follows`.
    func scrolledForDiagnostics(dx: CGFloat, dy: CGFloat, follows: Bool = false) {
        record(dx: dx, dy: dy, phase: [], momentum: [], at: ProcessInfo.processInfo.systemUptime, follows: follows)
    }
    var noteForDiagnostics: String? { note }
    var axisForDiagnostics: (axis: ScrollAxis, settled: Bool, automatic: ScrollAxis) { (stitched?.axis ?? .vertical, stitched?.axisSettled ?? false, autoAxis) }
    var autoSymbolForDiagnostics: String? { autoButton.symbolName }
    var showsStripForDiagnostics: Bool { showsStrip }
    func applyOverlapForDiagnostics(_ text: String) {
        overlapField.stringValue = text
        applyOverlap()
        waitForStitchingForDiagnostics()
    }
    var warningForDiagnostics: String? { warning.isHidden ? nil : warningText.stringValue }
    var statusForDiagnostics: String { statusChip.text }
    /// Marks a frame as being captured, without capturing the screen.
    func beginFrameForDiagnostics() { busy = true; busyFrame = (stitched?.frameCount ?? 0) + 1; update() }
    /// Completes the frame started by `beginFrameForDiagnostics`; unless `wait` is false, returns once it's stitched and shown.
    func frameArrivedForDiagnostics(_ frame: CGImage?, wait: Bool = true) {
        framesHandedInForDiagnostics = true
        frameArrived(frame, scrolled: takeScrolled())
        if wait { waitForStitchingForDiagnostics() }
    }
    /// Runs the main run loop until every stitch handed to the queue has come back (tests stitch through the real queue).
    func waitForStitchingForDiagnostics(timeout: TimeInterval = 10) {
        let end = Date(timeIntervalSinceNow: timeout)
        while stitchesInFlight > 0, Date() < end { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    var stitchesInFlightForDiagnostics: Int { stitchesInFlight }
    var stitchedOnMainThreadForDiagnostics: Bool? { worker?.lastRanOnMainThreadForDiagnostics }
    /// Shows automatic scrolling without posting scroll events or capturing the screen.
    func showAutomaticForDiagnostics() {
        automaticStepsSuppressedForDiagnostics = true
        automatic = true; paused = false; reachedEnd = false; duplicates = 0; note = nil
        autoAxis = startingAutoAxis
        update()
    }
    /// The length limit of sessions started from now on; nil for 60,000 px.
    var maxHeightForDiagnostics: Int?
    /// Reports a display change as if the capture's display had been rescaled.
    func displayChangedForDiagnostics() { display = (.zero, 0); displayChanged() }
    var maskForDiagnostics: ScrollMaskView { maskView }
    var maskWindowForDiagnostics: NSWindow? { mask }
    var buttonTitlesForDiagnostics: [String] { [autoButton, addButton, cancelButton, finishButton].map(\.title) }
    /// Receives the finished capture instead of history, which tests must not write to.
    var onFinishForDiagnostics: ((CaptureDocument, AfterCapture?) -> Void)?
    #endif

    // MARK: Layout

    private func buildPanel(_ panel: ScrollHUDPanel) {
        panel.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        panel.contentView = root
        let header = NSStackView.horizontal([titleLabel, Spacer(), statusChip], spacing: 8)

        preview.translatesAutoresizingMaskIntoConstraints = false
        previewWidthConstraint.isActive = true
        strip.translatesAutoresizingMaskIntoConstraints = false
        stripHeightConstraint.isActive = true
        for view in [preview, strip] {
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.image)
        }

        warning.border = nil
        warningText.preferredMaxLayoutWidth = warningContentWidth
        warningText.setAccessibilityRole(.staticText)
        overlapField.font = Theme.mono(12)
        overlapField.focusRingType = .none
        overlapField.isBordered = true
        overlapField.bezelStyle = .roundedBezel
        overlapField.target = self; overlapField.action = #selector(applyOverlap)
        overlapField.size(width: 96)
        overlapApply.pill = false
        overlapApply.target = self; overlapApply.action = #selector(applyOverlap)
        overlapRow.orientation = .horizontal; overlapRow.spacing = 6
        overlapRow.setViews([overlapField, overlapApply], in: .leading)
        for button in [retakeButton, overlapButton] { button.pill = false }
        retakeButton.target = self; retakeButton.action = #selector(retake)
        overlapButton.target = self; overlapButton.action = #selector(showOverlapField)
        // Side by side when they fit, else one below the other (the design's buttons wrap).
        warningButtons.spacing = 6
        for button in [retakeButton, overlapButton] { warningButtons.addArrangedSubview(button) }
        let warningStack = NSStackView.vertical([warningText, warningButtons, overlapRow], spacing: 8)
        warning.addSubview(warningStack)
        warningStack.pinEdges(to: warning, insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
        warning.setAccessibilityElement(true)
        warning.setAccessibilityRole(.group)

        frameScroll.drawsBackground = false
        frameScroll.hasVerticalScroller = true
        frameScroll.autohidesScrollers = true
        frameScroll.documentView = frames
        frameScroll.translatesAutoresizingMaskIntoConstraints = false
        frames.frame = NSRect(x: 0, y: 0, width: Self.columnWidth, height: ScrollFrameListView.rowHeight)
        let right = NSStackView.vertical([frameScroll, warning, Spacer()], spacing: 10, alignment: .leading)
        // Fixed, or the column takes whatever width it had when the warning is hidden (the stack leaves it free).
        columnWidthConstraint = right.widthAnchor.constraint(equalToConstant: Self.columnWidth)
        columnWidthConstraint.isActive = true
        frameScroll.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
        warning.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true
        // Below the warning's compression resistance: with many frames the list shrinks and scrolls, the warning doesn't.
        frameListHeight.priority = NSLayoutConstraint.Priority(500)
        frameListHeight.isActive = true
        frameScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        frameScroll.setContentCompressionResistancePriority(.init(1), for: .vertical)
        let middle = NSStackView.horizontal([preview, right], spacing: Self.columnGap, alignment: .top)
        preview.heightAnchor.constraint(equalTo: middle.heightAnchor).isActive = true
        right.heightAnchor.constraint(equalTo: middle.heightAnchor).isActive = true

        sizeLabel.font = Theme.mono(12)
        let sizeRow = NSStackView.horizontal([sizeLabel, Spacer(), limitLabel], spacing: 8)
        progress.size(height: 6)
        let sizeBlock = NSStackView.vertical([noteLabel, sizeRow, progress], spacing: 6)
        noteLabel.preferredMaxLayoutWidth = Self.panelWidth - 2 * Self.inset
        for view in [sizeRow, progress] { view.widthAnchor.constraint(equalTo: sizeBlock.widthAnchor).isActive = true }

        for (button, id, action) in [(autoButton, "scroll.auto", #selector(toggleAuto)), (addButton, "scroll.add", #selector(addFrame)),
                                     (cancelButton, "scroll.cancel", #selector(cancel)), (finishButton, "scroll.finish", #selector(finish))] {
            button.pill = false
            button.target = self; button.action = action
            RecUI.identify(button, id)
        }
        RecUI.identify(retakeButton, "scroll.retake")
        RecUI.identify(overlapButton, "scroll.overlap")
        RecUI.identify(overlapField, "scroll.overlap.field")
        RecUI.identify(overlapApply, "scroll.overlap.apply")
        let grid = NSGridView(views: [[autoButton, addButton], [cancelButton, finishButton]])
        grid.rowSpacing = 8; grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .fill; grid.column(at: 1).xPlacement = .fill
        for button in [autoButton, addButton, cancelButton, finishButton] {
            button.widthAnchor.constraint(equalToConstant: Self.buttonWidth).isActive = true
        }

        let stack = NSStackView.vertical([header, strip, middle, sizeBlock, grid], spacing: 14, alignment: .leading)
        for view in [header, strip, middle, sizeBlock] { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        // The strip has no height until a capture scrolls sideways; without it, the layout is as before.
        stack.setCustomSpacing(0, after: header)
        middle.setContentHuggingPriority(.init(1), for: .vertical)
        panelStack = stack; headerRow = header; middleRow = middle
        root.addSubview(stack)
        stack.pinEdges(to: root, insets: NSEdgeInsets(top: Self.inset, left: Self.inset, bottom: Self.inset, right: Self.inset))
    }

    /// Text that doesn't change during a session, set again at each start so it's in the current interface language.
    private func applyStaticText() {
        titleLabel.stringValue = L("Scrolling Capture")
        overlapButton.title = L("Enter Overlap…")
        overlapApply.title = L("Apply")
        limitLabel.stringValue = L("Limit 60,000 px")
        cancelButton.title = L("Cancel")
        finishButton.title = L("Done · Enter")
        warning.setAccessibilityLabel(L("Warning"))
        frames.setAccessibilityLabel(L("Frames"))
    }

    // MARK: Session

    /// `axis` nil finds which way the page scrolls from the first frame matched: the way the person scrolls to it,
    /// else down, else sideways.
    func start(screen: NSScreen, region: NSRect, first: CGImage, then: AfterCapture? = nil, axis: ScrollAxis? = nil) {
        teardown()
        self.screen = screen; self.region = region; self.then = then
        #if DEBUG
        framesHandedInForDiagnostics = false
        #endif
        display = (screen.frame, screen.backingScaleFactor)
        var maxLength = 60_000
        #if DEBUG
        if let limit = maxHeightForDiagnostics { maxLength = limit }
        #endif
        let worker = ScrollStitchWorker(first: first, maxLength: maxLength, axis: axis)
        self.worker = worker
        stitched = worker.initial.state; thumbnail = worker.initial.thumbnail
        duplicates = 0; problem = nil; failedFrame = nil; reachedEnd = false; note = nil; editingOverlap = false
        autoAxis = worker.initial.state.axis
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in self?.displayChanged() }
        observeScrolling()
        applyStaticText()
        let mask = self.mask ?? ScrollMaskWindow(maskView: maskView)
        self.mask = mask
        mask.show(on: screen, region: region, framePixels: NSSize(width: first.width, height: first.height))
        positionPanel()
        update()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(root)
        // Grows in beside the region with a short spring, like the recording bar. Reduce Motion: a fade.
        RecordingMotion.appear(root, scale: 0.97, duration: 0.32)
    }

    /// Watches the person scroll over the region, for which way a capture scrolls and when the page has stopped.
    /// Scroll events need no permission to watch; only those going to other apps arrive, never the HUD's own.
    private func observeScrolling() {
        #if DEBUG
        // Checks on the shared mini don't listen to its input, as they register no hot keys with the system.
        guard RecordingHotKeys.registersWithSystem else { return }
        #endif
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let screen = self.screen,
                  self.region.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY).contains(NSEvent.mouseLocation) else { return }
            // A mouse wheel counts lines, a trackpad points: about ten points a line.
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
            self.record(dx: event.scrollingDeltaX * scale, dy: event.scrollingDeltaY * scale, phase: event.phase,
                        momentum: event.momentumPhase, at: event.timestamp)
        }
    }

    private func record(dx: CGFloat, dy: CGFloat, phase: NSEvent.Phase, momentum: NSEvent.Phase, at time: TimeInterval, follows: Bool = true) {
        let shown = hintAxis
        motion.record(dx: dx, dy: dy, phase: phase, momentum: momentum, at: time)
        // The hint follows the way the person scrolls until the capture's axis is known.
        if hintAxis != shown { update() }
        if follows { personScrolled = true; followScrolling() }
    }

    /// The way the frame being captured was scrolled to (by automatic scrolling, else by the person), starting the
    /// count for the next one.
    private func takeScrolled() -> ScrollAxis? {
        defer { motion.startFrame(); personScrolled = false }
        return automatic ? autoAxis : motion.axis
    }

    /// Scrolling by hand adds frames by itself, as in automatic scrolling: one once the page has stopped, or straight
    /// away once it has moved `followDistance` of the region, so frames still overlap. Space and Add Frame still add one.
    private func followScrolling() {
        guard canFollow else { return }
        let id = generation, step = UUID()
        followStep = step
        let extent = knownAxis == .horizontal ? region.width : region.height
        if motion.progress(along: knownAxis) >= extent * Self.followDistance { captureNextFrame(giveUpWaitingAfter: 0); return }
        let wait = max(motion.settleDelay(at: ProcessInfo.processInfo.systemUptime), ScrollMotion.quiet)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.generation == id, self.followStep == step, self.canFollow else { return }
            self.addFrame()
        }
    }

    /// A frame may be added for the person's scrolling: they scrolled on (not back) since the last one, and nothing else
    /// is going on.
    private var canFollow: Bool {
        personScrolled && motion.progress(along: knownAxis) >= Self.followMinimum
            && !automatic && !busy && !finishWhenIdle && !editingOverlap && problem == nil && stitched != nil
    }

    /// The capture's axis once it's known, else the way the person is scrolling, else sideways if the frame taken back
    /// was; nil when none of these is.
    private var knownAxis: ScrollAxis? {
        guard let stitched else { return nil }
        if stitched.axisSettled { return stitched.axis }
        return motion.axis ?? (stitched.axis == .horizontal ? .horizontal : nil)
    }

    /// The axis the mask's hint and the HUD speak of; nil speaks of scrolling down.
    private var hintAxis: ScrollAxis? { automatic ? autoAxis : knownAxis }

    /// Automatic scrolling goes the capture's way once it's known, else the way the person scrolled, else down.
    private var startingAutoAxis: ScrollAxis {
        guard let stitched else { return .vertical }
        return stitched.axisSettled ? stitched.axis : motion.axis ?? autoAxis
    }

    private func positionPanel() {
        guard let screen, let panel = window else { return }
        let visible = screen.visibleFrame
        let height = min(620, max(420, visible.height - 40))
        let width = Self.panelWidth
        let global = region.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        var x = global.maxX + 24
        if x + width > visible.maxX - 12 { x = global.minX - 24 - width }
        if x < visible.minX + 12 { x = visible.maxX - width - 12 }
        let y = min(max(visible.minY + 12, global.maxY - height), visible.maxY - height - 12)
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 49: automatic ? toggleAuto() : addFrame(); return true
        case 36, 76: finish(); return true
        case 53: cancel(); return true
        default: return false
        }
    }

    /// The display moved, changed resolution or went away, so the region no longer shows the page. A frame on its way
    /// is dropped (its capture or stitch is ignored when it lands); what's stitched so far can still be kept with Done.
    private func displayChanged() {
        guard let display, stitched != nil, problem != .sizeChanged,
              !NSScreen.screens.contains(where: { $0.frame == display.frame && $0.backingScaleFactor == display.scale }) else { return }
        generation = UUID()
        busy = false; busyFrame = nil
        fail(.sizeChanged)
        if finishWhenIdle { finish() }
    }

    // MARK: Automatic scrolling

    @objc private func toggleAuto() {
        if automatic { automatic = false; paused = true; autoStep = UUID(); update(); return }
        guard worker != nil, !finishWhenIdle, problem != .limit, problem != .sizeChanged else { return }
        guard Self.canPostEvents() else { Self.showEventControlNeeded(); return }
        automatic = true; paused = false; duplicates = 0; reachedEnd = false; note = nil
        autoAxis = startingAutoAxis
        endOverlapEditing()
        switch problem {
        case .noMatch?, .captureFailed?:
            // Capture the current view again before scrolling any further.
            problem = nil; failedFrame = nil; scrolledSinceFrame = true
        case .lowOverlap?: problem = nil
        default: break
        }
        update()
        automaticStep()
    }

    /// Whether NeatShot may post the scroll events of automatic scrolling; replaced in checks.
    static var canPostEvents: () -> Bool = { Permissions.eventControl }

    /// Why automatic scrolling needs the switch, before anything is asked; Scroll Manually is Not Now.
    private static func showEventControlNeeded() {
        PermissionPrompt.explain(.eventControl, title: L("Automatic scrolling needs %@", Permissions.eventControlName),
            message: L("Turn on NeatShot in System Settings › Privacy & Security › %@. This is separate from Screen Recording; manual scrolling works without it.", Permissions.eventControlName),
            notNow: L("Scroll Manually"), key: "permission.events")
    }

    private func automaticStep() {
        guard automatic, !busy, problem == nil, let screen else { return }
        #if DEBUG
        if automaticStepsSuppressedForDiagnostics { return }
        #endif
        // Access taken away while scrolling: the events would be dropped and the page seem to end. Pause and say why.
        if !scrolledSinceFrame, !Self.canPostEvents() {
            automatic = false; paused = true; autoStep = UUID()
            update()
            Self.showEventControlNeeded()
            return
        }
        // After a quick pause and resume, the earlier scroll still waits for its frame.
        if !scrolledSinceFrame {
            let target = ScreenGeometry.flipped(CGPoint(x: screen.frame.minX + region.midX, y: screen.frame.minY + region.midY),
                                                primaryHeight: ScreenGeometry.primaryHeight)
            // Half a viewport down, or sideways to the right.
            let event = autoAxis == .horizontal
                ? CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -Int32(region.width * 0.5), wheel3: 0)
                : CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -Int32(region.height * 0.5), wheel2: 0, wheel3: 0)
            if let event {
                event.location = target; event.post(tap: .cghidEventTap)
                scrolledSinceFrame = true
            }
        }
        let id = generation, step = UUID()
        autoStep = step
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            guard let self, self.generation == id, self.autoStep == step, self.automatic else { return }
            self.addFrame()
        }
    }

    // MARK: Frames

    @objc private func addFrame() { captureNextFrame(giveUpWaitingAfter: 1.5) }

    /// Captures the next frame once the page stops, or after `wait` seconds if it keeps scrolling.
    private func captureNextFrame(giveUpWaitingAfter wait: TimeInterval) {
        guard !busy, screen != nil, let stitched, !finishWhenIdle, problem != .limit, problem != .sizeChanged else { return }
        busy = true; busyFrame = stitched.frameCount + 1
        note = nil; scrolledSinceFrame = false
        if !automatic { paused = false }
        endOverlapEditing()
        if case .noMatch = problem { problem = nil; failedFrame = nil }
        if case .captureFailed = problem { problem = nil }
        update()
        captureFrame(id: generation, giveUpWaiting: ProcessInfo.processInfo.systemUptime + wait)
    }

    /// Captures the region once the page has stopped scrolling (see `ScrollMotion`), or at `giveUpWaiting` if the
    /// person keeps scrolling.
    private func captureFrame(id: UUID, giveUpWaiting: TimeInterval) {
        guard generation == id, let screen else { return }
        let now = ProcessInfo.processInfo.systemUptime, wait = motion.settleDelay(at: now)
        if wait > 0, now < giveUpWaiting {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.captureFrame(id: id, giveUpWaiting: giveUpWaiting) }
            return
        }
        let scrolled = takeScrolled(), region = region, displaySize = screen.frame.size
        #if DEBUG
        if let source = frameSourceForDiagnostics {
            framesHandedInForDiagnostics = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == id else { return }
                self.frameArrived(source(), scrolled: scrolled)
            }
            return
        }
        #endif
        // The pointer sits over the page to scroll it; it must not be stitched into every frame. The mask's hints and
        // bands lie inside the region: a capture that can't leave them out is a failed frame.
        ScreenCaptureManager.shared.captureScreen(screen, showsCursor: false, allowsUnfilteredFallback: false) { [weak self] _, cg in
            guard let self, self.generation == id else { return }
            // Cropped like the overlay crops the first frame, so every frame has its size.
            self.frameArrived(cg.flatMap { ScreenGeometry.crop($0, to: region, displaySize: displaySize) }, scrolled: scrolled)
        }
    }

    /// The capture started by `addFrame` finished; nil when it failed. `scrolled`: the way the page was scrolled to it.
    private func frameArrived(_ frame: CGImage?, scrolled: ScrollAxis?) {
        guard let frame else {
            busy = false; busyFrame = nil
            fail(.captureFailed)
            if finishWhenIdle { finish() }
            return
        }
        #if DEBUG
        capturedFrameForDiagnostics?(frame)
        #endif
        stitch(.append(frame, overlap: nil, scrolled: scrolled))
    }

    /// Hands `operation` to the stitching queue. The HUD stays busy until its result is shown; a result from before
    /// Cancel, Done, a new session or a display change is ignored.
    private func stitch(_ operation: ScrollStitchWorker.Operation) {
        guard let worker, let stitched else { return }
        busy = true
        switch operation {
        case .append: busyFrame = stitched.frameCount + 1
        case .restitchLast: busyFrame = stitched.frameCount
        case .removeLast: busyFrame = nil
        }
        stitchesInFlight += 1
        update()
        let id = generation
        worker.perform(operation) { [weak self] result in
            guard let self else { return }
            self.stitchesInFlight -= 1
            guard self.generation == id else { return }
            self.integrate(result, of: operation)
        }
    }

    /// Shows a stitch's result and decides what comes next.
    private func integrate(_ result: ScrollStitchWorker.Result, of operation: ScrollStitchWorker.Operation) {
        busy = false; busyFrame = nil
        stitched = result.state
        thumbnail = result.thumbnail
        switch result.outcome {
        case .appended:
            duplicates = 0; failedFrame = nil; note = nil; reachedEnd = false
            if result.state.axisSettled { autoAxis = result.state.axis }
            if problem != .limit { problem = nil }
            if let last = result.state.lastOverlap, last < 1.0 / 3.0, !operation.isManual {
                problem = .lowOverlap(frame: result.state.frameCount, percent: Int((last * 100).rounded()))
                automatic = false
            }
        case .duplicate:
            duplicates += 1
            // A page that didn't move down may scroll sideways: before the axis is known, automatic scrolling tries
            // that next, and only a page that doesn't move either way has reached its end.
            if automatic, !result.state.axisSettled, autoAxis == .vertical { autoAxis = .horizontal }
            if automatic && duplicates >= 2 { automatic = false; reachedEnd = true; note = L("Reached the end of the page. Press Done to finish.") }
            else if !automatic {
                // The capture's way, or before that's known, the way the person scrolled to this frame.
                var scrolled: ScrollAxis? = result.state.axisSettled ? result.state.axis : nil
                if scrolled == nil, case .append(_, _, let way) = operation { scrolled = way }
                note = scrolled == .horizontal ? L("Nothing new to add. Scroll right, then add the frame.")
                    : L("Nothing new to add. Scroll down, then add the frame.")
            }
        case .removed:
            note = result.state.axis == .horizontal ? L("Scroll back left a little so frames overlap by at least a third, then add the frame again.")
                : L("Scroll back up a little so frames overlap by at least a third, then add the frame again.")
        case .notRemoved:
            note = L("This frame can't be redone. Add the next frame instead.")
        case .failed(let error, let frame):
            if case .restitchLast = operation {
                // The old seam is still intact. Keep its correction controls available rather than
                // treating the failed replacement as a missing/new frame or a terminal size limit.
                failedFrame = nil
                note = error.localizedDescription
                fail(.lowOverlap(frame: result.state.frameCount, percent: Int(((result.state.lastOverlap ?? 0) * 100).rounded())))
                if finishWhenIdle { finish() }
                return
            }
            switch error as? StitchError {
            case .noOverlap?:
                failedFrame = frame
                if case .append(_, _, let scrolled) = operation { failedScrolled = scrolled }
                coveredBy = coveringAppNow()
                fail(.noMatch(frame: result.state.frameCount + 1))
            case .limitReached?: fail(.limit)
            case .sizeMismatch?: fail(.sizeChanged)
            case nil: fail(.captureFailed)
            }
            if finishWhenIdle { finish() }
            return
        }
        update()
        if finishWhenIdle { finish(); return }
        if automatic && problem == nil { DispatchQueue.main.async { [weak self] in self?.automaticStep() } }
        // The person kept scrolling while this frame was stitched: the next one follows.
        else if !automatic { DispatchQueue.main.async { [weak self] in self?.followScrolling() } }
    }

    private func fail(_ problem: Problem) {
        self.problem = problem
        automatic = false
        endOverlapEditing()
        update()
        NSAccessibility.post(element: warning, notification: .announcementRequested,
                             userInfo: [.announcement: warningText.stringValue, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Low overlap: drop the frame so it can be captured again. No match: capture again.
    @objc private func retake() {
        guard !busy else { return }
        switch problem {
        case .lowOverlap?:
            problem = nil
            endOverlapEditing()
            guard stitched?.canRemoveLast == true else {
                note = L("This frame can't be redone. Add the next frame instead.")
                update(); return
            }
            stitch(.removeLast)
        case .noMatch?, .captureFailed?:
            addFrame()
        default: break
        }
    }

    /// Hides the overlap field and gives the keyboard back to the HUD, so Space and Return work again.
    private func endOverlapEditing() {
        guard editingOverlap else { return }
        editingOverlap = false
        window?.makeFirstResponder(root)
    }

    @objc private func showOverlapField() {
        guard !busy else { return }
        editingOverlap = true
        overlapField.stringValue = ""
        update()
        window?.makeFirstResponder(overlapField)
    }

    /// Stitches the problem frame again with the overlap the user entered.
    @objc private func applyOverlap() {
        guard let stitched, !busy else { return }
        let length = stitched.frameLength(along: overlapAxis)
        guard let value = Int(overlapField.stringValue.trimmingCharacters(in: .whitespaces)), (1..<length).contains(value) else {
            note = L("Enter a whole number of pixels between 1 and %d.", length - 1)
            update(); return
        }
        let operation: ScrollStitchWorker.Operation
        switch problem {
        case .noMatch?:
            guard let failedFrame else { return }
            operation = .append(failedFrame, overlap: value, scrolled: overlapAxis)
        case .lowOverlap?:
            guard stitched.canRemoveLast else { note = L("This frame can't be redone. Add the next frame instead."); update(); return }
            operation = .restitchLast(overlap: value)
        default: return
        }
        problem = nil; editingOverlap = false; note = nil
        window?.makeFirstResponder(root)
        stitch(operation)
    }

    /// The way an entered overlap is measured: the capture's axis, or before that's known, the way the person
    /// scrolled to the frame that couldn't be matched.
    private var overlapAxis: ScrollAxis {
        guard let stitched else { return .vertical }
        return stitched.axisSettled ? stitched.axis : failedScrolled ?? stitched.axis
    }

    /// A scrolling capture is in progress.
    var isActive: Bool { stitched != nil && screen != nil }

    /// Scrolling by itself, or finishing once the frame being stitched lands. For the command layer (MCPToolbox).
    var isScrollingAutomatically: Bool { automatic || finishWhenIdle }

    /// Starts scrolling by itself, as the Auto button does.
    func startAutomaticScrolling() { if !automatic { toggleAuto() } }

    /// Finishes as the Done button does.
    func finishNow() { finish() }

    /// Shows the running capture's panel again, for a capture asked for while it runs.
    func bringForward() {
        guard isActive else { return }
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(root)
    }

    /// Quit keeps what's stitched so far, as Done would, and answers once its document is queued for saving.
    func prepareForQuit(_ completion: @escaping (Bool) -> Void) {
        guard isActive else { completion(true); return }
        quitWaiters.append(completion)
        finish()
    }

    @objc private func finish() {
        guard let stitched, screen != nil else { return }
        // A frame is still on its way: keep it, then finish.
        if busy { finishWhenIdle = true; automatic = false; autoStep = UUID(); update(); return }
        finishWhenIdle = false
        let image = stitched.image, frames = stitched.frameCount, then = self.then
        let waiters = quitWaiters; quitWaiters = []
        defer { waiters.forEach { $0(true) } }
        let size = stitched.axis == .horizontal
            ? NSSize(width: CGFloat(image.width) * region.height / CGFloat(image.height), height: region.height)
            : NSSize(width: region.width, height: CGFloat(image.height) * region.width / CGFloat(image.width))
        #if DEBUG
        let diagnostics = onFinishForDiagnostics
        #endif
        teardown()
        // The stitched image can reach 100 megapixels: it's PNG-encoded off the main thread once the HUD is gone.
        CaptureDocument.make(image: image, logicalSize: size, title: L("Scrolling Capture"), kind: .scrolling) { result in
            switch result {
            case .success(var document):
                document.frameCount = frames
                #if DEBUG
                if let diagnostics { diagnostics(document, then); return }
                #endif
                CaptureActions.deliver(document, then: then)
            case .failure(let error):
                CaptureUI.show(error)
            }
        }
    }

    /// Asks before discarding more than one frame.
    @objc private func cancel() {
        if let frames = stitched?.frameCount, frames > 1 {
            let wasAutomatic = automatic, wasFinishing = finishWhenIdle
            automatic = false; finishWhenIdle = false; autoStep = UUID()
            // Keep the HUD from covering the alert.
            window?.level = .floating
            defer { window?.level = .statusBar }
            guard CaptureUI.confirm(L("Discard this scrolling capture?"), message: L("The %d frames captured so far will be discarded.", frames),
                                    confirmTitle: L("Discard")) else {
                if wasFinishing { finish() } else if wasAutomatic { toggleAuto() }
                window?.makeKeyAndOrderFront(nil)
                return
            }
        }
        teardown()
    }

    private func teardown() {
        generation = UUID(); busy = false; busyFrame = nil; automatic = false; paused = false
        worker = nil; stitched = nil; thumbnail = nil; screen = nil; display = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil; motion = ScrollMotion(); autoAxis = .vertical; failedScrolled = nil
        problem = nil; failedFrame = nil; editingOverlap = false; note = nil; reachedEnd = false; duplicates = 0
        finishWhenIdle = false; scrolledSinceFrame = false; autoStep = UUID(); then = nil
        let waiters = quitWaiters; quitWaiters = []
        waiters.forEach { $0(true) }
        #if DEBUG
        automaticStepsSuppressedForDiagnostics = false
        #endif
        preview.clear(); strip.clear()
        layOut(sideways: false)
        window?.orderOut(nil)
        mask?.orderOut(nil)
        mask?.close()
        mask = nil
        if case .scrolling = ActivityMonitor.shared.current { ActivityMonitor.shared.current = .idle }
    }

    // MARK: State → UI

    /// Whether `button` shows its title with at least 8 pt on each side.
    private static func fits(_ button: RecPillButton) -> Bool { button.intrinsicContentSize.width <= buttonWidth + 12 }

    /// Sideways, the preview is a strip across the panel above the frames, which then take its whole width.
    private func layOut(sideways: Bool) {
        guard sideways != showsStrip else { return }
        showsStrip = sideways
        stripHeightConstraint.constant = sideways ? Self.stripHeight : 0
        panelStack.setCustomSpacing(sideways ? panelStack.spacing : 0, after: headerRow)
        previewWidthConstraint.constant = sideways ? 0 : Self.previewWidth
        middleRow.spacing = sideways ? 0 : Self.columnGap
        columnWidthConstraint.constant = sideways ? Self.panelWidth - 2 * Self.inset : Self.columnWidth
        warningText.preferredMaxLayoutWidth = warningContentWidth
        preview.setAccessibilityElement(!sideways)
        strip.setAccessibilityElement(sideways)
    }

    private func update() {
        guard let stitched else { return }
        ActivityMonitor.shared.current = .scrolling(frames: stitched.frameCount)
        // The axis only turns sideways once a frame is matched that way; after taking that frame back it stays so.
        let sideways = stitched.axis == .horizontal
        layOut(sideways: sideways)
        let warningProblem: Bool = { if case .lowOverlap = problem { return true }; if case .noMatch = problem { return true }; return false }()
        // While scrolling automatically the status stays put; the frame list shows each frame being stitched.
        if problem != nil { statusChip.set(L("Needs attention"), .warning) }
        else if automatic { statusChip.set(L("Auto-scrolling"), .active) }
        else if busy { statusChip.set(L("Stitching…"), .active) }
        else if reachedEnd { statusChip.set(L("Reached the end"), .neutral) }
        else if paused { statusChip.set(L("Paused"), .neutral) }
        else { statusChip.set(L("Manual"), .neutral) }

        var rows: [ScrollFrameListView.Row] = [ScrollFrameListView.Row(title: L("Frame %d", 1), detail: L("Start"), style: .normal)]
        for (index, overlap) in stitched.overlaps.enumerated() where index + 2 < (busy ? busyFrame ?? .max : .max) {
            let low = overlap < 1.0 / 3.0
            rows.append(.init(title: L("Frame %d", index + 2), detail: L("Overlap %d%%", Int((overlap * 100).rounded())),
                              style: low ? .warning : .normal, mono: true))
        }
        if busy, let busyFrame { rows.append(.init(title: L("Frame %d", busyFrame), detail: L("Stitching…"), style: .active)) }
        if case .noMatch(let frame)? = problem { rows.append(.init(title: L("Frame %d", frame), detail: L("No match"), style: .warning)) }

        var lowFrame: Int?
        if case .lowOverlap(let frame, _)? = problem { lowFrame = frame }
        let shownPreview = sideways ? strip : preview
        shownPreview.update(thumbnail: thumbnail, imageHeight: sideways ? stitched.image.width : stitched.image.height, bottoms: stitched.frameBottoms,
                            warningFrame: lowFrame, busy: busy, axis: sideways ? .horizontal : .vertical)
        shownPreview.setAccessibilityLabel(L("Live preview: %d frames stitched", stitched.frameCount))

        switch problem {
        case .noMatch(let frame)?:
            warningText.stringValue = coveredBy.map { L("A window from %@ is over the capture area. Move it, then Try Again.", $0) }
                ?? L("Frame %d couldn't be matched reliably. Scroll less between frames, or enter the overlap.", frame)
            retakeButton.title = L("Try Again")
        case .lowOverlap(let frame, _)?:
            warningText.stringValue = L("Frame %d overlaps less than a third and may be misaligned. Scroll more slowly, or enter the overlap.", frame)
            retakeButton.title = L("Retake This Frame")
        case .limit?:
            warningText.stringValue = sideways ? L("The capture reached the 60,000 px width or 100-megapixel limit. Finish to keep it.")
                : StitchError.limitReached.localizedDescription
        case .sizeChanged?: warningText.stringValue = StitchError.sizeMismatch.localizedDescription
        case .captureFailed?:
            warningText.stringValue = L("The screen couldn't be captured. Check Screen Recording permission, then try again.")
            retakeButton.title = L("Try Again")
        case nil: break
        }
        let warningWasHidden = warning.isHidden
        warning.isHidden = problem == nil
        if warningWasHidden && !warning.isHidden && warning.window != nil { RecordingMotion.appear(warning, rise: 4, duration: 0.24) }
        retakeButton.isHidden = !(warningProblem || problem == .captureFailed)
        overlapButton.isHidden = !warningProblem || editingOverlap
        let shown = [retakeButton, overlapButton].filter { !$0.isHidden }
        warningButtons.isHidden = shown.isEmpty
        let wraps = shown.map(\.intrinsicContentSize.width).reduce(0, +) + warningButtons.spacing * CGFloat(max(0, shown.count - 1)) > warningContentWidth
        warningButtons.orientation = wraps ? .vertical : .horizontal
        warningButtons.alignment = wraps ? .leading : .centerY
        overlapRow.isHidden = !editingOverlap
        for button in [retakeButton, overlapButton, overlapApply] { button.isEnabled = !busy }
        overlapField.placeholderString = L("1–%d px", stitched.frameLength(along: overlapAxis) - 1)

        noteLabel.stringValue = note ?? ""
        noteLabel.isHidden = note == nil
        sizeLabel.stringValue = Format.pixels(stitched.image.width, stitched.image.height) + " px"
        progress.fraction = CGFloat(stitched.usage)
        progress.barColor = stitched.usage > 0.9 ? Theme.hudWarningText : Theme.hudBrand
        progress.setAccessibilityElement(true)
        progress.setAccessibilityRole(.progressIndicator)
        progress.setAccessibilityValue(L("%d%% of the size limit", Int((stitched.usage * 100).rounded())))

        // Shorter titles where a language's full one doesn't fit the design's 150 pt buttons.
        autoButton.title = automatic ? L("Pause Auto-Scroll") : L("Auto-Scroll")
        if automatic && !Self.fits(autoButton) { autoButton.title = L("Pause") }
        autoButton.symbolName = automatic ? "pause.fill" : (knownAxis == .horizontal ? "arrow.right" : "arrow.down")
        autoButton.isEnabled = problem != .limit && problem != .sizeChanged && !finishWhenIdle
        addButton.title = L("Add Frame · Space")
        if !Self.fits(addButton) { addButton.title = L("Add Frame") }
        addButton.isEnabled = !busy && !automatic && problem != .limit && problem != .sizeChanged && !finishWhenIdle
        // Done stays available while a frame is stitched (it finishes right after), so it doesn't flicker while auto-scrolling.
        finishButton.isEnabled = !finishWhenIdle

        let hint: ScrollMaskView.Hint? = automatic ? .scrolling : (problem == nil && !reachedEnd ? .addFrame : nil)
        // Pixels per point, across the axis, which every frame shares.
        let pixelScale = sideways ? CGFloat(stitched.image.height) / max(1, region.height) : CGFloat(stitched.image.width) / max(1, region.width)
        maskView.update(hint: hint, problem: problem != nil, header: stitched.frameCount > 1 ? stitched.header : 0,
                        footer: stitched.frameCount > 1 ? stitched.footer : 0, pixelScale: pixelScale, axis: hintAxis ?? .vertical)
        // The list's scroll view gets its height first, so the rows are sized to it (a scroller shown in between would narrow them).
        frameListHeight.constant = ScrollFrameListView.contentHeight(rows: rows.count)
        root.layoutSubtreeIfNeeded()
        frames.rows = rows
        frames.scrollToEnd()
    }
}

// MARK: - Views

/// Routes Space, Return and Escape to the controller unless a text field is being edited.
final class ScrollHUDPanel: HUDPanel {
    var onKey: ((NSEvent) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !(firstResponder is NSTextView), onKey?(event) == true { return }
        super.sendEvent(event)
    }
}

/// The HUD panel background.
final class ScrollHUDRootView: RecHUDSurface {
    init() {
        super.init(cornerRadius: 16)
        adoptRecordingBarLook(fill: RecSurfaceStyle.popoverFill)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var acceptsFirstResponder: Bool { true }
}

/// The HUD's status: a dot and a label, blue while scrolling or stitching and orange when something needs attention.
final class ScrollStatusChip: NSView {
    enum Kind { case neutral, active, warning }
    private(set) var text = ""
    private(set) var kind = Kind.neutral

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        // Its own layer, so a new status cross-fades in place.
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(_ text: String, _ kind: Kind) {
        guard text != self.text || kind != self.kind else { return }
        let resized = text != self.text
        self.text = text; self.kind = kind
        setAccessibilityLabel(text)
        if resized { invalidateIntrinsicContentSize() }
        RecordingMotion.crossFade(self, duration: 0.16)
        needsDisplay = true
    }

    private var color: NSColor {
        switch kind {
        case .neutral: return Theme.hudSecondaryText
        case .active: return Theme.hudBrand
        case .warning: return Theme.hudWarningText
        }
    }
    private var attributes: [NSAttributedString.Key: Any] { [.font: Theme.font(12, .semibold), .foregroundColor: color] }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil((text as NSString).size(withAttributes: attributes).width) + 29, height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        (kind == .warning ? Theme.hudWarningTint : Theme.hudHover).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        let dot = NSRect(x: 8, y: bounds.midY - 3.5, width: 7, height: 7)
        if kind == .active {
            color.withAlphaComponent(0.3).setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -3, dy: -3)).fill()
        }
        color.setFill()
        NSBezierPath(ovalIn: dot).fill()
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: dot.maxX + 6, y: bounds.midY - size.height / 2), withAttributes: attributes)
    }
}

/// Dims everything around the capture region; never receives the mouse so scrolling reaches the page.
final class ScrollMaskWindow: NSWindow {
    let maskView: ScrollMaskView

    init(maskView: ScrollMaskView) {
        self.maskView = maskView
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        ignoresMouseEvents = true
        level = .floating
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        contentView = maskView
    }

    func show(on screen: NSScreen, region: NSRect, framePixels: NSSize) {
        setFrame(screen.frame, display: false)
        maskView.region = region
        maskView.framePixels = framePixels
        orderFrontRegardless()
    }

}

final class ScrollMaskView: NSView {
    /// What the capsule at the bottom of the region says.
    enum Hint { case scrolling, addFrame }
    var region = NSRect.zero { didSet { if region != oldValue { needsDisplay = true } } }
    var framePixels = NSSize.zero { didSet { if framePixels != oldValue { needsDisplay = true } } }
    var hint: Hint?
    var problem = false
    /// The fixed bands at the start and end of the axis, in points: a header and footer, or sideways a sticky first
    /// column and a fixed right edge.
    var headerHeight: CGFloat = 0
    var footerHeight: CGFloat = 0
    /// Which way the page scrolls, for the hint and the bands.
    var axis = ScrollAxis.vertical

    /// Redraws (the whole display) only when something shown changed: the HUD updates on every stitched frame.
    func update(hint: Hint?, problem: Bool, header: Int, footer: Int, pixelScale: CGFloat, axis: ScrollAxis = .vertical) {
        let headerHeight = CGFloat(header) / max(1, pixelScale), footerHeight = CGFloat(footer) / max(1, pixelScale)
        guard hint != self.hint || problem != self.problem || headerHeight != self.headerHeight || footerHeight != self.footerHeight
                || axis != self.axis else { return }
        let hintChanged = hint != self.hint || axis != self.axis
        self.hint = hint
        self.problem = problem
        self.headerHeight = headerHeight
        self.footerHeight = footerHeight
        self.axis = axis
        #if DEBUG
        redrawsForTesting += 1
        #endif
        if hintChanged, window != nil, layer != nil { RecordingMotion.crossFade(self, duration: 0.18) }
        needsDisplay = true
    }
    #if DEBUG
    private(set) var redrawsForTesting = 0
    #endif

    /// A dark capsule with `text`, wrapped to `maxWidth` when it's longer (a narrow region, a long translation).
    private func capsule(_ text: String, symbol: String?, at point: NSPoint, centered: Bool, maxWidth: CGFloat, font: NSFont = Theme.font(12)) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = centered ? .center : .left
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.hudText, .paragraphStyle: paragraph]
        let icon = symbol.flatMap { NSImage.symbol($0, size: 12, weight: .bold)?.tinted(Theme.hudBrand) }
        let iconWidth = icon.map { $0.size.width + 8 } ?? 0
        let textWidth = min(ceil((text as NSString).size(withAttributes: attributes).width), max(60, maxWidth - 24 - iconWidth))
        let textHeight = ceil((text as NSString).boundingRect(with: NSSize(width: textWidth, height: 400), options: [.usesLineFragmentOrigin],
                                                              attributes: attributes, context: nil).height)
        let width = textWidth + 24 + iconWidth
        let height = max(centered ? 30 : 26, textHeight + 14)
        let radius = min(centered ? 15 : 7, height / 2)
        let rect = NSRect(x: centered ? point.x - width / 2 : point.x, y: point.y, width: width, height: height)
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        RecSurfaceStyle.fill.setFill(); shape.fill()
        RecordingBarStyle.border.setStroke(); shape.lineWidth = 1; shape.stroke()
        var x = rect.minX + 12
        if let icon {
            icon.draw(in: NSRect(x: x, y: rect.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
            x += icon.size.width + 8
        }
        (text as NSString).draw(in: NSRect(x: x, y: rect.midY - textHeight / 2, width: textWidth, height: textHeight), withAttributes: attributes)
    }

    /// A striped band over a fixed header, footer or column, edged on the side facing the scrolling content.
    private func band(_ rect: NSRect, label: String, edge: NSRectEdge) {
        let blue = NSColor(srgbRed: 47 / 255, green: 111 / 255, blue: 219 / 255, alpha: 1)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        blue.withAlphaComponent(0.04).setFill()
        rect.fill()
        blue.withAlphaComponent(0.09).setStroke()
        let stripes = NSBezierPath()
        var x = rect.minX - rect.height
        while x < rect.maxX { stripes.move(to: NSPoint(x: x, y: rect.minY)); stripes.line(to: NSPoint(x: x + rect.height, y: rect.maxY)); x += 16 }
        stripes.lineWidth = 8; stripes.stroke()
        blue.withAlphaComponent(0.6).setFill()
        switch edge {
        case .minY: NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: 2).fill()
        case .maxY: NSRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2).fill()
        case .minX: NSRect(x: rect.minX, y: rect.minY, width: 2, height: rect.height).fill()
        default: NSRect(x: rect.maxX - 2, y: rect.minY, width: 2, height: rect.height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(11, .semibold), .foregroundColor: NSColor.white]
        let size = (label as NSString).size(withAttributes: attributes)
        // At the right of a header or footer. A column is usually narrower than its label: from its outer side, as far
        // as it needs, the left one's above the middle and the right one's below, so they never meet.
        let chip: NSRect
        switch edge {
        case .maxX: chip = NSRect(x: rect.minX + 8, y: rect.midY + 4, width: size.width + 16, height: 22)
        case .minX: chip = NSRect(x: rect.maxX - size.width - 24, y: rect.midY - 26, width: size.width + 16, height: 22)
        default: chip = NSRect(x: rect.maxX - size.width - 28, y: rect.midY - 11, width: size.width + 16, height: 22)
        }
        NSColor(hex: 0x1D4E9E).setFill()
        NSBezierPath(roundedRect: chip, xRadius: 6, yRadius: 6).fill()
        (label as NSString).draw(at: NSPoint(x: chip.minX + 8, y: chip.midY - size.height / 2), withAttributes: attributes)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSBezierPath(rect: bounds)
        dim.append(NSBezierPath(rect: region))
        dim.windingRule = .evenOdd
        Theme.mask.setFill(); dim.fill()
        // The border sits outside the region so it never appears in a frame.
        let border = NSBezierPath(rect: region.insetBy(dx: -1, dy: -1))
        border.lineWidth = 2
        (problem ? NSColor(hex: 0xE8890C) : Theme.brand).setStroke()
        border.stroke()
        let sideways = axis == .horizontal
        if headerHeight >= 4 {
            if sideways {
                band(NSRect(x: region.minX, y: region.minY, width: headerHeight, height: region.height),
                     label: L("Fixed left column · kept once"), edge: .maxX)
            } else {
                band(NSRect(x: region.minX, y: region.maxY - headerHeight, width: region.width, height: headerHeight),
                     label: L("Fixed header · kept once"), edge: .minY)
            }
        }
        if footerHeight >= 4 {
            if sideways {
                band(NSRect(x: region.maxX - footerHeight, y: region.minY, width: footerHeight, height: region.height),
                     label: L("Fixed right column · kept once"), edge: .minX)
            } else {
                band(NSRect(x: region.minX, y: region.minY, width: region.width, height: footerHeight),
                     label: L("Fixed footer · kept once"), edge: .maxY)
            }
        }
        let badge = L("%@ · per frame", Format.pixels(framePixels))
        let above = region.maxY + 8 + 26 <= bounds.maxY - 24
        capsule(badge, symbol: nil, at: NSPoint(x: region.minX, y: above ? region.maxY + 8 : region.maxY - 34), centered: false,
                maxWidth: bounds.width - region.minX, font: Theme.mono(12))
        let bottom = NSPoint(x: region.midX, y: region.minY + 16 + (sideways ? 0 : footerHeight))
        switch hint {
        case .scrolling?:
            capsule(sideways ? L("Scrolling right") : L("Scrolling down"), symbol: sideways ? "arrow.right" : "arrow.down", at: bottom,
                    centered: true, maxWidth: region.width - 24)
        case .addFrame?:
            capsule(sideways ? L("Scroll right. Each stop adds a frame.") : L("Scroll down. Each stop adds a frame."),
                    symbol: nil, at: bottom, centered: true, maxWidth: region.width - 24)
        case nil: break
        }
    }
}

/// A narrow live preview of the stitched image with frame boundaries; sideways, a short strip.
final class ScrollPreviewView: NSView {
    private var thumbnail: CGImage?
    private var imageHeight = 1
    private var bottoms: [Int] = []
    private var warningFrame: Int?
    private var busy = false
    private var axis = ScrollAxis.vertical

    /// `thumbnail` is the stitched image scaled down by the stitching queue; `imageHeight` is the full image's length along
    /// `axis`, and `bottoms` are where each frame ends along it.
    func update(thumbnail: CGImage?, imageHeight: Int, bottoms: [Int], warningFrame: Int?, busy: Bool, axis: ScrollAxis = .vertical) {
        self.thumbnail = thumbnail
        self.imageHeight = max(1, imageHeight)
        self.bottoms = bottoms; self.warningFrame = warningFrame; self.busy = busy; self.axis = axis
        needsDisplay = true
    }

    func clear() {
        thumbnail = nil; bottoms = []; warningFrame = nil; busy = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        NSColor.white.setFill(); box.fill()
        guard let thumbnail else { return }
        NSGraphicsContext.saveGraphicsState()
        box.addClip()
        let scale = min(bounds.width / CGFloat(thumbnail.width), bounds.height / CGFloat(thumbnail.height))
        let size = NSSize(width: CGFloat(thumbnail.width) * scale, height: CGFloat(thumbnail.height) * scale)
        if axis == .horizontal {
            // From the left, so the strip grows to the right as frames are added.
            let rect = NSRect(x: bounds.minX, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
            NSGraphicsContext.current?.cgContext.draw(thumbnail, in: rect)
            drawFramesAcross(rect)
            NSGraphicsContext.restoreGraphicsState()
            return
        }
        let rect = NSRect(x: bounds.midX - size.width / 2, y: bounds.maxY - size.height, width: size.width, height: size.height)
        NSGraphicsContext.current?.cgContext.draw(thumbnail, in: rect)
        // Image rows from the top map to view y from the top of `rect`.
        func y(_ row: Int) -> CGFloat { rect.maxY - CGFloat(row) / CGFloat(max(1, imageHeight)) * rect.height }
        for (index, bottom) in bottoms.enumerated() {
            let top = index == 0 ? 0 : bottoms[index - 1]
            let frameRect = NSRect(x: rect.minX, y: y(bottom), width: rect.width, height: y(top) - y(bottom))
            if warningFrame == index + 1 {
                NSColor(srgbRed: 232 / 255, green: 137 / 255, blue: 12 / 255, alpha: 0.14).setFill(); frameRect.fill()
                let line = NSBezierPath(); line.move(to: NSPoint(x: rect.minX, y: frameRect.minY + 1)); line.line(to: NSPoint(x: rect.maxX, y: frameRect.minY + 1))
                line.lineWidth = 2; NSColor(hex: 0xE8890C).setStroke(); line.stroke()
            } else if index < bottoms.count - 1 {
                let line = NSBezierPath(); line.move(to: NSPoint(x: rect.minX, y: frameRect.minY)); line.line(to: NSPoint(x: rect.maxX, y: frameRect.minY))
                line.setLineDash([3, 2], count: 2, phase: 0); line.lineWidth = 1
                NSColor(hex: 0x9F9F9F).setStroke(); line.stroke()
            }
            if index == bottoms.count - 1 && warningFrame == nil {
                let ring = NSBezierPath(rect: frameRect.insetBy(dx: 1, dy: 1)); ring.lineWidth = 2
                Theme.brand.setStroke(); ring.stroke()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The frame boundaries of a sideways capture, as vertical lines across `rect`.
    private func drawFramesAcross(_ rect: NSRect) {
        func x(_ column: Int) -> CGFloat { rect.minX + CGFloat(column) / CGFloat(max(1, imageHeight)) * rect.width }
        for (index, end) in bottoms.enumerated() {
            let start = index == 0 ? 0 : bottoms[index - 1]
            let frameRect = NSRect(x: x(start), y: rect.minY, width: x(end) - x(start), height: rect.height)
            if warningFrame == index + 1 {
                NSColor(srgbRed: 232 / 255, green: 137 / 255, blue: 12 / 255, alpha: 0.14).setFill(); frameRect.fill()
                let line = NSBezierPath(); line.move(to: NSPoint(x: frameRect.maxX - 1, y: rect.minY)); line.line(to: NSPoint(x: frameRect.maxX - 1, y: rect.maxY))
                line.lineWidth = 2; NSColor(hex: 0xE8890C).setStroke(); line.stroke()
            } else if index < bottoms.count - 1 {
                let line = NSBezierPath(); line.move(to: NSPoint(x: frameRect.maxX, y: rect.minY)); line.line(to: NSPoint(x: frameRect.maxX, y: rect.maxY))
                line.setLineDash([3, 2], count: 2, phase: 0); line.lineWidth = 1
                NSColor(hex: 0x9F9F9F).setStroke(); line.stroke()
            }
            if index == bottoms.count - 1 && warningFrame == nil {
                let ring = NSBezierPath(rect: frameRect.insetBy(dx: 1, dy: 1)); ring.lineWidth = 2
                Theme.brand.setStroke(); ring.stroke()
            }
        }
    }
}

/// Rows of "Frame 3 · Overlap 38%".
final class ScrollFrameListView: NSView {
    struct Row: Equatable {
        enum Style { case normal, warning, active }
        var title: String
        var detail: String
        var style: Style
        /// The detail is a measurement, set in monospaced digits.
        var mono = false
    }
    static let rowHeight: CGFloat = 30
    static let rowPitch: CGFloat = 34
    /// The height of `rows` rows, without space after the last one.
    static func contentHeight(rows: Int) -> CGFloat { max(rowHeight, CGFloat(rows) * rowPitch - (rowPitch - rowHeight)) }
    var contentHeight: CGFloat { Self.contentHeight(rows: rows.count) }
    var rows: [Row] = [] {
        didSet {
            guard rows != oldValue else { return }
            setFrameSize(NSSize(width: superview?.bounds.width ?? frame.width, height: contentHeight))
            needsDisplay = true
            scrollToEnd()
            setAccessibilityValue(rows.map { $0.title + " " + $0.detail }.joined(separator: ", "))
        }
    }
    override var isFlipped: Bool { true }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows the newest frame when the list is taller than its scroll view.
    func scrollToEnd() {
        if let width = superview?.bounds.width, width > 0, abs(frame.width - width) > 0.5 { setFrameSize(NSSize(width: width, height: frame.height)) }
        scroll(NSPoint(x: 0, y: max(0, contentHeight - (superview?.bounds.height ?? 0))))
    }

    override func draw(_ dirtyRect: NSRect) {
        for (index, row) in rows.enumerated() {
            let rect = NSRect(x: 0, y: CGFloat(index) * Self.rowPitch, width: bounds.width, height: Self.rowHeight)
            let (fill, text, detail): (NSColor, NSColor, NSColor) = {
                switch row.style {
                case .normal: return (Theme.hudHover, Theme.hudText, Theme.hudSecondaryText)
                case .warning: return (Theme.hudWarningTint, Theme.hudWarningText, Theme.hudWarningText)
                case .active: return (Theme.hudBrandTint, Theme.hudBrand, Theme.hudBrand)
                }
            }()
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            let titleAttributes: [NSAttributedString.Key: Any] = [.font: Theme.font(12), .foregroundColor: text]
            let weight: NSFont.Weight = row.style == .warning ? .bold : .regular
            let detailAttributes: [NSAttributedString.Key: Any] = [.font: row.mono ? Theme.mono(12, weight) : Theme.font(12, weight), .foregroundColor: detail]
            let detailSize = (row.detail as NSString).size(withAttributes: detailAttributes)
            let titleSize = (row.title as NSString).size(withAttributes: titleAttributes)
            // The title gives way to the detail when a translation is long.
            let titleRect = NSRect(x: rect.minX + 8, y: rect.midY - titleSize.height / 2, width: max(0, rect.width - 24 - detailSize.width), height: titleSize.height)
            (row.title as NSString).draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: titleAttributes, context: nil)
            (row.detail as NSString).draw(at: NSPoint(x: rect.maxX - 8 - detailSize.width, y: rect.midY - detailSize.height / 2), withAttributes: detailAttributes)
        }
    }
}

// MARK: - Windows over the region

extension ScrollCaptureController {
    /// A window as the window server lists them, front to back, its bounds with a top-left origin.
    struct ListedWindow: Equatable {
        var pid: pid_t, layer: Int, alpha: Double, owner: String, bounds: CGRect
    }

    /// The app whose window is in front of the page and over `region` (global, top-left origin): a dialog, a
    /// notification or a floating panel stays put in every frame while the page scrolls under it, so frames can't be
    /// matched. The page is the frontmost normal window holding all of the region, else its middle. NeatShot's own
    /// windows (pins are meant to be in the frames), the Dock, the menu bar and a window over all of the region (an
    /// overlay) don't count.
    static func coveringApp(of region: CGRect, in windows: [ListedWindow], ownPID: pid_t) -> String? {
        let others = windows.filter { $0.pid != ownPID && (0..<24).contains($0.layer) && $0.layer != 20 && $0.alpha > 0.05 }
        let inner = region.insetBy(dx: 2, dy: 2), middle = CGPoint(x: region.midX, y: region.midY)
        guard let page = others.firstIndex(where: { $0.layer == 0 && $0.bounds.contains(inner) })
                ?? others.firstIndex(where: { $0.layer == 0 && $0.bounds.contains(middle) }) else { return nil }
        return others[..<page].first { window in
            let overlap = window.bounds.intersection(region)
            return !overlap.isNull && overlap.width * overlap.height >= 400 && !window.bounds.contains(inner)
        }?.owner
    }

    static func listedWindows() -> [ListedWindow] {
        ((CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []).compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary) else { return nil }
            return ListedWindow(pid: pid, layer: info[kCGWindowLayer as String] as? Int ?? 0, alpha: info[kCGWindowAlpha as String] as? Double ?? 1,
                                owner: info[kCGWindowOwnerName as String] as? String ?? "", bounds: bounds)
        }.filter { !$0.owner.isEmpty }
    }

    /// `coveringApp` for this capture's region now.
    private func coveringAppNow() -> String? {
        guard let display else { return nil }
        let global = region.offsetBy(dx: display.frame.minX, dy: display.frame.minY)
        var windows = Self.listedWindows
        #if DEBUG
        if let source = windowsForDiagnostics { windows = source } else if framesHandedInForDiagnostics { return nil }
        #endif
        return Self.coveringApp(of: ScreenGeometry.flipped(global, primaryHeight: ScreenGeometry.primaryHeight), in: windows(), ownPID: getpid())
    }
}
