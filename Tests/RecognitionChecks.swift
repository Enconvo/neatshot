import Cocoa
import CoreImage

/// Tiled OCR for tall and wide captures, QR link safety, and the OCR window.
func runRecognitionChecks() throws {
    try runTilingPlanChecks()
    try runRowRecoveryChecks()
    try runRealLongRecognitionChecks()
    let tall = try runTallRecognitionChecks()
    try runWideRecognitionChecks()
    try runOCRWindowChecks(tall: tall)
}

// MARK: - Fixtures

/// A white bitmap drawn with AppKit at one point per pixel, bottom-left origin.
private func renderBitmap(width: Int, height: Int, background: NSColor = .white, _ draw: (CGContext) -> Void) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(background.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    draw(context)
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()!
}

/// Draws a line of text whose top edge is `top` pixels below the top of the image; returns its rect (top-left origin).
@discardableResult
private func drawLine(_ text: String, x: CGFloat, top: CGFloat, imageHeight: Int, size: CGFloat = 44,
                      weight: NSFont.Weight = .semibold, color: NSColor = .black) -> CGRect {
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
    let measured = (text as NSString).size(withAttributes: attributes)
    (text as NSString).draw(at: NSPoint(x: x, y: CGFloat(imageHeight) - top - measured.height), withAttributes: attributes)
    return CGRect(x: x, y: top, width: measured.width, height: measured.height)
}

