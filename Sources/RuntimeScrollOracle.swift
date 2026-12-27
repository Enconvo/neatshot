#if DEBUG
import Cocoa
import Vision

/// Acceptance-only oracle. Geometry and row identities come from the independent fixture,
/// never from the scrolling controller or its stitch decisions.
enum RuntimeScrollOracle {
    private struct Rect: Decodable {
        let x: Double, y: Double, width: Double, height: Double
        var value: CGRect { CGRect(x: x, y: y, width: width, height: height) }
        var isValid: Bool { [x, y, width, height].allSatisfy(\.isFinite) && width > 0 && height > 0 }
    }
    private struct Strip: Decodable { let x: Double, width: Double }
    private struct Row: Decodable {
        let id: Int, token: Int, text: String, fillColor: [Double], fillRect: Rect, labelRect: Rect
    }
    private struct Chrome: Decodable {
        let role: String, fillColor: [Double], fillRect: Rect
    }
    private struct Metrics: Decodable {
        let version: Int, mode: String, documentHeight: Double, viewportHeight: Double
        let captureRegion: Rect, expectedHeight: Double, rowPitch: Double, fillHeight: Double
        let safeStrip: Strip, rows: [Row]
        let chrome: [Chrome]?
    }
    private struct Raster {
        let width: Int, height: Int
        let bytes: [UInt8]
        init(_ image: CGImage) throws {
            let width = image.width, height = image.height
            self.width = width; self.height = height
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let rendered = pixels.withUnsafeMutableBytes { raw -> Bool in
                guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
                else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard rendered else { throw error("Cannot read scroll image pixels") }
            bytes = pixels
        }
        func color(_ x: Int, _ y: Int) -> (rgb: [Double], alpha: UInt8) {
            let offset = (y * width + x) * 4, alpha = bytes[offset + 3]
            let divisor = Double(max(1, alpha))
            return ((0..<3).map { Double(bytes[offset + $0]) / divisor }, alpha)
        }
    }
    private struct Band { let id: Int, start: Int, end: Int }
    private static func error(_ description: String) -> Error {
        NSError(domain: "ENShot.RuntimeScrollOracle", code: 1, userInfo: [NSLocalizedDescriptionKey: description])
    }
    private static func require(_ condition: Bool, _ description: @autoclosure () -> String) throws {
        if !condition { throw error(description()) }
    }
    private static func scaled(_ rect: CGRect, by scale: Double) -> CGRect {
        CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
    }

    static func verify(image: CGImage, metricsURL: URL) throws -> [String: Any] {
        let metrics = try JSONDecoder().decode(Metrics.self, from: Data(contentsOf: metricsURL))
        try require(metrics.version == 1 && ["color", "article"].contains(metrics.mode), "Unsupported scrolling fixture metrics")
        try require(metrics.captureRegion.isValid && metrics.documentHeight.isFinite && metrics.viewportHeight.isFinite &&
                    metrics.documentHeight > metrics.viewportHeight && metrics.viewportHeight > 0 &&
                    metrics.expectedHeight.isFinite && metrics.expectedHeight > 0 && metrics.rowPitch > 0 && metrics.fillHeight > 0,
                    "Invalid scrolling fixture geometry")
        try require(metrics.rows.map(\.id) == Array(1...60), "Fixture must describe all 60 rows in order")
        try require(metrics.rows.allSatisfy { $0.fillRect.isValid && $0.labelRect.isValid && $0.fillColor.count == 3 &&
                    $0.fillColor.allSatisfy { $0.isFinite && (0...1).contains($0) } }, "Invalid fixture row geometry or colors")
        let scale = Double(image.width) / metrics.captureRegion.width
        let expectedHeight = Int((metrics.expectedHeight * scale).rounded())
        try require(abs(image.height - expectedHeight) <= 4, "Long image height \(image.height) differs from complete fixture height \(expectedHeight)")
        let raster = try Raster(image)
        var diagnostics: [String: Any] = ["mode": metrics.mode, "expectedHeight": expectedHeight, "actualHeight": image.height, "scale": scale]
        if metrics.mode == "color" {
            diagnostics["bands"] = try verifyBands(raster, metrics: metrics, scale: scale)
        } else {
            diagnostics["labels"] = try verifyArticle(image, raster: raster, metrics: metrics, scale: scale)
        }
        if let chrome = metrics.chrome {
            diagnostics["chrome"] = try verifyChrome(raster, chrome: chrome, metrics: metrics, scale: scale)
        }
        diagnostics["rows"] = metrics.rows.map(\.id)
        return diagnostics
    }

