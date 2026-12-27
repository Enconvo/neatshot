import Cocoa

/// The line tool, arrow, fill, mosaic, blur, counter and text styles, the smart highlighter and picture layers: their model,
/// rendering, the overlay and the editor.
func runAnnotationChecks() throws {
    try runAnnotationModelChecks()
    try runAnnotationRenderChecks()
    try runAnnotationMosaicChecks()
    try runAnnotationOverlayChecks()
    try runAnnotationEditorChecks()
    try runSmartHighlighterChecks()
    try runImageLayerChecks()
    try runShapeFinishedChecks()
    try runDuplicateDragChecks()
    try runEditorDragChecks()
    try runEditorKeyboardChecks()
    try runCounterOnTopChecks()
    try runColorPickerChecks()
    try runTextSizeChecks()
    runOverlaySpokenLabelsButtonChecks()
}

/// Renders `items` over `background` (or mid-gray) at `scale` pixels per point, through the export path.
private func renderAnnotations(_ items: [AnnotationItem], size: NSSize = NSSize(width: 300, height: 200), scale: CGFloat = 1,
                               background: CGImage? = nil) throws -> TestRaster {
    let width = Int(size.width * scale), height = Int(size.height * scale)
    var base = background
    if base == nil {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        base = context.makeImage()
    }
    var document = try CaptureDocument(image: base!, logicalSize: size, title: "Annotation fixture")
    document.annotations = items
    return TestRaster(try document.annotatedCGImage())!
}

/// The color at a point in annotation coordinates (y up) of a render at `scale`.
private func color(_ raster: TestRaster, _ x: CGFloat, _ y: CGFloat, scale: CGFloat = 1) -> NSColor {
    raster.colorAt(x: Int(x * scale), y: raster.height - 1 - Int(y * scale))!
}

private func similar(_ a: NSColor, _ b: NSColor, _ tolerance: CGFloat = 0.06) -> Bool {
    guard let a = a.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return false }
    return abs(a.redComponent - b.redComponent) <= tolerance && abs(a.greenComponent - b.greenComponent) <= tolerance
        && abs(a.blueComponent - b.blueComponent) <= tolerance
}

/// Pixels in `rect` (annotation coordinates) for which `test` holds.
private func count(_ raster: TestRaster, in rect: NSRect, scale: CGFloat = 1, where test: (NSColor) -> Bool) -> Int {
    var total = 0
    for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
        for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
            if let pixel = raster.colorAt(x: x, y: raster.height - 1 - y), test(pixel) { total += 1 }
        }
    }
    return total
}

/// The rows where any pixel differs from the background (the top-left pixel's color).
private func markedRows(_ raster: TestRaster) -> ClosedRange<Int>? {
    let background = raster.colorAt(x: 0, y: 0)!
    var rows: [Int] = []
    for y in 0..<raster.height {
        for x in 0..<raster.width where !similar(raster.colorAt(x: x, y: y)!, background, 0.04) { rows.append(y); break }
    }
    guard let first = rows.first, let last = rows.last else { return nil }
    return first...last
}

private func runAnnotationModelChecks() throws {
    check(AnnotationTool.line.shortcut == "l" && AnnotationTool.toolbarOrder.contains(.line) && AnnotationTool.line.isSegment
          && AnnotationTool.line.title == L("Line"), "the line tool is in the toolbar with the L key")
    check(StepStyle.capitals.label(1) == "A" && StepStyle.capitals.label(26) == "Z" && StepStyle.capitals.label(27) == "AA"
          && StepStyle.capitals.label(28) == "AB" && StepStyle.lowercase.label(3) == "c" && StepStyle.numbers.label(12) == "12",
          "counters count A … Z, AA, AB and a, b, c as well as 1, 2, 3")
    let letter = AnnotationItem(tool: .step, color: .red, size: .medium, startPoint: .zero, stepNumber: 2, stepStyle: .capitals)
    check(letter.displayName == L("Step %@", "B") && letter.stepLabel == "B", "a letter counter is named by its letter")

    // Every new style survives a save; a default annotation writes none of the new keys.
    var styled = AnnotationItem(tool: .arrow, color: .red, size: .large, startPoint: NSPoint(x: 10, y: 10), endPoint: NSPoint(x: 90, y: 40),
                                fill: .solid, arrowStyle: .curved, mosaicShape: .rectangle, stepStyle: .lowercase, textStyle: .outline, textWidth: 120)
    styled.curve = -0.5
    let decoded = try JSONDecoder().decode(AnnotationItem.self, from: JSONEncoder().encode(styled))
    check(decoded.fill == .solid && decoded.arrowStyle == .curved && decoded.curve == -0.5 && decoded.mosaicShape == .rectangle
          && decoded.stepStyle == .lowercase && decoded.textStyle == .outline && decoded.textWidth == 120, "the new styles round-trip through a project")
    func keys(_ item: AnnotationItem) throws -> Set<String> {
        Set((try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any] ?? [:]).keys)
    }
    let plain = AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: .zero, endPoint: NSPoint(x: 5, y: 5))
    let plainKeys = try keys(plain)
    check(plainKeys.isDisjoint(with: ["fill", "arrowStyle", "curve", "mosaicShape", "spotlightShape", "stepStyle", "textStyle", "textWidth", "filled",
                                      "textBackground"]),
          "an annotation with default styles is saved as earlier versions saved it")
    let solid = AnnotationItem(tool: .rectangle, color: .red, size: .medium, fill: .solid)
    let labelKeys = try keys(AnnotationItem(tool: .text, color: .red, size: .medium, text: "Hi", textStyle: .white))
    let solidJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(solid)) as! [String: Any]
    check(solidJSON["filled"] as? Bool == true && solidJSON["fill"] as? Int == FillStyle.solid.rawValue
          && labelKeys.contains("textBackground") && !labelKeys.contains("textStyle"),
          "solid fills and label text keep the keys earlier versions read")

    // A value from a newer version reads as the older keys say; values out of range are refused.
    func decode(_ change: (inout [String: Any]) -> Void) -> AnnotationItem? {
        var json = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as! [String: Any]
        change(&json)
        return try? JSONDecoder().decode(AnnotationItem.self, from: JSONSerialization.data(withJSONObject: json))
    }
    let future = decode { $0["filled"] = true; $0["fill"] = 99; $0["arrowStyle"] = 99; $0["textStyle"] = 99; $0["textBackground"] = 2 }
    check(future?.fill == .translucent && future?.arrowStyle == .tapered && future?.textStyle == .block,
          "styles from a newer version fall back to what the older keys say")
    let oval = AnnotationItem(tool: .spotlight, color: .black, size: .medium, endPoint: NSPoint(x: 50, y: 50), spotlightShape: .ellipse)
    let ovalJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(oval)) as! [String: Any]
    let reopenedOval = try JSONDecoder().decode(AnnotationItem.self, from: JSONEncoder().encode(oval))
    check(ovalJSON["spotlightShape"] as? Int == SpotlightShape.ellipse.rawValue && reopenedOval.spotlightShape == .ellipse
          && decode { $0["spotlightShape"] = 9 }?.spotlightShape == .rectangle, "an ellipse spotlight is saved; an unknown shape opens as a rectangle")
    check(decode { $0["curve"] = 5 } == nil && decode { $0["textWidth"] = -3 } == nil && decode { $0["textWidth"] = 1e9 } == nil,
          "projects with impossible curves or text widths are refused")

    // Lines and arrows are hit along their stroke, not anywhere in the rectangle around them.
    let diagonal = AnnotationItem(tool: .line, color: .red, size: .medium, startPoint: NSPoint(x: 0, y: 0), endPoint: NSPoint(x: 200, y: 200))
    check(diagonal.contains(NSPoint(x: 100, y: 102)) && !diagonal.contains(NSPoint(x: 160, y: 40)) && diagonal.hitBounds.contains(NSPoint(x: 160, y: 40)),
          "a click lands on a line only near its stroke")
    var bent = AnnotationItem(tool: .arrow, color: .red, size: .medium, startPoint: NSPoint(x: 0, y: 100), endPoint: NSPoint(x: 200, y: 100),
                              arrowStyle: .curved)
    bent.curve = bent.curve(through: NSPoint(x: 100, y: 160))
    check(abs(bent.curveMidpoint.y - 160) < 0.5 && abs(bent.curveMidpoint.x - 100) < 0.5 && bent.contains(NSPoint(x: 100, y: 158))
          && !bent.contains(NSPoint(x: 100, y: 100)), "a curved arrow bends through its handle and is hit along the curve")

    // Text in a box wraps at its width.
    let long = "Wraps inside the box you draw for it"
    let boxed = AnnotationItem(tool: .text, color: .red, size: .medium, text: long, textWidth: 90)
    let unboxed = AnnotationItem(tool: .text, color: .red, size: .medium, text: long)
    check(boxed.textSize.width == 90 && boxed.textSize.height > unboxed.textSize.height * 2 && unboxed.textSize.width > 200,
          "text with a width wraps into more lines and keeps that width")
}

