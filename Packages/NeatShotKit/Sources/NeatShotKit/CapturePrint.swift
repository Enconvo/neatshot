import Cocoa

/// Print (G20): a capture on paper, fit to the page's width and never enlarged, a long one over as many pages as it
/// takes. A page ends in the middle of a blank stretch of the picture (between lines of text, say) in its last fifth;
/// where there's none it ends full, and the next page repeats a little of it, so nothing is lost at the break. A capture
/// far wider than the page (a sideways scrolling capture) is fit to the page's height and split across instead.
enum CapturePrint {
    /// How much each line of a picture changes into the next, 0…1, and 1 where either isn't plain: a page can end where
    /// nothing does.
    struct Lines {
        /// Top to bottom: between each row and the one below it.
        var rows: [Float]
        /// Left to right: between each column and the one right of it.
        var columns: [Float]
        static let none = Lines(rows: [], columns: [])
    }

    /// The picture on paper.
    struct Layout: Equatable {
        /// Its size, in points.
        var size: NSSize
        /// Each page's part of it, from the top left.
        var pages: [NSRect]
        /// Split left to right, not top to bottom.
        var across: Bool
    }

    /// A line changing less than this into the next cuts nothing: about one level of 255.
    static let quietLimit: Float = 0.006
    /// A line busier than this along itself isn't blank, even where it matches the next: the middle of a line of text,
    /// whose upright strokes run on through it. A few edges, a divider's or a sidebar's, still leave it plain.
    static let plainLimit: Float = 0.02

    #if DEBUG
    /// Checks take the print operation here instead of it being run.
    static var runForTesting: ((NSPrintOperation) -> Void)?
    #endif

    /// The editor's capture as it's exported, rendered in the background when it's large.
    static func print(_ document: CaptureDocument, in window: NSWindow?) {
        let size = document.exportLogicalSize, title = document.title
        CaptureWork.run(document, title: L("Preparing screenshot…"), { Result { () throws -> (CGImage, Lines) in
            let image = try document.renderedCGImage()
            return (image, lines(of: image))
        } }) { result in
            switch result {
            case .success(let (image, lines)): run(NSImage(cgImage: image, size: size), lines: lines, title: title, in: window)
            case .failure(let error): CaptureUI.show(error)
            }
        }
    }

