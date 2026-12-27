import Cocoa
import ImageIO
import UniformTypeIdentifiers

enum CaptureError: LocalizedError {
    case invalidProject, imageUnavailable, captureFailed, permissionDenied, folderUnavailable(String)
    var errorDescription: String? {
        switch self {
        case .invalidProject: return L("This NeatShot project can't be opened. Its format, version or image size isn't supported.")
        case .imageUnavailable: return L("The image couldn't be read or rendered.")
        case .captureFailed: return L("The screen couldn't be captured. Check Screen Recording permission and try again.")
        case .permissionDenied: return L("NeatShot doesn't have Screen Recording permission.")
        case .folderUnavailable(let path): return L("NeatShot can't write to “%@”. Choose another folder in Settings.", path)
        }
    }
}

/// How a capture was made. Shown as a filter in history.
enum CaptureKind: String, Codable {
    case area, window, fullscreen, scrolling, imported
    /// A screen recording: a video (or GIF) rather than an editable image, see `CaptureStore.addRecording`.
    case recording
    var title: String {
        switch self {
        case .area: return L("Area")
        case .window: return L("Window")
        case .fullscreen: return L("Full Screen")
        case .scrolling: return L("Scrolling")
        case .imported: return L("Imported")
        case .recording: return L("Recording")
        }
    }
}

/// An editable capture: the selected pixels, annotations and presentation
/// settings. Rendering combines them; the original pixels are never modified.
/// Rendering draws into its own bitmap with the calling thread's graphics state,
/// so it is safe on a background thread (see `CaptureWork`).
/// A window capture's shadow, kept apart from the window so it can be turned off after capture (G30). The base image
/// holds the window with the shadow macOS drew around it; this says where the window is in it.
struct WindowShadow: Codable, Equatable {
    /// The window, in base logical coordinates.
    var window: CGRect
    /// Its corners' radius, in points.
    var radius: CGFloat
    /// Off: the window alone, its corners clear, as if it had been captured without the shadow.
    var shown = true
}

struct CaptureDocument: Codable {
    var version = 1
    var id = UUID()
    var createdAt = Date()
    // No default: it would call L() on every decode, also on background threads.
    var title: String
    // Only the selected region is persisted. Never store the surrounding desktop.
    var basePNG: Data
    var logicalSize: NSSize
    var annotations: [AnnotationItem]
    /// Non-destructive crop in base logical coordinates.
    var crop: CGRect?
    var beautify: BeautifyStyle?
    /// Image Size in the editor: the export's pixels as a share of the original's, after the background. nil keeps them.
    var outputScale: CGFloat?
    var kind: CaptureKind?
    /// Name of the app the capture came from, when known.
    var sourceApp: String?
    /// Viewports stitched into a scrolling capture.
    var frameCount: Int?
    /// A window captured with its shadow: where the window is, and whether the shadow shows.
    var windowShadow: WindowShadow?