private func runAnnotationRenderChecks() throws {
    let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    func item(_ tool: AnnotationTool, _ from: NSPoint, _ to: NSPoint, size: StrokeSize = .medium, arrow: ArrowStyle = .tapered, fill: FillStyle = .none) -> AnnotationItem {
        AnnotationItem(tool: tool, color: red, size: size, startPoint: from, endPoint: to, fill: fill, arrowStyle: arrow)
    }
    let line = try renderAnnotations([item(.line, NSPoint(x: 20, y: 100), NSPoint(x: 280, y: 100))])
    let gray = line.colorAt(x: 0, y: 0)!
    check(similar(color(line, 150, 100), red) && similar(color(line, 150, 108), gray, 0.01), "the line tool draws a line of its width")

    // Line and tapered arrows: the tapered one is thin at its tail, the line arrow keeps its width.
    let start = NSPoint(x: 30, y: 100), end = NSPoint(x: 270, y: 100)
    let tapered = try renderAnnotations([item(.arrow, start, end, size: .large)])
    let lineArrow = try renderAnnotations([item(.arrow, start, end, size: .large, arrow: .line)])
    check(similar(color(lineArrow, 40, 102.5), red) && !similar(color(tapered, 40, 102.5), red), "a line arrow keeps its width to the tail")
    check(similar(color(lineArrow, 262, 100), red) && similar(color(lineArrow, 250, 108), red), "a line arrow ends in a head")
    let double = try renderAnnotations([item(.arrow, start, end, size: .large, arrow: .double)])
    check(similar(color(double, 48, 108), red) && !similar(color(lineArrow, 48, 108), red) && similar(color(double, 250, 108), red),
          "a double arrow has a head at both ends")
    var curved = item(.arrow, start, end, size: .large, arrow: .curved)
    curved.curve = 0.4
    let bent = try renderAnnotations([curved])
    check(similar(color(bent, curved.curveMidpoint.x, curved.curveMidpoint.y), red) && !similar(color(bent, 150, 100), red),
          "a curved arrow bends away from the straight line")

    // A solid fill hides what is under it; a translucent one lets it show.
    let texture = testImage(width: 300, height: 200)
    let shapes = try renderAnnotations([item(.rectangle, NSPoint(x: 20, y: 20), NSPoint(x: 140, y: 180), fill: .solid),
                                        item(.ellipse, NSPoint(x: 160, y: 20), NSPoint(x: 280, y: 180), fill: .translucent)], background: texture)
    let covered = color(shapes, 80, 100)
    check(similar(covered, red) && count(shapes, in: NSRect(x: 40, y: 40, width: 80, height: 120), where: { $0 != covered }) == 0,
          "a solid fill covers what is under it completely")
    check(count(shapes, in: NSRect(x: 200, y: 80, width: 40, height: 40), where: { !similar($0, red, 0.1) }) > 1000, "a translucent fill shows what is under it")

    // Text styles, white letters on gray: the outline adds dark edges, the shadow a dark halo, the marker a band.
    func text(_ style: TextStyle, width: CGFloat? = nil, color: NSColor = .white) -> AnnotationItem {
        AnnotationItem(tool: .text, color: color, size: .large, startPoint: NSPoint(x: 30, y: 80), text: "Halo", textStyle: style, textWidth: width)
    }
    let area = NSRect(x: 20, y: 60, width: 140, height: 70)
    func dark(_ pixel: NSColor) -> Bool { (pixel.usingColorSpace(.sRGB)?.redComponent ?? 1) < 0.3 }
    let plainText = try renderAnnotations([text(.plain)]), outlined = try renderAnnotations([text(.outline)])
    let shadowed = try renderAnnotations([text(.shadow)])
    let marked = try renderAnnotations([text(.marker, color: red)])
    check(count(plainText, in: area, where: dark) == 0 && count(outlined, in: area, where: dark) > 150, "outlined text has a contrasting edge")
    check(count(shadowed, in: area, where: { ($0.usingColorSpace(.sRGB)?.redComponent ?? 1) < 0.42 }) > 150, "shadowed text casts a shadow")
    func reddish(_ pixel: NSColor) -> Bool {
        guard let c = pixel.usingColorSpace(.sRGB) else { return false }
        return c.redComponent > 0.6 && c.greenComponent < 0.4 && c.blueComponent < 0.4
    }
    check(count(marked, in: area, where: reddish) > 800 && count(marked, in: area, where: dark) > 100 && count(plainText, in: area, where: reddish) == 0,
          "marker text is dark on a band of its color")
    let wrapped = try renderAnnotations([AnnotationItem(tool: .text, color: .white, size: .medium, startPoint: NSPoint(x: 30, y: 30),
                                                       text: "One two three four five six", textWidth: 80)])
    check(count(wrapped, in: NSRect(x: 112, y: 0, width: 180, height: 200), where: { similar($0, .white, 0.2) }) == 0
          && count(wrapped, in: NSRect(x: 30, y: 30, width: 80, height: 120), where: { similar($0, .white, 0.2) }) > 100,
          "boxed text wraps inside its width")

    // At 2× (Retina export) every style scales with the image, the shadow too.
    let lineTwo = try renderAnnotations([item(.line, NSPoint(x: 20, y: 100), NSPoint(x: 280, y: 100))], scale: 2)
    check(similar(color(lineTwo, 150, 101.5, scale: 2), red) && similar(color(lineTwo, 150, 98.5, scale: 2), red)
          && !similar(color(lineTwo, 150, 103, scale: 2), red), "a Retina export draws lines at their width in points")
    // The rows the shadow adds below and above the letters double too.
    let shadowOne = markedRows(try renderAnnotations([text(.shadow)]))!, shadowTwo = markedRows(try renderAnnotations([text(.shadow)], scale: 2))!
    let lettersOne = markedRows(try renderAnnotations([text(.plain)]))!, lettersTwo = markedRows(try renderAnnotations([text(.plain)], scale: 2))!
    let ratio = CGFloat(shadowTwo.count - lettersTwo.count) / CGFloat(max(1, shadowOne.count - lettersOne.count))
    check(ratio > 1.6 && ratio < 2.4, "a text shadow scales with a Retina export (\(lettersOne.count)+\(shadowOne.count - lettersOne.count) → \(lettersTwo.count)+\(shadowTwo.count - lettersTwo.count) rows)")
    // An ellipse spotlight dims the corners of its box; a rectangle's stay bright.
    let box = AnnotationItem(tool: .spotlight, color: .black, size: .medium, startPoint: NSPoint(x: 60, y: 40), endPoint: NSPoint(x: 240, y: 160))
    var ellipse = box
    ellipse.spotlightShape = .ellipse
    let boxSpot = try renderAnnotations([box]), ovalSpot = try renderAnnotations([ellipse])
    check(similar(color(boxSpot, 150, 100), gray, 0.01) && similar(color(ovalSpot, 150, 100), gray, 0.01) && similar(color(boxSpot, 70, 150), gray, 0.01)
          && !similar(color(ovalSpot, 70, 150), gray) && !similar(color(ovalSpot, 30, 100), gray), "an ellipse spotlight keeps an ellipse bright")
    let doubleTwo = try renderAnnotations([item(.arrow, start, end, size: .large, arrow: .double)], scale: 2)
    check(similar(color(doubleTwo, 48, 108, scale: 2), red) && similar(color(doubleTwo, 250, 108, scale: 2), red), "arrow heads scale with a Retina export")
}

/// The mosaic can't be traced back to what it covers: each block takes a random neighbor's average, varied by noise.
private func runAnnotationMosaicChecks() throws {
    // 12 × 10 blocks of 18 points, each a flat color of its own.
    let columns = 12, rows = 10, side = 18
    let context = CGContext(data: nil, width: columns * side, height: rows * side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    func blockColor(_ column: Int, _ row: Int) -> (Int, Int, Int) { (20 * column, 25 * row, (37 * column + 53 * row) % 256) }
    for row in 0..<rows {
        for column in 0..<columns {
            let (r, g, b) = blockColor(column, row)
            context.setFillColor(CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1))
            // Rows from the top, as the mosaic's grid starts there.
            context.fill(CGRect(x: column * side, y: (rows - 1 - row) * side, width: side, height: side))
        }
    }
    let blocks = context.makeImage()!
    let size = NSSize(width: columns * side, height: rows * side)
    let seed = UUID()
    let first = RenderAssets.pixelated(blocks, size: size, block: CGFloat(side), seed: seed)!
    let again = RenderAssets.pixelated(blocks, size: size, block: CGFloat(side), seed: seed)!
    let other = RenderAssets.pixelated(blocks, size: size, block: CGFloat(side), seed: UUID())!
    func raster(_ image: NSImage) -> TestRaster { TestRaster(image.cgImage(forProposedRect: nil, context: nil, hints: nil)!)! }
    let (a, b, c) = (raster(first), raster(again), raster(other))
    func value(_ r: TestRaster, _ column: Int, _ row: Int) -> (Int, Int, Int) {
        let pixel = r.colorAt(x: column * side + side / 2, y: row * side + side / 2)!
        return (Int((pixel.redComponent * 255).rounded()), Int((pixel.greenComponent * 255).rounded()), Int((pixel.blueComponent * 255).rounded()))
    }
    var moved = 0, inRange = 0, sameSeed = 0, otherSeed = 0
    for row in 0..<rows {
        for column in 0..<columns {
            let shown = value(a, column, row)
            if shown == value(b, column, row) { sameSeed += 1 }
            if shown != value(c, column, row) { otherSeed += 1 }
            let own = blockColor(column, row)
            if abs(shown.0 - own.0) > 2 || abs(shown.1 - own.1) > 2 || abs(shown.2 - own.2) > 2 { moved += 1 }
            // Within the colors of its neighbors, widened by the noise.
            var low = (255, 255, 255), high = (0, 0, 0)
            for y in max(0, row - 1)...min(rows - 1, row + 1) {
                for x in max(0, column - 1)...min(columns - 1, column + 1) {
                    let neighbor = blockColor(x, y)
                    low = (min(low.0, neighbor.0), min(low.1, neighbor.1), min(low.2, neighbor.2))
                    high = (max(high.0, neighbor.0), max(high.1, neighbor.1), max(high.2, neighbor.2))
                }
            }
            func near(_ v: Int, _ lo: Int, _ hi: Int) -> Bool { v >= lo - (hi - lo) / 5 - 3 && v <= hi + (hi - lo) / 5 + 3 }
            if near(shown.0, low.0, high.0) && near(shown.1, low.1, high.1) && near(shown.2, low.2, high.2) { inRange += 1 }
        }
    }
    let total = columns * rows
    check(sameSeed == total, "the same document always gets the same mosaic")
    check(otherSeed > total / 2, "another seed shuffles the mosaic differently (\(otherSeed) of \(total) blocks)")
    check(moved > total * 2 / 3, "most blocks don't show their own average (\(moved) of \(total))")
    check(inRange == total, "every block shows a color from its neighborhood (\(inRange) of \(total))")
    let pixel = a.colorAt(x: 3, y: 3)!, inside = a.colorAt(x: side - 3, y: side - 3)!
    check(pixel == inside, "a block is one flat color")

    // An area of one color stays exactly that color: no noise where nothing varies.
    let flat = CGContext(data: nil, width: 100, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    flat.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1)); flat.fill(CGRect(x: 0, y: 0, width: 100, height: 60))
    let flatMosaic = raster(RenderAssets.pixelated(flat.makeImage()!, size: NSSize(width: 50, height: 30), block: 36, seed: UUID())!)
    check(flatMosaic.width == 100 && flatMosaic.height == 60 && (0..<60).allSatisfy { y in (0..<100).allSatisfy { x in
        similar(flatMosaic.colorAt(x: x, y: y)!, NSColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1), 0.005) } },
          "a mosaic of one color is that color, edge blocks included")

    // A mosaic rectangle pixelates only inside it; exports use the document's seed.
    let texture = testImage(width: 600, height: 400)
    var document = try CaptureDocument(image: texture, logicalSize: NSSize(width: 300, height: 200), title: "Mosaic")
    document.annotations = [AnnotationItem(tool: .mosaic, color: .gray, size: .medium, startPoint: NSPoint(x: 36, y: 20), endPoint: NSPoint(x: 180, y: 164),
                                           mosaicShape: .rectangle)]
    let exported = TestRaster(try document.annotatedCGImage())!, again2 = TestRaster(try document.annotatedCGImage())!
    let original = TestRaster(texture)!
    // In pixels from the top-left: the rectangle covers x 72…360, y 72…360; blocks are 36 pixels from the corner.
    check(exported.colorAt(x: 74, y: 74) == exported.colorAt(x: 106, y: 106) && exported.colorAt(x: 74, y: 74) != original.colorAt(x: 74, y: 74),
          "a mosaic rectangle fills its area with blocks")
    check(exported.colorAt(x: 400, y: 100) == original.colorAt(x: 400, y: 100) && exported.colorAt(x: 70, y: 200) == original.colorAt(x: 70, y: 200),
          "a mosaic rectangle leaves the image outside it alone")
    check((72..<360).allSatisfy { exported.colorAt(x: $0, y: 200) == again2.colorAt(x: $0, y: 200) }, "every export of a document has the same mosaic")
    try runAnnotationBlurChecks()
    try runRedactionStrengthChecks()
    try runPartialRedactionChecks()
}

