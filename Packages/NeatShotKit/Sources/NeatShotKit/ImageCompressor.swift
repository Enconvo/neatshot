import Cocoa
#if canImport(CCaesium)
import CCaesium
#endif

/// How images leaving NeatShot are compressed: Settings › Saving, "Compress images automatically".
struct ImageCompression: Equatable {
    /// 0–100: JPEG and WebP quality. PNGs are always optimized losslessly.
    var quality: Int
    /// Re-encodes losslessly (tighter PNG optimization, JPEG Huffman optimization, lossless WebP): every pixel stays the same.
    var lossless: Bool

    static let defaultQuality = 80
    /// Settings' choices: Smaller, Balanced (the default), Best Quality, Lossless.
    static let presets = [ImageCompression(quality: 60, lossless: false), ImageCompression(quality: defaultQuality, lossless: false),
                          ImageCompression(quality: 90, lossless: false), ImageCompression(quality: defaultQuality, lossless: true)]
}

extension AppSettings {
    /// On by default.
    var compressesImages: Bool {
        get { defaults.object(forKey: "ENShot.CompressImages") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "ENShot.CompressImages"); NotificationCenter.default.post(name: .settingsChanged, object: self) }
    }
    var compressionQuality: Int {
        get {
            guard let value = defaults.object(forKey: "ENShot.CompressionQuality") as? Int, (1...100).contains(value) else { return ImageCompression.defaultQuality }
            return value
        }
        set { defaults.set(min(100, max(1, newValue)), forKey: "ENShot.CompressionQuality"); NotificationCenter.default.post(name: .settingsChanged, object: self) }
    }
    var compressesLosslessly: Bool {
        get { defaults.object(forKey: "ENShot.CompressLossless") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "ENShot.CompressLossless"); NotificationCenter.default.post(name: .settingsChanged, object: self) }
    }
    /// What to apply to images leaving the app, or nil when it's off. Read on the main thread, used anywhere.
    var imageCompression: ImageCompression? {
        compressesImages ? ImageCompression(quality: compressionQuality, lossless: compressesLosslessly) : nil
    }
}

/// Compresses PNG, JPEG and WebP data in this process with libcaesium (Vendor/libcaesium): mozjpeg for JPEG,
/// oxipng for lossless PNG, libwebp for WebP. Anything else (HEIC), a failure, or a result that isn't smaller
/// returns the original. Blocking: call it off the main thread (`compress(_:with:completion:)` does).
enum ImageCompressor {
    struct Outcome {
        let data: Data
        /// The input's size; `data.count` when nothing changed.
        let originalSize: Int
        var compressed: Bool { data.count < originalSize }
        /// 0.62 when the output is 62 % smaller.
        var saving: Double { originalSize > 0 ? 1 - Double(data.count) / Double(originalSize) : 0 }
    }

    private static let queue = DispatchQueue(label: "com.lionheart.enshort.compress", qos: .userInitiated, attributes: .concurrent)

    /// Images larger than this aren't compressed (a 60 MP scrolling capture would take many seconds).
    static let maxPixels = 40_000_000

    #if DEBUG
    /// Set by checks to make the library call fail.
    static var failsForTesting = false
    /// Called with each compression's thread, to show it isn't the main one.
    static var onCompressForTesting: ((Bool) -> Void)?
    #endif

    static func isCompressible(_ data: Data) -> Bool { kind(of: data) != nil }

    private enum Kind { case png, jpeg, webp }
    private static func kind(of data: Data) -> Kind? {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if WebPEncoder.isWebP(data) { return .webp }
        return nil
    }