    /// A History capture: its PNG is its rendering.
    static func print(_ id: UUID, store: CaptureStore = .shared, in window: NSWindow?) {
        guard let entry = store.entry(id), !entry.isRecording else { NSSound.beep(); return }
        let url = store.imageURL(id), title = entry.title
        // The PNG's pixels per point when it says, else the screen's.
        let screenScale = NSScreen.main?.backingScaleFactor ?? 2
        CaptureWork.run(pixels: Double(entry.pixelWidth) * Double(entry.pixelHeight), title: L("Preparing screenshot…"), {
            Result { () throws -> (CGImage, NSSize, Lines) in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
                else { throw CaptureError.imageUnavailable }
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                let dpi = (properties?[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
                let perPoint = dpi > 72.5 ? CGFloat(dpi / 72) : screenScale
                return (image, NSSize(width: CGFloat(image.width) / perPoint, height: CGFloat(image.height) / perPoint), lines(of: image))
            }
        }) { result in
            switch result {
            case .success(let (image, size, lines)): run(NSImage(cgImage: image, size: size), lines: lines, title: title, in: window)
            case .failure(let error): CaptureUI.show(error)
            }
        }
    }

    /// The print panel, as a sheet on `window` when there is one, with the paper turned to the picture's shape.
    private static func run(_ image: NSImage, lines: Lines, title: String, in window: NSWindow?) {
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.orientation = image.size.width > image.size.height ? .landscape : .portrait
        info.topMargin = 36; info.bottomMargin = 36; info.leftMargin = 36; info.rightMargin = 36
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = false
        let view = CapturePrintView(image: image, lines: lines)
        view.layOut(for: info)
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = title
        operation.printPanel.options.formUnion([.showsPaperSize, .showsOrientation, .showsScaling, .showsPreview])
        #if DEBUG
        if let runForTesting { runForTesting(operation); return }
        #endif
        if let window { operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil); return }
        // From the quick overlay, which doesn't make NeatShot active: the print panel has to come to the front.
        NSApp.activate(ignoringOtherApps: true)
        operation.run()
    }

    /// `image` points on pages with `printable` points of room.
    static func layout(image: NSSize, printable: NSSize, lines: Lines) -> Layout {
        guard image.width > 0, image.height > 0, printable.width > 0, printable.height > 0 else { return Layout(size: .zero, pages: [], across: false) }
        let across = image.width / image.height > 2 * printable.width / printable.height
        let scale = across ? min(1, printable.height / image.height) : min(1, printable.width / image.width)
        let size = NSSize(width: image.width * scale, height: image.height * scale)
        let parts = breaks(length: across ? size.width : size.height, page: across ? printable.width : printable.height,
                           changes: across ? lines.columns : lines.rows)
        let pages = parts.map { part in
            across ? NSRect(x: part.lowerBound, y: 0, width: part.upperBound - part.lowerBound, height: size.height)
                : NSRect(x: 0, y: part.lowerBound, width: size.width, height: part.upperBound - part.lowerBound)
        }
        return Layout(size: size, pages: pages, across: across)
    }

    /// The pages along `length` points, `page` points each at most. `changes` are the picture's lines along it.
    static func breaks(length: CGFloat, page: CGFloat, changes: [Float]) -> [Range<CGFloat>] {
        guard length > 0, page > 0 else { return [] }
        let overlap = max(12, page * 0.02)
        var parts: [Range<CGFloat>] = [], start: CGFloat = 0
        while length - start > page + 0.5 {
            let full = start + page
            if let quiet = quietBreak(from: full - page * 0.2, to: full, length: length, changes: changes) {
                parts.append(start..<quiet)
                start = quiet
            } else {
                parts.append(start..<full)
                start = full - overlap
            }
        }
        parts.append(start..<length)
        return parts
    }

    /// The middle of the last quiet stretch between `from` and `to` (points along `length`), if any.
    private static func quietBreak(from: CGFloat, to: CGFloat, length: CGFloat, changes: [Float]) -> CGFloat? {
        guard !changes.isEmpty else { return nil }
        // `changes[i]` is between line i and i + 1, which meet at (i + 1) / perPoint.
        let perPoint = CGFloat(changes.count + 1) / length
        let first = max(0, Int((from * perPoint).rounded(.up)) - 1), last = min(changes.count - 1, Int((to * perPoint).rounded(.down)) - 1)
        guard first <= last, let end = (first...last).last(where: { changes[$0] < quietLimit }) else { return nil }
        var start = end
        while start > first, changes[start - 1] < quietLimit { start -= 1 }
        return (CGFloat(start + end) / 2 + 1) / perPoint
    }

    /// How much each row and column of `image` changes into the next, from a small gray copy: at most 4,096 lines along,
    /// each averaged over at most 256 across.
    static func lines(of image: CGImage) -> Lines {
        func changes(width: Int, height: Int, alongRows: Bool) -> [Float] {
            // `count` lines, each `size` pixels long.
            let count = alongRows ? height : width, size = alongRows ? width : height
            guard count > 1, size > 0,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let data = context.data else { return [] }
            let pixels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height)
            // Rows come top first in memory.
            func gray(_ line: Int, _ at: Int) -> Int { Int(alongRows ? pixels[line * width + at] : pixels[at * width + line]) }
            let busy = (0..<count).map { line in
                var sum = 0
                for at in 1..<size { sum += abs(gray(line, at) - gray(line, at - 1)) }
                return Float(sum) / Float(size * 255)
            }
            return (0..<(count - 1)).map { line in
                guard busy[line] < plainLimit, busy[line + 1] < plainLimit else { return 1 }
                var sum = 0
                for at in 0..<size { sum += abs(gray(line, at) - gray(line + 1, at)) }
                return Float(sum) / Float(size * 255)
            }
        }
        return Lines(rows: changes(width: min(256, image.width), height: min(4096, image.height), alongRows: true),
                     columns: changes(width: min(4096, image.width), height: min(256, image.height), alongRows: false))
    }
}

/// The picture as printed: `layout`'s size, a page at a time.
final class CapturePrintView: NSView {
    private let image: NSImage
    private let lines: CapturePrint.Lines
    private(set) var layout = CapturePrint.Layout(size: .zero, pages: [], across: false)

    init(image: NSImage, lines: CapturePrint.Lines) {
        self.image = image
        self.lines = lines
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    /// Fits the picture to `info`'s paper, orientation and margins.
    func layOut(for info: NSPrintInfo) {
        let printable = NSSize(width: info.paperSize.width - info.leftMargin - info.rightMargin,
                               height: info.paperSize.height - info.topMargin - info.bottomMargin)
        layout = CapturePrint.layout(image: image.size, printable: printable, lines: lines)
        setFrameSize(layout.size)
    }

    // Again for the paper and orientation chosen in the print panel.
    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        layOut(for: NSPrintOperation.current?.printInfo ?? NSPrintInfo.shared)
        range.pointee = NSRange(location: 1, length: layout.pages.count)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect { layout.pages.indices.contains(page - 1) ? layout.pages[page - 1] : .zero }

    /// Only the part of the picture on the page: a long capture isn't resampled whole for each one.
    override func draw(_ dirtyRect: NSRect) {
        let part = dirtyRect.intersection(bounds)
        guard !part.isEmpty, bounds.width > 0 else { return }
        let scale = image.size.width / bounds.width
        let source = NSRect(x: part.minX * scale, y: (bounds.height - part.maxY) * scale, width: part.width * scale, height: part.height * scale)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: part, from: source, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