    private static func verifyChrome(_ raster: Raster, chrome: [Chrome], metrics: Metrics, scale: Double) throws -> [[String: Any]] {
        try require(chrome.map(\.role).sorted() == ["footer", "header"], "Sticky fixture must describe one header and footer")
        let strip = try stripRange(metrics, width: raster.width, scale: scale)
        let bounds = CGRect(x: 0, y: 0, width: raster.width, height: raster.height)
        return try chrome.map { bar in
            try require(bar.fillRect.isValid && bar.fillColor.count == 3 && bar.fillColor.allSatisfy { $0.isFinite && (0...1).contains($0) },
                        "Invalid sticky \(bar.role) geometry or color")
            let expected = scaled(bar.fillRect.value, by: scale).intersection(bounds)
            try require(!expected.isNull && expected.width > 0 && expected.height > 0, "Sticky \(bar.role) is outside the image")
            var bands: [Range<Int>] = [], start: Int?
            for y in 0...raster.height {
                let matches = y < raster.height && strip.allSatisfy { x in
                    let color = raster.color(x, y)
                    return color.alpha >= 250 && (0..<3).allSatisfy { abs(color.rgb[$0] - bar.fillColor[$0]) <= 4.0 / 255 }
                }
                if matches && start == nil { start = y }
                if !matches, let beginning = start { bands.append(beginning..<y); start = nil }
            }
            try require(bands.count == 1 && abs(Double(bands[0].lowerBound) - expected.minY) <= 2 && abs(Double(bands[0].upperBound) - expected.maxY) <= 2,
                        "Sticky \(bar.role) is missing, repeated, or displaced: \(bands)")
            return ["role": bar.role, "y": bands[0].lowerBound, "height": bands[0].count]
        }
    }

    private static func stripRange(_ metrics: Metrics, width: Int, scale: Double) throws -> Range<Int> {
        try require(metrics.safeStrip.x.isFinite && metrics.safeStrip.width.isFinite && metrics.safeStrip.x >= 0 && metrics.safeStrip.width > 0,
                    "Invalid fixture sampling strip")
        let start = Int((metrics.safeStrip.x * scale).rounded()), end = Int(((metrics.safeStrip.x + metrics.safeStrip.width) * scale).rounded())
        try require(start >= 0 && end <= width && end > start, "Fixture sampling strip is outside the captured image")
        return start..<end
    }

    private static func verifyBands(_ raster: Raster, metrics: Metrics, scale: Double) throws -> [[String: Int]] {
        let strip = try stripRange(metrics, width: raster.width, scale: scale)
        let tolerance = 4.0 / 255
        // Every scanline must agree across the strip. Unknown colors are the gaps between rows;
        // an unknown scanline inside a row splits its band and therefore fails the exact ID sequence.
        func identity(at y: Int) -> Int? {
            var mean = [Double](repeating: 0, count: 3)
            for x in strip {
                let color = raster.color(x, y)
                guard color.alpha >= 250 else { return nil }
                for channel in 0..<3 { mean[channel] += color.rgb[channel] / Double(strip.count) }
            }
            let candidates = metrics.rows.filter { row in (0..<3).allSatisfy { abs(mean[$0] - row.fillColor[$0]) <= tolerance } }
            guard candidates.count == 1, let row = candidates.first else { return nil }
            for x in strip {
                let color = raster.color(x, y)
                guard (0..<3).allSatisfy({ abs(color.rgb[$0] - row.fillColor[$0]) <= tolerance }) else { return nil }
            }
            return row.id
        }
        var bands: [Band] = [], current: Int?, start = 0
        for y in 0...raster.height {
            let next = y < raster.height ? identity(at: y) : nil
            if next != current {
                if let current { bands.append(Band(id: current, start: start, end: y)) }
                current = next; start = y
            }
        }
        try require(bands.map(\.id) == metrics.rows.map(\.id), "Fixture color bands missing, duplicated, or out of order: \(bands.map(\.id))")
        let bounds = CGRect(x: 0, y: 0, width: raster.width, height: raster.height)
        for (band, row) in zip(bands, metrics.rows) {
            let expected = scaled(row.fillRect.value, by: scale).intersection(bounds)
            try require(!expected.isNull && expected.minX <= Double(strip.lowerBound) && expected.maxX >= Double(strip.upperBound),
                        "Fixture sampling strip misses row \(row.id)")
            try require(abs(Double(band.start) - expected.minY) <= 2 && abs(Double(band.end) - expected.maxY) <= 2,
                        "Row \(row.id) color band is \(band.start)..<\(band.end), expected \(expected.minY)..<\(expected.maxY)")
        }
        return bands.map { ["id": $0.id, "y": $0.start, "height": $0.end - $0.start] }
    }

