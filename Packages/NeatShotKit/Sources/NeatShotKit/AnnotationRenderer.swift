import Cocoa

/// Pixelated and blurred copies of the base image used by mosaic and blur annotations.
struct RenderAssets {
    /// Medium's, which every mosaic and blur had before `RedactionStrength`.
    var mosaic: NSImage?
    var blur: NSImage?
    /// Light's and Strong's, made only for annotations that use them.
    var mosaics: [RedactionStrength: NSImage] = [:]
    var blurs: [RedactionStrength: NSImage] = [:]

    init(mosaic: NSImage? = nil, blur: NSImage? = nil) {
        self.mosaic = mosaic
        self.blur = blur
    }

    func mosaic(_ strength: RedactionStrength) -> NSImage? { strength == .medium ? mosaic : mosaics[strength] }
    func blur(_ strength: RedactionStrength) -> NSImage? { strength == .medium ? blur : blurs[strength] }
    /// While a preview's image of one strength is still being made, one of another stands in: it hides the pixels too.
    /// An export makes every strength it draws (`make(for:logicalSize:annotations:seed:)`).
    var anyMosaic: NSImage? { mosaic ?? mosaics[.light] ?? mosaics[.strong] }
    var anyBlur: NSImage? { blur ?? blurs[.light] ?? blurs[.strong] }

    mutating func set(mosaic image: NSImage?, _ strength: RedactionStrength) {
        if strength == .medium { mosaic = image } else { mosaics[strength] = image }
    }

    mutating func set(blur image: NSImage?, _ strength: RedactionStrength) {
        if strength == .medium { blur = image } else { blurs[strength] = image }
    }

    /// What `other` has made, added to these.
    mutating func merge(_ other: RenderAssets) {
        if let image = other.mosaic { mosaic = image }
        if let image = other.blur { blur = image }
        mosaics.merge(other.mosaics) { $1 }
        blurs.merge(other.blurs) { $1 }
    }

    /// `seed` shuffles the blocks of the mosaic and the blur (see `pixelated`): a document's ID, so its renderings match,
    /// and nothing that can be read off the image it exports.
    static func make(for image: CGImage, logicalSize: NSSize, needsMosaic: Bool = true, needsBlur: Bool = true, seed: UUID = UUID()) -> RenderAssets {
        make(for: image, logicalSize: logicalSize, mosaics: needsMosaic ? [.medium] : [], blurs: needsBlur ? [.medium] : [], seed: seed)
    }

    /// The mosaics and blurs of the strengths asked for, of the whole image.
    static func make(for image: CGImage, logicalSize: NSSize, mosaics: Set<RedactionStrength>, blurs: Set<RedactionStrength>,
                     seed: UUID = UUID()) -> RenderAssets {
        let scale = CGFloat(image.width) / max(1, logicalSize.width)
        var assets = RenderAssets()
        for strength in mosaics { assets.set(mosaic: pixelated(image, size: logicalSize, block: strength.mosaicBlock * scale, seed: seed), strength) }
        for strength in blurs { assets.set(blur: blurred(image, size: logicalSize, radius: strength.blurRadius * scale, seed: seed), strength) }
        return assets
    }

    /// The blur, made from a fine mosaic (`pixelated`, blocks half the radius) so it can't be undone. A plain Gaussian
    /// blur of text can be partly sharpened again; here what lies inside each block is gone before blurring, and the
    /// blocks are too small to show through it.
    static func blurred(_ image: CGImage, size: NSSize, radius: CGFloat, seed: UUID) -> NSImage? {
        guard let blocks = RedactionBlocks(image, block: radius / 2, seed: seed), let blurred = blocks.blurred(radius: radius, pixels: blocks.extent)
        else { return nil }
        return NSImage(cgImage: blurred, size: size)
    }

