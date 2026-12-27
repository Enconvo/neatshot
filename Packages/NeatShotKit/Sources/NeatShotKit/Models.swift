import Cocoa

// MARK: - Annotation Tool Types
/// Raw values are persisted in .enshot projects; append new tools, never renumber.
enum AnnotationTool: Int, CaseIterable, Codable {
    case rectangle = 0
    case ellipse
    case arrow
    case brush
    case mosaic
    case text
    case step
    case highlighter
    case blur
    case spotlight
    case line
    /// A picture over the capture, to combine images (`ImageLayer`). Not a drawing tool: it's dropped, pasted or chosen.
    case image

    /// Toolbar order from the design: R E A L P H M B T S F.
    static let toolbarOrder: [AnnotationTool] = [.rectangle, .ellipse, .arrow, .line, .brush, .highlighter, .mosaic, .blur, .text, .step, .spotlight]

    var title: String {
        switch self {
        case .rectangle:   return L("Rectangle")
        case .ellipse:     return L("Ellipse")
        case .arrow:       return L("Arrow")
        case .line:        return L("Line")
        case .brush:       return L("Pen")
        case .highlighter: return L("Highlighter")
        case .mosaic:      return L("Mosaic")
        case .blur:        return L("Blur")
        case .text:        return L("Text")
        case .step:        return L("Step")
        case .spotlight:   return L("Spotlight")
        case .image:       return L("Image")
        }
    }

    var symbolName: String {
        switch self {
        case .rectangle:   return "rectangle"
        case .ellipse:     return "circle"
        case .arrow:       return "arrow.up.right"
        case .line:        return "line.diagonal"
        case .brush:       return "scribble"
        case .highlighter: return "highlighter"
        case .mosaic:      return "checkerboard.rectangle"
        case .blur:        return "drop.halffull"
        case .text:        return "textformat"
        case .step:        return "1.circle"
        case .spotlight:   return "light.max"
        case .image:       return "photo"
        }
    }

    var shortcut: String? {
        switch self {
        case .rectangle:   return "r"
        case .ellipse:     return "e"
        case .arrow:       return "a"
        case .line:        return "l"
        case .brush:       return "p"
        case .highlighter: return "h"
        case .mosaic:      return "m"
        case .blur:        return "b"
        case .text:        return "t"
        case .step:        return "s"
        case .spotlight:   return "f"
        case .image:       return nil
        }
    }

    var tooltip: String {
        guard let shortcut = shortcut else { return title }
        return "\(title) \(shortcut.uppercased())"
    }

    var supportsColorSelection: Bool { ![.mosaic, .blur, .spotlight, .image].contains(self) }
    /// Rectangle and ellipse can be a stroke, a translucent fill or a solid fill.
    var supportsFill: Bool { self == .rectangle || self == .ellipse }
    /// Tools defined by a dragged rectangle (a mosaic can be one too, see `AnnotationItem.isRegion`).
    var isRegion: Bool { [.rectangle, .ellipse, .blur, .spotlight, .image].contains(self) }
    /// Tools defined by a freehand stroke.
    var isStroke: Bool { [.brush, .highlighter, .mosaic].contains(self) }
    /// Tools defined by two end points.
    var isSegment: Bool { self == .arrow || self == .line }
}

// MARK: - Styles
// Raw values are persisted in .enshot projects; append new cases, never renumber.

/// How an arrow is drawn.
enum ArrowStyle: Int, CaseIterable, Codable {
    /// A filled arrow that widens from a thin tail to its head.
    case tapered = 0
    /// A line of even width with a head.
    case line
    /// A line with a head at both ends.
    case double
    /// A line that bends, with a head.
    case curved

    var title: String {
        switch self {
        case .tapered: return L("Tapered Arrow")
        case .line: return L("Line Arrow")
        case .double: return L("Double Arrow")
        case .curved: return L("Curved Arrow")
        }
    }
}

/// Inside of a rectangle or ellipse.
enum FillStyle: Int, CaseIterable, Codable {
    case none = 0
    /// The color at 28% over the screenshot.
    case translucent
    /// The color at full strength: covers what is under it.
    case solid

    var title: String {
        switch self {
        case .none: return L("Stroke")
        case .translucent: return L("Translucent Fill")
        case .solid: return L("Solid Fill")
        }
    }
}