    /// The compressed data, or the original. Blocking; thread-safe.
    static func compress(_ data: Data, with options: ImageCompression) -> Outcome {
        let original = Outcome(data: data, originalSize: data.count)
        #if DEBUG
        onCompressForTesting?(Thread.isMainThread)
        if failsForTesting { return original }
        #endif
        guard let kind = kind(of: data), data.count > 64, pixelCount(data).map({ $0 <= maxPixels }) ?? false else { return original }
        #if canImport(CCaesium)
        var params = CCSParameters()
        let quality = UInt32(min(100, max(1, options.quality)))
        // libcaesium writes a WebP's metadata where readers don't look for it (`WebPEncoder`); NeatShot's have none.
        params.keep_metadata = kind != .webp
        params.jpeg_quality = quality
        params.jpeg_chroma_subsampling = 0
        params.jpeg_progressive = true
        params.jpeg_optimize = options.lossless
        params.jpeg_preserve_icc = true
        params.png_quality = quality
        params.png_optimization_level = options.lossless ? 2 : 0
        params.png_force_zopfli = false
        params.png_optimize = true
        params.gif_quality = quality
        params.webp_quality = quality
        params.webp_lossless = options.lossless
        params.tiff_deflate_level = 6
        params.keep_rotation = true
        var output = CByteArray(data: nil, length: 0)
        let result = data.withUnsafeBytes { bytes -> CCSResult in
            guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return CCSResult(success: false, code: 1001, error_message: nil) }
            return c_compress_in_memory(base, UInt(bytes.count), params, &output)
        }
        if let message = result.error_message { c_free_string(UnsafeMutablePointer(mutating: message)) }
        defer { c_free_byte_array(output) }
        guard result.success, let bytes = output.data, output.length > 0, Int(output.length) < data.count else { return original }
        var compressed = Data(bytes: bytes, count: Int(output.length))
        // Keep the resolution chunk (pHYs) intact, which says a Retina capture's point size.
        let dpi = resolution(data)
        if resolution(compressed) != dpi { compressed = withResolution(compressed, dpi) ?? compressed }
        // Only an image that still reads, at the same size and resolution, replaces the original.
        guard compressed.count < data.count, let size = pixelSize(compressed), size == pixelSize(data),
              resolution(compressed) == resolution(data) else { return original }
        return Outcome(data: compressed, originalSize: data.count)
        #else
        // Built without libcaesium (Enconvo): images leave as they are.
        return original
        #endif
    }

    /// `compress(_:with:)` on a background queue; `completion` runs on the main thread.
    static func compress(_ data: Data, with options: ImageCompression, completion: @escaping (Outcome) -> Void) {
        queue.async {
            let outcome = compress(data, with: options)
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    /// Compresses a written image file in place, in the background: the smaller file replaces it atomically, under the
    /// same name, so the file is never missing or half written. `completion` (main thread) gets the outcome, or nil
    /// when the file couldn't be read or replaced.
    static func compressFile(at url: URL, with options: ImageCompression, completion: ((Outcome?) -> Void)? = nil) {
        queue.async {
            let outcome = compressFileNow(at: url, with: options)
            DispatchQueue.main.async { completion?(outcome) }
        }
    }

    /// After an image file was written: compressed in place now when this is a background thread, or in the background
    /// soon when it's the main thread (the outcome is then nil). Nothing happens when `options` is nil (the setting is off).
    @discardableResult
    static func compressWritten(_ url: URL, with options: ImageCompression?) -> Outcome? {
        guard let options else { return nil }
        if Thread.isMainThread { compressFile(at: url, with: options); return nil }
        return compressFileNow(at: url, with: options)
    }

    /// After `png` was put on the clipboard: the smaller encoding replaces it once it's ready, if the clipboard still
    /// holds that copy. The same pasteboard item is rewritten, so its change count (and clipboard history) stays the same.
    /// Each finished compression is posted as `.clipboardImageCompressed`, for the "Copied" notices to say what it saved.
    static func compressClipboard(_ png: Data, with options: ImageCompression?) {
        guard let options else { return }
        let board = NSPasteboard.general, count = board.changeCount
        compressingClipboard = count
        compress(png, with: options) { outcome in
            if compressingClipboard == count { compressingClipboard = nil }
            let replaced = outcome.compressed && board.changeCount == count
            if replaced { board.setData(outcome.data, forType: .png) }
            let done = ClipboardCompression(changeCount: count, saving: replaced ? outcome : nil)
            if replaced { lastClipboardSaving = done }
            NotificationCenter.default.post(name: .clipboardImageCompressed, object: done)
        }
    }

    /// A compression of the clipboard's image, copied at `changeCount`: `saving` is the smaller PNG that replaced it,
    /// nil when it couldn't be made smaller or something else was copied meanwhile.
    struct ClipboardCompression {
        let changeCount: Int
        let saving: Outcome?
    }

    /// The change count of the clipboard copy being compressed now. Main thread.
    private(set) static var compressingClipboard: Int?
    /// The last replacement, for a notice shown after it. Main thread.
    private(set) static var lastClipboardSaving: ClipboardCompression?

    /// "35% smaller" once the image the clipboard holds now was replaced by a smaller one; nil before, or when
    /// compression is off or saved nothing.
    static var clipboardSavingText: String? {
        guard let last = lastClipboardSaving, last.changeCount == NSPasteboard.general.changeCount else { return nil }
        return last.saving?.savingText
    }

    /// `compressFile(at:with:)` on the calling (background) thread.
    @discardableResult
    static func compressFileNow(at url: URL, with options: ImageCompression) -> Outcome? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let outcome = compress(data, with: options)
        guard outcome.compressed else { return outcome }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".ENShot-" + UUID().uuidString + ".tmp")
        do {
            try outcome.data.write(to: temporary)
            guard rename(temporary.path, url.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            return outcome
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            return nil
        }
    }

    private static func pixelSize(_ data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: width, height: height)
    }

    private static func pixelCount(_ data: Data) -> Int? { pixelSize(data).map { Int($0.width) * Int($0.height) } }

    /// Dots per inch (144 for a Retina capture); 72 when the file doesn't say, as ImageIO reads it.
    static func resolution(_ data: Data) -> Int {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let dpi = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue, dpi > 0 else { return 72 }
        return Int(dpi.rounded())
    }

    /// `data` saying `dpi`: a PNG gets a pHYs chunk after its header (replacing one it has), a JPEG's JFIF header
    /// its density. Nil when the file has no place for it.
    static func withResolution(_ data: Data, _ dpi: Int) -> Data? {
        let bytes = [UInt8](data)
        func be32(_ value: UInt32) -> [UInt8] { [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
        switch kind(of: data) {
        case .png?:
            // Signature, then IHDR (length 13): chunks start at 8, IHDR ends at 8 + 4 + 4 + 13 + 4.
            guard bytes.count > 33, bytes[12..<16] == [0x49, 0x48, 0x44, 0x52] else { return nil }
            let perMeter = UInt32((Double(dpi) / 0.0254).rounded())
            let body: [UInt8] = Array("pHYs".utf8) + be32(perMeter) + be32(perMeter) + [1]
            let chunk = be32(9) + body + be32(crc32(body))
            var out = Array(bytes[0..<33])
            // Copy the other chunks, leaving out an existing pHYs.
            var offset = 33
            while offset + 12 <= bytes.count {
                let length = Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
                let end = offset + 12 + length
                guard end <= bytes.count else { return nil }
                if Array(bytes[offset + 4..<offset + 8]) != Array("pHYs".utf8) { out += bytes[offset..<end] }
                offset = end
            }
            out.insert(contentsOf: chunk, at: 33)
            return Data(out)
        case .jpeg?:
            // SOI, then APP0 "JFIF\0", version (2), units (1: dots per inch), X and Y density (2 each).
            guard bytes.count > 18, bytes[2] == 0xFF, bytes[3] == 0xE0, bytes[6..<11] == [0x4A, 0x46, 0x49, 0x46, 0x00], dpi <= 0xFFFF else { return nil }
            var out = bytes
            out[13] = 1
            out[14] = UInt8(dpi >> 8); out[15] = UInt8(dpi & 0xFF)
            out[16] = UInt8(dpi >> 8); out[17] = UInt8(dpi & 0xFF)
            return Data(out)
        case .webp?, nil:
            return nil
        }
    }

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in bytes { c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

/// "Saved 62%": the size an automatic compression saved, for a toast's detail.
extension ImageCompressor.Outcome {
    var savingText: String? { compressed ? L("%d%% smaller", Int((saving * 100).rounded())) : nil }
}

extension Notification.Name {
    /// Posted on the main thread when a compression of the image NeatShot put on the clipboard finished; the object
    /// is the `ImageCompressor.ClipboardCompression`.
    static let clipboardImageCompressed = Notification.Name("ENShot.ClipboardImageCompressed")
}

extension Toast {
    private static var savingObserver: NSObjectProtocol?
    /// How long a Copied toast waits for the smaller PNG (lossless compression of a large capture takes seconds).
    static let copiedWaitLimit: TimeInterval = 5

    /// "Copied · 2612 × 2340" for an image just put on the clipboard. With automatic compression on, it stays until the
    /// smaller PNG replaces that copy (up to `copiedWaitLimit`), and "· 35% smaller" joins it in place; when nothing was
    /// saved, it goes as it would have.
    static func showCopied(_ detail: String?, symbol: String = "checkmark") {
        let copy = NSPasteboard.general.changeCount, shown = Date()
        func text(_ saving: String?) -> String? {
            let parts = [detail, saving].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        let waits = ImageCompressor.compressingClipboard == copy
        let toast = show(L("Copied"), detail: text(ImageCompressor.clipboardSavingText), symbol: symbol, duration: waits ? copiedWaitLimit : 2)
        if let savingObserver { NotificationCenter.default.removeObserver(savingObserver) }
        savingObserver = nil
        guard waits else { return }
        savingObserver = NotificationCenter.default.addObserver(forName: .clipboardImageCompressed, object: nil, queue: .main) { note in
            guard let done = note.object as? ImageCompressor.ClipboardCompression, done.changeCount == copy else { return }
            let remaining = 2 - Date().timeIntervalSince(shown)
            if let smaller = done.saving?.savingText {
                update(toast, detail: text(smaller), remaining: max(1.5, remaining))
            } else {
                update(toast, detail: nil, remaining: max(0.1, remaining))
            }
        }
    }
}
