import CoreGraphics
import CoreText
import Foundation

/// How captions look over the video: a pill in the lower third (or at the top), dark with white text or light with
/// dark text, which stays readable over any picture.
struct CaptionStyle: Codable, Equatable {
    enum Appearance: String, Codable, CaseIterable { case dark, light }
    enum Position: String, Codable, CaseIterable { case bottom, top }

    var appearance: Appearance = .dark
    /// The text's size as a fraction of the frame's shorter side.
    var size: Double = 0.042
    /// The space between the caption and the frame's edge it's at, as a fraction of the frame's shorter side.
    var bottom: Double = 0.07
    /// Words not said yet are dimmed, so the one being said stands out.
    var highlightsWords = true
    /// Which edge of the frame the caption sits at.
    var position = Position.bottom

    static let sizes = 0.02...0.08
    static let bottoms = 0.0...0.4
    /// How much of the text color words not said yet keep.
    static let dimmedAlpha: CGFloat = 0.62

    init(appearance: Appearance = .dark, size: Double = 0.042, bottom: Double = 0.07, highlightsWords: Bool = true, position: Position = .bottom) {
        self.appearance = appearance; self.size = size; self.bottom = bottom; self.highlightsWords = highlightsWords; self.position = position
    }

    private enum CodingKeys: String, CodingKey { case appearance, size, bottom, highlightsWords, position }

    /// Missing or unknown values read as the defaults; sizes are brought into range.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        appearance = (try? values.decodeIfPresent(Appearance.self, forKey: .appearance)) ?? .dark
        if let size = (try? values.decodeIfPresent(Double.self, forKey: .size)) ?? nil, size.isFinite {
            self.size = min(max(size, Self.sizes.lowerBound), Self.sizes.upperBound)
        }
        if let bottom = (try? values.decodeIfPresent(Double.self, forKey: .bottom)) ?? nil, bottom.isFinite {
            self.bottom = min(max(bottom, Self.bottoms.lowerBound), Self.bottoms.upperBound)
        }
        highlightsWords = (try? values.decodeIfPresent(Bool.self, forKey: .highlightsWords)) ?? true
        position = (try? values.decodeIfPresent(Position.self, forKey: .position)) ?? .bottom
    }

    var textColor: CGColor {
        appearance == .dark ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1) : CGColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1)
    }
    /// The pill: nearly opaque, so busy pictures don't show through the text.
    var fillColor: CGColor {
        appearance == .dark ? CGColor(srgbRed: 0.06, green: 0.06, blue: 0.07, alpha: 0.82) : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92)
    }
    /// A hairline that keeps the pill's edge on a picture of the same color.
    var strokeColor: CGColor {
        appearance == .dark ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14) : CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.08)
    }
    var shadowColor: CGColor { CGColor(srgbRed: 0, green: 0, blue: 0, alpha: appearance == .dark ? 0.35 : 0.25) }
}

/// Draws a recording's captions over its frames: the line shown at a time, as a pill centered in the lower third (or
/// at the top) that fades and rises in, and fades out. Only Core Graphics and Core Text, so it draws on any thread
/// (AVFoundation's render queues, an export) and the preview, the paused frame and exports match.
final class CaptionRenderer: @unchecked Sendable {
    /// The lines drawn, in seconds of the recording.
    let lines: [CaptionLine]
    private let words: [CaptionWord]

    /// How long a line takes to fade in or out, at most.
    static let fade: TimeInterval = 0.15
    /// Lines closer than this follow each other without fading between them.
    static let joined: TimeInterval = 0.05

    /// With a `timeMap`, lines whose sound the edit cuts or speeds up aren't drawn, as an export of it leaves them
    /// out (`RecordingCaptions.lines(for:)`). Times stay those of the recording.
    init(captions: RecordingCaptions, timeMap: VideoTimeMap? = nil) {
        words = captions.words
        lines = timeMap.map { map in captions.lines.filter { !RecordingCaptions.lines([$0], for: map).isEmpty } } ?? captions.lines
    }

    /// Where and how a caption is drawn in a frame.
    struct Layout {
        /// The pill, in the frame's coordinates with y going up.
        let pill: CGRect
        let cornerRadius: CGFloat
        let fontSize: CGFloat
        /// Each row's text and where its baseline starts.
        let rows: [(line: CTLine, origin: CGPoint)]
        /// 0…1 while fading.
        let alpha: CGFloat
        /// Which line, in `lines`.
        let line: Int
    }

