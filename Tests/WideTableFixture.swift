#if ACCEPTANCE_FIXTURE
import Cocoa

/// The acceptance fixture's wide table (`--wide-fixture`), for a real sideways scrolling capture: a title band and a
/// sticky first column that don't move, 24 columns that scroll sideways in an NSScrollView, and a fixed total column
/// at the right. Each column's header starts with a strip of its own color, which the runtime check finds in the long
/// image, exactly once and in order. fixture.json gives the geometry, in points from the capture region's top left.
enum WideTableFixture {
    static let columns = 24, columnWidth: CGFloat = 150, rows = 9, rowHeight: CGFloat = 38
    static let headerHeight: CGFloat = 44, stripHeight: CGFloat = 10, titleHeight: CGFloat = 40
    static let stickyWidth: CGFloat = 120, edgeWidth: CGFloat = 60
    static let stickyColor = NSColor(srgbRed: 0.23, green: 0.29, blue: 0.36, alpha: 1)
    static let edgeColor = NSColor(srgbRed: 0.36, green: 0.23, blue: 0.29, alpha: 1)

    static func color(_ column: Int) -> NSColor {
        NSColor(calibratedHue: CGFloat(column) / CGFloat(columns), saturation: 0.8, brightness: 0.85, alpha: 1).usingColorSpace(.sRGB)!
    }

    /// Lays the table out in `window` (its content view's other views stay below) and, once it's on screen, writes
    /// fixture.json to `metrics`.
    static func install(in window: NSWindow, metrics: URL?) {
        guard let content = window.contentView else { return }
        let tableHeight = headerHeight + CGFloat(rows) * rowHeight
        let area = NSRect(x: 20, y: 200, width: content.bounds.width - 40, height: titleHeight + tableHeight)
        let backdrop = WideTableBackdropView(frame: area)
        content.addSubview(backdrop)
        let title = NSTextField(labelWithString: "Quarterly sales by region")
        title.font = .systemFont(ofSize: 18, weight: .bold); title.textColor = .white
        title.frame = NSRect(x: 14, y: tableHeight + 8, width: 400, height: 24)
        backdrop.addSubview(title)
        let sticky = WideTableStickyView(frame: NSRect(x: area.minX, y: area.minY, width: stickyWidth, height: tableHeight))
        let edge = WideTableEdgeView(frame: NSRect(x: area.maxX - edgeWidth, y: area.minY, width: edgeWidth, height: tableHeight))
        let scroll = NSScrollView(frame: NSRect(x: sticky.frame.maxX, y: area.minY, width: area.width - stickyWidth - edgeWidth, height: tableHeight))
        // No scrollers or bounce: an overlay scroller or a rubber-banding page would show in the frames.
        scroll.hasHorizontalScroller = false; scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .none; scroll.verticalScrollElasticity = .none
        scroll.drawsBackground = true; scroll.backgroundColor = .white
        let document = WideTableDocumentView(frame: NSRect(x: 0, y: 0, width: CGFloat(columns) * columnWidth, height: tableHeight))
        scroll.documentView = document
        for view in [sticky, scroll, edge] { content.addSubview(view) }
        guard let metrics else { return }
        DispatchQueue.main.async {
            content.layoutSubtreeIfNeeded()
            document.scroll(.zero); scroll.reflectScrolledClipView(scroll.contentView)
            let capture = window.convertToScreen(content.convert(area, to: nil))
            /// A view's rect in points from the capture's top left.
            func local(_ view: NSView, _ rect: NSRect) -> [String: CGFloat] {
                let screen = window.convertToScreen(view.convert(rect, to: nil))
                return ["x": screen.minX - capture.minX, "y": capture.maxY - screen.maxY, "width": screen.width, "height": screen.height]
            }
            func components(_ color: NSColor) -> [CGFloat] { [color.redComponent, color.greenComponent, color.blueComponent] }
            let strip = NSRect(x: 0, y: 0, width: stickyWidth, height: stripHeight)
            let report: [String: Any] = [
                "version": 1, "mode": "wide",
                "captureRegion": ["x": capture.minX, "y": capture.minY, "width": capture.width, "height": capture.height],
                "documentWidth": document.bounds.width, "viewportWidth": scroll.contentView.bounds.width,
                "expectedWidth": capture.width + document.bounds.width - scroll.contentView.bounds.width,
                // The strips' middle line, from the capture's top.
                "stripY": local(sticky, strip)["y"]! + stripHeight / 2,
                "columns": (0..<columns).map { ["id": $0 + 1, "fillColor": components(color($0)), "width": columnWidth - 1] },
                "sticky": ["fillColor": components(stickyColor), "rect": local(sticky, strip)],
                "edge": ["fillColor": components(edgeColor), "rect": local(edge, NSRect(x: 0, y: 0, width: edgeWidth, height: stripHeight))],
                "windowFrame": ["x": window.frame.minX, "y": window.frame.minY, "width": window.frame.width, "height": window.frame.height]]
            do {
                try FileManager.default.createDirectory(at: metrics.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]).write(to: metrics, options: .atomic)
            } catch { NSLog("Wide table fixture metrics: %@", error.localizedDescription) }
        }
    }

    static func drawText(_ text: String, at point: NSPoint, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) {
        (text as NSString).draw(at: point, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }
}

