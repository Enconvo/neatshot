import Cocoa

/// Sideways scrolling captures of a wide table: a sticky first column, a fixed right edge and a title above the
/// table that doesn't move. Every expectation comes from the uncut table, drawn from the same pieces.
func runScrollHorizontalChecks() throws {
    let table = WideTable()
    try runHorizontalStitchChecks(table)
    try runAxisDetectionChecks(table)
    try runHorizontalEditChecks(table)
    try runHorizontalWorkerChecks(table)
    runScrollMotionChecks()
    try runHorizontalRecognitionChecks(table)
    try runHorizontalControllerChecks(table)
    runCoveringWindowChecks(table)
}

// MARK: - Fixture

/// A table wider than its viewport. A viewport is the sticky column, the title band and the fixed edge around the
/// columns from `offset`; the whole table is the viewport as wide as all of it.
private struct WideTable {
    static let height = 546, title = 44, sticky = 132, edge = 14
    let columns: Int
    let content: CGImage
    private let stickyColumn: CGImage, edgeColumn: CGImage, titleLabel: CGImage

    /// `sticky` false leaves out the sticky column and the fixed edge (the columns fill the viewport).
    init(columns: Int = 24, sticky: Bool = true) {
        self.columns = columns
        hasSticky = sticky
        let bodyHeight = Self.height - Self.title
        content = Self.render(width: columns * 150, height: bodyHeight) { context in
            let header = NSFont.systemFont(ofSize: 20, weight: .semibold), cell = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .regular)
            for row in 0..<12 where row % 2 == 1 {
                NSColor(hex: 0xF5F7FA).setFill()
                NSRect(x: 0, y: CGFloat(bodyHeight - 46 - (row + 1) * 38), width: CGFloat(columns * 150), height: 38).fill()
            }
            NSColor(hex: 0xE9EDF2).setFill(); NSRect(x: 0, y: CGFloat(bodyHeight - 46), width: CGFloat(columns * 150), height: 46).fill()
            NSColor(hex: 0xC9D0D8).setFill()
            for column in 0...columns { NSRect(x: CGFloat(column * 150), y: 0, width: 1, height: CGFloat(bodyHeight)).fill() }
            for column in 0..<columns {
                let x = CGFloat(column * 150 + 14)
                (String(format: "Col %02d", column + 1) as NSString).draw(at: NSPoint(x: x, y: CGFloat(bodyHeight - 36)),
                    withAttributes: [.font: header, .foregroundColor: NSColor(hex: 0x1C2430)])
                for row in 0..<12 {
                    let value = String(format: "%03d.%d", (row * 53 + column * 97 + 11) % 1000, (row + column) % 10)
                    (value as NSString).draw(at: NSPoint(x: x + CGFloat((row * 7 + column * 3) % 30), y: CGFloat(bodyHeight - 46 - (row + 1) * 38 + 10)),
                        withAttributes: [.font: cell, .foregroundColor: NSColor(hex: 0x37414D)])
                }
            }
        }
        stickyColumn = Self.render(width: Self.sticky, height: bodyHeight) { _ in
            NSColor(hex: 0xEEF2F7).setFill(); NSRect(x: 0, y: 0, width: Self.sticky, height: bodyHeight).fill()
            NSColor(hex: 0x8792A0).setFill(); NSRect(x: Self.sticky - 2, y: 0, width: 2, height: bodyHeight).fill()
            let font = NSFont.systemFont(ofSize: 18, weight: .bold)
            ("Region" as NSString).draw(at: NSPoint(x: 14, y: bodyHeight - 36), withAttributes: [.font: font, .foregroundColor: NSColor(hex: 0x1C2430)])
            for row in 0..<12 {
                (String(format: "Row %02d", row + 1) as NSString).draw(at: NSPoint(x: 14, y: bodyHeight - 46 - (row + 1) * 38 + 9),
                    withAttributes: [.font: font, .foregroundColor: NSColor(hex: 0x2B3440)])
            }
        }
        edgeColumn = Self.render(width: Self.edge, height: Self.height) { _ in
            NSColor(hex: 0xDDE2E8).setFill(); NSRect(x: 0, y: 0, width: Self.edge, height: Self.height).fill()
            NSColor(hex: 0x9AA4B1).setFill(); NSRect(x: 0, y: 0, width: 1, height: Self.height).fill()
        }
        titleLabel = Self.render(width: Self.sticky, height: Self.title, background: NSColor(hex: 0x24456E)) { _ in
            ("Sales" as NSString).draw(at: NSPoint(x: 14, y: 10), withAttributes: [.font: NSFont.systemFont(ofSize: 20, weight: .heavy),
                                                                                  .foregroundColor: NSColor.white])
        }
    }
    let hasSticky: Bool
    var stickyWidth: Int { hasSticky ? Self.sticky : 0 }
    var edgeWidth: Int { hasSticky ? Self.edge : 0 }
    /// The table's columns that a viewport `width` pixels wide shows.
    func visible(width: Int) -> Int { width - stickyWidth - edgeWidth }
    /// The widest offset: the last columns at the viewport's right.
    var lastOffset: Int { content.width - visible(width: 1000) }
    var whole: CGImage { viewport(0, width: content.width + stickyWidth + edgeWidth) }

    func viewport(_ offset: Int, width: Int = 1000) -> CGImage {
        let context = Self.context(width: width, height: Self.height)
        context.setFillColor(NSColor(hex: 0x24456E).cgColor)
        context.fill(CGRect(x: 0, y: Self.height - Self.title, width: width, height: Self.title))
        context.draw(titleLabel, in: CGRect(x: 0, y: Self.height - Self.title, width: Self.sticky, height: Self.title))
        let shown = content.cropping(to: CGRect(x: offset, y: 0, width: visible(width: width), height: content.height))!
        context.draw(shown, in: CGRect(x: stickyWidth, y: 0, width: shown.width, height: shown.height))
        if hasSticky {
            context.draw(stickyColumn, in: CGRect(x: 0, y: 0, width: Self.sticky, height: stickyColumn.height))
            context.draw(edgeColumn, in: CGRect(x: width - Self.edge, y: 0, width: Self.edge, height: Self.height))
        }
        return context.makeImage()!
    }

    private static func context(width: Int, height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    private static func render(width: Int, height: Int, background: NSColor = .white, _ draw: (CGContext) -> Void) -> CGImage {
        let context = Self.context(width: width, height: height)
        context.setFillColor(background.cgColor); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(context)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }
}