    /// What `annotations` draw with, made only where they draw: each mosaic from its blocks (`RedactionImageRep`), and each
    /// blur over its own area. An export of a long capture never makes a full-size mosaic or blur.
    static func make(for image: CGImage, logicalSize: NSSize, annotations: [AnnotationItem], seed: UUID = UUID()) -> RenderAssets {
        let scale = CGFloat(image.width) / max(1, logicalSize.width)
        var assets = RenderAssets()
        for strength in Set(annotations.filter { $0.tool == .mosaic }.map(\.strength)) {
            let blocks = RedactionBlocks(image, block: strength.mosaicBlock * scale, seed: seed)
            assets.set(mosaic: blocks.map { RedactionImageRep.image($0, size: logicalSize) }, strength)
        }
        for strength in Set(annotations.filter { $0.tool == .blur }.map(\.strength)) {
            let radius = strength.blurRadius * scale
            let blocks = RedactionBlocks(image, block: radius / 2, seed: seed)
            assets.set(blur: blocks.map { blocks in
                let areas = annotations.filter { $0.tool == .blur && $0.strength == strength }.map(\.boundingRect)
                return RedactionImageRep.image(blocks, size: logicalSize, parts: areas.map { blocks.blurredPart(radius: radius, around: $0, size: logicalSize) })
            }, strength)
        }
        return assets
    }

    /// The mosaic: blocks of `block` pixels from the top-left corner, whose colors can't be traced back to what they cover.
    /// Plain block averages of text in a known font can be matched to the text that made them. Here each block takes the
    /// average of a random block beside it (or its own), varied by up to a fifth of how much its neighbors differ, so an
    /// area of one color stays that color.
    static func pixelated(_ image: CGImage, size: NSSize, block: CGFloat, seed: UUID) -> NSImage? {
        pixelatedImage(image, block: block, seed: seed).map { NSImage(cgImage: $0, size: size) }
    }

    /// `pixelated`, as pixels the size of `image`.
    static func pixelatedImage(_ image: CGImage, block: CGFloat, seed: UUID) -> CGImage? {
        guard let blocks = RedactionBlocks(image, block: block, seed: seed),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .none
        context.draw(blocks.grid, in: blocks.frame)
        return context.makeImage()
    }
}

/// A mosaic's blocks, a pixel each (see `RenderAssets.pixelated`). Drawn `side` times larger without smoothing, they
/// are the mosaic; the blocks of a whole long capture take a few megabytes, its mosaic hundreds.
struct RedactionBlocks {
    let grid: CGImage
    let side: Int
    /// The image's size, in pixels.
    let width: Int, height: Int