    /// Draws the line shown at `time` (seconds of the recording) over `rect` of `ctx`, the video's frame, as `style`
    /// says; nothing between lines. `rect` is in the context's coordinates. A context flipped to y going down (its
    /// transform's `d` below zero, as in a flipped view) is drawn the right way up too.
    func draw(at time: TimeInterval, in ctx: CGContext, rect: CGRect, style: CaptionStyle) {
        guard let layout = layout(at: time, in: rect, style: style) else { return }
        ctx.saveGState()
        if ctx.ctm.d < 0 {
            ctx.translateBy(x: 0, y: rect.minY + rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
        }
        render(layout, in: ctx, style: style)
        ctx.restoreGState()
    }

    /// The caption at `time` on its own, for compositing over a frame of `canvas` pixels (Core Image, say): an
    /// image with room for its shadow, and where it goes, with y going up. nil between lines.
    func overlay(at time: TimeInterval, canvas: CGSize, style: CaptionStyle) -> (image: CGImage, frame: CGRect)? {
        let bounds = CGRect(origin: .zero, size: canvas)
        guard let layout = layout(at: time, in: bounds, style: style) else { return nil }
        let margin = (layout.fontSize * 0.7 + 2).rounded(.up)
        let frame = layout.pill.insetBy(dx: -margin, dy: -margin).integral.intersection(bounds)
        guard frame.width >= 1, frame.height >= 1, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(frame.width), height: Int(frame.height), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.translateBy(x: -frame.minX, y: -frame.minY)
        render(layout, in: context, style: style)
        return context.makeImage().map { ($0, frame) }
    }

    /// Where the line at `time` goes in `rect` (y going up); nil between lines or while it's fully faded.
    func layout(at time: TimeInterval, in rect: CGRect, style: CaptionStyle) -> Layout? {
        guard rect.width >= 8, rect.height >= 8, time.isFinite, let index = RecordingCaptions.lineIndex(in: lines, at: time) else { return nil }
        let line = lines[index]
        let fade = min(Self.fade, (line.end - line.start) / 4)
        let follows = index > 0 && line.start - lines[index - 1].end < Self.joined
        let followed = index + 1 < lines.count && lines[index + 1].start - line.end < Self.joined
        let coming = follows || fade <= 0 ? 1 : min(1, max(0, (time - line.start) / fade))
        let going = followed || fade <= 0 ? 1 : min(1, max(0, (line.end - time) / fade))
        let alpha = CGFloat(Self.ease(min(coming, going)))
        guard alpha > 0.004 else { return nil }

        let short = min(rect.width, rect.height)
        var fontSize = short * CGFloat(min(max(style.size, CaptionStyle.sizes.lowerBound), CaptionStyle.sizes.upperBound))
        // Dimmed from the first word not said yet to the end.
        let unsaid = style.highlightsWords ? firstUnsaid(line, at: time) : nil
        func dimmedFrom(_ row: Int) -> Int? {
            guard let unsaid, row >= unsaid.row else { return nil }
            return row == unsaid.row ? unsaid.offset : 0
        }
        var font = Self.font(size: fontSize)
        var built = line.rows.enumerated().map { Self.line($1, font: font, style: style, dimmedFrom: dimmedFrom($0)) }
        // Too wide for the frame: smaller, down to 60%, then cut short.
        let room = rect.width * 0.9 - 1.6 * fontSize
        let widest = built.map(Self.width).max() ?? 0
        if widest > room, widest > 0 {
            fontSize *= max(0.6, room / widest)
            font = Self.font(size: fontSize)
            built = line.rows.enumerated().map { Self.line($1, font: font, style: style, dimmedFrom: dimmedFrom($0)) }
        }
        let horizontal = 0.8 * fontSize, vertical = 0.42 * fontSize
        let fits = rect.width * 0.9 - 2 * horizontal
        built = built.map { row in
            guard Self.width(row) > fits else { return row }
            let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: Self.attributes(font, style.textColor)) as CFAttributedString)
            return CTLineCreateTruncatedLine(row, Double(fits), .end, token) ?? row
        }
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let rowHeight = ((ascent + descent) * 1.18).rounded()
        let width = ((built.map(Self.width).max() ?? 0) + 2 * horizontal).rounded(.up)
        let height = (CGFloat(built.count) * rowHeight + 2 * vertical).rounded(.up)
        let rise = CGFloat(1 - Self.ease(coming)) * 0.3 * fontSize
        let edge = short * CGFloat(min(max(style.bottom, CaptionStyle.bottoms.lowerBound), CaptionStyle.bottoms.upperBound))
        let y = style.position == .top ? rect.maxY - edge - height - rise : rect.minY + edge - rise
        let pill = CGRect(x: (rect.midX - width / 2).rounded(), y: y.rounded(), width: width, height: height)
        var rows: [(line: CTLine, origin: CGPoint)] = []
        for (number, row) in built.enumerated() {
            let baseline = pill.maxY - vertical - CGFloat(number) * rowHeight - (rowHeight - ascent - descent) / 2 - ascent
            rows.append((row, CGPoint(x: (pill.midX - Self.width(row) / 2).rounded(), y: baseline.rounded())))
        }
        return Layout(pill: pill, cornerRadius: min(height, rowHeight + 2 * vertical) / 2, fontSize: fontSize, rows: rows, alpha: alpha, line: index)
    }

    private func render(_ layout: Layout, in ctx: CGContext, style: CaptionStyle) {
        ctx.saveGState()
        ctx.setAlpha(layout.alpha)
        // One layer, so the text doesn't show the pill through it while fading.
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        let radius = layout.cornerRadius
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -layout.fontSize * 0.08), blur: layout.fontSize * 0.5, color: style.shadowColor)
        ctx.addPath(CGPath(roundedRect: layout.pill, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setFillColor(style.fillColor)
        ctx.fillPath()
        ctx.restoreGState()
        let hairline = max(1, layout.fontSize * 0.03)
        let edge = layout.pill.insetBy(dx: hairline / 2, dy: hairline / 2)
        ctx.addPath(CGPath(roundedRect: edge, cornerWidth: max(0, radius - hairline / 2), cornerHeight: max(0, radius - hairline / 2), transform: nil))
        ctx.setStrokeColor(style.strokeColor)
        ctx.setLineWidth(hairline)
        ctx.strokePath()
        ctx.textMatrix = .identity
        for row in layout.rows {
            ctx.textPosition = row.origin
            CTLineDraw(row.line, ctx)
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    // MARK: Text

    /// The first word of `line` not said by `time`: its row, and where it starts in that row's text (UTF-16). nil
    /// when every word was said, or the line's text was edited.
    private func firstUnsaid(_ line: CaptionLine, at time: TimeInterval) -> (row: Int, offset: Int)? {
        guard let range = line.words, range.lowerBound >= 0, range.upperBound <= words.count,
              let unsaid = range.first(where: { words[$0].start > time }) else { return nil }
        // Found by reading the rows, which were made of these words in order.
        var row = 0
        var from = line.rows.first?.startIndex
        for index in range {
            guard row < line.rows.count, let start = from else { return nil }
            var text = line.rows[row]
            var found = text.range(of: words[index].text, range: start..<text.endIndex)
            if found == nil, row + 1 < line.rows.count {
                row += 1
                text = line.rows[row]
                found = text.range(of: words[index].text)
            }
            guard let found else { return nil }
            if index == unsaid { return (row, found.lowerBound.utf16Offset(in: text)) }
            from = found.upperBound
        }
        return nil
    }

    private static func line(_ text: String, font: CTFont, style: CaptionStyle, dimmedFrom: Int?) -> CTLine {
        let string = NSMutableAttributedString(string: text, attributes: attributes(font, style.textColor))
        if let dimmedFrom, dimmedFrom < string.length {
            string.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String),
                                value: style.textColor.copy(alpha: CaptionStyle.dimmedAlpha) ?? style.textColor,
                                range: NSRange(location: dimmedFrom, length: string.length - dimmedFrom))
        }
        return CTLineCreateWithAttributedString(string as CFAttributedString)
    }

    private static func attributes(_ font: CTFont, _ color: CGColor) -> [NSAttributedString.Key: Any] {
        [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]
    }

    /// The width of a row's text, without trailing spaces.
    private static func width(_ line: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
    }

    /// The system font, semibold; other scripts fall back to their system fonts.
    static func font(size: CGFloat) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let semibold = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(base),
                                                                [kCTFontTraitsAttribute: [kCTFontWeightTrait: 0.3]] as CFDictionary)
        return CTFontCreateWithFontDescriptor(semibold, size, nil)
    }

    private static func ease(_ u: Double) -> Double { u <= 0 ? 0 : u >= 1 ? 1 : 1 - pow(1 - u, 3) }
}