private func qrImage(_ payload: String, side: CGFloat) -> CGImage {
    let filter = CIFilter(name: "CIQRCodeGenerator")!
    filter.setValue(Data(payload.utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    let output = filter.outputImage!
    let scale = (side / output.extent.width).rounded(.down)
    let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    return CIContext().createCGImage(scaled, from: scaled.extent)!
}

/// Draws a QR code whose top edge is `top` pixels below the top of the image; returns its rect (top-left origin).
@discardableResult
private func drawQR(_ code: CGImage, in context: CGContext, x: CGFloat, top: CGFloat, imageHeight: Int) -> CGRect {
    let rect = CGRect(x: x, y: CGFloat(imageHeight) - top - CGFloat(code.height), width: CGFloat(code.width), height: CGFloat(code.height))
    context.interpolationQuality = .none
    context.draw(code, in: rect)
    return CGRect(x: x, y: top, width: rect.width, height: rect.height)
}

private func occurrences(of word: String, in text: String) -> Int { text.components(separatedBy: word).count - 1 }

private func isolatedOCRSettings() -> AppSettings {
    AppSettings(defaults: UserDefaults(suiteName: "ENShotRecognitionChecks-" + UUID().uuidString)!)
}

private func arrowKey(_ key: Int) -> String { String(Character(UnicodeScalar(UInt32(key))!)) }

private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while Date() < deadline, !condition() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
}

// MARK: - Tiling

private func runTilingPlanChecks() throws {
    for (width, height) in [(3024, 1964), (1290, 2796), (5120, 1440), (6016, 3384), (1600, 4000), (600, 400)] {
        check(!RecognitionTiling(width: width, height: height).isTiled, "a \(width)×\(height) image is still read in one pass")
    }
    let tall = RecognitionTiling(width: 3000, height: 60000)
    check(tall.isTiled && tall.vertical && tall.spans.first?.lowerBound == 0 && tall.spans.last?.upperBound == 60000,
          "a 3000×60000 scrolling capture is split into strips that cover it")
    check(zip(tall.spans, tall.spans.dropFirst()).allSatisfy { $0.upperBound - $1.lowerBound >= 256 },
          "neighbouring strips overlap by more than a line of text")
    check(tall.spans.allSatisfy { $0.count <= 4500 } && tall.spans.count <= 20, "strips stay screenshot-sized and few")
    let cores = tall.spans.indices.map(tall.core)
    check(cores.first?.lower == 0 && cores.last?.upper == 60000 && zip(cores, cores.dropFirst()).allSatisfy { $0.upper == $1.lower },
          "strip cores partition the image, so every line belongs to one strip")
    let wide = RecognitionTiling(width: 20000, height: 1000)
    check(wide.isTiled && !wide.vertical && wide.rect(1).height == 1000 && wide.seamRects.count == wide.spans.count - 1,
          "a very wide image is split into full-height columns with a QR pass over each seam")
    let largestTile = tall.spans.indices.map { tall.rect($0).width * tall.rect($0).height }.max()!
    check(tall.seamRects.allSatisfy { $0.width * $0.height <= largestTile },
          "text recovery reuses tile-sized seam crops rather than allocating another full long image")

    // Cancelled work stops before Vision runs.
    let cancelled = RecognitionCancellation()
    cancelled.cancel()
    var threw = false
    do { _ = try CaptureRecognition.recognize(testImage(), languages: ["en-US"], cancellation: cancelled) } catch is CancellationError { threw = true }
    check(threw, "a cancelled recognition stops with CancellationError")
    threw = false
    do { _ = try CaptureRecognition.recognize(testImage(), languages: ["en-US"], cancellation: RecognitionCancellation(stopWhen: { true })) } catch is CancellationError { threw = true }
    check(threw, "a recognition whose source changed stops")

    // QR links that could mislead aren't offered as links.
    check(RecognizedCode(payload: "https://example.com/events", box: .zero).url != nil, "a plain https QR link can be opened")
    check(RecognizedCode(payload: "https://example.com/\u{202E}gpj.exe", box: .zero).url == nil, "a link with a right-to-left override isn't opened")
    check(RecognizedCode(payload: "https://exa\u{200B}mple.com", box: .zero).url == nil, "a link with an invisible character isn't opened")
    check(RecognizedCode(payload: "https://example.com\nhttps://evil.example", box: .zero).url == nil, "a payload with a line break isn't one link")
    check(RecognizedCode(payload: "file:///etc/passwd", box: .zero).url == nil, "file links aren't opened")
    for scheme in ["javascript:alert(1)", "enshot://history", "neatshot://history", "x-apple.systempreferences:com.apple.preference.security", "smb://server/share", "ftp://example.com"] {
        check(RecognizedCode(payload: scheme, box: .zero).url == nil, "a QR code can't open \(scheme.prefix(12))…")
    }
    check(RecognizedCode(payload: "https://\u{0430}pple.com/login", box: .zero).url == nil, "a host spelled with a look-alike Cyrillic letter isn't opened")
    check(RecognizedCode(payload: "https://例子.中国/", box: .zero).url == nil, "a host in another script is offered as text, not as a link")
    check(RecognizedCode(payload: "https://xn--pple-43d.com/", box: .zero).url != nil, "a host written as punycode, which shows what it is, can be opened")
    check(RecognizedCode(payload: "https://bank.example\\@evil.example/", box: .zero).url == nil, "a backslash that browsers read as a slash can't hide the host")
    check(RecognizedCode(payload: "https://bank.example@evil.example/", box: .zero).url == nil, "a user name before the host isn't opened")
    check(RecognizedCode(payload: "https://example.com/搜索?q=中文", box: .zero).url?.host == "example.com", "a link with text in its path still opens")
    let longPath = String(repeating: "a", count: 4_000)
    check(RecognizedCode(payload: "https://example.com/" + longPath, box: .zero).url != nil
          && RecognizedCode(payload: "https://example.com/" + longPath + longPath, box: .zero).url == nil,
          "very long QR payloads are offered as text instead of a link")
}

// MARK: - Text recovered from shifted row strips

private func runRowRecoveryChecks() throws {
    typealias Line = CaptureRecognition.TileLine
    func line(_ text: String, x: CGFloat = 20, y: CGFloat, width: CGFloat = 240, depth: CGFloat = 100) -> Line {
        Line(text: text, rect: CGRect(x: x, y: y, width: width, height: 20), tile: 0, depth: depth)
    }
    let alpha = line("ALPHA", y: 100), delta = line("DELTA", y: 400)
    let recovered = try CaptureRecognition.mergingRowRecovery(primary: [alpha, delta], recovery: [
        line("BRAVO", y: 200, depth: 300), line("CHARLIE", y: 300),
        line("BRAVO edge misread", y: 200, depth: 10), line("ALPHA alternate misread", y: 100, depth: 500),
    ])
    check(recovered.map(\.text) == ["ALPHA", "BRAVO", "CHARLIE", "DELTA"],
          "shifted OCR restores missing whole rows once, in reading order, keeping primary reads and the deepest recovery")
    check(recovered.map(\.rect.minY) == [100, 200, 300, 400] && recovered[0].rect == alpha.rect && recovered[3].rect == delta.rect,
          "recovering omitted lines preserves their whole-image boxes and existing line positions")

    let repeated = try CaptureRecognition.mergingRowRecovery(primary: [line("Repeated heading", y: 100), line("Repeated heading", y: 300)],
                                                             recovery: [line("Repeated heading", y: 100), line("Repeated heading", y: 300)])
    check(repeated.count == 2 && repeated.map(\.rect.minY) == [100, 300],
          "identical text in different places stays separate while duplicate observations at one position collapse")

    let full = line("FIRST MIDDLE LAST", y: 200, width: 220)
    let whole = try CaptureRecognition.mergingRowRecovery(primary: [line("LAST", x: 180, y: 200, width: 60)], recovery: [full])
    check(whole.count == 1 && whole[0].text == full.text && whole[0].rect == full.rect,
          "a complete recovery replaces a primary fragment without losing the start of its line")
    let fragments = try CaptureRecognition.mergingRowRecovery(primary: [line("FIRST", y: 200, width: 70),
        line("LAST", x: 180, y: 200, width: 60), line("SIDE", x: 400, y: 200, width: 80)], recovery: [full])
    check(fragments.map(\.text) == ["FIRST MIDDLE LAST", "SIDE"] && fragments[0].rect == full.rect,
          "one whole row replaces both horizontal fragments without repeating their words or swallowing another column")
    let intact = try CaptureRecognition.mergingRowRecovery(primary: [full], recovery: [line("LAST", x: 180, y: 200, width: 60)])
    check(intact.count == 1 && intact[0].text == full.text && intact[0].rect == full.rect,
          "a shorter recovery never truncates an intact primary line")

    let tiling = RecognitionTiling(width: 660, height: 5982), crop = tiling.seamRects[0]
    func box(top: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: 20 / crop.width, y: 1 - (top + height) / crop.height, width: 240 / crop.width, height: height / crop.height)
    }
    let clipped = CaptureRecognition.recoveryRowLine("CLIPPED", box(top: 1, height: 10), tile: 0, tileRect: crop, tiling: tiling)
    let complete = CaptureRecognition.recoveryRowLine("WHOLE", box(top: 100, height: 20), tile: 0, tileRect: crop, tiling: tiling)
    check(clipped == nil && complete.map { abs($0.rect.minY - crop.minY - 100) < 0.001 && abs($0.rect.height - 20) < 0.001 } == true,
          "recovery excludes clipped crop-edge text and maps complete lines onto the full long image")
    let cancelled = RecognitionCancellation()
    cancelled.cancel()
    var stopped = false
    do { _ = try CaptureRecognition.mergingRowRecovery(primary: [alpha], recovery: [full], cancellation: cancelled) }
    catch is CancellationError { stopped = true }
    check(stopped, "cancellation also stops the spatial recovery merge")
}