    /// Blocks of `block` pixels from the top-left corner of `image`.
    init?(_ image: CGImage, block: CGFloat, seed: UUID) {
        let side = max(2, Int(block.rounded()))
        let columns = (image.width + side - 1) / side, rows = (image.height + side - 1) / side
        guard columns > 0, rows > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        var averages = [UInt8](repeating: 0, count: columns * rows * 4)
        let averaged = averages.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns * 4,
                                          space: space, bitmapInfo: info) else { return false }
            // Medium is an even average of each block's pixels; high rings at sharp edges.
            context.interpolationQuality = .medium
            // The last row and column of blocks reach past the image: the image stretched over all of them fills that part.
            context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
            let width = CGFloat(image.width) / CGFloat(side), height = CGFloat(image.height) / CGFloat(side)
            context.draw(image, in: CGRect(x: 0, y: CGFloat(rows) - height, width: width, height: height))
            return true
        }
        guard averaged else { return nil }
        var generator = SeededGenerator(seed)
        var blocks = averages
        for row in 0..<rows {
            for column in 0..<columns {
                let source = (min(rows - 1, max(0, row + Int(generator.next() % 3) - 1)) * columns
                    + min(columns - 1, max(0, column + Int(generator.next() % 3) - 1))) * 4
                let target = (row * columns + column) * 4
                let alpha = Int(averages[source + 3])
                for channel in 0..<3 {
                    var low = 255, high = 0
                    for y in max(0, row - 1)...min(rows - 1, row + 1) {
                        for x in max(0, column - 1)...min(columns - 1, column + 1) {
                            let value = Int(averages[(y * columns + x) * 4 + channel])
                            low = min(low, value); high = max(high, value)
                        }
                    }
                    let spread = (high - low) / 5
                    let noise = spread == 0 ? 0 : Int(generator.next() % UInt64(spread * 2 + 1)) - spread
                    blocks[target + channel] = UInt8(max(0, min(alpha, Int(averages[source + channel]) + noise)))
                }
                blocks[target + 3] = UInt8(alpha)
            }
        }
        guard let provider = CGDataProvider(data: Data(blocks) as CFData),
              let grid = CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4, space: space,
                                 bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        self.grid = grid
        self.side = side
        width = image.width
        height = image.height
    }

    var extent: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }
    /// Where the blocks lie, in the image's pixels from its bottom-left corner: the last row and column reach past it.
    var frame: CGRect { CGRect(x: 0, y: height - grid.height * side, width: grid.width * side, height: grid.height * side) }

    /// A Gaussian blur of the blocks drawn full size, over `pixels` of the image: those pixels of the whole image's blur.
    /// Core Image reads only the blocks it needs. Safe on a background thread.
    func blurred(radius: CGFloat, pixels: CGRect) -> CGImage? {
        let blocks = CIImage(cgImage: grid).samplingNearest()
            .transformed(by: CGAffineTransform(translationX: 0, y: frame.minY).scaledBy(x: CGFloat(side), y: CGFloat(side)))
            .cropped(to: extent)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(blocks.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: pixels) else { return nil }
        return Self.context.createCGImage(output, from: pixels, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB), deferred: false)
    }

    /// The blur over `rect`, in points of an image `size` points large, and a pixel past it; nil where it can't be made,
    /// so the blocks show there instead.
    func blurredPart(radius: CGFloat, around rect: NSRect, size: NSSize) -> RedactionImageRep.Part {
        let scale = CGFloat(width) / max(1, size.width)
        let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
            .insetBy(dx: -1, dy: -1).integral.intersection(extent)
        let frame = NSRect(x: pixels.minX / scale, y: pixels.minY / scale, width: pixels.width / scale, height: pixels.height / scale)
        return RedactionImageRep.Part(frame: frame, image: pixels.isEmpty ? nil : blurred(radius: radius, pixels: pixels))
    }

    /// Its own, so a blur made in the background doesn't wait on a capture's filters; it keeps no intermediates.
    private static let context = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
}

/// A mosaic or a blur drawn from its blocks, with blurred parts over them where blurs are (`RedactionBlocks`). It is
/// drawn afresh each time, never cached: a cache would be the full-size copy this avoids.
final class RedactionImageRep: NSImageRep {
    /// Blurred pixels, and where they go in points; with no pixels, the blocks show there.
    struct Part {
        let frame: NSRect
        let image: CGImage?
    }

    let blocks: RedactionBlocks
    let parts: [Part]

    init(blocks: RedactionBlocks, size: NSSize, parts: [Part]) {
        self.blocks = blocks
        self.parts = parts
        super.init()
        self.size = size
        pixelsWide = blocks.width
        pixelsHigh = blocks.height
        hasAlpha = true
    }

    required init?(coder: NSCoder) { nil }

    override func copy(with zone: NSZone? = nil) -> Any { RedactionImageRep(blocks: blocks, size: size, parts: parts) }

    static func image(_ blocks: RedactionBlocks, size: NSSize, parts: [Part] = []) -> NSImage {
        let image = NSImage(size: size)
        image.addRepresentation(RedactionImageRep(blocks: blocks, size: size, parts: parts))
        image.cacheMode = .never
        return image
    }