    init(image: CGImage, logicalSize: NSSize, annotations: [AnnotationItem] = [], title: String = L("Screenshot"),
         kind: CaptureKind = .area, sourceApp: String? = nil) throws {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CaptureError.imageUnavailable }
        self.basePNG = png
        // An image with an extreme resolution (a pasted 1,200 dpi scan) is shown at the largest supported scale.
        self.logicalSize = NSSize(width: max(logicalSize.width, CGFloat(image.width) / Self.maxScale),
                                  height: max(logicalSize.height, CGFloat(image.height) / Self.maxScale))
        self.annotations = annotations
        self.title = title
        self.kind = kind
        self.sourceApp = sourceApp
        try validate()
        EncodedPixels.keep(image, encodedAs: png, for: id)
    }

    /// Like `init(image:…)`, but PNG-encodes a large image off the main thread: a long scrolling
    /// capture takes seconds. `completion` runs on the main thread, at once for a small image.
    static func make(image: CGImage, logicalSize: NSSize, annotations: [AnnotationItem] = [], title: String = L("Screenshot"),
                     kind: CaptureKind = .area, sourceApp: String? = nil, completion: @escaping (Result<CaptureDocument, Error>) -> Void) {
        let createdAt = Date()
        CaptureWork.run(pixels: Double(image.width) * Double(image.height), title: L("Saving screenshot…"), {
            Result {
                var document = try CaptureDocument(image: image, logicalSize: logicalSize, annotations: annotations, title: title,
                                                   kind: kind, sourceApp: sourceApp)
                document.createdAt = createdAt
                return document
            }
        }, done: completion)
    }

    var baseCGImage: CGImage? {
        guard let source = CGImageSourceCreateWithData(basePNG as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    var baseImage: NSImage? { baseCGImage.map { NSImage(cgImage: $0, size: logicalSize) } }
    /// The original pixels to render from: those it was just encoded from when still at hand (see `EncodedPixels`),
    /// else decoded. Only for a rendering made from them, not to keep: they can be part of a whole screen's image.
    var basePixels: CGImage? { EncodedPixels.image(for: id, encodedAs: basePNG) ?? baseCGImage }

    /// Size of the original pixels, read from the PNG header without decoding the image.
    var basePixelSize: NSSize {
        guard let source = CGImageSourceCreateWithData(basePNG as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int else { return .zero }
        return NSSize(width: width, height: height)
    }

    /// Pixels per point of the original capture (2 on Retina).
    var scale: CGFloat {
        let width = basePixelSize.width
        return width > 0 ? width / max(1, logicalSize.width) : 1
    }

    /// Pixels a render touches: the larger of the original and the exported image.
    var renderPixelCount: Double {
        let base = basePixelSize, export = exportPixelSize
        return max(Double(base.width) * Double(base.height), Double(export.width) * Double(export.height))
    }

    /// The window without the shadow around it: the shadow is off, or Beautify frames the window instead.
    var showsWindowAlone: Bool {
        guard let windowShadow else { return false }
        return !windowShadow.shown || beautify?.enabled == true
    }

    /// The window's rounded outline, in base logical coordinates, while it's shown alone: what's outside it isn't drawn.
    var windowClip: (rect: CGRect, radius: CGFloat)? {
        guard showsWindowAlone, let windowShadow else { return nil }
        let rect = windowShadow.window.intersection(CGRect(origin: .zero, size: logicalSize))
        return (rect, max(0, min(windowShadow.radius, min(rect.width, rect.height) / 2)))
    }

    /// Beautify as it's drawn, nil when off: its corners are at least as round as a window it frames.
    var renderedBeautify: BeautifyStyle? {
        guard var style = beautify, style.enabled else { return nil }
        if let clip = windowClip { style.cornerRadius = min(200, max(style.cornerRadius, clip.radius)) }
        return style
    }

    /// The visible part of the base image in logical coordinates.
    var contentRect: CGRect {
        let whole = CGRect(origin: .zero, size: logicalSize)
        let bounds = windowClip.map { $0.rect.width >= 2 && $0.rect.height >= 2 ? $0.rect : whole } ?? whole
        guard let crop else { return bounds }
        let clipped = crop.intersection(bounds)
        return clipped.width >= 2 && clipped.height >= 2 ? clipped : bounds
    }

    /// Size of the exported image in points (after crop and background).
    var exportLogicalSize: NSSize {
        let content = contentRect.size
        guard let beautify, beautify.enabled else { return content }
        return BeautifyRenderer.canvasSize(content: content, style: beautify)
    }

    var exportPixelSize: NSSize {
        let pixels = scale * (outputScale ?? 1)
        return NSSize(width: max(1, (exportLogicalSize.width * pixels).rounded()), height: max(1, (exportLogicalSize.height * pixels).rounded()))
    }

    /// The shares of the original an export can be resized to.
    static let outputScales: ClosedRange<CGFloat> = 0.05...2

    /// The most pixels a capture holds: a scrolling capture stops at `ScrollStitcher.pixelLimit`.
    static let maxPixels = 100_000_000.0
    /// The most pixels per point. Annotations, blur and shadows are drawn at this scale, so a crafted
    /// project with a tiny point size over a large image would otherwise multiply their cost.
    static let maxScale: CGFloat = 16
    static let maxAnnotations = 10_000
    /// The largest PNG of `maxPixels` 8-bit RGBA pixels (what captures are): PNG never stores more than their 4 bytes,
    /// plus a filter byte per row and deflate's framing of incompressible data, both well under 1 %. About 404 MB,
    /// so a photo-heavy 100-megapixel scrolling capture fits.
    static let maxPNGBytes = Int(maxPixels * 4 * 1.01)
    /// A project file holds the PNG in base64 (4/3 of it) and the annotations, which `validate` bounds to well under
    /// 128 MB of JSON (2 million points). About 673 MB; a file is memory-mapped, not read, so this bounds decoding only.
    static let maxProjectBytes = maxPNGBytes / 3 * 4 + maxLayerBytes / 3 * 4 + 128 * 1024 * 1024
    /// All image layers' pictures together (`ImageLayer`).
    static let maxLayerBytes = 192 * 1024 * 1024

    func validate() throws {
        guard version == 1, basePNG.count <= Self.maxPNGBytes,
              // Byte counts first: counting the characters of a huge string takes seconds.
              annotations.count <= Self.maxAnnotations, title.utf8.count < 640_000, title.count < 10_000,
              // About 300 years either side of 2001: calendars and date formatters misbehave far beyond.
              abs(createdAt.timeIntervalSinceReferenceDate) < 1e10, (frameCount ?? 0) >= 0, (frameCount ?? 0) <= 1_000_000,
              // Each annotation is bounded on decode; bound the totals too so a crafted file can't stall drawing.
              annotations.reduce(0, { $0 + $1.points.count }) <= 2_000_000,
              annotations.reduce(0, { $0 + $1.text.utf16.count }) <= 1_000_000,
              annotations.reduce(0, { $0 + ($1.image?.count ?? 0) }) <= Self.maxLayerBytes,
              logicalSize.width.isFinite, logicalSize.height.isFinite,
              logicalSize.width >= 2, logicalSize.height >= 2,
              let source = CGImageSourceCreateWithData(basePNG as CFData, nil),
              // Only PNG is ever written; don't hand other (attack-surface) image decoders untrusted data.
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w >= 2, h >= 2, w <= 60_000, h <= 60_000, Double(w) * Double(h) <= Self.maxPixels,
              logicalSize.width <= CGFloat(w), logicalSize.height <= CGFloat(h),
              CGFloat(w) <= logicalSize.width * Self.maxScale, CGFloat(h) <= logicalSize.height * Self.maxScale else { throw CaptureError.invalidProject }
        if let crop {
            guard [crop.minX, crop.minY, crop.width, crop.height].allSatisfy({ $0.isFinite }),
                  crop.width >= 2, crop.height >= 2,
                  crop.intersection(CGRect(origin: .zero, size: logicalSize)).width >= 2 else { throw CaptureError.invalidProject }
        }
        if let beautify, !beautify.isValid { throw CaptureError.invalidProject }
        if let windowShadow {
            let window = windowShadow.window
            guard [window.minX, window.minY, window.width, window.height, windowShadow.radius].allSatisfy({ $0.isFinite }),
                  window.width >= 2, window.height >= 2, (0...200).contains(windowShadow.radius),
                  CGRect(origin: .zero, size: logicalSize).insetBy(dx: -1, dy: -1).contains(window) else { throw CaptureError.invalidProject }
        }
        if let outputScale, !(outputScale.isFinite && Self.outputScales.contains(outputScale)) { throw CaptureError.invalidProject }
        if let sourceApp, sourceApp.utf8.count > 64_000 || sourceApp.count > 1_000 { throw CaptureError.invalidProject }
    }

    /// Reads and validates a project file. Files come from anywhere (Finder, Import Project…), so the
    /// size, the annotation count and every value are checked before the document is used.
    static func read(from link: URL) throws -> CaptureDocument {
        let url = link.resolvingSymlinksInPath()
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        // A FIFO or device named *.enshot would otherwise be read without limit.
        guard values.isRegularFile == true, let bytes = values.fileSize, bytes <= maxProjectBytes else { throw CaptureError.invalidProject }
        let document = try JSONDecoder().decode(CaptureDocument.self, from: Data(contentsOf: url, options: .mappedIfSafe))
        try document.validate()
        return document
    }

    private enum CodingKeys: String, CodingKey {
        case version, id, createdAt, title, basePNG, logicalSize, annotations, crop, beautify, outputScale, kind, sourceApp, frameCount, windowShadow
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        id = try c.decode(UUID.self, forKey: .id)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        title = try c.decode(String.self, forKey: .title)
        basePNG = try c.decode(Data.self, forKey: .basePNG)
        logicalSize = try c.decode(NSSize.self, forKey: .logicalSize)
        // Counted before any is decoded: millions of tiny annotations would take gigabytes before `validate` ran.
        var list = try c.nestedUnkeyedContainer(forKey: .annotations)
        guard let count = list.count, count <= Self.maxAnnotations else { throw CaptureError.invalidProject }
        var annotations: [AnnotationItem] = []
        annotations.reserveCapacity(count)
        while !list.isAtEnd { annotations.append(try list.decode(AnnotationItem.self)) }
        self.annotations = annotations
        crop = try c.decodeIfPresent(CGRect.self, forKey: .crop)
        beautify = try c.decodeIfPresent(BeautifyStyle.self, forKey: .beautify)
        outputScale = try c.decodeIfPresent(CGFloat.self, forKey: .outputScale)
        // A kind added by a newer version reads as unknown rather than refusing the project.
        kind = (try? c.decodeIfPresent(CaptureKind.self, forKey: .kind)) ?? nil
        sourceApp = try c.decodeIfPresent(String.self, forKey: .sourceApp)
        frameCount = try c.decodeIfPresent(Int.self, forKey: .frameCount)
        windowShadow = try c.decodeIfPresent(WindowShadow.self, forKey: .windowShadow)
    }

    func write(to url: URL) throws {
        try validate()
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    /// Base image plus annotations, uncropped, at the original pixel size.
    func annotatedCGImage() throws -> CGImage {
        guard let cg = basePixels, let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: cg.width, pixelsHigh: cg.height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw CaptureError.imageUnavailable }
        bitmap.size = logicalSize
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CaptureError.imageUnavailable }
        let bounds = NSRect(origin: .zero, size: logicalSize)
        let assets = RenderAssets.make(for: cg, logicalSize: logicalSize, annotations: annotations, seed: id)
        // The graphics state is per thread; the pool releases AppKit's drawing temporaries before the caller encodes.
        autoreleasepool {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            NSImage(cgImage: cg, size: logicalSize).draw(in: bounds)
            AnnotationRenderer.drawAll(annotations, in: bounds, assets: assets)
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let image = bitmap.cgImage else { throw CaptureError.imageUnavailable }
        return image
    }

    /// The final image: annotations, crop (and the window alone, without its shadow) and background.
    func renderedCGImage() throws -> CGImage {
        var image = try annotatedCGImage()
        let content = contentRect
        let clip = windowClip
        if crop != nil || clip != nil {
            let s = CGFloat(image.width) / logicalSize.width
            let pixels = CGRect(x: content.minX * s, y: (logicalSize.height - content.maxY) * s, width: content.width * s, height: content.height * s).integral
            guard let cropped = image.cropping(to: pixels) else { throw CaptureError.imageUnavailable }
            image = cropped
        }
        if let clip {
            image = try Self.clearing(image, outside: clip.rect.offsetBy(dx: -content.minX, dy: -content.minY), radius: clip.radius, size: content.size)
        }
        if let beautify = renderedBeautify {
            image = try BeautifyRenderer.render(image, logicalSize: content.size, style: beautify, scale: scale)
        }
        let size = exportPixelSize
        if outputScale != nil, Int(size.width) != image.width || Int(size.height) != image.height {
            guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw CaptureError.imageUnavailable }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(origin: .zero, size: size))
            guard let resized = context.makeImage() else { throw CaptureError.imageUnavailable }
            image = resized
        }
        return image
    }

    /// `image`, showing `size` points, with what's outside `rect`'s rounded corners (points, from the bottom left) cleared.
    private static func clearing(_ image: CGImage, outside rect: CGRect, radius: CGFloat, size: NSSize) throws -> CGImage {
        let s = CGFloat(image.width) / max(1, size.width)
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let pixels = CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s)
        let corner = max(0, min(radius * s, min(pixels.width, pixels.height) / 2))
        guard pixels.width > 0, pixels.height > 0,
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: image.bitsPerComponent > 8 ? 16 : 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CaptureError.imageUnavailable }
        context.addPath(CGPath(roundedRect: pixels, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.clip()
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let cleared = context.makeImage() else { throw CaptureError.imageUnavailable }
        return cleared
    }

    /// The document turned or mirrored: its pixels (`pixels`, from `turn.apply(to:)`, encoded as `png`),
    /// annotations and crop. Lossless: four turns the same way, or two flips, give back the same pixels.
    mutating func apply(_ turn: ImageTurn, pixels: CGImage, png: Data) {
        let size = logicalSize
        basePNG = png
        if turn.swapsSides { logicalSize = NSSize(width: size.height, height: size.width) }
        annotations = annotations.map { $0.turned(turn, in: size) }
        func turned(_ rect: CGRect) -> CGRect {
            let a = turn.map(NSPoint(x: rect.minX, y: rect.minY), in: size), b = turn.map(NSPoint(x: rect.maxX, y: rect.maxY), in: size)
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        }
        crop = crop.map(turned)
        if let shadow = windowShadow { windowShadow?.window = turned(shadow.window) }
        EncodedPixels.keep(pixels, encodedAs: png, for: id)
    }

    /// The image on a canvas grown to `bounds` (annotation coordinates, around the current canvas), clear where it's new,
    /// for `extend(to:pixels:png:)`. nil past the size a capture may have. Safe on a background thread.
    static func extendedPixels(_ image: CGImage, size: NSSize, to bounds: CGRect) -> (pixels: CGImage, png: Data)? {
        let scale = CGFloat(image.width) / max(1, size.width)
        let width = Int((bounds.width * scale).rounded()), height = Int((bounds.height * scale).rounded())
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard width >= 2, height >= 2, width <= 60_000, height <= 60_000, Double(width) * Double(height) <= maxPixels,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: image.bitsPerComponent > 8 ? 16 : 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: (-bounds.minX * scale).rounded(), y: (-bounds.minY * scale).rounded(),
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
        guard let pixels = context.makeImage(), let png = try? png(from: pixels) else { return nil }
        return (pixels, png)
    }

    /// Takes the image grown to `bounds`: the annotations and the crop keep their place on it.
    mutating func extend(to bounds: CGRect, pixels: CGImage, png: Data) {
        basePNG = png
        logicalSize = bounds.size
        annotations = annotations.map { $0.translated(x: -bounds.minX, y: -bounds.minY) }
        crop = crop.map { $0.offsetBy(dx: -bounds.minX, dy: -bounds.minY) }
        if let shadow = windowShadow { windowShadow?.window = shadow.window.offsetBy(dx: -bounds.minX, dy: -bounds.minY) }
        EncodedPixels.keep(pixels, encodedAs: png, for: id)
    }

    /// The image resampled to `size` pixels, for `resize(from:to:png:)`. nil past the size a capture may have. Safe on a
    /// background thread.
    static func resizedPixels(_ image: CGImage, to size: CGSize) -> (pixels: CGImage, png: Data)? {
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard width >= 2, height >= 2, width <= 60_000, height <= 60_000, Double(width) * Double(height) <= maxPixels,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: image.bitsPerComponent > 8 ? 16 : 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.makeImage(), let png = try? png(from: pixels) else { return nil }
        return (pixels, png)
    }

    /// Takes the image resampled from `previous` pixels to `pixels`. Its pixels per point stay, so the canvas grows or
    /// shrinks with it, and the annotations and the crop scale with it, along each axis on its own.
    mutating func resize(from previous: CGSize, to pixels: CGImage, png: Data) {
        let x = CGFloat(pixels.width) / max(1, previous.width), y = CGFloat(pixels.height) / max(1, previous.height)
        basePNG = png
        logicalSize = NSSize(width: logicalSize.width * x, height: logicalSize.height * y)
        annotations = annotations.map { $0.scaled(x: x, y: y) }
        crop = crop.map { CGRect(x: $0.minX * x, y: $0.minY * y, width: $0.width * x, height: $0.height * y) }
        if let shadow = windowShadow {
            windowShadow?.window = CGRect(x: shadow.window.minX * x, y: shadow.window.minY * y, width: shadow.window.width * x, height: shadow.window.height * y)
            windowShadow?.radius = min(200, shadow.radius * min(x, y))
        }
        EncodedPixels.keep(pixels, encodedAs: png, for: id)
    }

    /// The pixels turned and encoded, for `apply(_:pixels:png:)`. Safe on a background thread.
    static func turnedPixels(_ image: CGImage, _ turn: ImageTurn) -> (pixels: CGImage, png: Data)? {
        guard let pixels = turn.apply(to: image), let png = try? png(from: pixels) else { return nil }
        return (pixels, png)
    }

    func renderedImage() throws -> NSImage {
        image(rendered: try renderedCGImage())
    }

    /// A rendering of this document at its point size, without copying the pixels.
    func image(rendered cg: CGImage) -> NSImage {
        let bitmap = NSBitmapImageRep(cgImage: cg)
        bitmap.size = exportLogicalSize
        let image = NSImage(size: exportLogicalSize)
        image.addRepresentation(bitmap)
        return image
    }

    func renderedPNG() throws -> Data {
        try Self.png(from: renderedCGImage())
    }

    /// The PNG encoding used for history, the clipboard and `renderedPNG()`, so all three are byte-identical.
    /// The encoder makes a full-size scratch copy; the pool frees it right away, also on background threads.
    static func png(from image: CGImage) throws -> Data {
        guard let png = autoreleasepool(invoking: { NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) })
        else { throw CaptureError.imageUnavailable }
        return png
    }
}