/// Safe acceptance screenshots containing only 60 fixture rows. On macOS 27, the narrow primary pass omits
/// rows 40/41, while every wide primary strip is empty. Short crops alone would hide those context-dependent misses.
private func runRealLongRecognitionChecks() throws {
    let pattern = try NSRegularExpression(pattern: #"row\s+(\d{3})\s*[•·・]?\s*token\s*(\d+)"#, options: .caseInsensitive)
    func verify(_ name: String, tokens: [Int], firstRowY: CGFloat, highlighted: [Int]) throws {
        let url = TestEnv.projectDirectory.appendingPathComponent("Tests/Fixtures/" + name)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CaptureError.imageUnavailable
        }
        let result = try CaptureRecognition.recognize(image, languages: ["en-US"])
        let text = result.text
        let found = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> [Int]? in
            guard let row = Range(match.range(at: 1), in: text), let token = Range(match.range(at: 2), in: text),
                  let id = Int(text[row]), let value = Int(text[token]) else { return nil }
            return [id, value]
        }
        check(found == (0..<60).map { [$0 + 1, tokens[$0]] },
              "\(name) OCR reads all 60 numbered rows and tokens exactly once in order")
        for id in highlighted {
            let word = String(format: "%03d", id)
            let block = result.blocks.first { $0.lines.contains { $0.contains(word) && $0.localizedCaseInsensitiveContains("row") } }
            let expectedY = firstRowY + CGFloat((id - 1) * 100)
            check(block.map { abs((1 - $0.box.midY) * CGFloat(image.height) - expectedY) < 10 } == true,
                  "\(name) row \(id) keeps its original whole-image OCR highlight position")
        }
        check(result.codes.isEmpty, "\(name) text recovery does not invent or duplicate QR codes")
    }
    try verify("scroll-60-rows.png", tokens: (0..<60).map { $0 * $0 + 131 }, firstRowY: 27, highlighted: [40, 41])
    try verify("scroll-wide-60-rows.png", tokens: Array(repeating: 131, count: 60), firstRowY: 34, highlighted: [1, 9, 52, 60])
}

