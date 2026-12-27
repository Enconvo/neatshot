import Cocoa
import CryptoKit

/// Raw values are stored in projects; earlier versions read one they don't know as `auto`.
enum BeautifyRatio: String, Codable, CaseIterable {
    case auto, wide, standard, square
    case classic = "3:2", photo = "5:4", portrait = "4:5", story = "9:16"
    var title: String {
        switch self {
        case .auto: return L("Auto")
        case .wide: return "16:9"
        case .standard: return "4:3"
        case .square: return "1:1"
        case .classic, .photo, .portrait, .story: return rawValue
        }
    }
    var value: CGFloat? {
        switch self {
        case .auto: return nil
        case .wide: return 16.0 / 9.0
        case .standard: return 4.0 / 3.0
        case .square: return 1
        case .classic: return 3.0 / 2.0
        case .photo: return 5.0 / 4.0
        case .portrait: return 4.0 / 5.0
        case .story: return 9.0 / 16.0
        }
    }
}

/// Backgrounds drawn in code: a diagonal gradient under soft glows. No image files, and nothing from another app.
enum BeautifyWallpaper: String, CaseIterable, Codable {
    case aurora, sunset, lagoon, meadow, lilac, graphite

    var title: String {
        switch self {
        case .aurora: return L("Aurora")
        case .sunset: return L("Sunset")
        case .lagoon: return L("Lagoon")
        case .meadow: return L("Meadow")
        case .lilac: return L("Lilac")
        case .graphite: return L("Graphite")
        }
    }

    /// Top-left and bottom-right colors of the gradient.
    private var gradient: (UInt32, UInt32) {
        switch self {
        case .aurora: return (0x16324F, 0x2A1B4A)
        case .sunset: return (0xFFD3A5, 0xF78CA0)
        case .lagoon: return (0xA8E6F0, 0x4A7BD6)
        case .meadow: return (0xE3F5C8, 0x8FCF9E)
        case .lilac: return (0xE7DDFB, 0xF4C6DC)
        case .graphite: return (0x3A3F47, 0x15171B)
        }
    }

    /// Glows: center as a share of the width and height from the bottom-left, radius as a share of the longer side.
    private var glows: [(x: CGFloat, y: CGFloat, radius: CGFloat, color: UInt32, alpha: CGFloat)] {
        switch self {
        case .aurora: return [(0.2, 0.8, 0.7, 0x2BD9A5, 0.55), (0.85, 0.3, 0.6, 0x8A5CF6, 0.5)]
        case .sunset: return [(0.8, 0.85, 0.6, 0xFFE29A, 0.7), (0.15, 0.15, 0.55, 0xF76B8A, 0.45)]
        case .lagoon: return [(0.25, 0.25, 0.65, 0x3FE0D0, 0.5), (0.8, 0.85, 0.5, 0xFFFFFF, 0.35)]
        case .meadow: return [(0.75, 0.8, 0.55, 0xFFF3A8, 0.6), (0.2, 0.2, 0.6, 0x5DBB8A, 0.4)]
        case .lilac: return [(0.2, 0.75, 0.6, 0xB9A4F5, 0.5), (0.85, 0.2, 0.55, 0xFFD6E8, 0.6)]
        case .graphite: return [(0.25, 0.8, 0.7, 0x4C6A92, 0.45), (0.85, 0.15, 0.5, 0x6B4C7A, 0.3)]
        }
    }

    /// The solid color that stands for it: earlier versions, which don't know wallpapers, show it.
    var fallback: String { NSColor(hex: gradient.0).blended(withFraction: 0.5, of: NSColor(hex: gradient.1))?.hexString ?? "#FFFFFF" }