private func pixels(_ image: CGImage) -> Data {
    let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return Data(bytes: context.data!, count: image.width * image.height * 4)
}

/// Appends `frame`, failing the check with the error rather than ending the run when it can't be stitched.
@discardableResult
private func add(_ frame: CGImage, to stitcher: ScrollStitcher, _ what: String, scrolled: ScrollAxis? = nil) -> Bool {
    do { return try stitcher.append(frame, scrolled: scrolled) }
    catch { check(false, "\(what) is stitched (\(error))"); return false }
}

/// Scrolling 430 px at a time, then the last bit to the end.
private func offsets(_ table: WideTable) -> [Int] { Array(stride(from: 0, to: table.lastOffset, by: 430)) + [table.lastOffset] }

/// A tall article page, for the vertical captures that must not change.
private let articlePage: CGImage = {
    let width = 660, height = 2400
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 22, weight: .medium), .foregroundColor: NSColor.black]
    for index in 0..<(height / 100) {
        (String(format: "Article row %03d · token %d", index + 1, index * index + 131) as NSString)
            .draw(at: NSPoint(x: 24, y: height - index * 100 - 50), withAttributes: attributes)
    }
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()!
}()

/// The article's viewport from `y`, under a fixed header and above a fixed footer.
private func article(_ y: Int, height: Int = 620) -> CGImage {
    let width = articlePage.width
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(articlePage.cropping(to: CGRect(x: 0, y: y, width: width, height: height))!, in: CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(NSColor(hex: 0x20406A).cgColor); context.fill(CGRect(x: 0, y: height - 48, width: width, height: 48))
    context.setFillColor(NSColor(hex: 0x6A2A18).cgColor); context.fill(CGRect(x: 0, y: 0, width: width, height: 30))
    return context.makeImage()!
}

// MARK: - Stitching

private func runHorizontalStitchChecks(_ table: WideTable) throws {
    let frames = offsets(table).map { table.viewport($0) }
    let stitcher = ScrollStitcher(first: frames[0], axis: .horizontal)
    for (index, frame) in frames.enumerated().dropFirst() {
        check(try stitcher.append(frame), "sideways frame \(index + 1) of the wide table is matched")
    }
    let whole = table.whole
    check(stitcher.image.width == whole.width && stitcher.image.height == WideTable.height && pixels(stitcher.image) == pixels(whole),
          "a sideways capture is the whole table, pixel for pixel: the sticky column, the title and the fixed edge kept once")
    check(stitcher.header >= WideTable.sticky && stitcher.footer >= WideTable.edge, "the sticky first column and the fixed edge are found as fixed bands")
    check(stitcher.frameBottoms == [1000] + offsets(table).dropFirst().map { $0 + 1000 }, "each frame ends where its viewport ends in the table")
    let shifts = zip(offsets(table).dropFirst(), offsets(table)).map { $0 - $1 }
    check(stitcher.overlaps == shifts.map { Double(1000 - $0) / 1000 }, "each frame's overlap is measured along the width")
    check(stitcher.axis == .horizontal && stitcher.isAxisSettled && abs(stitcher.usage - Double(whole.width) / 60_000) < 1e-9,
          "a sideways capture's size limit is its width")

    let before = pixels(stitcher.image)
    check(try !stitcher.append(frames.last!) && stitcher.frameCount == frames.count && pixels(stitcher.image) == before,
          "the same viewport again is the end of the table and adds nothing")
    do {
        try stitcher.append(testImage(width: 1000, height: WideTable.height))
        check(false, "an unrelated frame must not be stitched sideways")
    } catch { check(stitcher.frameCount == frames.count && pixels(stitcher.image) == before, "an unrelated frame leaves the sideways capture intact") }
    do {
        try stitcher.append(table.viewport(table.lastOffset, width: 900))
        check(false, "a frame of another size must not be stitched")
    } catch { check(error as? StitchError == .sizeMismatch, "a sideways frame of another size is a size change") }

    // Too far for a match: the overlap entered in pixels, measured along the width.
    let manual = ScrollStitcher(first: table.viewport(0), axis: .horizontal)
    do { try manual.append(table.viewport(700)); check(false, "a frame overlapping by less than a third isn't matched by itself") }
    catch { check(error as? StitchError == .noOverlap && manual.frameCount == 1, "a frame scrolled too far is not guessed") }
    check(try manual.append(table.viewport(700), overlap: 300) && pixels(manual.image) == pixels(table.viewport(0, width: 1700)),
          "an entered overlap stitches a sideways frame at the distance given")

    // The width limit, and a much wider table.
    let limited = ScrollStitcher(first: frames[0], maxLength: 1500, axis: .horizontal)
    check(try limited.append(frames[1]) && limited.image.width == 1430, "a sideways frame within the width limit is stitched")
    do { try limited.append(frames[2]); check(false, "the width limit stops a sideways capture") }
    catch { check(error as? StitchError == .limitReached && limited.image.width == 1430 && limited.frameCount == 2, "reaching the width limit keeps what was stitched") }
    let wide = WideTable(columns: 70)
    let wideFrames = offsets(wide).map { wide.viewport($0) }
    let started = Date()
    let long = ScrollStitcher(first: wideFrames[0], axis: .horizontal)
    for (index, frame) in wideFrames.enumerated().dropFirst() { add(frame, to: long, "frame \(index + 1) of the 70-column table") }
    check(long.frameCount == wideFrames.count && pixels(long.image) == pixels(wide.whole),
          "a 10,000 px wide table is stitched exactly from \(wideFrames.count) frames (\(Int(Date().timeIntervalSince(started) * 1000)) ms)")
}

private func runAxisDetectionChecks(_ table: WideTable) throws {
    let frames = offsets(table).map { table.viewport($0) }
    // Found from the frames alone: down is tried first, then sideways.
    let found = ScrollStitcher(first: frames[0], axis: nil)
    check(found.axis == .vertical && !found.isAxisSettled, "a capture finding its axis starts out unsettled")
    for (index, frame) in frames.enumerated().dropFirst() { add(frame, to: found, "frame \(index + 1), its axis found") }
    check(found.axis == .horizontal && found.isAxisSettled && pixels(found.image) == pixels(table.whole),
          "a page that scrolls sideways is found from its frames and stitched exactly")

    // Scrolling down is evidence enough: a frame isn't then matched sideways.
    let down = ScrollStitcher(first: frames[0], axis: nil)
    do { try down.append(frames[1], scrolled: .vertical); check(false, "a frame scrolled down to isn't matched sideways") }
    catch { check(error as? StitchError == .noOverlap && down.frameCount == 1 && !down.isAxisSettled, "a frame that doesn't match the way it was scrolled is not stitched") }
    check(try down.append(frames[1], scrolled: .horizontal) && down.axis == .horizontal, "the same frame scrolled to sideways is stitched sideways")
    do { try down.append(article(300), scrolled: .vertical); check(false, "a settled sideways capture takes no frame of another size") }
    catch { check(down.frameCount == 2, "a settled sideways capture stays intact") }

    // Vertical pages give exactly what they gave before, whether the axis is given, found, or wrongly hinted.
    let tops = [0, 270, 540, 810, 1080, 1350, 1620, 1780]
    let vertical = ScrollStitcher(first: article(0)), detected = ScrollStitcher(first: article(0), axis: nil)
    let hinted = ScrollStitcher(first: article(0), axis: nil)
    for top in tops.dropFirst() {
        for (name, stitcher) in [("down", vertical), ("found", detected), ("hinted", hinted)] {
            add(article(top), to: stitcher, "the article frame at \(top) (\(name))", scrolled: name == "hinted" && top == tops[1] ? .horizontal : nil)
        }
    }
    for (name, other) in [("found", detected), ("hinted sideways at first", hinted)] {
        check(other.axis == .vertical && other.isAxisSettled && pixels(other.image) == pixels(vertical.image) && other.overlaps == vertical.overlaps
              && other.frameBottoms == vertical.frameBottoms && other.header == vertical.header && other.footer == vertical.footer,
              "a vertical capture whose axis is \(name) is the same, pixel for pixel, as one scrolling down")
    }
    let sideways = ScrollStitcher(first: article(0), axis: .horizontal)
    do { try sideways.append(article(300)); check(false, "a sideways capture doesn't take a frame scrolled down") }
    catch { check(sideways.frameCount == 1 && pixels(sideways.image) == pixels(article(0)), "a frame scrolled down leaves a sideways capture intact") }

    check(try !ScrollStitcher(first: frames[0], axis: nil).append(frames[0]), "an unmoved first frame is a duplicate, not a match either way")
    check(ScrollAxis.dominant(horizontal: -40, vertical: 3) == .horizontal && ScrollAxis.dominant(horizontal: 2, vertical: 30) == .vertical
          && ScrollAxis.dominant(horizontal: 20, vertical: 14) == nil && ScrollAxis.dominant(horizontal: 4, vertical: 0) == nil,
          "the way a page was scrolled counts only when it clearly dominates")
}

private func runHorizontalEditChecks(_ table: WideTable) throws {
    let frames = offsets(table).prefix(3).map { table.viewport($0) }
    let stitcher = ScrollStitcher(first: frames[0], axis: .horizontal)
    add(frames[1], to: stitcher, "sideways frame 2"); add(frames[2], to: stitcher, "sideways frame 3")
    check(stitcher.canRemoveLast && stitcher.removeLast() && stitcher.frameCount == 2 && pixels(stitcher.image) == pixels(table.viewport(0, width: 1430)),
          "taking back a sideways frame restores the capture exactly")
    check(try stitcher.append(frames[2]) && pixels(stitcher.image) == pixels(table.viewport(0, width: 1860)), "the frame taken back can be added again")
    check(try stitcher.restitchLast(overlap: 570) == true && pixels(stitcher.image) == pixels(table.viewport(0, width: 1860)),
          "a sideways seam can be redone with the overlap entered")
    let saved = pixels(stitcher.image)
    do { _ = try stitcher.restitchLast(overlap: 5); check(false, "an overlap smaller than the fixed bands is rejected") }
    catch { check(pixels(stitcher.image) == saved && stitcher.frameCount == 3 && stitcher.canRemoveLast, "a rejected sideways overlap keeps every frame") }

    // Found sideways, then taken back to the first frame: the next frame finds the axis again.
    let found = ScrollStitcher(first: article(0), axis: nil)
    check(add(article(270), to: found, "the article's second frame") && found.axis == .vertical, "a vertical page is found from its frames")
    check(found.removeLast() && !found.isAxisSettled && found.frameCount == 1, "taking the only match back leaves the axis to be found again")
    let foundTable = ScrollStitcher(first: frames[0], axis: nil)
    add(frames[1], to: foundTable, "the table's second frame")
    check(foundTable.removeLast() && !foundTable.isAxisSettled && pixels(foundTable.image) == pixels(frames[0]), "a sideways capture taken back to one frame is that frame")
    check(try foundTable.append(frames[1]) && foundTable.axis == .horizontal && pixels(foundTable.image) == pixels(table.viewport(0, width: 1430)),
          "it is found sideways again from the next frame")
}

private func runHorizontalWorkerChecks(_ table: WideTable) throws {
    let frames = offsets(table).map { table.viewport($0) }
    let worker = ScrollStitchWorker(first: frames[0], axis: nil)
    check(worker.initial.thumbnail?.width == ScrollStitchWorker.thumbnailWidth, "a capture finding its axis starts with the vertical preview")
    var result: ScrollStitchWorker.Result?
    for frame in frames.dropFirst() {
        result = nil
        worker.perform(.append(frame, overlap: nil, scrolled: .horizontal)) { result = $0 }
        let end = Date(timeIntervalSinceNow: 10)
        while result == nil, Date() < end { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    guard let result else { check(false, "the stitching queue answers"); return }
    check(result.state.axis == .horizontal && result.state.axisSettled && result.state.frameCount == frames.count
          && pixels(result.state.image) == pixels(table.whole), "the stitching queue stitches sideways exactly as on the main thread")
    check(result.state.frameLength(along: .horizontal) == 1000 && result.state.frameLength(along: .vertical) == WideTable.height,
          "a frame's length is measured along either axis")
    let strip = result.thumbnail
    check(strip.map { $0.width <= Int(ScrollStitchWorker.stripSize.width) && $0.height <= Int(ScrollStitchWorker.stripSize.height)
        && abs(Double($0.width) / Double($0.height) - Double(table.whole.width) / Double(WideTable.height)) < 0.15 } == true,
          "a sideways capture's preview is a strip within 640×160 that keeps its shape")
}

private func runScrollMotionChecks() {
    var motion = ScrollMotion()
    check(motion.axis == nil && motion.settleDelay(at: 10) == 0, "without scrolling, a frame needn't wait")
    motion.record(dx: -24, dy: 2, phase: .began, at: 10)
    motion.record(dx: -30, dy: 0, phase: .changed, at: 10.05)
    check(motion.axis == .horizontal && abs(motion.settleDelay(at: 10.1) - (ScrollMotion.quiet - 0.05)) < 1e-9,
          "scrolling sideways is measured, and a frame waits for the page to stop")
    motion.record(dx: -40, dy: 0, momentum: .began, at: 10.2)
    check(motion.coasting && abs(motion.settleDelay(at: 10.25) - (ScrollMotion.coastingQuiet - 0.05)) < 1e-9,
          "while a swipe's momentum scrolls the page, a frame waits longer")
    motion.record(dx: 0, dy: 0, momentum: .ended, at: 10.6)
    check(!motion.coasting && motion.settleDelay(at: 11) == 0, "once the momentum ends, the frame is taken")
    motion.startFrame()
    check(motion.axis == nil, "each frame counts the scrolling since the one before")
    motion.record(dx: 8, dy: 90, at: 12)
    check(motion.axis == .vertical, "scrolling down is told apart from scrolling sideways")
}

/// Text recognition reads each column header and row label of the stitched table exactly once.
private func runHorizontalRecognitionChecks(_ table: WideTable) throws {
    let stitcher = ScrollStitcher(first: table.viewport(0), axis: nil)
    for offset in offsets(table).dropFirst() { add(table.viewport(offset), to: stitcher, "the table at \(offset)") }
    // Read in pieces cut between columns, so no header is split.
    let cuts = [0, WideTable.sticky + 8 * 150, WideTable.sticky + 16 * 150, stitcher.image.width]
    var text: [String] = []
    for (start, end) in zip(cuts, cuts.dropFirst()) {
        let piece = stitcher.image.cropping(to: CGRect(x: start, y: 0, width: end - start, height: stitcher.image.height))!
        text.append(try CaptureRecognition.recognize(piece, languages: ["en-US"]).text)
    }
    let all = text.joined(separator: "\n")
    func numbers(after word: String) -> [Int] {
        let pattern = try! NSRegularExpression(pattern: word + "\\s*([0-9OoIl]{2})\\b")
        return pattern.matches(in: all, range: NSRange(all.startIndex..., in: all)).compactMap { match in
            let digits = (all as NSString).substring(with: match.range(at: 1))
                .replacingOccurrences(of: "O", with: "0").replacingOccurrences(of: "o", with: "0")
                .replacingOccurrences(of: "I", with: "1").replacingOccurrences(of: "l", with: "1")
            return Int(digits)
        }
    }
    let headers = numbers(after: "[Cc][Oo0][Ll1I]"), rows = numbers(after: "R[Oo0]w")
    check(headers.sorted() == Array(1...table.columns), "OCR reads every column header of the stitched table exactly once (\(headers.sorted()))")
    check(rows.sorted() == Array(1...12), "OCR reads each row label of the sticky column exactly once (\(rows.sorted()))")
    check(all.contains("Sales") && all.components(separatedBy: "Sales").count == 2, "the title above the table appears once")
}

// MARK: - HUD

private func runHorizontalControllerChecks(_ table: WideTable) throws {
    let controller = ScrollCaptureController.shared
    let screen = NSScreen.main ?? NSScreen.screens[0]
    // 1000×546 px frames at 2 px per point.
    let region = NSRect(x: 120, y: max(40, screen.frame.height - 440), width: 500, height: 273)
    let content = controller.window!.contentView!
    var finished: CaptureDocument?
    controller.onFinishForDiagnostics = { document, _ in finished = document }
    defer { controller.onFinishForDiagnostics = nil }

    controller.start(screen: screen, region: region, first: table.viewport(0))
    check(controller.axisForDiagnostics.settled == false && !controller.showsStripForDiagnostics && controller.maskForDiagnostics.axis == .vertical,
          "a scrolling capture starts with its axis to be found, speaking of scrolling down")
    controller.scrolledForDiagnostics(dx: -215, dy: 0)
    check(controller.maskForDiagnostics.axis == .horizontal && controller.autoSymbolForDiagnostics == "arrow.right",
          "scrolling sideways over the region turns the hint and Auto-Scroll sideways")
    controller.appendForDiagnostics(table.viewport(430))
    check(controller.stateForDiagnostics.frames == 2 && controller.axisForDiagnostics == (.horizontal, true, .horizontal)
          && controller.showsStripForDiagnostics, "the frame scrolled to sideways settles the capture sideways, with the strip preview")
    check(controller.maskForDiagnostics.headerHeight == CGFloat(WideTable.sticky) / 2 && controller.maskForDiagnostics.footerHeight >= CGFloat(WideTable.edge) / 2,
          "the mask marks the sticky column and the fixed edge in points")
    controller.appendForDiagnostics(table.viewport(430))
    check(controller.stateForDiagnostics.frames == 2 && controller.noteForDiagnostics == "Nothing new to add. Scroll right, then add the frame.",
          "an unmoved sideways frame asks to scroll right")

    // Too far: the overlap entered is measured along the width.
    controller.scrolledForDiagnostics(dx: -700, dy: 0)
    controller.appendForDiagnostics(table.viewport(1130))
    check(controller.warningForDiagnostics != nil && controller.stateForDiagnostics.frames == 2, "a sideways frame scrolled too far is explained, not stitched")
    content.descendant("scroll.overlap", as: NSButton.self)?.performClick(nil)
    check((content.descendant("scroll.overlap.field", as: NSTextField.self)?.placeholderString ?? "").contains("999"),
          "the overlap field offers the frame's width")
    controller.applyOverlapForDiagnostics("300")
    check(controller.stateForDiagnostics.frames == 3 && controller.imageForDiagnostics.map { pixels($0) == pixels(table.viewport(0, width: 2130)) } == true,
          "an entered overlap stitches the sideways frame exactly")
    for offset in offsets(table).filter({ $0 > 1130 }) { controller.appendForDiagnostics(table.viewport(offset)) }
    try snapshot(window: controller.window!, name: "scroll-hud-horizontal")
    content.descendant("scroll.finish", as: NSButton.self)?.performClick(nil)
    let end = Date(timeIntervalSinceNow: 10)
    while finished == nil, Date() < end { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    check(finished?.baseCGImage.map { pixels($0) == pixels(table.whole) } == true
          && finished?.logicalSize == NSSize(width: CGFloat(table.whole.width) / 2, height: 273),
          "Done keeps the whole table at the region's height in points")

    // Too little overlap is flagged and can be retaken; the HUD stays sideways while the frame is taken back.
    let plain = WideTable(sticky: false)
    controller.start(screen: screen, region: region, first: plain.viewport(0))
    controller.appendForDiagnostics(plain.viewport(700))
    check(controller.warningForDiagnostics?.contains("2") == true && controller.axisForDiagnostics.axis == .horizontal, "a sideways frame with little overlap is stitched but flagged")
    content.descendant("scroll.retake", as: NSButton.self)?.performClick(nil)
    controller.waitForStitchingForDiagnostics()
    check(controller.stateForDiagnostics.frames == 1 && controller.showsStripForDiagnostics
          && controller.noteForDiagnostics == "Scroll back left a little so frames overlap by at least a third, then add the frame again.",
          "Retake This Frame asks to scroll back left")
    controller.appendForDiagnostics(plain.viewport(400))
    check(controller.stateForDiagnostics.frames == 2 && controller.imageForDiagnostics.map { pixels($0) == pixels(plain.viewport(0, width: 1400)) } == true,
          "the retaken sideways frame is stitched exactly")
    controller.cancelForDiagnostics()

    // Automatic scrolling tries sideways when the page doesn't move down, and only then has it reached the end.
    controller.start(screen: screen, region: region, first: table.viewport(0))
    controller.showAutomaticForDiagnostics()
    controller.appendForDiagnostics(table.viewport(0))
    check(controller.stateForDiagnostics.automatic && controller.axisForDiagnostics.automatic == .horizontal
          && controller.maskForDiagnostics.axis == .horizontal, "a page that doesn't move down is scrolled sideways next")
    controller.appendForDiagnostics(table.viewport(430))
    check(controller.stateForDiagnostics.frames == 2 && controller.axisForDiagnostics == (.horizontal, true, .horizontal), "automatic scrolling settles the capture sideways")
    controller.appendForDiagnostics(table.viewport(430))
    controller.appendForDiagnostics(table.viewport(430))
    check(!controller.stateForDiagnostics.automatic && controller.statusForDiagnostics == "Reached the end", "two unmoved sideways frames are the end of the table")
    controller.cancelForDiagnostics()
    check(controller.axisForDiagnostics == (.vertical, false, .vertical) && !controller.showsStripForDiagnostics, "the next capture starts vertical again")

    // The mask over a wide table: the sticky column and the fixed edge, and the sideways hint.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 480), styleMask: .borderless, backing: .buffered, defer: false)
    let page = TablePageView(frame: NSRect(x: 0, y: 0, width: 900, height: 480))
    page.region = NSRect(x: 200, y: 100, width: 500, height: 273)
    page.viewport = table.viewport(430)
    let mask = ScrollMaskView(frame: page.bounds)
    mask.region = page.region
    mask.framePixels = NSSize(width: 1000, height: 546)
    let before = mask.redrawsForTesting
    mask.update(hint: .addFrame, problem: false, header: WideTable.sticky, footer: WideTable.edge, pixelScale: 2, axis: .horizontal)
    mask.update(hint: .addFrame, problem: false, header: WideTable.sticky, footer: WideTable.edge, pixelScale: 2, axis: .horizontal)
    check(mask.redrawsForTesting == before + 1 && mask.headerHeight == 66 && mask.footerHeight == 7, "the mask redraws sideways bands once")
    let root = NSView(frame: page.bounds)
    root.addSubview(page); root.addSubview(mask)
    window.contentView = root
    try snapshot(window: window, name: "scroll-mask-horizontal")
}

/// A white page with the table's viewport where the region is.
private final class TablePageView: NSView {
    var region = NSRect.zero
    var viewport: CGImage?
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        if let viewport { NSGraphicsContext.current?.cgContext.draw(viewport, in: region) }
    }
}

// MARK: - A window over the region

/// Another app's window in front of the page stays put while the page scrolls under it: a frame that then doesn't
/// match names the app, and Try Again recovers once it's moved.
private func runCoveringWindowChecks(_ table: WideTable) {
    typealias Listed = ScrollCaptureController.ListedWindow
    let region = CGRect(x: 100, y: 100, width: 500, height: 300), own = getpid()
    let page = Listed(pid: 10, layer: 0, alpha: 1, owner: "Safari", bounds: CGRect(x: 0, y: 0, width: 1200, height: 800))
    let dialog = Listed(pid: 20, layer: 0, alpha: 1, owner: "Notifier", bounds: CGRect(x: 300, y: 80, width: 260, height: 120))
    func covering(_ windows: [Listed]) -> String? { ScrollCaptureController.coveringApp(of: region, in: windows, ownPID: own) }
    check(covering([dialog, page]) == "Notifier", "a dialog in front of the page and over the region is named")
    check(covering([page, dialog]) == nil, "a window behind the page isn't")
    var panel = dialog; panel.layer = 3; panel.owner = "Stickies"
    check(covering([panel, page]) == "Stickies", "a floating panel over the region is named")
    var pin = dialog; pin.pid = own
    check(covering([pin, page]) == nil, "NeatShot's own windows, pins among them, aren't")
    var dock = dialog; dock.layer = 20
    var menuBar = dialog; menuBar.layer = 24
    var clear = dialog; clear.alpha = 0
    var corner = dialog; corner.bounds = CGRect(x: 590, y: 390, width: 300, height: 300)
    var overlay = dialog; overlay.layer = 3; overlay.bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
    check([dock, menuBar, clear, corner, overlay].allSatisfy { covering([$0, page]) == nil },
          "the Dock, the menu bar, a clear window, a corner overlapping a few points and an overlay over all of the region aren't")
    check(covering([dialog]) == nil, "without a page under the region nothing is named")

    let controller = ScrollCaptureController.shared
    let screen = NSScreen.main ?? NSScreen.screens[0]
    let local = NSRect(x: 120, y: max(40, screen.frame.height - 440), width: 500, height: 273)
    let shown = ScreenGeometry.flipped(local.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY), primaryHeight: ScreenGeometry.primaryHeight)
    let everywhere = Listed(pid: 10, layer: 0, alpha: 1, owner: "Safari", bounds: CGRect(x: -20_000, y: -20_000, width: 40_000, height: 40_000))
    let over = Listed(pid: 20, layer: 0, alpha: 1, owner: "Notifier", bounds: CGRect(x: shown.minX + 50, y: shown.minY + 20, width: 200, height: 100))
    defer { controller.windowsForDiagnostics = nil; controller.frameSourceForDiagnostics = nil; controller.cancelForDiagnostics() }

    controller.start(screen: screen, region: local, first: table.viewport(0))
    controller.windowsForDiagnostics = { [over, everywhere] }
    controller.appendForDiagnostics(table.viewport(1130))
    check(controller.warningForDiagnostics == "A window from Notifier is over the capture area. Move it, then Try Again."
          && controller.stateForDiagnostics.frames == 1, "a frame that doesn't match names the window over the region")
    let content = controller.window!.contentView!
    check(content.descendant("scroll.retake", as: NSButton.self).map { !$0.isHiddenOrHasHiddenAncestor && $0.title == "Try Again" } == true,
          "Try Again is offered")
    controller.windowsForDiagnostics = { [everywhere] }
    controller.frameSourceForDiagnostics = { table.viewport(430) }
    controller.scrolledForDiagnostics(dx: -215, dy: 0)
    content.descendant("scroll.retake", as: NSButton.self)?.performClick(nil)
    let end = Date(timeIntervalSinceNow: 10)
    while controller.stateForDiagnostics.frames < 2 || controller.stateForDiagnostics.busy, Date() < end {
        RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
    }
    check(controller.stateForDiagnostics.frames == 2 && controller.warningForDiagnostics == nil, "once it's moved, Try Again adds the frame")

    controller.start(screen: screen, region: local, first: table.viewport(0))
    controller.appendForDiagnostics(table.viewport(1130))
    check(controller.warningForDiagnostics?.hasPrefix("Frame 2 couldn't be matched reliably") == true, "with nothing over the region the warning is the usual one")
}