    override func draw() -> Bool {
        guard let context = NSGraphicsContext.current?.cgContext else { return false }
        let scale = size.width / CGFloat(max(1, blocks.width)), frame = blocks.frame, quality = context.interpolationQuality
        context.saveGState()
        context.clip(to: CGRect(origin: .zero, size: size))
        context.interpolationQuality = .none
        context.draw(blocks.grid, in: CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale))
        context.interpolationQuality = quality
        for part in parts { if let image = part.image { context.draw(image, in: part.frame) } }
        context.restoreGState()
        return true
    }
}

/// SplitMix64: the same numbers for the same seed on every run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(_ seed: UUID) {
        let bytes = withUnsafeBytes(of: seed.uuid) { Array($0) }
        state = bytes[0..<8].reduce(0) { $0 << 8 | UInt64($1) } ^ bytes[8..<16].reduce(0) { $0 << 8 | UInt64($1) }
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Shared by the capture overlay, project editor, and all image exports.
enum AnnotationRenderer {
    /// Draws every annotation in order. Spotlights are combined into one dimmed
    /// layer under the other annotations so marks inside and outside stay bright.
    /// Text shadows ignore the current transform: `shadowScale` is the number of shadow units per point, the zoom
    /// in the editor. AppKit's window and image contexts measure shadows in their own points, so it's 1 for an export.
    static func drawAll(_ items: [AnnotationItem], in bounds: NSRect, assets: RenderAssets, shadowScale: CGFloat = 1) {
        let spotlights = items.filter { $0.tool == .spotlight && $0.boundingRect.width > 1 && $0.boundingRect.height > 1 }
        if !spotlights.isEmpty {
            // Clip out each spotlight in turn: the dim covers what lies outside all of them,
            // so overlapping spotlights stay bright where they overlap.
            NSGraphicsContext.saveGraphicsState()
            for item in spotlights {
                let outside = NSBezierPath(rect: bounds)
                outside.append(item.spotlightShape == .ellipse ? NSBezierPath(ovalIn: item.boundingRect)
                               : NSBezierPath(roundedRect: item.boundingRect, xRadius: 6, yRadius: 6))
                outside.windingRule = .evenOdd
                outside.addClip()
            }
            NSColor(white: 0, alpha: 0.55).setFill()
            bounds.fill(using: .sourceOver)
            NSGraphicsContext.restoreGraphicsState()
        }
        // Counters go over everything else, so a shape drawn later never hides the number of a step.
        for item in items where item.tool != .spotlight && item.tool != .step { draw(item, in: bounds, assets: assets, shadowScale: shadowScale) }
        for item in items where item.tool == .step { draw(item, in: bounds, assets: assets, shadowScale: shadowScale) }
    }

    static func draw(_ item: AnnotationItem, in bounds: NSRect, mosaicImage: NSImage?) {
        draw(item, in: bounds, assets: RenderAssets(mosaic: mosaicImage, blur: nil))
    }