/// A large capture's mosaic is drawn from its blocks, and its blur made only where blurs are: the same pixels as the
/// whole image's, in an export and in the editor's preview.
private func runPartialRedactionChecks() throws {
    let image = testImage(width: 2000, height: 1200), size = NSSize(width: 1000, height: 600), seed = UUID()
    /// What `draw` draws over the image's pixels.
    func render(_ draw: () -> Void) -> TestRaster {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        context.scaleBy(x: 2, y: 2)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return TestRaster(context.makeImage()!)!
    }
    func render(_ picture: NSImage?) -> TestRaster { render { picture?.draw(in: NSRect(origin: .zero, size: size)) } }
    /// The largest difference of a channel, out of 255, over `rect` (points from the bottom-left), every third pixel.
    func apart(_ a: TestRaster, _ b: TestRaster, in rect: NSRect) -> Int {
        var most = 0
        for y in stride(from: Int((size.height - rect.maxY) * 2), to: Int((size.height - rect.minY) * 2), by: 3) {
            for x in stride(from: Int(rect.minX * 2), to: Int(rect.maxX * 2), by: 3) {
                let p = a.colorAt(x: x, y: y)!, q = b.colorAt(x: x, y: y)!
                most = max(most, Int((max(abs(p.redComponent - q.redComponent), abs(p.greenComponent - q.greenComponent),
                                          abs(p.blueComponent - q.blueComponent)) * 255).rounded()))
            }
        }
        return most
    }
    let everything = NSRect(origin: .zero, size: size)

    let blocks = RedactionBlocks(image, block: 36, seed: seed)!
    check(blocks.grid.width == 56 && blocks.grid.height == 34, "a mosaic's blocks are a pixel each (\(blocks.grid.width) × \(blocks.grid.height))")
    check(apart(render(RedactionImageRep.image(blocks, size: size)), render(RenderAssets.pixelated(image, size: size, block: 36, seed: seed)), in: everything) == 0,
          "a mosaic drawn from its blocks is the full-size mosaic, edge blocks included")

    // A blur's part, and the blocks it's made from around it.
    let radius: CGFloat = 28, area = NSRect(x: 130, y: 70, width: 240, height: 160)
    let fine = RedactionBlocks(image, block: radius / 2, seed: seed)!
    let part = fine.blurredPart(radius: radius, around: area, size: size)
    check(part.image != nil && part.frame.contains(area) && part.frame.width < area.width + 2, "a blur's part covers its area, and a pixel more")
    let whole = render(RenderAssets.blurred(image, size: size, radius: radius, seed: seed))
    let parted = render(RedactionImageRep.image(fine, size: size, parts: [part]))
    let partApart = apart(parted, whole, in: area)
    check(partApart <= 2, "a blur made for its area matches the whole image's blur there (\(partApart) of 255)")
    let outside = NSRect(x: 600, y: 300, width: 200, height: 100)
    check(apart(parted, render(RenderAssets.pixelated(image, size: size, block: radius / 2, seed: seed)), in: outside) == 0,
          "away from its parts, a blur shows the blocks it's made from")

    // An export: only where the annotations are, the same as from the whole image's mosaic and blur.
    var document = try CaptureDocument(image: image, logicalSize: size, title: "Partial redactions")
    var strong = AnnotationItem(tool: .mosaic, color: .gray, size: .medium, startPoint: NSPoint(x: 500, y: 100), endPoint: NSPoint(x: 700, y: 400), mosaicShape: .rectangle)
    strong.strength = .strong
    document.annotations = [AnnotationItem(tool: .blur, color: .gray, size: .medium, startPoint: area.origin, endPoint: NSPoint(x: area.maxX, y: area.maxY)),
                            AnnotationItem(tool: .mosaic, color: .gray, size: .medium, startPoint: NSPoint(x: 40, y: 300), endPoint: NSPoint(x: 400, y: 560),
                                           mosaicShape: .rectangle), strong]
    let exported = TestRaster(try document.annotatedCGImage())!
    // Drawn the way an export draws, from the whole image's mosaics and blur.
    let wholeAssets = RenderAssets.make(for: image, logicalSize: size, mosaics: [.medium, .strong], blurs: [.medium], seed: document.id)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: image.width, pixelsHigh: image.height, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSImage(cgImage: image, size: size).draw(in: everything)
    AnnotationRenderer.drawAll(document.annotations, in: everything, assets: wholeAssets)
    NSGraphicsContext.restoreGraphicsState()
    let expected = TestRaster(bitmap.cgImage!)!
    let exportApart = document.annotations.map { apart(exported, expected, in: $0.boundingRect.insetBy(dx: 1, dy: 1)) }
    check(exportApart[0] <= 2 && exportApart[1] == 0 && exportApart[2] == 0,
          "an export's blur and mosaics, made only where they are, match the whole image's (\(exportApart) of 255)")

    // The editor's preview: the blocks first, then a part where the blur is, then another when it moves away.
    let preview = PreviewRenderAssets()
    preview.reset(image: image, logicalSize: size, seed: seed)
    let need: Set<PreviewRenderAssets.Need> = [PreviewRenderAssets.Need(tool: .blur, strength: .medium)]
    func ready(_ areas: [NSRect]) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 10)
        while !preview.isReady(need, blurs: [.medium: areas]) && Date() < deadline {
            _ = preview.prepare(need, blurs: [.medium: areas])
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
        }
        return preview.isReady(need, blurs: [.medium: areas])
    }
    check(!preview.isReady(need, blurs: [.medium: [area]]) && ready([area]), "the preview makes a part for a blur")
    let shownApart = apart(render(preview.prepare(need, blurs: [.medium: [area]]).blur), whole, in: area)
    check(shownApart <= 2, "the preview's blur matches the export's (\(shownApart) of 255)")
    let moved = area.offsetBy(dx: 560, dy: 300)
    check(!preview.isReady(need, blurs: [.medium: [moved]]) && ready([moved]), "a blur moved far away gets a part of its own")
    let movedApart = apart(render(preview.prepare(need, blurs: [.medium: [moved]]).blur), whole, in: moved.intersection(everything))
    check(movedApart <= 2, "the moved blur matches the whole image's there too (\(movedApart) of 255)")
}

