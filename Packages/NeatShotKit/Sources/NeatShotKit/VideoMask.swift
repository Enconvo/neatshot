import Cocoa
import CoreImage.CIFilterBuiltins

// Parts of a recording hidden or picked out for a while (`VideoEdit.masks`), and the part of it kept (`VideoEdit.crop`).

// MARK: - Masks

/// A part of the recording, `rect`, blurred or pixelated so what's in it can't be read, or picked out with the rest
/// darkened, from `start` to `end` (seconds of the recording). It's drawn on the recording before the zoom, so it stays
/// on what it covers as the camera moves, but it doesn't follow what scrolls inside the recording.
struct VideoMask: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case blur, pixelate, highlight

        var name: String {
            switch self {
            case .blur: L("Blur")
            case .pixelate: L("Pixelate")
            case .highlight: L("Highlight")
            }
        }

        var symbol: String {
            switch self {
            case .blur: "drop.fill"
            case .pixelate: "checkerboard.rectangle"
            case .highlight: "rectangle.dashed"
            }
        }
    }

    var id = UUID()
    var start: TimeInterval
    var end: TimeInterval
    /// Fractions of the recording, origin top left.
    var rect: CGRect
    var kind = Kind.blur
    /// How strongly, 0…1: how far the blur spreads, how big the blocks are, how dark the rest goes.
    var amount = 0.6

    static let minimumLength: TimeInterval = 0.3
    /// One added by hand.
    static let defaultLength: TimeInterval = 3
    static let defaultRect = CGRect(x: 0.35, y: 0.4, width: 0.3, height: 0.2)
    /// The shortest a side can be, as a fraction of the recording's.
    static let smallest: CGFloat = 0.02
    /// How long a highlight takes to darken the rest, and to let it go. A blur or pixelation comes and goes at once, so
    /// what it hides never shows.
    static let fade: TimeInterval = 0.2

    init(id: UUID = UUID(), start: TimeInterval, end: TimeInterval, rect: CGRect = Self.defaultRect, kind: Kind = .blur, amount: Double = 0.6) {
        self.id = id; self.start = start; self.end = end; self.rect = Self.area(rect); self.kind = kind
        self.amount = amount.isFinite ? min(max(amount, 0), 1) : 0.6
    }

    private enum CodingKeys: String, CodingKey { case id, start, end, rect, kind, amount }

    /// Missing or unknown values read as the defaults; only the times must be there.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: (try? values.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID(),
                  start: try values.decode(Double.self, forKey: .start), end: try values.decode(Double.self, forKey: .end),
                  rect: (try? values.decodeIfPresent(CGRect.self, forKey: .rect)) ?? Self.defaultRect,
                  kind: (try? values.decodeIfPresent(Kind.self, forKey: .kind)) ?? .blur,
                  amount: (try? values.decodeIfPresent(Double.self, forKey: .amount)) ?? 0.6)
    }

    /// `rect` inside the recording, each side at least `smallest`.
    static func area(_ rect: CGRect) -> CGRect {
        let parts = [rect.minX, rect.minY, rect.width, rect.height]
        guard parts.allSatisfy(\.isFinite) else { return defaultRect }
        let rect = rect.standardized
        let width = min(max(rect.width, smallest), 1), height = min(max(rect.height, smallest), 1)
        return CGRect(x: min(max(rect.minX, 0), 1 - width), y: min(max(rect.minY, 0), 1 - height), width: width, height: height)
    }

    /// Masks inside a recording of `duration`, each at least `minimumLength` long, in the order given (later ones are
    /// drawn over earlier ones). Unlike the other parts of the timeline, they may overlap.
    static func normalized(_ masks: [VideoMask], duration: TimeInterval) -> [VideoMask] {
        let total = max(0, duration.isFinite ? duration : 0)
        guard total >= minimumLength else { return [] }
        return masks.compactMap { mask in
            guard mask.start.isFinite, mask.end.isFinite else { return nil }
            var mask = mask
            mask.start = min(max(0, mask.start), total - minimumLength)
            mask.end = min(max(mask.end, mask.start + minimumLength), total)
            mask.rect = area(mask.rect)
            return mask
        }
    }

    /// How much of it shows at `time`: all of it from `start` until `end`, a highlight easing in and out inside that.
    func strength(at time: TimeInterval) -> Double {
        guard time >= start, time < end else { return 0 }
        guard kind == .highlight else { return 1 }
        return VideoCamera.ease(min(time - start, end - time) / Self.fade)
    }

    /// Opaque fallback used when a redaction filter fails, matching `AnnotationRenderer` so unmasked pixels are never exposed.
    static let opaqueFallbackColor = CIColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)

    /// `source` (a frame of the recording, or a smaller copy of one) with the masks showing at `time` drawn on it: blurs
    /// and pixelations first, so a highlight darkens them too.
    static func draw(_ masks: [VideoMask], on source: CIImage, at time: TimeInterval,
                     pixelate: ((CIImage, Float, CGPoint) -> CIImage?)? = nil) -> CIImage {
        let shown = masks.compactMap { mask -> (mask: VideoMask, strength: Double)? in
            let strength = mask.strength(at: time)
            return strength > 0.001 ? (mask, strength) : nil
        }
        let extent = source.extent
        guard !shown.isEmpty, !extent.isInfinite, extent.width >= 1, extent.height >= 1 else { return source }
        let short = min(extent.width, extent.height)
        func pixels(_ rect: CGRect) -> CGRect {
            CGRect(x: extent.minX + rect.minX * extent.width, y: extent.minY + (1 - rect.maxY) * extent.height,
                   width: rect.width * extent.width, height: rect.height * extent.height).integral.intersection(extent)
        }
        let fallback = CIImage(color: Self.opaqueFallbackColor)
        var image = source
        for (mask, _) in shown where mask.kind != .highlight {
            let area = pixels(mask.rect)
            guard area.width >= 1, area.height >= 1 else { continue }
            // Only what's inside is spread, so nothing sharp around it bleeds in and its edge stays straight.
            let inside = image.cropped(to: area).clampedToExtent()
            let covered: CIImage
            if mask.kind == .blur {
                let blurred = inside.applyingGaussianBlur(sigma: Double((0.006 + 0.024 * mask.amount) * short))
                covered = blurred.extent.isEmpty ? fallback : blurred
            } else {
                let scale = Float(max(4, (0.01 + 0.03 * mask.amount) * short))
                let center = CGPoint(x: area.minX, y: area.maxY)
                let output: CIImage?
                if let pixelate {
                    output = pixelate(inside, scale, center)
                } else {
                    let blocks = CIFilter.pixellate()
                    blocks.inputImage = inside
                    blocks.scale = scale
                    blocks.center = center
                    output = blocks.outputImage
                }
                covered = (output.map { $0.extent.isEmpty ? nil : $0 } ?? nil) ?? fallback
            }
            image = covered.cropped(to: area).composited(over: image)
        }
        let highlights = shown.filter { $0.mask.kind == .highlight }
        if !highlights.isEmpty {
            // How much darker the rest looks; Core Image blends in linear light, where that takes more black.
            let darkness = highlights.map { (0.3 + 0.45 * $0.mask.amount) * $0.strength }.max() ?? 0
            let black = 1 - pow(1 - darkness, 2.2)
            let dimmed = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: black)).cropped(to: extent).composited(over: image)
            var picked = CIImage.empty()
            for (mask, _) in highlights {
                let area = pixels(mask.rect)
                let shape = CIFilter.roundedRectangleGenerator()
                shape.extent = area
                shape.radius = Float(min(0.012 * short, min(area.width, area.height) / 2))
                shape.color = .white
                if let output = shape.outputImage { picked = output.cropped(to: area).composited(over: picked) }
            }
            let blend = CIFilter.blendWithAlphaMask()
            blend.inputImage = image
            blend.backgroundImage = dimmed
            blend.maskImage = picked
            image = blend.outputImage ?? dimmed
        }
        return image.cropped(to: extent)
    }
}

