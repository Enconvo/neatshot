import Cocoa
import PDFKit

/// Print (G20): fit to the paper's width and never enlarged; a long capture over pages that end between lines of text,
/// or end full and repeat a little where there's no gap; a sideways one split across. ⌘P in the editor, Print… in
/// History and the quick overlay.
func runPrintChecks() throws {
    try runPrintLayoutChecks()
    try runPrintOutputChecks()
}

/// A page of text, `width` × `height` points at 1 pixel a point: lines of uneven upright glyphs every 24 points from
/// 10 points down, each up to 17 points tall, so the blank rows between lines are 3 to 10 points into each 24.
private func textPage(width: Int, height: Int) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(gray: 0.15, alpha: 1))
    for top in stride(from: 10, to: height - 14, by: 24) {
        for x in stride(from: 40, to: width - 40, by: 9) {
            let rise = (x * 7) % 5, tall = 8 + x % 6
            context.fill(CGRect(x: x, y: height - top - rise - tall, width: 6, height: tall))
        }
    }
    return context.makeImage()!
}

/// Pages that start at 0, end at `length`, each at most `page` long, each starting no later than the last one ended.
private func covers(_ parts: [ClosedRange<CGFloat>], length: CGFloat, page: CGFloat) -> Bool {
    guard let first = parts.first, let last = parts.last else { return false }
    return abs(first.lowerBound) < 0.01 && abs(last.upperBound - length) < 0.01
        && parts.allSatisfy { $0.upperBound - $0.lowerBound <= page + 0.5 }
        && zip(parts, parts.dropFirst()).allSatisfy { $1.lowerBound <= $0.upperBound + 0.01 && $1.lowerBound > $0.lowerBound }
}

private func runPrintLayoutChecks() throws {
    let portrait = NSSize(width: 540, height: 720), landscape = NSSize(width: 720, height: 540)

    // A screenshot fits the page's width, on one page; a small one isn't enlarged.
    let screen = CapturePrint.layout(image: NSSize(width: 1440, height: 900), printable: landscape, lines: .none)
    check(screen.size == NSSize(width: 720, height: 450) && screen.pages == [NSRect(x: 0, y: 0, width: 720, height: 450)] && !screen.across,
          "a screenshot is printed the page's width, on one page")
    let small = CapturePrint.layout(image: NSSize(width: 300, height: 200), printable: landscape, lines: .none)
    check(small.size == NSSize(width: 300, height: 200) && small.pages.count == 1, "a small capture is printed at its own size, not enlarged")

    // Rows through the middle of a line of text match each other, as its strokes run on, but aren't blank; the rows
    // between lines are.
    let text = textPage(width: 800, height: 4000), textLines = CapturePrint.lines(of: text)
    check(textLines.rows.count == 3999 && textLines.rows[24 * 40 + 10 + 5] == 1 && textLines.rows[24 * 40 + 5] < CapturePrint.quietLimit,
          "a page can't end through a line of text, only between lines (\(textLines.rows[24 * 40 + 10 + 5]), \(textLines.rows[24 * 40 + 5]))")

    // A long page of text: 800 points wide at 0.675 on paper, 2,700 points long. Each page ends in a gap between lines,
    // in its last fifth, and the next starts there.
    let long = CapturePrint.layout(image: NSSize(width: 800, height: 4000), printable: portrait, lines: textLines)
    let parts = long.pages.map { $0.minY...$0.maxY }
    let scale = long.size.width / 800
    let breaks = long.pages.dropLast().map { $0.maxY / scale }
    check(abs(scale - 0.675) < 0.001 && long.pages.count == 4 && covers(parts, length: long.size.height, page: 720),
          "a long capture fits the page's width over 4 pages (\(long.pages.map { Int($0.height) }))")
    check(breaks.allSatisfy { (4...9).contains($0.truncatingRemainder(dividingBy: 24)) }
          && long.pages.dropLast().allSatisfy { $0.height >= 720 * 0.8 - 0.5 }
          && zip(long.pages, long.pages.dropFirst()).allSatisfy { abs($1.minY - $0.maxY) < 0.01 },
          "its pages end between lines of text, and the next page starts there (\(breaks.map { String(format: "%.1f", $0) }))")

    // A picture with no quiet line: pages end full, and each next one repeats a little of the last.
    let noise = testImage(width: 400, height: 3000)
    let busy = CapturePrint.layout(image: NSSize(width: 400, height: 3000), printable: portrait, lines: CapturePrint.lines(of: noise))
    let overlap = max(12, 720 * 0.02)
    check(busy.size == NSSize(width: 400, height: 3000) && covers(busy.pages.map { $0.minY...$0.maxY }, length: 3000, page: 720)
          && busy.pages.dropLast().allSatisfy { abs($0.height - 720) < 0.01 }
          && zip(busy.pages, busy.pages.dropFirst()).allSatisfy { abs($0.maxY - $1.minY - overlap) < 0.01 },
          "with no gap to end on, pages end full and the next repeats \(overlap) points (\(busy.pages.count) pages)")

    // A sideways scrolling capture: fit to the page's height and split across.
    let sideways = CapturePrint.layout(image: NSSize(width: 20000, height: 600), printable: landscape, lines: .none)
    check(sideways.across && sideways.size == NSSize(width: 18000, height: 540)
          && covers(sideways.pages.map { $0.minX...$0.maxX }, length: 18000, page: 720) && sideways.pages.allSatisfy { $0.height == 540 },
          "a sideways scrolling capture is fit to the page's height and split across (\(sideways.pages.count) pages)")
    check(CapturePrint.layout(image: .zero, printable: portrait, lines: .none).pages.isEmpty, "nothing to print gives no pages")
}