/// What a mosaic is drawn with.
enum MosaicShape: Int, CaseIterable, Codable {
    case brush = 0
    case rectangle

    var title: String { self == .brush ? L("Mosaic Brush") : L("Mosaic Rectangle") }
}

/// How strongly a mosaic or a blur hides what it covers. Medium is what every one had before there was a choice.
enum RedactionStrength: Int, CaseIterable, Codable {
    case light = 0
    case medium
    case strong

    var title: String {
        switch self {
        case .light: return L("Light [strength]")
        case .medium: return L("Medium")
        case .strong: return L("Strong")
        }
    }

    /// A mosaic's blocks, in points. Light's are two thirds of Medium's, never under half.
    var mosaicBlock: CGFloat {
        switch self {
        case .light: return 12
        case .medium: return 18
        case .strong: return 28
        }
    }

    /// A blur's radius, in points. It's made from a mosaic with blocks half as wide (`RenderAssets.blurred`), so Light
    /// can't be sharpened back either.
    var blurRadius: CGFloat {
        switch self {
        case .light: return 9
        case .medium: return 14
        case .strong: return 22
        }
    }
}

/// What a spotlight keeps bright.
enum SpotlightShape: Int, CaseIterable, Codable {
    case rectangle = 0
    case ellipse

    var title: String { self == .rectangle ? L("Rectangle") : L("Ellipse") }
}

/// How a step counter is labeled.
enum StepStyle: Int, CaseIterable, Codable {
    case numbers = 0
    case capitals
    case lowercase

    var title: String {
        switch self {
        case .numbers: return L("Numbers")
        case .capitals: return L("Capital Letters")
        case .lowercase: return L("Lowercase Letters")
        }
    }

    /// 1, 2, 3 … or A … Z, AA, AB …
    func label(_ number: Int) -> String {
        guard self != .numbers, number > 0 else { return "\(number)" }
        var value = number, letters = ""
        while value > 0 {
            value -= 1
            letters = String(UnicodeScalar(UInt8(65 + value % 26))) + letters
            value /= 26
        }
        return self == .capitals ? letters : letters.lowercased()
    }
}

/// How text annotations look. The first three are the `TextBackground`s of earlier versions.
enum TextStyle: Int, CaseIterable, Codable {
    case plain = 0
    /// On a white label.
    case white
    /// On a label of the text's color.
    case block
    /// With a contrasting outline around the letters.
    case outline
    /// With a soft shadow (a glow behind dark text).
    case shadow
    /// Dark text over a highlighter-like band of the color.
    case marker
    /// Monospaced letters of the color on a dark label, like code.
    case mono

    init(_ background: TextBackground) { self = TextStyle(rawValue: background.rawValue) ?? .plain }

    var title: String {
        switch self {
        case .plain: return L("Plain")
        case .white: return L("White")
        case .block: return L("Color Block")
        case .outline: return L("Outlined")
        case .shadow: return L("Shadow")
        case .marker: return L("Marker")
        case .mono: return L("Mono")
        }
    }

    /// Drawn on a label, with padding around the text.
    var hasLabel: Bool { self == .white || self == .block || self == .mono }
}

// MARK: - Stroke / Font Size Level
enum StrokeSize: Int, CaseIterable, Codable {
    case small = 0
    case medium = 1
    case large = 2

    var title: String {
        switch self {
        case .small: return L("Thin")
        case .medium: return L("Medium")
        case .large: return L("Thick")
        }
    }

    var lineWidth: CGFloat {
        switch self {
        case .small:  return 2.0
        case .medium: return 4.0
        case .large:  return 8.0
        }
    }

    var mosaicBrushWidth: CGFloat {
        switch self {
        case .small:  return 12.0
        case .medium: return 22.0
        case .large:  return 36.0
        }
    }

    var highlighterWidth: CGFloat {
        switch self {
        case .small:  return 12.0
        case .medium: return 20.0
        case .large:  return 30.0
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .small:  return 14.0
        case .medium: return 20.0
        case .large:  return 28.0
        }
    }

    var dotDiameter: CGFloat {
        switch self {
        case .small:  return 6.0
        case .medium: return 10.0
        case .large:  return 14.0
        }
    }
}

