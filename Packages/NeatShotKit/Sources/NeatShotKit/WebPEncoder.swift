import Cocoa
#if canImport(CCaesium)
import CCaesium
#endif
import UniformTypeIdentifiers

/// Writes WebP with libcaesium (Vendor/libcaesium, built with its webp feature): ImageIO reads WebP but can't write it.
/// The image goes in as sRGB and comes out without metadata. libcaesium puts a color profile or EXIF in the wrong
/// place of a WebP file (ImageIO can't read a P3 one with transparency), and a WebP without a profile is read as sRGB.
/// Blocking; thread-safe.
enum WebPEncoder {
    /// Whether this build can write WebP: Enconvo builds the kit without libcaesium.
    static var isAvailable: Bool {
        #if canImport(CCaesium)
        return true
        #else
        return false
        #endif
    }

    /// Lossless unless `quality` (1–100) is given.
    static func data(from image: CGImage, quality: Int? = nil) throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ENShot-WebP-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // libcaesium converts files only, and reads PNG losslessly.
        #if canImport(CCaesium)
        let input = folder.appendingPathComponent("image.png"), output = folder.appendingPathComponent("image.webp")
        try ImageEncoder.data(from: ImageEncoder.sRGB(image), format: .png).write(to: input)
        var params = parameters(quality: quality)
        params.keep_metadata = false
        let result = c_convert(input.path, output.path, WebP, params)
        if let message = result.error_message { c_free_string(UnsafeMutablePointer(mutating: message)) }
        guard result.success, let data = try? Data(contentsOf: output), isWebP(data) else { throw CaptureError.imageUnavailable }
        return data
        #else
        // Built without libcaesium (Enconvo), which is the only WebP writer.
        throw CaptureError.imageUnavailable
        #endif
    }

    static func isWebP(_ data: Data) -> Bool {
        data.count > 12 && data.starts(with: Array("RIFF".utf8)) && data.dropFirst(8).starts(with: Array("WEBP".utf8))
    }

    #if canImport(CCaesium)
    /// libcaesium checks every format's settings, also those it doesn't use.
    static func parameters(quality: Int?) -> CCSParameters {
        var params = CCSParameters()
        let value = UInt32(min(100, max(1, quality ?? 100)))
        params.jpeg_quality = value; params.png_quality = value; params.gif_quality = value
        params.png_optimization_level = 3
        params.webp_quality = value
        params.webp_lossless = quality == nil
        params.tiff_deflate_level = 6
        params.keep_rotation = true
        return params
    }
    #endif
}

extension ImageEncoder {
    /// `image` converted to sRGB (Settings › Saving › Convert to sRGB, and every WebP). Captures are in the display's
    /// colors, Display P3 on most Macs; a page or app that ignores the profile shows P3 colors too strong. Any thread.
    static func sRGB(_ image: CGImage) -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), image.colorSpace?.name != CGColorSpace.sRGB,
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        // Drawing converts the colors; copying with another color space would only relabel them.
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }

    /// A PNG file from History (a drag out of the quick overlay) rewritten in sRGB, atomically under its name and at the
    /// same resolution. Nothing when it's in sRGB already or isn't a PNG. Blocking: off the main thread.
    @discardableResult
    static func convertWrittenToSRGB(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.colorSpace?.name != CGColorSpace.sRGB else { return false }
        // The resolution says a Retina capture's point size.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let resolution = [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight].reduce(into: [CFString: Any]()) { $0[$1] = properties[$1] }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, sRGB(image), resolution as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return false }
        return (try? (output as Data).write(to: url, options: .atomic)) != nil
    }
}