/// The blur is a Gaussian blur over a shuffled mosaic of blocks half its radius.
private func runAnnotationBlurChecks() throws {
    // Blocks of 8 pixels (a radius of 16), 20 × 12 of them.
    let side = 8, columns = 20, rows = 12
    let size = NSSize(width: columns * side, height: rows * side), seed = UUID()
    func picture(_ draw: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: columns * side, height: rows * side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: columns * side, height: rows * side))
        draw(context)
        return context.makeImage()!
    }
    // A dark square in one quarter of every block or another: the same block averages, different detail.
    func dotted(_ dx: Int, _ dy: Int) -> CGImage {
        picture { context in
            context.setFillColor(CGColor(gray: 0.1, alpha: 1))
            for row in 0..<rows { for column in 0..<columns { context.fill(CGRect(x: column * side + dx, y: row * side + dy, width: 4, height: 4)) } }
        }
    }
    // Blocks of their own flat colors.
    let tiles = picture { context in
        for row in 0..<rows {
            for column in 0..<columns {
                context.setFillColor(CGColor(srgbRed: CGFloat((column * 53) % 256) / 255, green: CGFloat((row * 71 + column * 29) % 256) / 255,
                                             blue: CGFloat((column * row * 17) % 256) / 255, alpha: 1))
                context.fill(CGRect(x: column * side, y: row * side, width: side, height: side))
            }
        }
    }
    func raster(_ image: NSImage?) -> TestRaster? { image?.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap { TestRaster($0) } }
    func blur(_ image: CGImage, _ seed: UUID) -> TestRaster? { raster(RenderAssets.blurred(image, size: size, radius: CGFloat(side * 2), seed: seed)) }
    func same(_ a: TestRaster, _ b: TestRaster) -> Bool {
        a.width == b.width && (0..<a.height).allSatisfy { y in (0..<a.width).allSatisfy { x in a.colorAt(x: x, y: y) == b.colorAt(x: x, y: y) } }
    }
    guard let first = blur(dotted(0, 0), seed), let moved = blur(dotted(4, 4), seed), let again = blur(dotted(0, 0), seed),
          let shuffled = blur(tiles, seed), let reshuffled = blur(tiles, UUID()) else { check(false, "the blur renders"); return }
    check(first.width == columns * side && first.height == rows * side, "the blur keeps the image's size")
    check(same(first, again), "the same document always gets the same blur")
    check(same(first, moved), "nothing finer than the blur's blocks reaches it, so it can't be sharpened back")
    // Light's too: at 16/9 pixels a point its radius is these 16 pixels, and its blocks these 8.
    let lightSize = NSSize(width: size.width * 9 / 16, height: size.height * 9 / 16)
    func light(_ image: CGImage) -> TestRaster? {
        raster(RenderAssets.make(for: image, logicalSize: lightSize, mosaics: [], blurs: [.light], seed: seed).blur(.light))
    }
    if let lightFirst = light(dotted(0, 0)), let lightMoved = light(dotted(4, 4)) {
        check(same(lightFirst, lightMoved), "a Light blur can't be sharpened back either: nothing finer than its blocks reaches it")
    } else {
        check(false, "the Light blur renders")
    }
    var differing = 0
    for y in stride(from: 2, to: shuffled.height, by: 4) {
        for x in stride(from: 2, to: shuffled.width, by: 4) where !similar(shuffled.colorAt(x: x, y: y)!, reshuffled.colorAt(x: x, y: y)!, 0.008) {
            differing += 1
        }
    }
    let samples = (shuffled.width / 4) * (shuffled.height / 4)
    check(differing > samples / 3, "another seed blurs differently, so a guess blurred the same way doesn't match (\(differing) of \(samples))")

    // It still looks like a blur of the text: no block edges, and close to a plain blur. The snapshot shows all three.
    let text = NSSize(width: 320, height: 96)
    let context = CGContext(data: nil, width: Int(text.width) * 2, height: Int(text.height) * 2, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    context.scaleBy(x: 2, y: 2)
    for (index, line) in ["Card 4821 9930 1177 2046", "ana.rivera@example.com", "Token sk-7Qe2-xV9m-41Lp"].enumerated() {
        (line as NSString).draw(at: NSPoint(x: 12, y: text.height - 30 - CGFloat(index) * 28),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor(white: 0.1, alpha: 1)])
    }
    NSGraphicsContext.restoreGraphicsState()
    let shot = context.makeImage()!
    let secureImage = RenderAssets.make(for: shot, logicalSize: text, needsMosaic: false, seed: seed).blur
    let plainImage = ScreenCaptureManager.shared.createBlurImage(from: shot, size: text, radius: 28)
    guard let secure = raster(secureImage), let plain = raster(plainImage) else { check(false, "the text blurs render"); return }
    var step: CGFloat = 0, apart: CGFloat = 0
    for y in 0..<secure.height {
        for x in 0..<secure.width {
            let a = secure.colorAt(x: x, y: y)!, b = plain.colorAt(x: x, y: y)!
            apart += abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent)
            if x > 0 { step = max(step, abs(a.greenComponent - secure.colorAt(x: x - 1, y: y)!.greenComponent)) }
            if y > 0 { step = max(step, abs(a.greenComponent - secure.colorAt(x: x, y: y - 1)!.greenComponent)) }
        }
    }
    let mean = apart / CGFloat(secure.width * secure.height * 3)
    check(step < 0.04 && mean < 0.06, "the secure blur looks like a plain blur, with no blocks showing (step \(step), mean \(mean))")
    let sheet = NSImage(size: NSSize(width: text.width, height: text.height * 3 + 8))
    sheet.lockFocus()
    NSColor(white: 0.85, alpha: 1).setFill(); NSRect(origin: .zero, size: sheet.size).fill()
    NSImage(cgImage: shot, size: text).draw(in: NSRect(x: 0, y: text.height * 2 + 8, width: text.width, height: text.height))
    plainImage?.draw(in: NSRect(x: 0, y: text.height + 4, width: text.width, height: text.height))
    secureImage?.draw(in: NSRect(x: 0, y: 0, width: text.width, height: text.height))
    sheet.unlockFocus()
    if let tiff = sheet.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
        try png.write(to: TestEnv.output.appendingPathComponent("annotation-secure-blur.png"))
    }
}

/// Light, Medium and Strong mosaics and blurs. Medium is what every one was before there was a choice, so old files and
/// new ones made without choosing look as they did.
private func runRedactionStrengthChecks() throws {
    let medium = RedactionStrength.medium, light = RedactionStrength.light, strong = RedactionStrength.strong
    check(medium.mosaicBlock == 18 && medium.blurRadius == 14, "Medium is the mosaic and the blur there were before")
    check(RedactionStrength.allCases.allSatisfy { $0.mosaicBlock >= medium.mosaicBlock / 2 && $0.blurRadius >= medium.blurRadius / 2 }
          && light.mosaicBlock < medium.mosaicBlock && medium.mosaicBlock < strong.mosaicBlock
          && light.blurRadius < medium.blurRadius && medium.blurRadius < strong.blurRadius,
          "Light's blocks are smaller than Medium's but never under half of them, and Strong's larger")

    // Saved: Medium isn't written, so files don't change; a strength that's missing or unknown is Medium.
    let plain = AnnotationItem(tool: .blur, color: .gray, size: .medium, startPoint: NSPoint(x: 10, y: 10), endPoint: NSPoint(x: 50, y: 40))
    var hidden = plain
    hidden.strength = .strong
    let plainJSON = try JSONEncoder().encode(plain), strongJSON = try JSONEncoder().encode(hidden)
    let reopened = try JSONDecoder().decode(AnnotationItem.self, from: plainJSON), strongReopened = try JSONDecoder().decode(AnnotationItem.self, from: strongJSON)
    check(!String(decoding: plainJSON, as: UTF8.self).contains("strength") && reopened.strength == .medium && strongReopened.strength == .strong,
          "a Medium blur saves no strength, and a Strong one keeps its own")
    var object = try JSONSerialization.jsonObject(with: strongJSON) as? [String: Any] ?? [:]
    object["strength"] = 9
    let unknown = try? JSONDecoder().decode(AnnotationItem.self, from: JSONSerialization.data(withJSONObject: object))
    check(unknown?.tool == .blur && unknown?.strength == .medium, "a strength this version doesn't know opens as Medium")

    // Exported: a mosaic in blocks of its strength, 2 pixels a point, from the top-left corner.
    let texture = testImage(width: 600, height: 400)
    for strength in RedactionStrength.allCases {
        var document = try CaptureDocument(image: texture, logicalSize: NSSize(width: 300, height: 200), title: "Mosaic strength")
        var box = AnnotationItem(tool: .mosaic, color: .gray, size: .medium, startPoint: .zero, endPoint: NSPoint(x: 300, y: 200), mosaicShape: .rectangle)
        box.strength = strength
        document.annotations = [box]
        let exported = TestRaster(try document.annotatedCGImage())!
        let block = Int(strength.mosaicBlock * 2), rows = Array(stride(from: block / 2, to: 400, by: block))
        let edges = rows.filter { exported.colorAt(x: block - 1, y: $0) != exported.colorAt(x: block, y: $0) }.count
        check(rows.allSatisfy { exported.colorAt(x: 1, y: $0) == exported.colorAt(x: block - 2, y: $0) } && edges > rows.count / 2,
              "a \(strength.title) mosaic exports in blocks of \(block) pixels (\(edges) of \(rows.count) block edges)")
    }
    // Blurred: Light keeps more of broad stripes than Medium, and Strong less. The stripes are wide, so the shuffled blocks
    // (only where neighbors differ, at the stripes' edges) don't drown that out; each column is averaged down the image.
    let stripes = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    stripes.setFillColor(CGColor(gray: 1, alpha: 1)); stripes.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
    stripes.setFillColor(CGColor(gray: 0, alpha: 1))
    for x in stride(from: 0, to: 600, by: 240) { stripes.fill(CGRect(x: x, y: 0, width: 120, height: 400)) }
    let striped = stripes.makeImage()!
    let spreads = try RedactionStrength.allCases.map { strength -> CGFloat in
        var document = try CaptureDocument(image: striped, logicalSize: NSSize(width: 300, height: 200), title: "Blur strength")
        var blur = AnnotationItem(tool: .blur, color: .gray, size: .medium, startPoint: .zero, endPoint: NSPoint(x: 300, y: 200))
        blur.strength = strength
        document.annotations = [blur]
        let exported = TestRaster(try document.annotatedCGImage())!
        let rows = Array(stride(from: 20, to: 380, by: 4))
        let values = (60..<540).map { x in rows.map { exported.colorAt(x: x, y: $0)!.greenComponent }.reduce(0, +) / CGFloat(rows.count) }
        let mean = values.reduce(0, +) / CGFloat(values.count)
        return (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / CGFloat(values.count)).squareRoot()
    }
    check(spreads[0] > spreads[1] && spreads[1] > spreads[2] && spreads[2] > 0.001,
          "a Light blur leaves more of the picture than Medium, and Strong less (\(spreads.map { String(format: "%.3f", $0) }.joined(separator: " ")))")

    // In the editor: Strength for blurs and mosaics, remembered for each tool, and on [ and ].
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-strength-" + UUID().uuidString)!)
    let editor = ProjectEditorController(document: try TestEnv.document(title: "Strength", annotations: []))
    let canvas = editor.canvas, window = editor.window!
    canvas.settings = settings
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }
    editor.selectInspector(.annotate)
    window.layoutIfNeeded()
    let content = window.contentView!
    var control: NSSegmentedControl? { content.descendant("editor.style.strength", as: NSSegmentedControl.self) }
    check(control == nil, "Strength isn't made before a blur or a mosaic needs it")
    canvas.choose(.blur)
    window.layoutIfNeeded()
    check(control.map { !$0.isHiddenOrHasHiddenAncestor && $0.segmentCount == 3 && $0.selectedSegment == medium.rawValue
                        && $0.accessibilityLabel() == L("Strength") && $0.label(forSegment: 0) == light.title } == true,
          "a blur offers Light, Medium and Strong, at Medium, named for VoiceOver")
    control?.selectedSegment = strong.rawValue
    if let control { _ = control.sendAction(control.action, to: control.target) }
    func send(_ type: NSEvent.EventType, _ point: NSPoint) {
        let local = canvas.convert(canvas.viewRect(forDocument: NSRect(origin: point, size: .zero)).origin, to: nil)
        let event = mouseEvent(type, local.x, local.y, window: window)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }
    send(.leftMouseDown, NSPoint(x: 40, y: 40)); send(.leftMouseDragged, NSPoint(x: 100, y: 80)); send(.leftMouseUp, NSPoint(x: 160, y: 120))
    let drawn = canvas.document.annotations.last
    check(drawn?.tool == .blur && drawn?.strength == .strong, "a blur drawn after choosing Strong is Strong")
    let deadline = Date(timeIntervalSinceNow: 10)
    while !canvas.isPreviewReadyForDiagnostics && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
    check(canvas.isPreviewReadyForDiagnostics, "the editor makes the Strong blur's picture")
    canvas.choose(.mosaic)
    canvas.changeStyle(mosaicShape: .rectangle)
    window.layoutIfNeeded()
    check(control.map { !$0.isHiddenOrHasHiddenAncestor && $0.selectedSegment == medium.rawValue } == true
          && content.descendant("editor.style.mosaic")?.isHiddenOrHasHiddenAncestor == false,
          "the mosaic offers its shape and a strength of its own, still Medium")
    canvas.choose(.blur)
    check(canvas.strength == .strong && control?.selectedSegment == strong.rawValue, "the blur's Strong is remembered")

    guard let drawn else { return }
    canvas.select(drawn.id)
    window.makeFirstResponder(canvas)
    func press(_ chars: String, _ code: UInt16) { canvas.keyDown(with: keyEvent(chars, code: code, window: window)) }
    press("[", 33)
    var strength: RedactionStrength? { canvas.document.annotations.first { $0.id == drawn.id }?.strength }
    check(strength == .medium && canvas.undoManager?.undoActionName == L("Change Style") && control?.selectedSegment == medium.rawValue,
          "[ makes the selected blur Medium, in one undo step, and the inspector follows")
    press("[", 33); press("[", 33)
    check(strength == .light, "[ again makes it Light, and no lighter")
    press("]", 30); press("]", 30); press("]", 30)
    check(strength == .strong, "] makes it Strong, and no stronger")
    canvas.undo()
    check(strength == .medium, "the change is undone")
    try snapshot(editor, name: "editor-strength")
}