/// What a tool draws with next in the editor: the color, size and options last chosen for it
/// (`AppSettings.annotationToolStyles`). A field left nil is the editor's own.
struct AnnotationToolStyle: Codable, Equatable {
    /// "#RRGGBB".
    var color: String?
    var size: StrokeSize?
    /// Text only: a size in points of its own.
    var fontSize: CGFloat?
    var fill: FillStyle?
    var arrowStyle: ArrowStyle?
    var textStyle: TextStyle?
    var stepStyle: StepStyle?
    var mosaicShape: MosaicShape?
    var spotlightShape: SpotlightShape?
    /// Mosaic and blur.
    var strength: RedactionStrength?
}

/// Backing drawn behind text annotations: what projects stored before `TextStyle`.
enum TextBackground: Int, CaseIterable, Codable {
    case none = 0, white, block
    var title: String {
        switch self {
        case .none: return L("None")
        case .white: return L("White")
        case .block: return L("Color Block")
        }
    }
}

// MARK: - Annotation Item Model
struct AnnotationItem: Codable {
    var id = UUID()
    var tool: AnnotationTool
    var color: NSColor
    var size: StrokeSize
    /// Start & end points (in view coordinates) for region tools and arrows
    var startPoint: NSPoint
    var endPoint: NSPoint
    /// Points array for freehand strokes (pen, highlighter, mosaic)
    var points: [NSPoint]
    /// Text string for text annotations (may contain line breaks)
    var text: String
    /// Sequential label used only by the step tool.
    var stepNumber: Int
    /// Rectangle and ellipse.
    var fill: FillStyle = .none
    /// Any fill, translucent or solid.
    var filled: Bool {
        get { fill != .none }
        set { fill = newValue ? (fill == .none ? .translucent : fill) : .none }
    }
    var arrowStyle: ArrowStyle = .tapered
    /// Curved arrows: how far the middle bends out, as a share of the length, to the left of the arrow's direction
    /// when positive. nil is `defaultCurve`.
    var curve: CGFloat?
    var mosaicShape: MosaicShape = .brush
    var spotlightShape: SpotlightShape = .rectangle
    var stepStyle: StepStyle = .numbers
    var textStyle: TextStyle = .plain
    /// Mosaic and blur.
    var strength: RedactionStrength = .medium
    /// Text: the width of its box, which the text wraps in; nil grows with the text.
    var textWidth: CGFloat?
    /// Text: its size in points, set with the font size stepper; nil is the size's (`StrokeSize.fontSize`).
    var fontSize: CGFloat?
    /// A highlighter snapped to a line of text (`SmartHighlighter`): the band's height, in place of the size's.
    var highlightHeight: CGFloat?
    /// An image layer's picture, a PNG (`ImageLayer`).
    var image: Data?
    /// A stroke width in points chosen on a continuous scale (the embedded toolbar's slider), in place of the size's.
    var lineWidth: CGFloat?
    /// The width strokes are drawn with: `lineWidth`, or the size's.
    var strokeWidth: CGFloat { lineWidth ?? size.lineWidth }
    /// How much a continuous `lineWidth` scales what the size draws (arrow heads), 1 without one.
    var strokeScale: CGFloat { lineWidth.map { $0 / size.lineWidth } ?? 1 }
    /// The widths `lineWidth` may have.
    static let lineWidths: ClosedRange<CGFloat> = 0.5...40

    static let defaultCurve: CGFloat = 0.3
    /// Text boxes are never narrower.
    static let minimumTextWidth: CGFloat = 40
    /// The font sizes text may have, in points.
    static let fontSizes: ClosedRange<CGFloat> = 8...160

    /// How wide a highlighter stroke is: the height of a snapped band, else the size's width.
    var highlighterWidth: CGFloat { highlightHeight ?? size.highlighterWidth }

    var textBackground: TextBackground {
        get { TextBackground(rawValue: textStyle.rawValue) ?? .none }
        set { textStyle = TextStyle(newValue) }
    }