/// Images from outside NeatShot (the clipboard, a file copied in Finder), checked before they are decoded:
/// a PNG of a few kilobytes can claim billions of pixels, and a PDF page can be miles wide.
enum PastedImage {
    /// The most pixels a PDF page is drawn with: twice its size, like a Retina screen, up to this.
    static let maxPDFPixels = 16_000_000.0

    /// The image on `pasteboard`, decoded, at its point size; nil when there is none, it can't be read
    /// or it is larger than a capture may be. A PDF or a multi-page TIFF gives its first page.
    static func image(from pasteboard: NSPasteboard) -> NSImage? {
        if let url = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first {
            return image(at: url)
        }
        // In the order the app that copied prefers, like NSImage(pasteboard:).
        for type in pasteboard.types ?? [] where NSImage.imageTypes.contains(type.rawValue) {
            guard let data = pasteboard.data(forType: type) else { continue }
            let isPDF = UTType(type.rawValue)?.conforms(to: .pdf) == true
            if let image = isPDF ? image(pdf: data) : image(data: data) { return image }
        }
        return nil
    }

    /// An image file. A FIFO or device is never opened, and the file's header is checked before its pixels are read.
    static func image(at url: URL) -> NSImage? {
        let file = url.resolvingSymlinksInPath()
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              let bytes = values.fileSize, bytes <= CaptureDocument.maxPNGBytes else { return nil }
        if UTType(filenameExtension: file.pathExtension)?.conforms(to: .pdf) == true {
            return (try? Data(contentsOf: file, options: .mappedIfSafe)).flatMap(image(pdf:))
        }
        return CGImageSourceCreateWithURL(file as CFURL, nil).flatMap(image(source:))
    }

