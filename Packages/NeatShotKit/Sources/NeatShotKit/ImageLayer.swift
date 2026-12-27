import Cocoa
import UniformTypeIdentifiers

/// Pictures added over a capture to combine images (`AnnotationTool.image`). A layer keeps its picture in the annotation
/// as a PNG, like the capture itself (no other decoder sees a project's data), and is drawn from a decoded copy.
enum ImageLayer {
    /// The most a layer's file may weigh.
    static let maxBytes = 64 * 1024 * 1024
    /// The longest side a layer keeps; a larger picture is scaled down when it's added.
    static let maxSide = 8000
    private static let decoded: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 24
        return cache
    }()

    /// The pixel size of `data`, from its header; nil when it isn't a picture a layer can hold.
    static func pixelSize(of data: Data) -> CGSize? {
        guard data.count <= maxBytes, let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, max(width, height) <= maxSide else { return nil }
        return CGSize(width: width, height: height)
    }

    /// The layer's picture, decoded once. Keyed by the annotation and its file's length: turning a layer gives it a new ID.
    static func image(for item: AnnotationItem) -> NSImage? {
        guard let data = item.image else { return nil }
        let key = "\(item.id.uuidString)-\(data.count)" as NSString
        if let image = decoded.object(forKey: key) { return image }
        guard pixelSize(of: data) != nil, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        decoded.setObject(image, forKey: key)
        return image
    }

    /// `data` (any picture) as a layer keeps it: an upright PNG as it is, anything else (JPEG, TIFF, HEIC, a photo taken
    /// sideways, a picture over `maxSide`) drawn upright into a PNG.
    static func layerData(from data: Data) -> Data? {
        guard data.count <= maxBytes, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let upright = (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1
        let type = CGImageSourceGetType(source) as String?
        if upright, max(width, height) <= maxSide, type == UTType.png.identifier { return data }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), maxSide)]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return try? CaptureDocument.png(from: image)
    }

    /// An image file as a layer's picture.
    static func layer(contentsOf url: URL) -> Data? {
        guard let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= maxBytes else { return nil }
        return (try? Data(contentsOf: url, options: .mappedIfSafe)).flatMap(layerData)
    }

    private static let fileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier]
    ]

    /// Whether `pasteboard` holds pictures: image files, or image data copied from another app.
    static func canRead(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: fileOptions) || pasteboard.availableType(from: [.png, .tiff]) != nil
    }

    /// The pictures on `pasteboard` as layer files: image files first (up to eight), else image data.
    static func layers(from pasteboard: NSPasteboard) -> [Data] {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: fileOptions) as? [URL], !urls.isEmpty {
            return urls.prefix(8).compactMap(layer(contentsOf:))
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pasteboard.data(forType: type), let layer = layerData(from: data) { return [layer] }
        }
        return []
    }

    /// A layer of `data` centered at `center`, as large as its pixels are on a capture of `pixelsPerPoint`, and no larger
    /// than `limit`, keeping its shape.
    static func item(_ data: Data, centeredAt center: NSPoint, pixelsPerPoint: CGFloat, limit: NSSize) -> AnnotationItem? {
        guard let pixels = pixelSize(of: data) else { return nil }
        let natural = NSSize(width: pixels.width / max(1, pixelsPerPoint), height: pixels.height / max(1, pixelsPerPoint))
        let fit = min(1, limit.width / natural.width, limit.height / natural.height)
        let size = NSSize(width: max(4, (natural.width * fit).rounded()), height: max(4, (natural.height * fit).rounded()))
        let origin = NSPoint(x: (center.x - size.width / 2).rounded(), y: (center.y - size.height / 2).rounded())
        var item = AnnotationItem(tool: .image, color: .white, size: .medium, startPoint: origin,
                                  endPoint: NSPoint(x: origin.x + size.width, y: origin.y + size.height))
        item.image = data
        return item
    }

    /// A layer's file turned like the capture under it, as a PNG.
    static func turned(_ data: Data, _ turn: ImageTurn) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let turned = turn.apply(to: image) else { return nil }
        return try? CaptureDocument.png(from: turned)
    }
}