// MARK: - Tall capture

private func runTallRecognitionChecks() throws -> (image: CGImage, result: CaptureRecognitionResult) {
    let width = 1200, height = 24000
    let tiling = RecognitionTiling(width: width, height: height)
    check(tiling.isTiled && tiling.vertical, "a 1200×24000 capture is read in strips")
    let seams = (1..<tiling.spans.count).map { CGFloat(tiling.spans[$0].lowerBound + tiling.spans[$0 - 1].upperBound) / 2 }
    let payload = "https://enshot.app/tiles/lower-part"
    let code = qrImage(payload, side: 420)
    var drawn: [(word: String, rect: CGRect)] = []
    var qrRect = CGRect.zero
    let image = renderBitmap(width: width, height: height) { context in
        func line(_ word: String, _ text: String, top: CGFloat) { drawn.append((word, drawLine(text, x: 60, top: top, imageHeight: height))) }
        line("ALPHA", "ALPHA TOP LINE 1111", top: 300)
        // Inside an overlap, away from its middle: whole in two strips.
        line("ECHO", "ECHO OVERLAP LINE 5555", top: CGFloat(tiling.spans[2].lowerBound) + 40)
        // Centred on the middle of an overlap, where the strips hand over.
        line("CHARLIE", "CHARLIE ON THE SEAM 3333", top: seams[4] - 26)
        line("BRAVO", "BRAVO MIDDLE LINE 2222", top: 12000)
        line("DELTA", "DELTA BOTTOM LINE 4444", top: 23700)
        // Larger than the overlap and centred on a seam, so neither neighbouring strip holds all of it.
        let seam = seams[seams.count * 3 / 4]
        qrRect = drawQR(code, in: context, x: 700, top: seam - CGFloat(code.height) / 2, imageHeight: height)
    }
    let start = Date()
    let result = try CaptureRecognition.recognize(image, languages: ["en-US"])
    print("Tall recognition: \(tiling.spans.count) strips in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
    let text = result.text
    for (word, _) in drawn {
        check(occurrences(of: word, in: text) == 1, "tiled OCR reads the \(word) line of a tall capture exactly once")
    }
    let positions = drawn.sorted { $0.rect.minY < $1.rect.minY }.compactMap { text.range(of: $0.word)?.lowerBound }
    check(positions.count == drawn.count && zip(positions, positions.dropFirst()).allSatisfy { $0 < $1 },
          "tiled OCR keeps top-to-bottom reading order")
    for (word, rect) in drawn {
        guard let block = result.blocks.first(where: { $0.text.contains(word) }) else { continue }
        let midY = (1 - block.box.midY) * CGFloat(height), minX = block.box.minX * CGFloat(width)
        check(abs(midY - rect.midY) < 40 && abs(minX - rect.minX) < 40 && abs(block.box.width * CGFloat(width) - rect.width) < rect.width * 0.3,
              "the \(word) block's box maps back onto the whole image (Vision coordinates)")
    }
    check(result.codes.count == 1 && result.codes.first?.payload == payload, "a QR code across a strip seam is found once")
    if let box = result.codes.first?.box {
        check(abs(box.midX * CGFloat(width) - qrRect.midX) < 40 && abs((1 - box.midY) * CGFloat(height) - qrRect.midY) < 40,
              "the QR box maps back onto the whole image")
    }
    return (image, result)
}

// MARK: - Wide capture

private func runWideRecognitionChecks() throws {
    let width = 9000, height = 1000
    let tiling = RecognitionTiling(width: width, height: height)
    check(tiling.isTiled && !tiling.vertical, "a 9000×1000 image is read in columns")
    let seam = CGFloat(tiling.spans[1].lowerBound + tiling.spans[0].upperBound) / 2
    let sentence = "QUICK BROWN FOXES JUMP OVER LAZY DOGS"
    var crossing = CGRect.zero
    let image = renderBitmap(width: width, height: height) { _ in
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 48, weight: .semibold)]
        let lineWidth = (sentence as NSString).size(withAttributes: attributes).width
        crossing = drawLine(sentence, x: seam - lineWidth / 2, top: 300, imageHeight: height, size: 48)
        drawLine("SECOND LINE STAYS WHOLE", x: CGFloat(tiling.spans[3].lowerBound) + 400, top: 600, imageHeight: height, size: 48)
    }
    let result = try CaptureRecognition.recognize(image, languages: ["en-US"])
    let lines = result.blocks.flatMap(\.lines)
    let joined = lines.first { $0.contains("QUICK") }
    check(joined?.contains("DOGS") == true && occurrences(of: "QUICK", in: result.text) == 1 && occurrences(of: "DOGS", in: result.text) == 1,
          "a line cut by a column seam is joined back into one line")
    check(occurrences(of: "BROWN", in: result.text) + occurrences(of: "JUMP", in: result.text) + occurrences(of: "LAZY", in: result.text) == 3,
          "words near a column seam aren't repeated")
    check(occurrences(of: "SECOND", in: result.text) == 1, "a line inside one column is read once")
    if let block = result.blocks.first(where: { $0.text.contains("QUICK") }) {
        check(abs(block.box.minX * CGFloat(width) - crossing.minX) < 60 && abs(block.box.maxX * CGFloat(width) - crossing.maxX) < 60,
              "the joined line's box spans both columns")
    }
}