    static func image(data: Data) -> NSImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(image(source:))
    }

    private static func image(source: CGImageSource) -> NSImage? {
        guard CGImageSourceGetCount(source) > 0, let type = CGImageSourceGetType(source) as String?,
              UTType(type)?.conforms(to: .pdf) != true,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              width >= 1, height >= 1, width <= 60_000, height <= 60_000, Double(width) * Double(height) <= CaptureDocument.maxPixels,
              // Full size, turned the way the photo's orientation says.
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: max(width, height)
              ] as CFDictionary) else { return nil }
        // The resolution gives the point size (144 dpi is a Retina screenshot), within the scales a capture supports.
        // PNG stores dots per meter, so 144 dpi reads back as 143.99: round the scale to hundredths.
        let dpi = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let scale = dpi.isFinite && dpi > 0 ? min(CaptureDocument.maxScale, max(1, (CGFloat(dpi) / 72 * 100).rounded() / 100)) : 1
        // A bitmap rep keeps the pixel count visible to callers; NSImage(cgImage:size:) reports the point size.
        let bitmap = NSBitmapImageRep(cgImage: image)
        bitmap.size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let result = NSImage(size: bitmap.size)
        result.addRepresentation(bitmap)
        return result
    }

    /// The first page of a PDF, drawn once into a bitmap of bounded size.
    static func image(pdf data: Data) -> NSImage? {
        guard let rep = NSPDFImageRep(data: data), rep.pageCount > 0 else { return nil }
        rep.currentPage = 0
        let size = rep.bounds.size
        guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1, size.width <= 1e6, size.height <= 1e6 else { return nil }
        let scale = min(2, (maxPDFPixels / Double(size.width * size.height)).squareRoot(), 16_384 / Double(max(size.width, size.height)))
        let width = max(1, Int((Double(size.width) * scale).rounded())), height = max(1, Int((Double(size.height) * scale).rounded()))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        // Set before the context exists, so drawing is in points.
        bitmap.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        autoreleasepool {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            rep.draw(in: NSRect(origin: .zero, size: size))
            NSGraphicsContext.restoreGraphicsState()
        }
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }
}