private func runAnnotationOverlayChecks() throws {
    let size = NSSize(width: 900, height: 600)
    let panel = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    let desktop = testImage(width: 1800, height: 1200)
    let canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(cgImage: desktop, size: size),
                                      screenCGImage: desktop, detectedWindows: [], settings: TestEnv.settings)
    let delegate = CanvasDelegate()
    canvas.delegate = delegate
    panel.contentView = canvas
    panel.makeFirstResponder(canvas)
    let toolbar = canvas.toolbar
    func mouse(_ type: NSEvent.EventType, _ point: NSPoint, modifiers: NSEvent.ModifierFlags = []) {
        let event = mouseEvent(type, point.x, point.y, window: panel, modifiers: modifiers)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }
    func drag(_ from: NSPoint, _ to: NSPoint) {
        mouse(.leftMouseDown, from)
        mouse(.leftMouseDragged, NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2))
        mouse(.leftMouseDragged, to)
        mouse(.leftMouseUp, to)
    }
    func click(_ point: NSPoint) { mouse(.leftMouseDown, point); mouse(.leftMouseUp, point) }
    func key(_ chars: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        canvas.keyDown(with: keyEvent(chars, code: code, window: panel, modifiers: modifiers))
    }
    func press(_ identifier: String) {
        let button = canvas.descendant(identifier) as? NSButton
        check(button != nil, "the style bar offers \(identifier)")
        button?.performClick(nil)
    }
    drag(NSPoint(x: 100, y: 550), NSPoint(x: 820, y: 60))
    check(canvas.isSelectionLocked, "a region is selected for annotating")

    key("l", code: 37)
    check(toolbar.selectedTool == .line && canvas.descendant("overlay.style.color.0") != nil, "L selects the line tool, with sizes and colors")
    drag(NSPoint(x: 150, y: 500), NSPoint(x: 400, y: 520))
    check(canvas.annotations.last?.tool == .line && toolbar.canUndo, "dragging draws a line")
    key("z", code: 6, modifiers: .command)
    check(canvas.annotations.isEmpty, "Command-Z undoes the line")
    key("z", code: 6, modifiers: [.command, .shift])

    // Arrow styles: the bar's choice draws new arrows and restyles a selected one, one undo step each.
    key("a", code: 0)
    for style in ArrowStyle.allCases {
        let button = canvas.descendant("overlay.style.arrow.\(style.rawValue)", as: OverlayHUDButton.self)
        check(button?.accessibilityLabel() == style.title, "the \(style.title) option is named for VoiceOver")
    }
    press("overlay.style.arrow.2")
    drag(NSPoint(x: 150, y: 440), NSPoint(x: 400, y: 440))
    check(canvas.annotations.last?.arrowStyle == .double, "new arrows take the chosen style")
    toolbar.selectTool(nil)
    click(NSPoint(x: 275, y: 441))
    check(canvas.selectedAnnotationID == canvas.annotations.last?.id && toolbar.arrowStyle == .double, "selecting an arrow shows its style")
    let beforeCurve = canvas.annotations.count
    press("overlay.style.arrow.3")
    check(canvas.annotations.last?.arrowStyle == .curved && canvas.annotations.count == beforeCurve, "the style bar restyles the selected arrow")
    key("z", code: 6, modifiers: .command)
    check(canvas.annotations.last?.arrowStyle == .double, "restyling an arrow is undone in one step")

    // A solid rectangle.
    key("r", code: 15)
    press("overlay.style.solid")
    drag(NSPoint(x: 450, y: 520), NSPoint(x: 560, y: 450))
    check(canvas.annotations.last?.fill == .solid && toolbar.fill == .solid, "the solid fill draws redaction boxes")

    // Mosaic: a rectangle by default, without sizes; the brush has them.
    key("m", code: 46)
    check(toolbar.mosaicShape == .rectangle && canvas.descendant("overlay.style.size.0") == nil && canvas.descendant("overlay.style.mosaic.0") != nil,
          "the mosaic draws rectangles by default, which have no size")
    drag(NSPoint(x: 600, y: 520), NSPoint(x: 760, y: 440))
    let mosaic = canvas.annotations.last!
    check(mosaic.tool == .mosaic && mosaic.mosaicShape == .rectangle && mosaic.isRegion && mosaic.boundingRect.width == 160, "dragging draws a mosaic rectangle")
    press("overlay.style.mosaic.0")
    check(canvas.descendant("overlay.style.size.0") != nil, "the mosaic brush has sizes")
    drag(NSPoint(x: 600, y: 400), NSPoint(x: 760, y: 400))
    check(canvas.annotations.last?.mosaicShape == .brush && canvas.annotations.last?.points.count == 3, "the mosaic brush still paints strokes")
    press("overlay.style.mosaic.1")

    // Letter counters count on their own.
    key("s", code: 1)
    press("overlay.style.step.1")
    click(NSPoint(x: 160, y: 360)); click(NSPoint(x: 200, y: 360))
    press("overlay.style.step.0")
    click(NSPoint(x: 240, y: 360))
    let steps = canvas.annotations.filter { $0.tool == .step }
    check(steps.map(\.stepLabel) == ["A", "B", "1"], "letter and number counters count separately")

    // Text: a drag draws a box the text wraps in; its style applies while typing.
    key("t", code: 17)
    press("overlay.style.textStyle.3")
    drag(NSPoint(x: 300, y: 340), NSPoint(x: 420, y: 300))
    let editor = canvas.textEditor
    check(editor?.wrapWidth == 120 && editor?.textStyle == .outline && abs((editor?.frame.maxY ?? 0) - 340) < 0.5,
          "dragging with the text tool opens a box of that width, from its top")
    editor?.insertText("Wraps inside the box", replacementRange: NSRange(location: NSNotFound, length: 0))
    let oneLine = AnnotationItem(tool: .text, color: .red, size: toolbar.selectedSize, text: "Wraps").textSize.height
    check((editor?.frame.height ?? 0) > oneLine * 1.5 && editor?.frame.width == 120, "typed text wraps in the box")
    press("overlay.style.textStyle.4")
    check(editor?.textStyle == .shadow, "a text style applies while typing")
    canvas.commitTextEditor()
    let text = canvas.annotations.last!
    check(text.tool == .text && text.textWidth == 120 && text.textStyle == .shadow && abs(text.startPoint.y + text.textSize.height - 340) < 1,
          "the finished text keeps its box and style")
    click(NSPoint(x: 600, y: 300))
    canvas.textEditor?.insertText("Plain", replacementRange: NSRange(location: NSNotFound, length: 0))
    canvas.commitTextEditor()
    check(canvas.annotations.last?.textWidth == nil, "a click with the text tool still starts text that grows with its line")

    // Spotlight: a rectangle or an ellipse, without sizes or colors.
    key("f", code: 3)
    check(canvas.descendant("overlay.style.size.0") == nil && canvas.descendant("overlay.style.color.0") == nil
          && canvas.descendant("overlay.style.spotlight.1", as: OverlayHUDButton.self)?.accessibilityLabel() == L("Spotlight: %@", SpotlightShape.ellipse.title),
          "the spotlight offers its shapes, named for VoiceOver")
    press("overlay.style.spotlight.1")
    drag(NSPoint(x: 640, y: 240), NSPoint(x: 780, y: 140))
    let spot = canvas.annotations.last!
    check(spot.tool == .spotlight && spot.spotlightShape == .ellipse, "the spotlight draws ellipses")
    toolbar.selectTool(nil)
    click(NSPoint(x: 710, y: 190))
    check(canvas.selectedAnnotationID == spot.id && toolbar.spotlightShape == .ellipse, "selecting a spotlight shows its shape")
    press("overlay.style.spotlight.0")
    check(canvas.annotations.last?.spotlightShape == .rectangle, "the style bar reshapes the selected spotlight")
    key("z", code: 6, modifiers: .command)
    check(canvas.annotations.last?.spotlightShape == .ellipse, "reshaping a spotlight is undone in one step")

    toolbar.selectTool(.text)
    try snapshot(window: panel, name: "annotation-styles-overlay", maxHeight: 1000)
    for tool in [AnnotationTool.arrow, .text, .step, .mosaic, .rectangle, .spotlight] {
        toolbar.selectTool(tool)
        canvas.layoutSubtreeIfNeeded()
        let frame = canvas.toolbar.frame
        check(frame.minX >= 0 && frame.maxX <= canvas.bounds.width, "the \(tool) style bar fits on the screen")
        let rendered = renderedTestBitmap(of: canvas, rect: frame.insetBy(dx: -12, dy: -12))
        try rendered?.representation(using: .png, properties: [:])?.write(to: TestEnv.output.appendingPathComponent("annotation-style-bar-\(tool).png"))
    }
    // A counter is reached first, even under a filled shape drawn after it.
    let counter = NSPoint(x: 480, y: 330)
    key("s", code: 1); click(counter)
    key("r", code: 15); press("overlay.style.solid")
    drag(NSPoint(x: counter.x - 50, y: counter.y + 40), NSPoint(x: counter.x + 50, y: counter.y - 40))
    toolbar.selectTool(nil)
    click(counter)
    let picked = canvas.annotations.first { $0.id == canvas.selectedAnnotationID }
    check(canvas.annotations.last?.tool == .rectangle && picked?.tool == .step && picked?.startPoint == counter,
          "in the overlay, a click on a counter under a shape picks the counter")
    panel.close()
}