    init(
        tool: AnnotationTool,
        color: NSColor,
        size: StrokeSize,
        startPoint: NSPoint = .zero,
        endPoint: NSPoint = .zero,
        points: [NSPoint] = [],
        text: String = "",
        stepNumber: Int = 0,
        filled: Bool = false,
        textBackground: TextBackground = .none,
        fill: FillStyle? = nil,
        arrowStyle: ArrowStyle = .tapered,
        mosaicShape: MosaicShape = .brush,
        spotlightShape: SpotlightShape = .rectangle,
        stepStyle: StepStyle = .numbers,
        textStyle: TextStyle? = nil,
        textWidth: CGFloat? = nil
    ) {
        self.tool = tool
        self.color = color
        self.size = size
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.points = points
        self.text = text
        self.stepNumber = stepNumber
        self.fill = fill ?? (filled ? .translucent : .none)
        self.arrowStyle = arrowStyle
        self.mosaicShape = mosaicShape
        self.spotlightShape = spotlightShape
        self.stepStyle = stepStyle
        self.textStyle = textStyle ?? TextStyle(textBackground)
        self.textWidth = textWidth
    }

    /// A mosaic drawn as a rectangle is a region like the tools that always are.
    var isRegion: Bool { tool.isRegion || (tool == .mosaic && mosaicShape == .rectangle) }
    var isStroke: Bool { tool.isStroke && !isRegion }

    /// The label of a step counter.
    var stepLabel: String { stepStyle.label(stepNumber) }

    /// The bend of a curved arrow in effect; 0 for any other.
    var effectiveCurve: CGFloat { tool == .arrow && arrowStyle == .curved ? curve ?? Self.defaultCurve : 0 }

    /// Control point of a curved arrow's quadratic curve.
    var curveControlPoint: NSPoint {
        let dx = endPoint.x - startPoint.x, dy = endPoint.y - startPoint.y, bend = effectiveCurve
        return NSPoint(x: (startPoint.x + endPoint.x) / 2 - dy * bend, y: (startPoint.y + endPoint.y) / 2 + dx * bend)
    }

    /// Where a curved arrow's curve passes halfway: its bend handle.
    var curveMidpoint: NSPoint {
        let control = curveControlPoint
        return NSPoint(x: (startPoint.x + 2 * control.x + endPoint.x) / 4, y: (startPoint.y + 2 * control.y + endPoint.y) / 4)
    }

    /// The bend that puts a curved arrow's middle at `point`, measured across the line between its ends.
    func curve(through point: NSPoint) -> CGFloat {
        let dx = endPoint.x - startPoint.x, dy = endPoint.y - startPoint.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 1 else { return 0 }
        let offset = (point.x - (startPoint.x + endPoint.x) / 2) * -dy + (point.y - (startPoint.y + endPoint.y) / 2) * dx
        // The middle of the curve is half as far out as its control point.
        return max(-2, min(2, 2 * offset / lengthSquared))
    }