    func draw(in rect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        NSGradient(starting: NSColor(hex: gradient.0), ending: NSColor(hex: gradient.1))?.draw(in: rect, angle: -45)
        let side = max(rect.width, rect.height)
        for glow in glows {
            let color = NSColor(hex: glow.color)
            let center = NSPoint(x: rect.minX + rect.width * glow.x, y: rect.minY + rect.height * glow.y)
            NSGradient(colors: [color.withAlphaComponent(glow.alpha), color.withAlphaComponent(0)])?
                .draw(fromCenter: center, radius: 0, toCenter: center, radius: side * glow.radius, options: [])
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// The picture macOS shows on a desktop, as a Beautify background. The checks swap `url`.
enum DesktopPicture {
    static var url: (NSScreen) -> URL? = { NSWorkspace.shared.desktopImageURL(for: $0) }

    /// Pixels in the picture at `url`, read from its header; nil when it isn't one (a folder of pictures, say).
    static func pixelCount(at url: URL) -> Double? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return Double(width) * Double(height)
    }

    /// The picture at `url`, at most `side` pixels on its longer side. Safe on a background thread.
    static func image(at url: URL, side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: side]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Non-destructive presentation: background, padding, rounded corners and shadow.
/// Stored in the project; the original pixels are never changed.
struct BeautifyStyle: Codable, Equatable {
    var enabled = true
    var background = "#D7EBDF"
    /// Second color of a diagonal gradient.
    var gradientEnd: String?
    var ratio: BeautifyRatio = .auto
    var padding: CGFloat = 64
    var cornerRadius: CGFloat = 12
    /// 0…1
    var shadow: CGFloat = 0.4
    /// 0…8 in reading order: top-left … bottom-right; 4 is centered.
    var alignment = 4
    /// Drawn instead of the colors. `background` holds a color like it for earlier versions.
    var wallpaper: BeautifyWallpaper?
    /// The person's own picture (JPEG, see `backgroundImage(from:)`), drawn to fill the background. Over a wallpaper.
    var image: Data?

    var backgroundColor: NSColor { NSColor(hexString: background) ?? .white }
    var gradientEndColor: NSColor? { gradientEnd.flatMap { NSColor(hexString: $0) } }

    var isValid: Bool {
        (0...400).contains(padding) && (0...200).contains(cornerRadius) && (0...1).contains(shadow) && (0...8).contains(alignment)
            && NSColor(hexString: background) != nil && (gradientEnd == nil || gradientEndColor != nil) && (image?.count ?? 0) <= Self.maxImageBytes
    }

    /// A background picture is at most this large once prepared, well under it in practice.
    static let maxImageBytes = 8_000_000

    /// The style with `wallpaper` as its background.
    func with(_ wallpaper: BeautifyWallpaper) -> BeautifyStyle {
        var style = self
        style.wallpaper = wallpaper
        style.image = nil
        style.background = wallpaper.fallback
        style.gradientEnd = nil
        return style
    }

    /// A picture prepared for the background: at most 2,400 pixels on its longer side, as JPEG, with its average color
    /// for earlier versions. nil when it can't be read.
    static func backgroundImage(from source: CGImage) -> (data: Data, color: String)? {
        let scale = min(1, 2400 / CGFloat(max(source.width, source.height)))
        let width = max(1, Int(CGFloat(source.width) * scale)), height = max(1, Int(CGFloat(source.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        // Transparent parts show white, as on a page.
        context.setFillColor(.white); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85]),
              data.count <= maxImageBytes,
              let average = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        average.interpolationQuality = .medium
        average.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let pixel = average.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let color = NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
        return (data, color.hexString)
    }

    static let backgrounds: [(name: String, hex: String, end: String?)] = [
        (L("Mint"), "#D7EBDF", nil), (L("Warm Gray"), "#E9E4DD", nil), (L("Light Blue"), "#DCE8F7", nil),
        (L("White"), "#FFFFFF", nil), (L("Dark"), "#1F2120", nil),
        (L("Sunrise"), "#FDE2C8", "#F7B4C6"), (L("Ocean"), "#C9E7FF", "#A7B8F8")
    ]

    static let presets: [(name: String, style: BeautifyStyle)] = [
        (L("Social 16:9"), BeautifyStyle(background: "#D7EBDF", ratio: .wide, padding: 64, cornerRadius: 12, shadow: 0.4)),
        (L("Document"), BeautifyStyle(background: "#FFFFFF", ratio: .auto, padding: 32, cornerRadius: 8, shadow: 0.25)),
        (L("Dark Slide"), BeautifyStyle(background: "#1F2120", ratio: .wide, padding: 80, cornerRadius: 14, shadow: 0.5))
    ]

    private enum CodingKeys: String, CodingKey {
        case enabled, background, gradientEnd, ratio, padding, cornerRadius, shadow, alignment, wallpaper, image
    }
}

/// A style saved under a name, beside the built-in presets.
struct BeautifyPreset: Codable, Equatable {
    var name: String
    var style: BeautifyStyle
    /// At most this many are kept.
    static let limit = 12
}

/// The background pictures of the styles settings keep (the default and the saved presets), as files beside the
/// settings rather than in them: UserDefaults reads all it holds at launch, and a picture can weigh megabytes. A file is
/// named for what's in it, so styles with the same picture share one. Projects keep their pictures themselves.
struct BeautifyImageFiles {
    let directory: URL
    private static let cache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 32_000_000
        return cache
    }()

    /// The name of the file holding `data`, written when it isn't there yet; nil when it couldn't be.
    func store(_ data: Data) -> String? {
        let name = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + ".jpg"
        let url = directory.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch { return nil }
        }
        Self.cache.setObject(data as NSData, forKey: url.path as NSString, cost: data.count)
        return name
    }

    /// The picture in the file `name`; nil when it's gone, too large, or `name` isn't one `store` gives.
    func data(named name: String) -> Data? {
        guard Self.isName(name) else { return nil }
        let url = directory.appendingPathComponent(name)
        if let data = Self.cache.object(forKey: url.path as NSString) { return data as Data }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= BeautifyStyle.maxImageBytes,
              let data = try? Data(contentsOf: url) else { return nil }
        Self.cache.setObject(data as NSData, forKey: url.path as NSString, cost: data.count)
        return data
    }

    /// Removes the pictures no style names any more.
    func keep(only names: Set<String>) {
        for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where Self.isName(url.lastPathComponent) && !names.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
            Self.cache.removeObject(forKey: url.path as NSString)
        }
    }

    private static func isName(_ name: String) -> Bool { name.range(of: "^[0-9a-f]{64}\\.jpg$", options: .regularExpression) != nil }

    /// A saved preset as settings keep it. Earlier versions read it as a `BeautifyPreset`, without its picture.
    struct Preset: Codable {
        var name: String
        var style: BeautifyStyle
        var imageFile: String?
    }

    /// `style` as settings keep it: without its picture, which is in the file `file`. When the file can't be written
    /// the picture stays in the style.
    func storing(_ style: BeautifyStyle) -> (style: BeautifyStyle, file: String?) {
        guard let image = style.image, let name = store(image) else { return (style, nil) }
        var kept = style
        kept.image = nil
        return (kept, name)
    }

    /// A style settings kept, with its picture from `file` again. A picture still in the style (an earlier version kept
    /// it there) is used as it is; a picture whose file is gone leaves the color kept beside it.
    func restoring(_ style: BeautifyStyle, from file: String?) -> BeautifyStyle {
        guard style.image == nil, let file, let data = data(named: file) else { return style }
        var restored = style
        restored.image = data
        return restored
    }
}

extension AppSettings {
    /// Where the default's and the presets' background pictures are kept: the app's own settings in Application
    /// Support, any others (the checks') in a temporary folder of their own.
    var beautifyImages: BeautifyImageFiles {
        guard defaults === UserDefaults.standard else {
            let name = "ENShot-tests-backgrounds-\(ProcessInfo.processInfo.processIdentifier)-\(UInt(bitPattern: ObjectIdentifier(defaults).hashValue))"
            return BeautifyImageFiles(directory: FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return BeautifyImageFiles(directory: support.appendingPathComponent("ENShot/Backgrounds", isDirectory: true))
    }

    /// Removes the pictures neither the default nor a saved preset uses any more.
    func keepBeautifyImages() {
        let presets = defaults.data(forKey: "ENShot.BeautifyPresets").flatMap { try? JSONDecoder().decode([BeautifyImageFiles.Preset].self, from: $0) } ?? []
        beautifyImages.keep(only: Set(presets.compactMap(\.imageFile) + [defaults.string(forKey: "ENShot.BeautifyImageFile")].compactMap { $0 }))
    }
}

extension BeautifyStyle {
    /// Missing or unknown values fall back to the defaults, so projects from other versions still open.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? enabled
        background = (try? c.decodeIfPresent(String.self, forKey: .background)) ?? background
        gradientEnd = (try? c.decodeIfPresent(String.self, forKey: .gradientEnd)) ?? nil
        ratio = (try? c.decodeIfPresent(BeautifyRatio.self, forKey: .ratio)) ?? ratio
        padding = (try? c.decodeIfPresent(CGFloat.self, forKey: .padding)) ?? padding
        cornerRadius = (try? c.decodeIfPresent(CGFloat.self, forKey: .cornerRadius)) ?? cornerRadius
        shadow = (try? c.decodeIfPresent(CGFloat.self, forKey: .shadow)) ?? shadow
        alignment = (try? c.decodeIfPresent(Int.self, forKey: .alignment)) ?? alignment
        wallpaper = (try? c.decodeIfPresent(BeautifyWallpaper.self, forKey: .wallpaper)) ?? nil
        image = (try? c.decodeIfPresent(Data.self, forKey: .image)) ?? nil
    }
}

enum BeautifyRenderer {
    /// Output size in points for content of `content` points.
    static func canvasSize(content: NSSize, style: BeautifyStyle) -> NSSize {
        var size = NSSize(width: content.width + style.padding * 2, height: content.height + style.padding * 2)
        if let ratio = style.ratio.value {
            if size.width / size.height > ratio { size.height = size.width / ratio } else { size.width = size.height * ratio }
        }
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    /// Where the content sits on the canvas (points, bottom-left origin).
    static func contentFrame(content: NSSize, canvas: NSSize, style: BeautifyStyle) -> NSRect {
        let column = CGFloat(style.alignment % 3), row = CGFloat(style.alignment / 3)
        let freeX = canvas.width - content.width - style.padding * 2
        let freeY = canvas.height - content.height - style.padding * 2
        // Whole points keep the screenshot on the pixel grid; half-point offsets would resample it blurry.
        let x = (style.padding + freeX * column / 2).rounded(.down)
        let top = (style.padding + freeY * row / 2).rounded(.down)
        return NSRect(x: x, y: canvas.height - top - content.height, width: content.width, height: content.height)
    }

    /// Paints the background and the screenshot's shadow, for both the export and the editor preview.
    /// Shadows ignore the current transform, so `shadowScale` is the number of device units per point
    /// (pixels per point when exporting, the zoom factor in the editor).
    static func drawBackdrop(_ style: BeautifyStyle, canvas: NSRect, content frame: NSRect, shadowScale: CGFloat) {
        drawBackground(style, in: canvas)
        guard style.shadow > 0 else { return }
        let radius = min(style.cornerRadius, min(frame.width, frame.height) / 2)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.65 * style.shadow)
        shadow.shadowBlurRadius = (10 + 34 * style.shadow) * shadowScale
        shadow.shadowOffset = NSSize(width: 0, height: -(4 + 10 * style.shadow) * shadowScale)
        shadow.set()
        style.backgroundColor.setFill()
        NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The background alone: the picture, else the wallpaper, else the color or gradient.
    static func drawBackground(_ style: BeautifyStyle, in canvas: NSRect) {
        if let data = style.image, let image = backgroundImage(data), let context = NSGraphicsContext.current?.cgContext {
            // Fills the canvas, cropped evenly on the longer side.
            let scale = max(canvas.width / CGFloat(image.width), canvas.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            context.saveGState()
            context.clip(to: canvas)
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: canvas.midX - size.width / 2, y: canvas.midY - size.height / 2, width: size.width, height: size.height))
            context.restoreGState()
        } else if let wallpaper = style.wallpaper {
            wallpaper.draw(in: canvas)
        } else if let end = style.gradientEndColor, let gradient = NSGradient(starting: style.backgroundColor, ending: end) {
            gradient.draw(in: canvas, angle: -45)
        } else {
            style.backgroundColor.setFill(); canvas.fill()
        }
    }