/// Counters are drawn over every other annotation and reached first by a click, whatever was drawn after them.
private func runCounterOnTopChecks() throws {
    let step = AnnotationItem(tool: .step, color: Theme.annotationRed, size: .medium, startPoint: NSPoint(x: 100, y: 100), stepNumber: 1)
    var cover = AnnotationItem(tool: .rectangle, color: Theme.annotationBlue, size: .medium, startPoint: NSPoint(x: 60, y: 60), endPoint: NSPoint(x: 140, y: 140))
    cover.fill = .solid
    // Left of the number, inside the circle; y from the top.
    let shown = try renderAnnotations([step, cover]).colorAt(x: 89, y: 100)?.usingColorSpace(.sRGB)
    let red = Theme.annotationRed.usingColorSpace(.sRGB)!
    check(shown.map { abs($0.redComponent - red.redComponent) < 0.08 && abs($0.greenComponent - red.greenComponent) < 0.08
        && abs($0.blueComponent - red.blueComponent) < 0.08 } == true, "a counter is drawn over a filled shape drawn after it")

    let controller = ProjectEditorController(document: try TestEnv.document(title: "Counters on top", annotations: [step, cover]))
    let canvas = controller.canvas, window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    window.layoutIfNeeded()
    canvas.tool = nil
    let local = canvas.convert(step.startPoint, to: nil)
    canvas.mouseDown(with: mouseEvent(.leftMouseDown, local.x, local.y, window: window))
    canvas.mouseUp(with: mouseEvent(.leftMouseUp, local.x, local.y, window: window))
    check(canvas.selectedItem?.id == step.id, "in the editor, a click on a counter under a shape picks the counter")
    let beside = canvas.convert(NSPoint(x: 130, y: 70), to: nil)
    canvas.mouseDown(with: mouseEvent(.leftMouseDown, beside.x, beside.y, window: window))
    canvas.mouseUp(with: mouseEvent(.leftMouseUp, beside.x, beside.y, window: window))
    check(canvas.selectedItem?.id == cover.id, "and a click beside it picks the shape")
    window.orderOut(nil)
}

/// What spoken labels hook into: each shape drawn is reported once committed, and a label added while text is typed
/// is an undo step of its own that undoing the typing keeps.
private func runShapeFinishedChecks() throws {
    let controller = ProjectEditorController(document: try TestEnv.document(title: "Shapes finished", annotations: []))
    let canvas = controller.canvas, window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    window.layoutIfNeeded()
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
        let local = canvas.convert(NSPoint(x: x, y: y), to: nil)
        let event = mouseEvent(type, local.x, local.y, window: window)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }
    var finished: [AnnotationItem] = []
    canvas.onShapeFinished = { finished.append($0) }
    canvas.tool = .rectangle
    mouse(.leftMouseDown, 20, 20); mouse(.leftMouseDragged, 80, 60); mouse(.leftMouseUp, 80, 60)
    canvas.tool = .step
    mouse(.leftMouseDown, 120, 40); mouse(.leftMouseUp, 120, 40)
    canvas.tool = .rectangle
    mouse(.leftMouseDown, 20, 20); mouse(.leftMouseUp, 21, 21)
    check(finished.map(\.tool) == [.rectangle, .step] && finished.map(\.id) == canvas.document.annotations.map(\.id),
          "each shape drawn is reported once, after it's committed, and a slip of the mouse isn't")
    check(canvas.viewRect(forDocument: NSRect(x: 10, y: 10, width: 20, height: 20)).size == NSSize(width: 20, height: 20),
          "a document rect can be placed in the canvas")

    // A label lands while new text is typed.
    let shapes = canvas.document.annotations
    canvas.tool = nil
    canvas.beginText(in: NSRect(x: 40, y: 100, width: 120, height: 30))
    (window.firstResponder as? NSTextView)?.insertText("Typed", replacementRange: NSRange(location: NSNotFound, length: 0))
    let label = AnnotationItem(tool: .text, color: .red, size: .medium, startPoint: NSPoint(x: 90, y: 70), text: "Spoken")
    canvas.addAnnotation(label, actionName: L("Text"))
    check(canvas.isEditingText && canvas.document.annotations.contains { $0.id == label.id }, "a label lands without ending the typing")
    canvas.finishTextEditing()
    check(canvas.document.annotations.map(\.text).suffix(2) == ["Typed", "Spoken"], "the typed text and the label are both kept")
    canvas.undo()
    check(canvas.document.annotations.map(\.id) == shapes.map(\.id) + [label.id], "undoing the typing keeps the label")
    canvas.undo()
    check(canvas.document.annotations.map(\.id) == shapes.map(\.id), "undoing again takes the label away, as before both")
    canvas.redo(); canvas.redo()
    check(canvas.document.annotations.count == shapes.count + 2 && canvas.document.annotations.map(\.text).suffix(2) == ["Typed", "Spoken"],
          "redo brings both back")
    canvas.addAnnotation(AnnotationItem(tool: .text, color: .red, size: .medium, startPoint: NSPoint(x: 30, y: 130), text: "Again"), actionName: L("Text"))
    check(canvas.undoManager?.undoActionName == L("Text"), "a label added on its own is one undo step, named as asked")
    canvas.undo()
    check(canvas.document.annotations.count == shapes.count + 2, "and it undoes alone")
    window.orderOut(nil)
}