    var boundingRect: NSRect {
        let minX = min(startPoint.x, endPoint.x)
        let minY = min(startPoint.y, endPoint.y)
        let maxX = max(startPoint.x, endPoint.x)
        let maxY = max(startPoint.y, endPoint.y)
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private enum CodingKeys: String, CodingKey {
        case id, tool, color, size, startPoint, endPoint, points, text, stepNumber, filled, textBackground
        case fill, arrowStyle, curve, mosaicShape, spotlightShape, stepStyle, textStyle, textWidth, fontSize, highlightHeight, image, strength, lineWidth
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        tool = try c.decode(AnnotationTool.self, forKey: .tool)
        size = try c.decode(StrokeSize.self, forKey: .size)
        let rgba = try c.decode([Double].self, forKey: .color)
        guard rgba.count == 4, rgba.allSatisfy({ $0.isFinite }) else { throw CaptureError.invalidProject }
        // Color conversion can land a hair outside 0…1; clamp rather than refuse the whole project.
        let unit = rgba.map { min(1, max(0, $0)) }
        color = NSColor(srgbRed: unit[0], green: unit[1], blue: unit[2], alpha: unit[3])
        startPoint = try c.decode(NSPoint.self, forKey: .startPoint)
        endPoint = try c.decode(NSPoint.self, forKey: .endPoint)
        points = try c.decode([NSPoint].self, forKey: .points)
        text = try c.decode(String.self, forKey: .text)
        stepNumber = try c.decode(Int.self, forKey: .stepNumber)
        let filled = try c.decodeIfPresent(Bool.self, forKey: .filled) ?? false
        let background = try c.decodeIfPresent(TextBackground.self, forKey: .textBackground) ?? .none
        // Styles added later: a value from a newer version reads as what the older keys say.
        fill = (try? c.decodeIfPresent(FillStyle.self, forKey: .fill)) ?? nil ?? (filled ? .translucent : .none)
        textStyle = (try? c.decodeIfPresent(TextStyle.self, forKey: .textStyle)) ?? nil ?? TextStyle(background)
        arrowStyle = (try? c.decodeIfPresent(ArrowStyle.self, forKey: .arrowStyle)) ?? nil ?? .tapered
        mosaicShape = (try? c.decodeIfPresent(MosaicShape.self, forKey: .mosaicShape)) ?? nil ?? .brush
        spotlightShape = (try? c.decodeIfPresent(SpotlightShape.self, forKey: .spotlightShape)) ?? nil ?? .rectangle
        stepStyle = (try? c.decodeIfPresent(StepStyle.self, forKey: .stepStyle)) ?? nil ?? .numbers
        strength = (try? c.decodeIfPresent(RedactionStrength.self, forKey: .strength)) ?? .medium
        curve = try c.decodeIfPresent(CGFloat.self, forKey: .curve)
        textWidth = try c.decodeIfPresent(CGFloat.self, forKey: .textWidth)
        fontSize = try c.decodeIfPresent(CGFloat.self, forKey: .fontSize)
        highlightHeight = try c.decodeIfPresent(CGFloat.self, forKey: .highlightHeight)
        lineWidth = try c.decodeIfPresent(CGFloat.self, forKey: .lineWidth)
        if let lineWidth, !(lineWidth.isFinite && Self.lineWidths.contains(lineWidth)) { throw CaptureError.invalidProject }
        // A layer's picture is checked from its header: a PNG no larger than a layer may be.
        image = try tool == .image ? c.decode(Data.self, forKey: .image) : nil
        if let image, ImageLayer.pixelSize(of: image) == nil { throw CaptureError.invalidProject }
        if let curve, !(curve.isFinite && abs(curve) <= 2) { throw CaptureError.invalidProject }
        if let textWidth, !(textWidth.isFinite && (1...1_000_000).contains(textWidth)) { throw CaptureError.invalidProject }
        if let fontSize, !(fontSize.isFinite && Self.fontSizes.contains(fontSize)) { throw CaptureError.invalidProject }
        if let highlightHeight, !(highlightHeight.isFinite && (1...100_000).contains(highlightHeight)) { throw CaptureError.invalidProject }
        // Step numbers are incremented when adding the next step; a huge value would overflow.
        guard points.count <= 100_000, text.count <= 100_000, (0...100_000).contains(stepNumber),
              ([startPoint, endPoint] + points).allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) < 1_000_000 && abs($0.y) < 1_000_000 }) else {
            throw CaptureError.invalidProject
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(tool, forKey: .tool)
        let rgb = color.usingColorSpace(.sRGB) ?? .black
        try c.encode([rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent].map { min(1, max(0, $0)) }, forKey: .color)
        try c.encode(size, forKey: .size)
        try c.encode(startPoint, forKey: .startPoint)
        try c.encode(endPoint, forKey: .endPoint)
        try c.encode(points, forKey: .points)
        try c.encode(text, forKey: .text)
        try c.encode(stepNumber, forKey: .stepNumber)
        // Earlier versions read `filled` and `textBackground` and skip the keys they don't know.
        if filled { try c.encode(filled, forKey: .filled) }
        if fill == .solid { try c.encode(fill, forKey: .fill) }
        if textBackground != .none { try c.encode(textBackground, forKey: .textBackground) }
        // The styles `textBackground` can't say; earlier versions draw them plain.
        if textStyle != .plain && textBackground == .none { try c.encode(textStyle, forKey: .textStyle) }
        if arrowStyle != .tapered { try c.encode(arrowStyle, forKey: .arrowStyle) }
        if let curve { try c.encode(curve, forKey: .curve) }
        if mosaicShape != .brush { try c.encode(mosaicShape, forKey: .mosaicShape) }
        if spotlightShape != .rectangle { try c.encode(spotlightShape, forKey: .spotlightShape) }
        if stepStyle != .numbers { try c.encode(stepStyle, forKey: .stepStyle) }
        if strength != .medium { try c.encode(strength, forKey: .strength) }
        if let textWidth { try c.encode(textWidth, forKey: .textWidth) }
        if let fontSize { try c.encode(fontSize, forKey: .fontSize) }
        if let highlightHeight { try c.encode(highlightHeight, forKey: .highlightHeight) }
        if let image { try c.encode(image, forKey: .image) }
        if let lineWidth { try c.encode(lineWidth, forKey: .lineWidth) }
    }

    func translated(x: CGFloat, y: CGFloat) -> AnnotationItem {
        var item = self
        item.startPoint.x += x; item.startPoint.y += y
        item.endPoint.x += x; item.endPoint.y += y
        item.points = points.map { NSPoint(x: $0.x + x, y: $0.y + y) }
        return item
    }

    /// Scaled with the image under it, `x` and `y` times along each axis (Resize…). Lines and type keep their size;
    /// text keeps the place of its top-left corner, and the width it wraps at scales.
    func scaled(x: CGFloat, y: CGFloat) -> AnnotationItem {
        var item = self
        func scale(_ point: NSPoint) -> NSPoint { NSPoint(x: point.x * x, y: point.y * y) }
        item.endPoint = scale(endPoint)
        item.points = points.map(scale)
        if tool == .text {
            let top = (startPoint.y + textSize.height) * y
            item.textWidth = textWidth.map { max(Self.minimumTextWidth, $0 * x) }
            item.startPoint = NSPoint(x: startPoint.x * x, y: top - item.textSize.height)
        } else {
            item.startPoint = scale(startPoint)
        }
        item.highlightHeight = highlightHeight.map { min(100_000, max(1, $0 * y)) }
        return item
    }

    /// Moved with the image under it when that is turned or mirrored, `size` being the image's size before.
    /// Text stays upright, its box centered where it was; a mirrored arrow bends the other way.
    func turned(_ turn: ImageTurn, in size: NSSize) -> AnnotationItem {
        var item = self
        if tool == .text {
            let box = NSRect(origin: startPoint, size: textSize)
            let center = turn.map(NSPoint(x: box.midX, y: box.midY), in: size)
            item = translated(x: center.x - box.midX, y: center.y - box.midY)
        } else {
            item.startPoint = turn.map(startPoint, in: size)
            item.endPoint = turn.map(endPoint, in: size)
            item.points = points.map { turn.map($0, in: size) }
        }
        if turn.mirrors, let curve { item.curve = -curve }
        // A picture turns with the capture. It's a new picture, so it gets a new ID (`ImageLayer.image(for:)`).
        if let image, let turned = ImageLayer.turned(image, turn) { item.image = turned; item.id = UUID() }
        return item
    }

    /// Short description for layer lists and accessibility.
    var displayName: String {
        switch tool {
        case .text: return L("Text “%@”", String(text.replacingOccurrences(of: "\n", with: " ").prefix(24)))
        case .step: return stepStyle == .numbers ? L("Step %d", stepNumber) : L("Step %@", stepLabel)
        default: return tool.title
        }
    }

    /// Text: its size in points.
    var textFontSize: CGFloat { fontSize ?? size.fontSize }
    var textFont: NSFont {
        textStyle == .mono ? Theme.mono(textFontSize, .medium) : Theme.font(textFontSize, .medium)
    }

    /// Space between a label's edge and its text.
    var textInset: NSSize { textStyle.hasLabel ? NSSize(width: 6, height: 4) : .zero }

    /// Size of the text block including its background padding. A box of `textWidth` keeps that width.
    var textSize: NSSize {
        let inset = textInset
        let wrap = textWidth.map { max(1, $0 - inset.width * 2) } ?? 100_000
        let measured = (text as NSString).boundingRect(with: NSSize(width: wrap, height: 100_000),
            options: [.usesLineFragmentOrigin], attributes: [.font: textFont]).size
        return NSSize(width: textWidth ?? ceil(measured.width) + inset.width * 2, height: ceil(measured.height) + inset.height * 2)
    }

    /// Half the width of an arrow's head, or of a line: how far it reaches beside its end points.
    var segmentReach: CGFloat {
        guard tool == .arrow else { return strokeWidth / 2 }
        return (arrowStyle == .tapered ? [6.5, 9.5, 13.5][size.rawValue] : AnnotationRenderer.arrowHead(for: size).halfWidth) * strokeScale
    }

    /// The points a curved arrow's curve passes through.
    var curvePoints: [NSPoint] {
        let control = curveControlPoint
        return (0...24).map { step in
            let t = CGFloat(step) / 24, u = 1 - t
            return NSPoint(x: u * u * startPoint.x + 2 * u * t * control.x + t * t * endPoint.x,
                           y: u * u * startPoint.y + 2 * u * t * control.y + t * t * endPoint.y)
        }
    }

    var hitBounds: NSRect {
        switch tool {
        case .text:
            return NSRect(origin: startPoint, size: textSize).insetBy(dx: -5, dy: -5)
        case .step:
            return NSRect(x: startPoint.x - 24, y: startPoint.y - 24, width: 48, height: 48)
        case .brush, .mosaic, .highlighter:
            if isRegion { return boundingRect.insetBy(dx: -8, dy: -8) }
            let width = tool == .highlighter ? highlighterWidth : (tool == .brush ? strokeWidth + 8 : size.mosaicBrushWidth)
            return points.reduce(NSRect.null) { $0.union(NSRect(origin: $1, size: NSSize(width: 1, height: 1))) }
                .insetBy(dx: -width / 2, dy: -width / 2)
        case .arrow, .line:
            let reach = max(8, segmentReach + 3)
            let path = effectiveCurve == 0 ? [startPoint, endPoint] : curvePoints
            return path.reduce(NSRect.null) { $0.union(NSRect(origin: $1, size: .zero)) }.insetBy(dx: -reach, dy: -reach)
        default: return boundingRect.insetBy(dx: -8, dy: -8)
        }
    }

    /// Whether a click at `point` lands on the annotation. Lines and arrows count only near their stroke, not
    /// anywhere in the rectangle around them.
    func contains(_ point: NSPoint) -> Bool {
        guard tool.isSegment else { return hitBounds.contains(point) }
        let path = effectiveCurve == 0 ? [startPoint, endPoint] : curvePoints
        let reach = max(6, segmentReach + 3)
        return zip(path, path.dropFirst()).contains { a, b in
            let dx = b.x - a.x, dy = b.y - a.y, lengthSquared = dx * dx + dy * dy
            let t = lengthSquared > 0 ? max(0, min(1, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared)) : 0
            return hypot(point.x - (a.x + t * dx), point.y - (a.y + t * dy)) <= reach
        }
    }
}