/// The title band behind the table, which stays put while the columns scroll.
final class WideTableBackdropView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.14, green: 0.27, blue: 0.43, alpha: 1).setFill(); bounds.fill()
    }
}

/// Table rows from the top: the header, then the body rows.
final class WideTableDocumentView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        typealias F = WideTableFixture
        NSColor.white.setFill(); bounds.fill()
        for row in 0..<F.rows where row % 2 == 1 {
            NSColor(srgbRed: 0.96, green: 0.97, blue: 0.98, alpha: 1).setFill()
            NSRect(x: 0, y: F.headerHeight + CGFloat(row) * F.rowHeight, width: bounds.width, height: F.rowHeight).fill()
        }
        for column in 0..<F.columns {
            let x = CGFloat(column) * F.columnWidth
            NSColor(srgbRed: 0.91, green: 0.93, blue: 0.95, alpha: 1).setFill()
            NSRect(x: x, y: F.stripHeight, width: F.columnWidth, height: F.headerHeight - F.stripHeight).fill()
            F.color(column).setFill(); NSRect(x: x, y: 0, width: F.columnWidth - 1, height: F.stripHeight).fill()
            F.drawText(String(format: "Col %02d", column + 1), at: NSPoint(x: x + 14, y: F.stripHeight + 6), size: 18, weight: .semibold,
                       color: NSColor(srgbRed: 0.11, green: 0.14, blue: 0.19, alpha: 1))
            for row in 0..<F.rows {
                let value = String(format: "%03d.%d", (row * 53 + column * 97 + 11) % 1000, (row + column) % 10)
                F.drawText(value, at: NSPoint(x: x + 14 + CGFloat((row * 7 + column * 3) % 30), y: F.headerHeight + CGFloat(row) * F.rowHeight + 10),
                           size: 15, color: NSColor(srgbRed: 0.22, green: 0.25, blue: 0.3, alpha: 1))
            }
            NSColor(srgbRed: 0.79, green: 0.82, blue: 0.85, alpha: 1).setFill()
            NSRect(x: x + F.columnWidth - 1, y: F.stripHeight, width: 1, height: bounds.height - F.stripHeight).fill()
        }
    }
}

/// The sticky first column: row labels that don't scroll.
final class WideTableStickyView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        typealias F = WideTableFixture
        NSColor(srgbRed: 0.93, green: 0.95, blue: 0.97, alpha: 1).setFill(); bounds.fill()
        F.stickyColor.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: F.stripHeight).fill()
        F.drawText("Region", at: NSPoint(x: 12, y: F.stripHeight + 6), size: 18, weight: .bold, color: .black)
        for row in 0..<F.rows {
            F.drawText(String(format: "Row %02d", row + 1), at: NSPoint(x: 12, y: F.headerHeight + CGFloat(row) * F.rowHeight + 9), size: 17,
                       weight: .semibold, color: .black)
        }
        NSColor(srgbRed: 0.53, green: 0.57, blue: 0.63, alpha: 1).setFill(); NSRect(x: bounds.width - 2, y: 0, width: 2, height: bounds.height).fill()
    }
}

/// The fixed total column at the right.
final class WideTableEdgeView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        typealias F = WideTableFixture
        NSColor(srgbRed: 0.87, green: 0.89, blue: 0.91, alpha: 1).setFill(); bounds.fill()
        F.edgeColor.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: F.stripHeight).fill()
        F.drawText("Σ", at: NSPoint(x: 22, y: F.stripHeight + 6), size: 18, weight: .bold, color: .black)
        NSColor(srgbRed: 0.6, green: 0.64, blue: 0.69, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }
}
#endif