/// ⌥-drag in the editor moves a copy, as on the capture overlay; ⇧ still keeps the move on one axis.
private func runDuplicateDragChecks() throws {
    let box = AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 30, y: 40), endPoint: NSPoint(x: 180, y: 120))
    let arrow = AnnotationItem(tool: .arrow, color: .blue, size: .medium, startPoint: NSPoint(x: 220, y: 30), endPoint: NSPoint(x: 280, y: 90))
    let controller = ProjectEditorController(document: try TestEnv.document(title: "Duplicate drag", annotations: [box, arrow]))
    let canvas = controller.canvas, window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    window.layoutIfNeeded()
    defer { window.orderOut(nil) }
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ modifiers: NSEvent.ModifierFlags) {
        let local = canvas.convert(NSPoint(x: x, y: y), to: nil)
        let event = mouseEvent(type, local.x, local.y, window: window, modifiers: modifiers)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        default: canvas.mouseUp(with: event)
        }
    }
    func drag(_ from: NSPoint, _ to: NSPoint, _ modifiers: NSEvent.ModifierFlags) {
        mouse(.leftMouseDown, from.x, from.y, modifiers)
        mouse(.leftMouseDragged, (from.x + to.x) / 2, (from.y + to.y) / 2, modifiers)
        mouse(.leftMouseDragged, to.x, to.y, modifiers)
        mouse(.leftMouseUp, to.x, to.y, modifiers)
    }
    // The bottom edge, away from its handles.
    let edge = NSPoint(x: 60, y: 40)
    func unchanged(_ items: [AnnotationItem]) -> Bool {
        items.map(\.id) == [box.id, arrow.id] && items.map(\.startPoint) == [box.startPoint, arrow.startPoint]
    }

    drag(edge, NSPoint(x: 90, y: 20), .option)
    var items = canvas.document.annotations
    let copy = items.count == 3 ? items[1] : nil
    check(items.count == 3 && unchanged([items[0], items[2]]) && copy?.id != box.id && copy?.tool == .rectangle
          && copy?.startPoint == NSPoint(x: 60, y: 20) && copy?.endPoint == NSPoint(x: 210, y: 100) && canvas.selectedID == copy?.id,
          "⌥-drag moves a chosen copy, just above the annotation it copies, and leaves the annotation where it was")
    check(canvas.undoManager?.undoActionName == L("Duplicate"), "the copy is one undo step, named Duplicate")
    canvas.undo()
    check(unchanged(canvas.document.annotations), "one undo takes the copy away")
    canvas.redo()
    check(canvas.document.annotations.count == 3 && canvas.document.annotations[1].id == copy?.id, "and redo brings it back")
    canvas.undo()

    mouse(.leftMouseDown, edge.x, edge.y, .option)
    mouse(.leftMouseUp, edge.x, edge.y, .option)
    check(unchanged(canvas.document.annotations) && canvas.selectedID == box.id && canvas.undoManager?.canRedo == true,
          "⌥-click without a drag makes no copy, chooses the annotation and isn't an edit")

    // ⌥⇧: the copy moves along the larger part of the drag only.
    drag(edge, NSPoint(x: 100, y: 52), [.option, .shift])
    items = canvas.document.annotations
    check(items.count == 3 && unchanged([items[0], items[2]]) && items[1].startPoint == NSPoint(x: 70, y: 40) && items[1].endPoint == NSPoint(x: 220, y: 120),
          "⌥⇧-drag keeps the copy's move on one axis")
    canvas.undo()

    // A plain drag still moves the annotation itself.
    drag(edge, NSPoint(x: 70, y: 50), [])
    items = canvas.document.annotations
    check(items.count == 2 && items[0].id == box.id && items[0].startPoint == NSPoint(x: 40, y: 50)
          && canvas.undoManager?.undoActionName == L("Move"), "a drag without ⌥ moves the annotation, named Move")
}

private func runAnnotationEditorChecks() throws {
    let document = try TestEnv.document(title: "Annotation styles", annotations: [])
    let controller = ProjectEditorController(document: document)
    let canvas = controller.canvas
    let window = controller.window!
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
        // Document points (no crop or background: the canvas's own) to the window.
        let local = canvas.convert(NSPoint(x: x, y: y), to: nil)
        let placed = mouseEvent(type, local.x, local.y, window: window)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: placed)
        case .leftMouseDragged: canvas.mouseDragged(with: placed)
        default: canvas.mouseUp(with: placed)
        }
    }
    func drag(_ from: NSPoint, _ to: NSPoint) {
        mouse(.leftMouseDown, from.x, from.y)
        mouse(.leftMouseDragged, (from.x + to.x) / 2, (from.y + to.y) / 2)
        mouse(.leftMouseDragged, to.x, to.y)
        mouse(.leftMouseUp, to.x, to.y)
    }
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    window.layoutIfNeeded()
    controller.selectInspector(.annotate)

    canvas.keyDown(with: keyEvent("l", code: 37, window: window))
    check(canvas.tool == .line, "L chooses the line tool in the editor")
    drag(NSPoint(x: 20, y: 20), NSPoint(x: 120, y: 60))
    check(canvas.document.annotations.last?.tool == .line, "the editor draws lines")
    canvas.undo()
    check(canvas.document.annotations.isEmpty, "a line is undone in the editor")
    canvas.redo()

    // A curved arrow's middle handle bends it.
    canvas.tool = .arrow
    canvas.changeStyle(arrowStyle: .curved)
    drag(NSPoint(x: 40, y: 100), NSPoint(x: 240, y: 100))
    let arrow = canvas.document.annotations.last!
    check(arrow.arrowStyle == .curved && arrow.curve == nil && abs(arrow.effectiveCurve - AnnotationItem.defaultCurve) < 0.001, "the editor draws curved arrows")
    canvas.tool = nil
    canvas.select(arrow.id)
    let middle = arrow.curveMidpoint
    drag(middle, NSPoint(x: middle.x, y: 100 + 20))
    let bentArrow = canvas.document.annotations.last!
    check(abs(bentArrow.curveMidpoint.y - 120) < 1 && bentArrow.endPoint == arrow.endPoint, "dragging the middle handle bends the arrow")
    canvas.undo()
    check(canvas.document.annotations.last?.curve == nil, "bending is undone in one step")

    // Styles on a selection, undoable: fill, counter letters.
    canvas.tool = .rectangle
    drag(NSPoint(x: 160, y: 30), NSPoint(x: 260, y: 80))
    canvas.tool = nil
    canvas.select(canvas.document.annotations.last!.id)
    canvas.changeStyle(fill: .solid)
    check(canvas.document.annotations.last?.fill == .solid, "the inspector's fill makes a solid box")
    canvas.undo()
    check(canvas.document.annotations.last?.fill == FillStyle.none, "a fill change is undone")
    canvas.tool = .step
    canvas.changeStyle(stepStyle: .lowercase)
    mouse(.leftMouseDown, 280, 150); mouse(.leftMouseUp, 280, 150)
    check(canvas.document.annotations.last?.stepLabel == "a", "the editor adds letter counters")

    // Text: a drag sets the box, the side handles change its width.
    canvas.tool = .text
    canvas.changeStyle(textStyle: .marker)
    drag(NSPoint(x: 30, y: 180), NSPoint(x: 130, y: 150))
    check(canvas.isEditingText && canvas.textEditor != nil, "dragging with the text tool starts text in a box")
    canvas.textEditor?.insertText("Marked words that wrap", replacementRange: NSRange(location: NSNotFound, length: 0))
    canvas.finishTextEditing()
    let boxed = canvas.document.annotations.last!
    check(boxed.tool == .text && boxed.textWidth == 100 && boxed.textStyle == .marker && abs(boxed.startPoint.y + boxed.textSize.height - 180) < 1,
          "the text keeps its box width, style and top edge")
    canvas.tool = nil
    canvas.select(boxed.id)
    let right = boxed.hitBounds.insetBy(dx: 2, dy: 2)
    drag(NSPoint(x: right.maxX, y: right.midY), NSPoint(x: right.maxX + 60, y: right.midY))
    let wider = canvas.document.annotations.last!
    check(wider.textWidth == 160 && abs(wider.startPoint.y + wider.textSize.height - 180) < 1 && wider.textSize.height < boxed.textSize.height,
          "the right handle widens the box and the text rewraps from its top")
    canvas.undo()
    check(canvas.document.annotations.last?.textWidth == 100, "a width change is undone")

    // The inspector shows each tool's options, named for VoiceOver.
    let content = window.contentView!
    canvas.select(arrow.id)
    controller.selectInspector(.annotate)
    window.layoutIfNeeded()
    let arrowControl = content.descendant("editor.style.arrow", as: NSSegmentedControl.self)
    check(arrowControl.map { !$0.isHiddenOrHasHiddenAncestor && $0.selectedSegment == ArrowStyle.curved.rawValue } == true,
          "the inspector shows the selected arrow's style")
    check(arrowControl.map { control in ArrowStyle.allCases.allSatisfy { control.image(forSegment: $0.rawValue)?.accessibilityDescription == $0.title } } == true,
          "arrow style segments are named for VoiceOver")
    try snapshot(controller, name: "annotation-styles-editor-arrow")
    canvas.select(boxed.id)
    window.layoutIfNeeded()
    let textControl = content.descendant("editor.style.textStyle", as: NSSegmentedControl.self)
    check(textControl.map { !$0.isHiddenOrHasHiddenAncestor && $0.selectedSegment == TextStyle.marker.rawValue } == true,
          "the inspector shows the selected text's style")
    try snapshot(controller, name: "annotation-styles-editor-text")
    canvas.select(nil)
    canvas.tool = .mosaic
    window.layoutIfNeeded()
    check(content.descendant("editor.style.mosaic", as: NSSegmentedControl.self).map { !$0.isHiddenOrHasHiddenAncestor } == true
          && content.descendant("editor.style.size", as: NSSegmentedControl.self).map { $0.isHiddenOrHasHiddenAncestor } == true,
          "a mosaic rectangle offers its shape and no size")

    // The fixture is a 2× capture: the export draws the line drawn above at its place in pixels.
    let raster = TestRaster(try canvas.document.renderedCGImage())!
    let line = canvas.document.annotations.first { $0.tool == .line }!
    check(raster.width == 600 && similar(raster.colorAt(x: 140, y: 400 - 1 - 80)!, line.color, 0.12), "a Retina export draws the editor's annotations in pixels")

    // Spotlights: the inspector offers their shape, which a selected one takes.
    canvas.tool = .spotlight
    window.layoutIfNeeded()
    let spotlightControl = content.descendant("editor.style.spotlight", as: NSSegmentedControl.self)
    check(spotlightControl.map { !$0.isHiddenOrHasHiddenAncestor && $0.segmentCount == 2 } == true
          && content.descendant("editor.style.size", as: NSSegmentedControl.self)?.isHiddenOrHasHiddenAncestor == true,
          "the inspector offers spotlight shapes and no size")
    canvas.changeStyle(spotlightShape: .ellipse)
    drag(NSPoint(x: 200, y: 120), NSPoint(x: 280, y: 180))
    let spot = canvas.document.annotations.last!
    check(spot.tool == .spotlight && spot.spotlightShape == .ellipse, "the editor draws ellipse spotlights")
    canvas.tool = nil
    canvas.select(spot.id)
    window.layoutIfNeeded()
    check(spotlightControl?.selectedSegment == SpotlightShape.ellipse.rawValue, "the inspector shows the selected spotlight's shape")
    canvas.changeStyle(spotlightShape: .rectangle)
    check(canvas.document.annotations.last?.spotlightShape == .rectangle, "a selected spotlight takes the chosen shape")
    canvas.undo()
    check(canvas.document.annotations.last?.spotlightShape == .ellipse, "a shape change is undone")
    window.close()
}