// MARK: - OCR window

private func posterImage() -> CGImage {
    let width = 840, height = 1200
    let ink = NSColor(srgbRed: 0.09, green: 0.10, blue: 0.10, alpha: 1)
    let muted = NSColor(srgbRed: 0.29, green: 0.32, blue: 0.31, alpha: 1)
    let code = qrImage("https://events.example.com/autumn-2026", side: 190)
    return renderBitmap(width: width, height: height, background: NSColor(srgbRed: 0.984, green: 0.973, blue: 0.949, alpha: 1)) { context in
        drawLine("PRODUCT TALK", x: 80, top: 90, imageHeight: height, size: 26, weight: .medium, color: muted)
        drawLine("Autumn Product", x: 80, top: 160, imageHeight: height, size: 66, weight: .heavy, color: ink)
        drawLine("Briefing", x: 80, top: 240, imageHeight: height, size: 66, weight: .heavy, color: ink)
        drawLine("Thursday, October 30 · 14:00", x: 80, top: 370, imageHeight: height, size: 30, weight: .semibold,
                 color: NSColor(srgbRed: 0.016, green: 0.467, blue: 0.231, alpha: 1))
        drawLine("Building 3, Floor 2, Main Hall", x: 80, top: 430, imageHeight: height, size: 26, color: ink)
        drawLine("See the new capture workflow, long", x: 80, top: 520, imageHeight: height, size: 26, color: ink)
        drawLine("screenshots, text recognition and", x: 80, top: 562, imageHeight: height, size: 26, color: ink)
        drawLine("tutorial export. Bring your questions.", x: 80, top: 604, imageHeight: height, size: 26, color: ink)
        drawLine("Scan to register", x: 80, top: 1000, imageHeight: height, size: 24, color: muted)
        drawLine("80 seats", x: 80, top: 1036, imageHeight: height, size: 24, color: muted)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 600, y: 60, width: 190, height: 190))
        drawQR(code, in: context, x: 600, top: CGFloat(height) - 250, imageHeight: height)
    }
}