    /// Decoded background pictures: the editor draws them on every repaint.
    private static let images: NSCache<NSData, CGImage> = {
        let cache = NSCache<NSData, CGImage>()
        cache.countLimit = 4
        return cache
    }()

    private static func backgroundImage(_ data: Data) -> CGImage? {
        let key = data as NSData
        if let image = images.object(forKey: key) { return image }
        guard let image = NSBitmapImageRep(data: data)?.cgImage else { return nil }
        images.setObject(image, forKey: key)
        return image
    }

    /// Auto Balance: a crop of `image` (in its `logicalSize` points, within `crop`) that leaves the same margin of its own
    /// background on every side of what it shows, keeping `keep` (annotations) inside. nil when the edges aren't one
    /// color, so there are no margins to even out.
    static func balancedCrop(of image: CGImage, logicalSize: NSSize, within crop: CGRect?, keeping keep: [NSRect]) -> CGRect? {
        let bounds = NSRect(origin: .zero, size: logicalSize)
        let area = (crop ?? bounds).intersection(bounds)
        guard area.width >= 8, area.height >= 8 else { return nil }
        // Measured on a copy at most 800 pixels on its longer side.
        let pixelScale = CGFloat(image.width) / max(1, logicalSize.width)
        let source = CGRect(x: area.minX * pixelScale, y: (logicalSize.height - area.maxY) * pixelScale, width: area.width * pixelScale, height: area.height * pixelScale).integral
        guard let part = image.cropping(to: source) else { return nil }
        let factor = min(1, 800 / CGFloat(max(part.width, part.height)))
        let width = max(2, Int(CGFloat(part.width) * factor)), height = max(2, Int(CGFloat(part.height) * factor))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // Rows from the top.
        func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let index = (y * width + x) * 4
            return (Int(pixels[index]), Int(pixels[index + 1]), Int(pixels[index + 2]))
        }
        var edge: [(Int, Int, Int)] = []
        for x in 0..<width { edge.append(pixel(x, 0)); edge.append(pixel(x, height - 1)) }
        for y in 0..<height { edge.append(pixel(0, y)); edge.append(pixel(width - 1, y)) }
        // The background is the edges' most common color; most of the edge has to be it.
        var counts: [Int: Int] = [:]
        for color in edge { counts[(color.0 >> 4) << 8 | (color.1 >> 4) << 4 | color.2 >> 4, default: 0] += 1 }
        guard let common = counts.max(by: { $0.value < $1.value })?.key else { return nil }
        let matching = edge.filter { (($0.0 >> 4) << 8 | ($0.1 >> 4) << 4 | $0.2 >> 4) == common }
        guard matching.count * 10 >= edge.count * 6 else { return nil }
        let background = (matching.reduce(0) { $0 + $1.0 } / matching.count, matching.reduce(0) { $0 + $1.1 } / matching.count,
                          matching.reduce(0) { $0 + $1.2 } / matching.count)
        func isContent(_ x: Int, _ y: Int) -> Bool {
            let color = pixel(x, y)
            return max(abs(color.0 - background.0), abs(color.1 - background.1), abs(color.2 - background.2)) > 24
        }
        var minX = width, maxX = -1, minY = height, maxY = -1
        for y in 0..<height {
            for x in 0..<width where isContent(x, y) {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        // Back to points, one measured pixel wider on each side for what the copy blurred.
        let step = area.width / CGFloat(width), rowStep = area.height / CGFloat(height)
        var content = NSRect(x: area.minX + CGFloat(minX - 1) * step, y: area.maxY - CGFloat(maxY + 2) * rowStep,
                             width: CGFloat(maxX - minX + 3) * step, height: CGFloat(maxY - minY + 3) * rowStep).intersection(area)
        for rect in keep { content = content.union(rect.intersection(area)) }
        let margin = max(0, min(content.minX - area.minX, area.maxX - content.maxX, content.minY - area.minY, area.maxY - content.maxY))
        let balanced = content.insetBy(dx: -margin, dy: -margin).intersection(area).integral.intersection(bounds)
        return balanced.width >= 2 && balanced.height >= 2 ? balanced : nil
    }

    /// Composes `content` (already annotated and cropped) onto the background.
    /// `scale` is the document's pixels per point; by default it's derived from the content.
    static func render(_ content: CGImage, logicalSize: NSSize, style: BeautifyStyle, scale pixelScale: CGFloat? = nil) throws -> CGImage {
        let scale = pixelScale ?? CGFloat(content.width) / max(1, logicalSize.width)
        let canvas = canvasSize(content: logicalSize, style: style)
        let width = Int((canvas.width * scale).rounded()), height = Int((canvas.height * scale).rounded())
        guard width > 0, height > 0, Double(width) * Double(height) <= 150_000_000,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CaptureError.imageUnavailable }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let frame = contentFrame(content: logicalSize, canvas: canvas, style: style)
        drawBackdrop(style, canvas: NSRect(origin: .zero, size: canvas), content: frame, shadowScale: scale)
        let radius = min(style.cornerRadius, min(frame.width, frame.height) / 2)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).addClip()
        context.interpolationQuality = .high
        context.draw(content, in: frame)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { throw CaptureError.imageUnavailable }
        return image
    }
}