/// Text in points of one's own from the font size stepper, the sizes as its quick picks, and the Mono style.
private func runTextSizeChecks() throws {
    // The model: a size in points over the size's, saved only when set; Mono letters are monospaced on a dark label.
    var big = AnnotationItem(tool: .text, color: .red, size: .medium, startPoint: NSPoint(x: 20, y: 20), text: "Big")
    let medium = big.textSize
    big.fontSize = 36
    check(big.textFont.pointSize == 36 && big.textFontSize == 36 && big.textSize.height > medium.height, "a font size of its own sizes the text")
    let plainJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AnnotationItem(tool: .text, color: .red, size: .medium, text: "A"))) as! [String: Any]
    let bigJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(big)) as! [String: Any]
    let reopened = try JSONDecoder().decode(AnnotationItem.self, from: JSONEncoder().encode(big))
    check(plainJSON["fontSize"] == nil && bigJSON["fontSize"] as? Double == 36 && reopened.fontSize == 36, "the size is saved with the project only when set")
    for bad in [2.0, 500] {
        var json = bigJSON
        json["fontSize"] = bad
        check((try? JSONDecoder().decode(AnnotationItem.self, from: JSONSerialization.data(withJSONObject: json))) == nil, "a project with text of \(bad) pt isn't opened")
    }
    let mono = AnnotationItem(tool: .text, color: Theme.ink, size: .medium, startPoint: NSPoint(x: 40, y: 60), text: "ls -la", textStyle: .mono)
    check(mono.textFont.fontDescriptor.symbolicTraits.contains(.monoSpace) && mono.textStyle.hasLabel && TextStyle.mono.title == L("Mono"),
          "Mono text is monospaced, on a label")
    let (letters, label) = AnnotationRenderer.textColors(mono)
    check(letters.hexString == "#FFFFFF" && (label?.perceivedBrightness ?? 1) < 0.2, "dark Mono letters turn white on its dark label")
    let monoJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(mono)) as! [String: Any]
    let reopenedMono = try JSONDecoder().decode(AnnotationItem.self, from: JSONEncoder().encode(mono))
    check(monoJSON["textStyle"] as? Int == TextStyle.mono.rawValue && monoJSON["textBackground"] == nil && reopenedMono.textStyle == .mono,
          "Mono is saved as itself; earlier versions draw it plain")
    let raster = try renderAnnotations([mono])
    let box = NSRect(origin: mono.startPoint, size: mono.textSize)
    check(color(raster, box.minX + 2, box.midY).perceivedBrightness < 0.2 && color(raster, box.minX - 4, box.midY).perceivedBrightness > 0.4,
          "Mono draws its dark label behind the letters")

    // The editor: the stepper and the field set the selected text's size; the sizes pick theirs again.
    let text = AnnotationItem(tool: .text, color: .red, size: .medium, startPoint: NSPoint(x: 30, y: 60), text: "Sized")
    let controller = ProjectEditorController(document: try TestEnv.document(title: "Text sizes", annotations: [text]))
    let canvas = controller.canvas, window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    controller.selectInspector(.annotate)
    canvas.select(text.id)
    window.layoutIfNeeded()
    let content = window.contentView!
    let field = content.descendant("editor.style.fontSize", as: NSTextField.self)!
    let stepper = content.descendant("editor.style.fontSizeStepper", as: NSStepper.self)!
    let sizes = content.descendant("editor.style.size", as: NSSegmentedControl.self)!
    check(!field.isHiddenOrHasHiddenAncestor && field.stringValue == "20" && sizes.selectedSegment == StrokeSize.medium.rawValue
          && field.accessibilityLabel() == L("Font Size") && stepper.accessibilityLabel() == L("Font Size"),
          "selected text shows its size in points beside the quick picks, named for VoiceOver")
    stepper.doubleValue = 21
    stepper.sendAction(stepper.action, to: stepper.target)
    check(canvas.document.annotations[0].fontSize == 21 && field.stringValue == "21" && sizes.selectedSegment == -1
          && canvas.undoManager?.undoActionName == L("Font Size"), "the stepper sets 21 pt, which none of the quick picks is")
    field.stringValue = "500"
    field.sendAction(field.action, to: field.target)
    check(canvas.document.annotations[0].fontSize == AnnotationItem.fontSizes.upperBound && field.stringValue == "160", "a typed size stays within the sizes text may have")
    field.stringValue = "big"
    field.sendAction(field.action, to: field.target)
    check(canvas.document.annotations[0].fontSize == 160 && field.stringValue == "160", "what isn't a number changes nothing")
    try snapshot(controller, name: "editor-text-size")
    window.makeKeyAndOrderFront(nil)
    sizes.selectedSegment = StrokeSize.small.rawValue
    sizes.sendAction(sizes.action, to: sizes.target)
    check(canvas.document.annotations[0].size == .small && canvas.document.annotations[0].fontSize == nil && field.stringValue == "14",
          "a quick pick sets its size again")
    canvas.undo()
    check(canvas.document.annotations[0].fontSize == 160, "and is undone back to the size of one's own")

    // Mono from the text styles, and new text in the size the stepper shows.
    let styles = content.descendant("editor.style.textStyle", as: NSSegmentedControl.self)!
    check(styles.segmentCount == TextStyle.allCases.count, "the text styles include Mono")
    styles.selectedSegment = TextStyle.mono.rawValue
    styles.sendAction(styles.action, to: styles.target)
    check(canvas.document.annotations[0].textStyle == .mono, "Mono is chosen for the selected text")
    canvas.select(nil)
    canvas.tool = .text
    controller.selectInspector(.annotate)
    window.layoutIfNeeded()
    stepper.doubleValue = 30
    stepper.sendAction(stepper.action, to: stepper.target)
    canvas.beginText(in: NSRect(x: 40, y: 120, width: 140, height: 30))
    (window.firstResponder as? NSTextView)?.insertText("New", replacementRange: NSRange(location: NSNotFound, length: 0))
    canvas.finishTextEditing()
    check(canvas.fontSize == 30 && canvas.document.annotations.last?.text == "New" && canvas.document.annotations.last?.fontSize == 30,
          "new text takes the size the stepper shows")
    window.orderOut(nil)

    // The overlay offers Mono with the other text styles.
    let toolbar = OverlayToolbarView()
    toolbar.selectTool(.text)
    let monoButton = toolbar.descendant("overlay.style.textStyle.\(TextStyle.mono.rawValue)", as: OverlayHUDButton.self)
    check(monoButton?.accessibilityLabel() == L("Text Style: %@", L("Mono")), "the overlay's text styles include Mono")
}

/// Counts what the toolbar asks of its canvas.
private final class ToolbarRecorder: OverlayToolbarDelegate {
    var spokenLabelClicks = 0
    func toolbarDidSelectTool(_ tool: AnnotationTool?) {}
    func toolbarDidSelectSize(_ size: StrokeSize) {}
    func toolbarDidSelectColor(_ color: NSColor) {}
    func toolbarDidChangeOption(_ option: OverlayToolbarView.Option) {}
    func toolbarDidClickUndo() {}
    func toolbarDidClickRedo() {}
    func toolbarDidClickOCR() {}
    func toolbarDidClickPin() {}
    func toolbarDidClickBeautify() {}
    func toolbarDidClickSave() {}
    func toolbarDidClickCancel() {}
    func toolbarDidClickDone() {}
    func toolbarDidHover(_ rect: NSRect?, title: String, shortcut: String?) {}
    func toolbarDidClickSpokenLabels() { spokenLabelClicks += 1 }
}

/// The overlay's mic for Speak After Each Shape: hidden until the canvas says how it stands, then after the tools.
private func runOverlaySpokenLabelsButtonChecks() {
    let toolbar = OverlayToolbarView()
    let recorder = ToolbarRecorder()
    toolbar.delegate = recorder
    let width = toolbar.mainBarSize.width
    check(toolbar.descendant("overlay.spokenLabels") == nil && toolbar.spokenLabels == nil, "the overlay's mic is hidden until it's shown")
    toolbar.showSpokenLabels(.on)
    let mic = toolbar.descendant("overlay.spokenLabels", as: OverlayHUDButton.self)
    let lastTool = toolbar.descendant("overlay.tool." + String(describing: AnnotationTool.toolbarOrder.last!))
    check(mic?.symbol == "mic.fill" && mic?.iconTint == Theme.hudBrand && mic?.label == L("Speak After Each Shape: On")
          && mic?.accessibilityValue() as? String == L("On") && toolbar.mainBarSize.width > width
          && (mic.map { $0.frame.minX > (lastTool?.frame.maxX ?? .infinity) } ?? false), "on, the mic shows filled in the brand color after the tools")
    mic?.performClick(nil)
    check(recorder.spokenLabelClicks == 1, "a click on the mic goes to the canvas")
    toolbar.showSpokenLabels(.microphoneDenied)
    let dot = mic?.subviews.first
    check(mic?.symbol == "mic" && mic?.iconTint == nil && dot?.isHidden == false && mic?.accessibilityValue() as? String == L("Off")
          && mic?.label == L("Microphone access is off. Turn it on in System Settings › Privacy & Security › Microphone."),
          "with the microphone off in System Settings, a dot marks the mic and its tooltip says where to turn it on")
    toolbar.showSpokenLabels(.off)
    check(mic?.symbol == "mic.slash" && dot?.isHidden == true && mic?.label == L("Speak After Each Shape: Off"), "off, the mic is struck through")
    toolbar.showSpokenLabels(nil)
    check(toolbar.descendant("overlay.spokenLabels") == nil && toolbar.mainBarSize.width == width, "hidden again, the bar is as before")
}