    static func draw(_ item: AnnotationItem, in bounds: NSRect, assets: RenderAssets, shadowScale: CGFloat = 1) {
        switch item.tool {
        case .rectangle, .ellipse:
            let r = item.boundingRect
            guard r.width > 1 || r.height > 1 else { return }
            let path = item.tool == .rectangle ? NSBezierPath(rect: r) : NSBezierPath(ovalIn: r)
            switch item.fill {
            case .none: break
            case .translucent:
                item.color.withAlphaComponent(item.color.alphaComponent * 0.28).setFill()
                path.fill()
            case .solid:
                // A redaction: nothing of what is under it may show through.
                item.color.withAlphaComponent(1).setFill()
                path.fill()
            }
            path.lineWidth = item.strokeWidth
            path.lineJoinStyle = .miter
            (item.fill == .solid ? item.color.withAlphaComponent(1) : item.color).setStroke()
            path.stroke()

        case .arrow:
            let dist = hypot(item.endPoint.x - item.startPoint.x, item.endPoint.y - item.startPoint.y)
            guard dist > 4.0 else { return }
            item.color.setFill()
            item.color.setStroke()
            if item.arrowStyle == .tapered {
                taperedArrowPath(from: item.startPoint, to: item.endPoint, size: item.size, scale: item.strokeScale).fill()
            } else {
                drawLineArrow(item, length: dist)
            }

        case .line:
            guard hypot(item.endPoint.x - item.startPoint.x, item.endPoint.y - item.startPoint.y) > 1 else { return }
            let path = NSBezierPath()
            path.move(to: item.startPoint)
            path.line(to: item.endPoint)
            path.lineWidth = item.strokeWidth
            path.lineCapStyle = .round
            item.color.setStroke()
            path.stroke()

        case .brush:
            guard item.points.count >= 2 else { return }
            let path = createSmoothBrushPath(points: item.points)
            path.lineWidth = item.strokeWidth
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            item.color.setStroke()
            path.stroke()

        case .highlighter:
            guard item.points.count >= 2 else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .multiply
            let path = createSmoothBrushPath(points: item.points)
            path.lineWidth = item.highlighterWidth
            // A band snapped to text ends at the words; a freehand stroke reaches past its ends.
            path.lineCapStyle = item.highlightHeight == nil ? .square : .butt
            path.lineJoinStyle = .round
            item.color.withAlphaComponent(0.42).setStroke()
            path.stroke()
            NSGraphicsContext.restoreGraphicsState()

        case .mosaic:
            if item.isRegion {
                let r = item.boundingRect
                guard r.width > 1, r.height > 1 else { return }
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: r).addClip()
                drawMosaic(assets, item.strength, in: bounds)
                NSGraphicsContext.restoreGraphicsState()
                return
            }
            guard item.points.count >= 2 else { return }
            NSGraphicsContext.saveGraphicsState()
            let strokePath = createSmoothBrushPath(points: item.points)
            let cgPath = bezierPathToCGPath(strokePath)
            let strokedCGPath = cgPath.copy(
                strokingWithWidth: item.size.mosaicBrushWidth,
                lineCap: .round,
                lineJoin: .round,
                miterLimit: 10
            )
            if let ctx = NSGraphicsContext.current?.cgContext {
                ctx.addPath(strokedCGPath)
                ctx.clip()
                drawMosaic(assets, item.strength, in: bounds)
            }
            NSGraphicsContext.restoreGraphicsState()

        case .blur:
            let r = item.boundingRect
            guard r.width > 1, r.height > 1 else { return }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).addClip()
            if let blur = assets.blur(item.strength) ?? assets.anyBlur { blur.draw(in: bounds) }
            else if let mosaic = assets.anyMosaic { mosaic.draw(in: bounds) }
            else { NSColor(white: 0.5, alpha: 1).setFill(); r.fill(using: .sourceOver) }
            NSGraphicsContext.restoreGraphicsState()

        case .spotlight:
            drawAll([item], in: bounds, assets: assets)

        case .text:
            guard !item.text.isEmpty else { return }
            drawText(item, shadowScale: shadowScale)

        case .image:
            let r = item.boundingRect
            guard r.width > 0, r.height > 0, let image = ImageLayer.image(for: item) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()