/// The pixels documents were just encoded from, for a few seconds: delivering a capture, pinning it or reading its text
/// right after renders from them instead of decoding the PNG again (8 ms for a 1600 × 1000 pixel selection, about 70 ms
/// for a 5K screen). Matched by the document and its very PNG bytes, so a document whose image changed misses.
/// A quarter turn or a mirror image of a whole capture (Rotate and Flip in the editor).
enum ImageTurn: CaseIterable {
    case left, right, horizontal, vertical

    var title: String {
        switch self {
        case .left: return L("Rotate Left")
        case .right: return L("Rotate Right")
        case .horizontal: return L("Flip Horizontal")
        case .vertical: return L("Flip Vertical")
        }
    }

    var swapsSides: Bool { self == .left || self == .right }
    var mirrors: Bool { self == .horizontal || self == .vertical }

    /// Where point `p` of an image of `size` (bottom-left origin) is afterwards. Pixels map the same way.
    func map(_ p: NSPoint, in size: NSSize) -> NSPoint {
        switch self {
        case .right: return NSPoint(x: p.y, y: size.width - p.x)
        case .left: return NSPoint(x: size.height - p.y, y: p.x)
        case .horizontal: return NSPoint(x: size.width - p.x, y: p.y)
        case .vertical: return NSPoint(x: p.x, y: size.height - p.y)
        }
    }