private func runOCRWindowChecks(tall capture: (image: CGImage, result: CaptureRecognitionResult)) throws {
    let controller = OCRWindowController(settings: isolatedOCRSettings())
    let window = controller.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))

    // Stale results: a second capture replaces the first while it is still being read.
    let first = renderBitmap(width: 700, height: 200) { _ in drawLine("APPLES FIRST CAPTURE", x: 30, top: 70, imageHeight: 200) }
    let second = renderBitmap(width: 700, height: 200) { _ in drawLine("BANANAS SECOND CAPTURE", x: 30, top: 70, imageHeight: 200) }
    controller.recognizeAndShow(image: NSImage(cgImage: first, size: NSSize(width: 700, height: 200)), title: "First")
    controller.recognizeAndShow(image: NSImage(cgImage: second, size: NSSize(width: 700, height: 200)), title: "Second")
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    waitUntil(30) { controller.state != .recognizing }
    check(controller.state == .done && controller.result.text.contains("BANANAS") && !controller.result.text.contains("APPLES"),
          "switching captures shows only the newest capture's text")
    check(!controller.isRecognizingForTesting, "the replaced recognition was cancelled and the newest finished")

    // Closing stops the work and releases the capture and its results.
    controller.recognizeAndShow(image: NSImage(cgImage: first, size: NSSize(width: 700, height: 200)), title: "First")
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    controller.close()
    check(controller.state == .idle && controller.result.isEmpty && !controller.isRecognizingForTesting && controller.canvasForTesting.image == nil,
          "closing the OCR window cancels recognition and releases the image and results")

    // Real recognition of a poster for the snapshots.
    let poster = posterImage()
    let recognized = try CaptureRecognition.recognize(poster, languages: ["en-US"])
    check(recognized.codes.count == 1 && recognized.text.contains("PRODUCT TALK") && recognized.text.contains("Briefing"),
          "the poster fixture is recognized with its QR code")
    let posterPicture = NSImage(cgImage: poster, size: NSSize(width: 840, height: 1200))
    controller.showForTesting(image: posterPicture, result: recognized, title: "Event poster")
    controller.setKeepLineBreaksForTesting(true)
    window.contentView?.layoutSubtreeIfNeeded()
    check(window.contentView?.descendant("ocr.qr.open.0") != nil && window.contentView?.descendant("ocr.copyBlock.0") != nil,
          "the result list builds its QR and block rows after layout, before the window is shown")

    // Copy: ⌘C copies all text, or the selected block.
    NSPasteboard.general.clearContents()
    controller.copy(nil)
    check(NSPasteboard.general.string(forType: .string) == recognized.joinedText(keepLineBreaks: true), "⌘C without a selection copies all text")
    let multiLine = recognized.blocks.firstIndex { $0.lines.count > 1 } ?? 0
    controller.selectBlock(multiLine, copy: false)
    controller.copy(nil)
    check(NSPasteboard.general.string(forType: .string) == recognized.blocks[multiLine].lines.joined(separator: "\n"),
          "⌘C copies the selected block with its line breaks")
    controller.setKeepLineBreaksForTesting(false)
    controller.copy(nil)
    check(NSPasteboard.general.string(forType: .string) == recognized.blocks[multiLine].text && !(NSPasteboard.general.string(forType: .string) ?? "\n").contains("\n"),
          "with line breaks off a block is copied as one line")
    controller.setKeepLineBreaksForTesting(true)
    let menuItem = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    check(controller.validateMenuItem(menuItem), "Edit > Copy is enabled while text is shown")

    // Keyboard: arrow keys move through blocks without copying; Space copies.
    let canvas = controller.canvasForTesting
    window.makeKeyAndOrderFront(nil)
    check(window.makeFirstResponder(canvas), "the image with text blocks takes keyboard focus")
    NSPasteboard.general.clearContents()
    controller.selectBlock(0, copy: false)
    canvas.keyDown(with: keyEvent(arrowKey(NSDownArrowFunctionKey), code: 125, window: window))
    check(controller.selectedBlock == 1 && NSPasteboard.general.string(forType: .string) == nil, "the down arrow selects the next block without copying")
    canvas.keyDown(with: keyEvent(" ", code: 49, window: window))
    check(NSPasteboard.general.string(forType: .string) == controller.text(ofBlock: 1), "Space copies the selected block")
    canvas.keyDown(with: keyEvent(arrowKey(NSUpArrowFunctionKey), code: 126, window: window))
    canvas.keyDown(with: keyEvent(arrowKey(NSUpArrowFunctionKey), code: 126, window: window))
    check(controller.selectedBlock == 0, "the up arrow stops at the first block")
    window.orderOut(nil)

    // VoiceOver: every control in the window has a name.
    let content = window.contentView!
    let unnamed = content.allSubviews.filter { view in
        guard view is NSButton || view is NSSwitch, !(view is NSPopUpButton), !view.isHiddenOrHasHiddenAncestor else { return false }
        return (view.accessibilityLabel() ?? "").isEmpty && ((view as? NSButton)?.title ?? "").isEmpty
    }
    check(unnamed.isEmpty, "every OCR window control has an accessibility name")
    check(!(canvas.accessibilityHelp() ?? "").isEmpty, "the block image explains its keyboard use")

    // QR link safety in the window.
    let deceptive = CaptureRecognitionResult(blocks: [], codes: [RecognizedCode(payload: "https://bank.example\u{202E}moc.live", box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2))])
    controller.showForTesting(image: posterPicture, result: deceptive, title: "QR")
    content.layoutSubtreeIfNeeded()
    check(content.descendant("ocr.qr.open.0") == nil && content.descendant("ocr.qr.copy.0") != nil,
          "a QR link with hidden direction marks can be copied but not opened")
    controller.showForTesting(image: posterPicture, result: recognized, title: "Event poster")
    content.layoutSubtreeIfNeeded()
    let open = content.descendant("ocr.qr.open.0", as: ENButton.self)
    check(open?.toolTip == recognized.codes.first?.url?.absoluteString, "Open in Browser shows the exact address it opens")

    // No text: a clear empty state and nothing to copy.
    controller.showForTesting(image: posterPicture, result: CaptureRecognitionResult(), title: "Blank")
    content.layoutSubtreeIfNeeded()
    let status = content.descendant("ocr.status", as: NSStackView.self)
    let copyAll = content.descendant("ocr.copyAll", as: ENButton.self)
    check(controller.state == .empty && status?.isHidden == false && copyAll?.isEnabled == false && content.descendant("ocr.copyBlock.0") == nil,
          "an image without text shows the empty state and disables copying")
    check(!controller.validateMenuItem(menuItem), "Edit > Copy is disabled when there is no text")

    // Very long text: thousands of blocks render quickly.
    let many = CaptureRecognitionResult(blocks: (0..<2000).map { index in
        let y = 1 - CGFloat(index + 1) / 2001
        return RecognizedBlock(text: "Line \(index) of a very long scrolling capture", box: CGRect(x: 0.05, y: y, width: 0.6, height: 0.0003),
                               lines: ["Line \(index) of a very long scrolling capture"])
    })
    let tall = NSImage(cgImage: testImage(width: 50, height: 1000), size: NSSize(width: 300, height: 6000))
    let renderStart = Date()
    controller.showForTesting(image: tall, result: many, title: "Long")
    content.layoutSubtreeIfNeeded()
    let renderTime = Date().timeIntervalSince(renderStart)
    print("OCR window: 2000 blocks laid out in \(String(format: "%.2f", renderTime)) s")
    check(renderTime < 1.5, "the OCR window shows 2000 blocks within 1.5 s")
    check(content.descendant("ocr.copyBlock.0") != nil && content.descendant("ocr.copyBlock.1999") == nil,
          "only the result rows on screen are built")
    controller.selectBlock(1500, copy: true)
    content.layoutSubtreeIfNeeded()
    check(content.descendant("ocr.copyBlock.1500") != nil,
          "selecting a block far down the list scrolls its row into view")
    check(NSPasteboard.general.string(forType: .string) == controller.text(ofBlock: 1500), "a block far down the list is copied")
    check(canvas.isScrollable && canvas.imageRect.width > canvas.bounds.width * 0.5,
          "a long capture is shown at a readable width instead of a thin strip")
    let revealed = canvas.rect(for: many.blocks[1500].box)
    check(canvas.scrollOffset > 0 && canvas.bounds.contains(NSPoint(x: revealed.midX, y: revealed.midY)),
          "selecting a block of a long capture scrolls the image to it")
    check(canvas.blockIndex(at: NSPoint(x: revealed.midX, y: revealed.midY)) == 1500, "a scrolled block can be clicked")
    let toggleStart = Date()
    controller.setKeepLineBreaksForTesting(false)
    content.layoutSubtreeIfNeeded()
    check(Date().timeIntervalSince(toggleStart) < 2, "switching line breaks on a long result stays fast")
    controller.setKeepLineBreaksForTesting(true)

    // A real long capture: fitted to the width, scrolled to the selected block.
    controller.showForTesting(image: NSImage(cgImage: capture.image, size: NSSize(width: 1200, height: 24000)), result: capture.result, title: "Long capture")
    content.layoutSubtreeIfNeeded()
    if let middle = capture.result.blocks.firstIndex(where: { $0.text.contains("BRAVO") }) { controller.selectBlock(middle, copy: true) }
    window.appearance = NSAppearance(named: .darkAqua)
    try snapshot(controller, name: "it2-ocr-long")
    check(canvas.isScrollable && canvas.scrollOffset > 0, "a long capture scrolls to the selected block")

    // Snapshots, dark and light.
    controller.showForTesting(image: posterPicture, result: recognized, title: "Event poster")
    let dateBlock = recognized.blocks.firstIndex { $0.text.contains("14:00") } ?? 0
    controller.selectBlock(dateBlock, copy: true)
    window.appearance = NSAppearance(named: .darkAqua)
    try snapshot(controller, name: "it2-ocr-dark")
    window.appearance = NSAppearance(named: .aqua)
    try snapshot(controller, name: "it2-ocr-light")
    content.layoutSubtreeIfNeeded()
    if let copyLink = content.descendant("ocr.qr.copy.0"), let card = copyLink.superview?.superview?.superview {
        let frame = copyLink.convert(copyLink.bounds, to: card)
        check(frame.maxX <= card.bounds.maxX - 13, "the QR card's Copy Link button keeps the card's right padding")
    } else {
        check(false, "the poster shows a QR card with Copy Link")
    }
    window.appearance = nil
    controller.close()
}