private func runPrintOutputChecks() throws {
    // To a PDF, as Save as PDF in the print panel does: one sheet of Letter for each page laid out.
    let text = textPage(width: 800, height: 4000)
    let view = CapturePrintView(image: NSImage(cgImage: text, size: NSSize(width: 800, height: 4000)), lines: CapturePrint.lines(of: text))
    let url = TestEnv.output.appendingPathComponent("print-long.pdf")
    try? FileManager.default.removeItem(at: url)
    let info = NSPrintInfo()
    info.paperSize = NSSize(width: 612, height: 792)
    info.orientation = .portrait
    info.topMargin = 36; info.bottomMargin = 36; info.leftMargin = 36; info.rightMargin = 36
    info.jobDisposition = .save
    info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
    view.layOut(for: info)
    let operation = NSPrintOperation(view: view, printInfo: info)
    operation.showsPrintPanel = false
    operation.showsProgressPanel = false
    check(operation.run(), "the long capture prints")
    let pdf = PDFDocument(url: url)
    check(pdf?.pageCount == view.layout.pages.count && pdf?.page(at: 0)?.bounds(for: .mediaBox).size == NSSize(width: 612, height: 792),
          "the PDF has a Letter page for each of the \(view.layout.pages.count) pages (\(pdf?.pageCount ?? 0))")
    if let page = pdf?.page(at: 1), let tiff = page.thumbnail(of: NSSize(width: 612, height: 792), for: .mediaBox).tiffRepresentation,
       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
        try png.write(to: TestEnv.output.appendingPathComponent("print-long-page-2.png"))
    }

    // ⌘P in the editor: the image as it's exported, on paper turned to its shape.
    var printed: NSPrintOperation?
    CapturePrint.runForTesting = { printed = $0 }
    defer { CapturePrint.runForTesting = nil }
    let editor = ProjectEditorController(document: try TestEnv.document(title: "Print me"))
    let window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }
    let handled = window.performKeyEquivalent(with: keyEvent("p", code: 35, window: window, modifiers: .command))
    let printView = printed?.view as? CapturePrintView
    check(handled && printed?.jobTitle == "Print me" && printed?.printInfo.orientation == .landscape
          && printView?.layout.pages.count == 1 && printView?.layout.size == NSSize(width: 300, height: 200),
          "⌘P prints the editor's image at its size, on paper turned sideways for a wide capture")

    // History's and the quick overlay's Print…: the capture's PNG, by its ID.
    printed = nil
    let store = TestEnv.store("print-history")
    let saved = try TestEnv.document(title: "Printed from History")
    try store.save(saved)
    CapturePrint.print(saved.id, store: store, in: nil)
    let historyView = printed?.view as? CapturePrintView
    check(printed?.jobTitle == "Printed from History" && historyView?.layout.pages.count == 1 && (historyView?.layout.size.width ?? 0) > 0,
          "a History capture prints from its saved image")
}