        case .step:
            let label = item.stepLabel as NSString
            let font = Theme.digits(item.size.fontSize, .semibold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: item.color.perceivedBrightness > 0.65 ? Theme.ink : NSColor.white
            ]
            let labelSize = label.size(withAttributes: attrs)
            let diameter = max(item.size.fontSize + 14.0, labelSize.width + 14.0)
            let circleRect = NSRect(
                x: item.startPoint.x - diameter / 2,
                y: item.startPoint.y - diameter / 2,
                width: diameter,
                height: diameter
            )
            item.color.setFill()
            NSBezierPath(ovalIn: circleRect).fill()
            label.draw(at: NSPoint(
                x: circleRect.midX - labelSize.width / 2,
                y: circleRect.midY - labelSize.height / 2
            ), withAttributes: attrs)
        }
    }

    /// The mosaic image of `strength` within the current clip.
    private static func drawMosaic(_ assets: RenderAssets, _ strength: RedactionStrength, in bounds: NSRect) {
        if let mosaicImg = assets.mosaic(strength) ?? assets.anyMosaic { mosaicImg.draw(in: bounds) }
        else {
            // Filtering can still be in flight: never expose the pixels being redacted.
            NSColor(white: 0.5, alpha: 1).setFill()
            bounds.fill()
        }
    }

    // MARK: Text

    /// The color of a text annotation's letters and of its label or marker band; the inline editors show the same.
    static func textColors(_ item: AnnotationItem) -> (text: NSColor, label: NSColor?) {
        switch item.textStyle {
        case .plain, .outline, .shadow: return (item.color, nil)
        case .white: return (item.color.perceivedBrightness > 0.85 ? Theme.ink : item.color, .white)
        case .block: return (item.color.perceivedBrightness > 0.65 ? Theme.ink : .white, item.color)
        case .marker: return (Theme.ink, item.color.withAlphaComponent(0.45))
        // Dark letters would vanish on the dark label.
        case .mono: return (item.color.perceivedBrightness < 0.3 ? .white : item.color, Theme.ink.withAlphaComponent(0.92))
        }
    }

    /// Around outlined letters and behind shadowed ones: dark for light text, white (a glow) for dark text.
    static func textContrast(_ item: AnnotationItem) -> NSColor {
        item.color.perceivedBrightness > 0.6 ? Theme.ink : .white
    }

    /// Outline width, in percent of the font size, as `NSAttributedString.Key.strokeWidth` takes it: half of it lies
    /// outside the letters.
    static let outlineWidth: CGFloat = 26

    /// The used rectangle of each line of `text` laid out `width` wide as string drawing lays it out, top line first,
    /// in a space whose y grows downward from the top of the text.
    static func lineRects(_ text: String, font: NSFont, width: CGFloat) -> [NSRect] {
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: 1_000_000))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        var rects: [NSRect] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, used, _, _, _ in rects.append(used) }
        return rects
    }

    private static func drawText(_ item: AnnotationItem, shadowScale scale: CGFloat) {
        let box = NSRect(origin: item.startPoint, size: item.textSize)
        let textRect = box.insetBy(dx: item.textInset.width, dy: item.textInset.height)
        let (textColor, label) = textColors(item)
        let font = item.textFont
        if let label, item.textStyle.hasLabel {
            label.setFill()
            NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        } else if let label, item.textStyle == .marker {
            label.setFill()
            for line in lineRects(item.text, font: font, width: item.textWidth == nil ? 100_000 : textRect.width) where line.width > 0 {
                let band = NSRect(x: textRect.minX + line.minX - 3, y: textRect.maxY - line.maxY + 1, width: line.width + 6, height: line.height - 2)
                NSBezierPath(roundedRect: band, xRadius: 2, yRadius: 2).fill()
            }
        }
        let text = item.text as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        switch item.textStyle {
        case .outline:
            context.saveGState()
            context.setLineJoin(.round)
            var outline = attributes
            outline[.strokeColor] = textContrast(item)
            outline[.strokeWidth] = outlineWidth
            text.draw(with: textRect, options: [.usesLineFragmentOrigin], attributes: outline)
            context.restoreGState()
            text.draw(with: textRect, options: [.usesLineFragmentOrigin], attributes: attributes)
        case .shadow:
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -font.pointSize * 0.08 * scale), blur: font.pointSize * 0.3 * scale,
                              color: textContrast(item).withAlphaComponent(0.85).cgColor)
            text.draw(with: textRect, options: [.usesLineFragmentOrigin], attributes: attributes)
            context.restoreGState()
        case .plain, .white, .block, .marker, .mono:
            text.draw(with: textRect, options: [.usesLineFragmentOrigin], attributes: attributes)
        }
    }

    // MARK: Arrows

    /// The head of a line, double or curved arrow: its length along the line and half its width.
    static func arrowHead(for size: StrokeSize) -> (length: CGFloat, halfWidth: CGFloat) {
        let length = size.lineWidth * 3.2 + 8
        return (length, length * 0.5)
    }

    /// How far back from the tip the line meets the head: the head's back edge is notched.
    private static let notch: CGFloat = 0.8

    /// Line, double and curved arrows: a line of even width that ends in the notch of each head.
    private static func drawLineArrow(_ item: AnnotationItem, length: CGFloat) {
        var head = arrowHead(for: item.size)
        head = (head.length * item.strokeScale, head.halfWidth * item.strokeScale)
        // Short arrows get smaller heads, so some line is left between them.
        let share: CGFloat = item.arrowStyle == .double ? 0.4 : 0.6
        if head.length > length * share {
            let factor = length * share / head.length
            head = (head.length * factor, head.halfWidth * factor)
        }
        let start = item.startPoint, end = item.endPoint
        let shaft = NSBezierPath()
        shaft.lineWidth = item.strokeWidth
        shaft.lineCapStyle = .round
        shaft.lineJoinStyle = .round
        if item.arrowStyle == .curved {
            let control = item.curveControlPoint
            func point(_ t: CGFloat) -> NSPoint {
                let u = 1 - t
                return NSPoint(x: u * u * start.x + 2 * u * t * control.x + t * t * end.x, y: u * u * start.y + 2 * u * t * control.y + t * t * end.y)
            }
            /// The curve's parameter where it is `distance` from the tip, found by halving.
            func parameter(back distance: CGFloat) -> CGFloat {
                var low: CGFloat = 0, high: CGFloat = 1
                for _ in 0..<24 {
                    let middle = (low + high) / 2
                    let p = point(middle)
                    if hypot(end.x - p.x, end.y - p.y) > distance { low = middle } else { high = middle }
                }
                return (low + high) / 2
            }
            // The head points along the part of the curve it covers.
            let base = point(parameter(back: head.length))
            let t = parameter(back: head.length * notch)
            shaft.move(to: start)
            // The curve from 0 to t (de Casteljau): its control point moves toward the start.
            shaft.curve(to: point(t), controlPoint1: NSPoint(x: start.x + (control.x - start.x) * t * 2 / 3, y: start.y + (control.y - start.y) * t * 2 / 3),
                        controlPoint2: {
                            let c = NSPoint(x: start.x + (control.x - start.x) * t, y: start.y + (control.y - start.y) * t)
                            let p = point(t)
                            return NSPoint(x: p.x + (c.x - p.x) * 2 / 3, y: p.y + (c.y - p.y) * 2 / 3)
                        }())
            shaft.stroke()
            arrowHeadPath(tip: end, from: base, head: head).fill()
            return
        }
        let ux = (end.x - start.x) / length, uy = (end.y - start.y) / length
        let back = head.length * notch
        let from = item.arrowStyle == .double ? NSPoint(x: start.x + ux * back, y: start.y + uy * back) : start
        shaft.move(to: from)
        shaft.line(to: NSPoint(x: end.x - ux * back, y: end.y - uy * back))
        shaft.stroke()
        arrowHeadPath(tip: end, from: NSPoint(x: end.x - ux, y: end.y - uy), head: head).fill()
        if item.arrowStyle == .double {
            arrowHeadPath(tip: start, from: NSPoint(x: start.x + ux, y: start.y + uy), head: head).fill()
        }
    }

    /// A head with its tip at `tip`, pointing away from `from`.
    private static func arrowHeadPath(tip: NSPoint, from: NSPoint, head: (length: CGFloat, halfWidth: CGFloat)) -> NSBezierPath {
        let dx = tip.x - from.x, dy = tip.y - from.y, distance = max(0.0001, hypot(dx, dy))
        let ux = dx / distance, uy = dy / distance
        func at(_ along: CGFloat, _ across: CGFloat) -> NSPoint {
            NSPoint(x: tip.x + ux * along - uy * across, y: tip.y + uy * along + ux * across)
        }
        let path = NSBezierPath()
        path.move(to: tip)
        path.line(to: at(-head.length, head.halfWidth))
        path.line(to: at(-head.length * notch, 0))
        path.line(to: at(-head.length, -head.halfWidth))
        path.close()
        return path
    }

    /// A filled arrow that widens from a thin tail to its head.
    private static func taperedArrowPath(from start: NSPoint, to end: NSPoint, size: StrokeSize, scale: CGFloat = 1) -> NSBezierPath {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        let angle = atan2(dy, dx)

        // Head length, head, neck and tail half widths of each size; a continuous width (`AnnotationItem.lineWidth`)
        // scales them all.
        let shape: (head: CGFloat, headHalf: CGFloat, neckHalf: CGFloat, tailHalf: CGFloat)
        switch size {
        case .small: shape = (14.0, 6.5, 2.2, 0.8)
        case .medium: shape = (20.0, 9.5, 3.5, 1.2)
        case .large: shape = (28.0, 13.5, 5.2, 1.8)
        }
        let headLength = min(shape.head * scale, length * 0.45)
        let headHalfWidth = shape.headHalf * scale, neckHalfWidth = shape.neckHalf * scale, tailHalfWidth = shape.tailHalf * scale

        let neckX = length - headLength
        let flareBackX = length - headLength * 1.15

        // Define arrow in local coordinates along +X axis from (0,0) to (length,0)
        let localPoints: [NSPoint] = [
            NSPoint(x: 0, y: tailHalfWidth),
            NSPoint(x: neckX, y: neckHalfWidth),
            NSPoint(x: flareBackX, y: headHalfWidth),
            NSPoint(x: length, y: 0),
            NSPoint(x: flareBackX, y: -headHalfWidth),
            NSPoint(x: neckX, y: -neckHalfWidth),
            NSPoint(x: 0, y: -tailHalfWidth)
        ]

        let cosA = cos(angle)
        let sinA = sin(angle)

        let path = NSBezierPath()
        for (i, pt) in localPoints.enumerated() {
            let rx = start.x + pt.x * cosA - pt.y * sinA
            let ry = start.y + pt.x * sinA + pt.y * cosA
            if i == 0 {
                path.move(to: NSPoint(x: rx, y: ry))
            } else {
                path.line(to: NSPoint(x: rx, y: ry))
            }
        }
        path.close()
        return path
    }

    private static func createSmoothBrushPath(points: [NSPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 2 {
            path.line(to: points[1])
            return path
        }
        for i in 1..<points.count {
            let prev = points[i - 1]
            let curr = points[i]
            let mid = NSPoint(x: (prev.x + curr.x) / 2.0, y: (prev.y + curr.y) / 2.0)
            path.curve(to: mid, controlPoint1: prev, controlPoint2: prev)
        }
        if let last = points.last {
            path.line(to: last)
        }
        return path
    }

    private static func bezierPathToCGPath(_ bezierPath: NSBezierPath) -> CGPath {
        let path = CGMutablePath()
        var points = [CGPoint](repeating: .zero, count: 3)
        for i in 0..<bezierPath.elementCount {
            let type = bezierPath.element(at: i, associatedPoints: &points)
            switch type {
            case .moveTo:
                path.move(to: points[0])
            case .lineTo:
                path.addLine(to: points[0])
            case .curveTo, .cubicCurveTo:
                path.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .quadraticCurveTo:
                path.addQuadCurve(to: points[1], control: points[0])
            case .closePath:
                path.closeSubpath()
            @unknown default:
                break
            }
        }
        return path
    }

}
