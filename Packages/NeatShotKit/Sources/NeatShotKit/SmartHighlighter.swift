import Cocoa
import Vision

/// The smart highlighter: a stroke drawn along a line of text becomes a straight band over the words it crosses, as
/// tall as the line. The text is read on the Mac, only around the stroke.
enum SmartHighlighter {
    /// A line of text and its words, in annotation coordinates (points, y up).
    struct Line: Equatable {
        var rect: CGRect
        var words: [CGRect]
    }

    private static let queue = DispatchQueue(label: "com.lionheart.enshort.smart-highlighter", qos: .userInitiated)

    /// Whether `item` is a highlighter stroke drawn roughly straight across, which is worth reading the text under.
    static func canSnap(_ item: AnnotationItem) -> Bool {
        guard item.tool == .highlighter, item.highlightHeight == nil, item.points.count >= 2 else { return false }
        let bounds = strokeBounds(item)
        return bounds.width >= 8 && bounds.height <= max(item.size.highlighterWidth, bounds.width / 3)
    }

    private static func strokeBounds(_ item: AnnotationItem) -> CGRect {
        item.points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    /// `item` snapped to the line of text it was drawn along: from the first word it covers a third of to the last,
    /// as tall as the line. nil when it wasn't drawn straight across a line.
    static func snapped(_ item: AnnotationItem, to lines: [Line]) -> AnnotationItem? {
        guard canSnap(item) else { return nil }
        let bounds = strokeBounds(item)
        let middle = item.points.map(\.y).sorted()[item.points.count / 2]
        func across(_ rect: CGRect) -> CGFloat { max(0, min(rect.maxX, bounds.maxX) - max(rect.minX, bounds.minX)) }
        // A stroke a little above or below the line still means it.
        let reached = lines.filter { line in
            let band = line.rect.insetBy(dx: 0, dy: -line.rect.height / 4)
            return band.minY <= middle && middle <= band.maxY && across(line.rect) > 0
        }
        guard let line = reached.min(by: { abs($0.rect.midY - middle) < abs($1.rect.midY - middle) }) else { return nil }
        let words = line.words.filter { across($0) >= $0.width / 3 }
        let start = words.map(\.minX).min() ?? max(line.rect.minX, bounds.minX)
        let end = words.map(\.maxX).max() ?? min(line.rect.maxX, bounds.maxX)
        guard end - start >= 2 else { return nil }
        let pad = max(1, (line.rect.height * 0.12).rounded())
        var snapped = item
        snapped.points = [NSPoint(x: start - pad, y: line.rect.midY), NSPoint(x: end + pad, y: line.rect.midY)]
        snapped.highlightHeight = line.rect.height + pad * 2
        return snapped
    }

    /// Reads the lines of text around `stroke` (annotation coordinates) in `image`, which covers `logicalSize`.
    /// It blocks, so it's for a background queue.
    static func lines(in image: CGImage, logicalSize: NSSize, around stroke: CGRect, languages: RecognitionLanguages) -> [Line] {
        let scale = CGFloat(image.width) / max(1, logicalSize.width)
        // Room for the lines above and below and for the words the stroke ends in.
        let area = stroke.insetBy(dx: -80, dy: -max(40, stroke.height)).intersection(CGRect(origin: .zero, size: logicalSize))
        guard !area.isNull else { return [] }
        let pixels = CGRect(x: area.minX * scale, y: (logicalSize.height - area.maxY) * scale, width: area.width * scale, height: area.height * scale)
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard pixels.width >= 8, pixels.height >= 8, let crop = image.cropping(to: pixels) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = languages.codes
        request.automaticallyDetectsLanguage = languages.detects
        // Guarded: a Vision that stalls leaves the stroke as drawn instead of holding the highlighter's queue.
        do { try CaptureRecognition.perform([request], on: crop) } catch { return [] }
        // Vision's boxes are fractions of the crop, from its bottom left.
        let cut = CGRect(x: pixels.minX / scale, y: logicalSize.height - pixels.maxY / scale, width: pixels.width / scale, height: pixels.height / scale)
        func placed(_ box: CGRect) -> CGRect {
            CGRect(x: cut.minX + box.minX * cut.width, y: cut.minY + box.minY * cut.height, width: box.width * cut.width, height: box.height * cut.height)
        }
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string
            var words: [CGRect] = []
            text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { _, range, _, _ in
                if let box = try? candidate.boundingBox(for: range)?.boundingBox { words.append(placed(box)) }
            }
            return Line(rect: placed(observation.boundingBox), words: words)
        }
    }

    /// Reads the text under `item` in the background, then calls `completion` on the main thread with the item snapped
    /// to it, or nil. A stroke that can't snap calls it right away.
    static func snap(_ item: AnnotationItem, in image: CGImage, logicalSize: NSSize, completion: @escaping (AnnotationItem?) -> Void) {
        guard canSnap(item) else { completion(nil); return }
        let languages = L10n.recognitionLanguages, stroke = item.hitBounds
        queue.async {
            let found = lines(in: image, logicalSize: logicalSize, around: stroke, languages: languages)
            let result = snapped(item, to: found)
            DispatchQueue.main.async { completion(result) }
        }
    }
}
