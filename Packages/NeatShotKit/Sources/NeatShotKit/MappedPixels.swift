import Cocoa

/// A large capture's pixels, decoded once into a file of their own and mapped into memory. The editor draws any part of
/// a long capture straight from them, so zooming in and scrolling never decode the PNG again. The pages are the file's:
/// the system writes them out and drops them when memory is short, and they don't count as NeatShot's memory.
enum MappedPixels {
    /// Room left on the disk besides the file, so a big capture never fills it.
    static let spareBytes: Int64 = 1 << 30

    #if DEBUG
    /// Checks make the file fail, to see the pixels decoded into memory instead.
    static var failsForTesting = false
    #endif

    /// `image` decoded, `width` by `height` pixels (its own size unless given), in a mapped file when there's room for
    /// one (`mapped`), else in memory; nil if neither can be made. The file has no name from the start, so nothing is
    /// left behind, even after a crash. Safe on a background thread.
    static func decode(_ image: CGImage, width: Int? = nil, height: Int? = nil) -> (image: CGImage, mapped: Bool)? {
        let width = width ?? image.width, height = height ?? image.height
        if let pixels = mapped(image, width: width, height: height) { return (pixels, true) }
        return inMemory(image, width: width, height: height).map { ($0, false) }
    }

    /// The pixels as the editor draws them fastest: 8-bit BGRA, premultiplied, in the image's own RGB space.
    private static func format(_ image: CGImage) -> (space: CGColorSpace, info: UInt32) {
        (image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!,
         CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    /// Copied exactly at its own size. Halved, each pixel is the even average of the four it stands for, with none of
    /// the ringing high quality adds at the edges of text, in two thirds of the time.
    private static func draw(_ image: CGImage, in context: CGContext) {
        context.interpolationQuality = image.width == context.width && image.height == context.height ? .none : .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
    }

    private static func mapped(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        #if DEBUG
        if failsForTesting { return nil }
        #endif
        let bytesPerRow = width * 4, size = bytesPerRow * height
        guard size > 0 else { return nil }
        let folder = FileManager.default.temporaryDirectory
        guard let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
              free > Int64(size) + spareBytes else { return nil }
        let path = folder.appendingPathComponent("NeatShot-\(UUID().uuidString).pixels").path
        let file = open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard file >= 0 else { return nil }
        unlink(path)
        defer { close(file) }
        // The disk space is taken now: writing to a mapping the disk can't hold would crash.
        var claim = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0, fst_length: off_t(size), fst_bytesalloc: 0)
        guard fcntl(file, F_PREALLOCATE, &claim) != -1, ftruncate(file, off_t(size)) == 0,
              let base = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0), base != MAP_FAILED else { return nil }
        let (space, info) = format(image)
        guard let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: space, bitmapInfo: info),
              let provider = CGDataProvider(dataInfo: nil, data: base, size: size, releaseData: { _, data, size in
                  munmap(UnsafeMutableRawPointer(mutating: data), size)
              }) else {
            munmap(base, size)
            return nil
        }
        draw(image, in: context)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func inMemory(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let (space, info) = format(image)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: info) else { return nil }
        draw(image, in: context)
        return context.makeImage()
    }
}