    private static func verifyArticle(_ image: CGImage, raster: Raster, metrics: Metrics, scale: Double) throws -> [[String: Any]] {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let strip = try stripRange(metrics, width: raster.width, scale: scale)
        var labels: [[String: Any]] = [], referenceInk: (top: Double, bottom: Double)?
        for row in metrics.rows {
            let result: [String: Any] = try autoreleasepool {
                let expected = scaled(row.labelRect.value, by: scale)
                let cropRect = expected.insetBy(dx: -4 * scale, dy: -3 * scale).integral.intersection(bounds)
                try require(!cropRect.isNull && cropRect.contains(expected), "Article label \(row.id) is outside the complete image")
                guard let crop = image.cropping(to: cropRect) else { throw error("Cannot crop article label \(row.id)") }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate; request.recognitionLanguages = ["en-US"]; request.usesLanguageCorrection = false
                try VNImageRequestHandler(cgImage: crop, options: [:]).perform([request])
                let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ").lowercased()
                func number(after word: String) -> Int? {
                    guard let expression = try? NSRegularExpression(pattern: "\\b" + word + "\\s+(\\d+)\\b"),
                          let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                          let range = Range(match.range(at: 1), in: text) else { return nil }
                    return Int(text[range])
                }
                try require(number(after: "row") == row.id && number(after: "token") == row.token,
                            "Article row \(row.id) is missing or changed at its expected position; OCR: \(text)")
                var inkTop = Int.max, inkBottom = Int.min
                for y in Int(expected.minY.rounded(.down))..<Int(expected.maxY.rounded(.up)) {
                    for x in Int(expected.minX.rounded(.down))..<Int(expected.maxX.rounded(.up)) where bounds.contains(CGPoint(x: x, y: y)) {
                        let color = raster.color(x, y)
                        if color.alpha >= 250 && color.rgb.allSatisfy({ $0 < 0.5 }) { inkTop = min(inkTop, y); inkBottom = max(inkBottom, y + 1) }
                    }
                }
                try require(inkTop < inkBottom, "Article row \(row.id) has no rendered text")
                let ink = (top: Double(inkTop) - expected.minY, bottom: Double(inkBottom) - expected.minY)
                if let referenceInk {
                    try require(abs(ink.top - referenceInk.top) <= 2 && abs(ink.bottom - referenceInk.bottom) <= 2,
                                "Article row \(row.id) text is vertically displaced or cut")
                } else { referenceInk = ink }
                let center = Int(scaled(row.fillRect.value, by: scale).midY.rounded())
                try require((0..<raster.height).contains(center), "Article row \(row.id) lies outside the image")
                try require(strip.allSatisfy { x in let color = raster.color(x, center); return color.alpha >= 250 && color.rgb.allSatisfy { $0 >= 0.97 } },
                            "Article row \(row.id) background is not plain white")
                return ["id": row.id, "text": text, "inkY": inkTop, "inkHeight": inkBottom - inkTop]
            }
            labels.append(result)
        }
        return labels
    }
}
#endif