// MARK: - Crop

/// The part of the recording kept (`VideoEdit.crop`): fractions of it, origin top left. The canvas is made around it,
/// and zooms and the drawn pointer stay on the same spots of the recording.
enum VideoCrop {
    /// The shortest a side can be cropped to, as a fraction of the recording's.
    static let smallest: CGFloat = 0.1

    /// `crop` inside the recording, each side at least `smallest`; nil for (nearly) all of it.
    static func normalized(_ crop: CGRect?) -> CGRect? {
        guard let crop, [crop.minX, crop.minY, crop.width, crop.height].allSatisfy(\.isFinite) else { return nil }
        let rect = crop.standardized
        let width = min(max(rect.width, smallest), 1), height = min(max(rect.height, smallest), 1)
        let kept = CGRect(x: min(max(rect.minX, 0), 1 - width), y: min(max(rect.minY, 0), 1 - height), width: width, height: height)
        return kept.minX < 0.0005 && kept.minY < 0.0005 && kept.width > 0.9995 && kept.height > 0.9995 ? nil : kept
    }

    /// `crop` on whole pixels of a recording of `size`, origin top left; all of it without one.
    static func pixels(_ crop: CGRect?, of size: CGSize) -> CGRect {
        let whole = CGRect(origin: .zero, size: size)
        guard let crop = normalized(crop), size.width >= 2, size.height >= 2, size.width.isFinite, size.height.isFinite else { return whole }
        let minX = (crop.minX * size.width).rounded(), maxX = max(minX + 2, (crop.maxX * size.width).rounded())
        let minY = (crop.minY * size.height).rounded(), maxY = max(minY + 2, (crop.maxY * size.height).rounded())
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).intersection(whole)
    }

    /// `pixels` as fractions of `size` again: what the renderer keeps, exactly.
    static func kept(_ crop: CGRect?, of size: CGSize) -> CGRect {
        let pixels = pixels(crop, of: size)
        guard size.width >= 1, size.height >= 1, pixels.width >= 1, pixels.height >= 1 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return CGRect(x: pixels.minX / size.width, y: pixels.minY / size.height, width: pixels.width / size.width, height: pixels.height / size.height)
    }
}

extension VideoEdit {
    /// The recording's size in pixels once cropped: what the canvas is made around.
    func shownSize(of source: CGSize) -> CGSize { VideoCrop.pixels(crop, of: source).size }
}