// MARK: - 8 Resize Handles
enum ResizeHandle: CaseIterable {
    case topLeft, topCenter, topRight
    case middleLeft, middleRight
    case bottomLeft, bottomCenter, bottomRight

    func point(in rect: NSRect) -> NSPoint {
        switch self {
        case .topLeft:      return NSPoint(x: rect.minX, y: rect.maxY)
        case .topCenter:    return NSPoint(x: rect.midX, y: rect.maxY)
        case .topRight:     return NSPoint(x: rect.maxX, y: rect.maxY)
        case .middleLeft:   return NSPoint(x: rect.minX, y: rect.midY)
        case .middleRight:  return NSPoint(x: rect.maxX, y: rect.midY)
        case .bottomLeft:   return NSPoint(x: rect.minX, y: rect.minY)
        case .bottomCenter: return NSPoint(x: rect.midX, y: rect.minY)
        case .bottomRight:  return NSPoint(x: rect.maxX, y: rect.minY)
        }
    }

    func handleRect(in rect: NSRect, size: CGFloat = 8.0) -> NSRect {
        let pt = point(in: rect)
        return NSRect(x: pt.x - size / 2.0, y: pt.y - size / 2.0, width: size, height: size)
    }
}

// MARK: - Detected System Window Info
struct DetectedWindow {
    let windowID: CGWindowID
    let ownerName: String
    let title: String
    /// Frame in AppKit screen coordinates (bottom-left origin)
    let frame: NSRect
}