    /// `image` turned, pixel for pixel. Safe on a background thread.
    func apply(to image: CGImage) -> CGImage? {
        let width = swapsSides ? image.height : image.width, height = swapsSides ? image.width : image.height
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let deep = image.bitsPerComponent > 8
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: deep ? 16 : 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        switch self {
        case .right: context.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w))
        case .left: context.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0))
        case .horizontal: context.concatenate(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0))
        case .vertical: context.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h))
        }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }
}

enum EncodedPixels {
    private struct Entry {
        let id: UUID
        let png: UInt
        /// Held so its bytes' address can't be reused by another PNG while the entry lives.
        let bytes: Data
        let image: CGImage
        let kept: TimeInterval
    }
    private static let lock = NSLock()
    private static var entries: [Entry] = []
    static let lifetime: TimeInterval = 3
    /// Larger images (long scrolling captures) aren't kept.
    static let maxPixels = 16_000_000

    /// Where the PNG's bytes are: copies of the document share them, a document read from disk doesn't.
    private static func address(_ png: Data) -> UInt { png.withUnsafeBytes { UInt(bitPattern: $0.baseAddress) } }

    static func keep(_ image: CGImage, encodedAs png: Data, for id: UUID) {
        guard image.width * image.height <= maxPixels, png.count > 64 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            entries.removeAll { now - $0.kept > lifetime || $0.id == id }
            entries.append(Entry(id: id, png: address(png), bytes: png, image: image, kept: now))
            if entries.count > 2 { entries.removeFirst(entries.count - 2) }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + lifetime + 0.1) { purge() }
    }

    static func image(for id: UUID, encodedAs png: Data) -> CGImage? {
        let now = ProcessInfo.processInfo.systemUptime, bytes = address(png)
        return lock.withLock { entries.first { $0.id == id && $0.png == bytes && now - $0.kept <= lifetime }?.image }
    }

    private static func purge() {
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock { entries.removeAll { now - $0.kept > lifetime } }
    }

    #if DEBUG
    static var countForTesting: Int { lock.withLock { entries.count } }
    #endif
}
