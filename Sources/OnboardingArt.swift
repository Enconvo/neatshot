import Cocoa

/// The guide's pictures, drawn in code from the app's own colors so they follow light and dark mode and Increase
/// Contrast: the welcome scene, one per feature on the tour, and the menu bar on the last step. They are decoration;
/// the text beside each says what it shows.
final class OnboardingArt: NSView {
    enum Kind { case welcome, capture, annotate, text, record, pin, history, phone, menuBar }
    let kind: Kind

    init(_ kind: Kind, width: CGFloat? = nil, height: CGFloat) {
        self.kind = kind
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        if let width { widthAnchor.constraint(equalToConstant: width).isActive = true }
        heightAnchor.constraint(equalToConstant: height).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    /// The annotation red and the click ring yellow of the annotation palette and recordings.
    private static let annotationRed = Theme.annotationRed
    private static let clickYellow = Theme.annotationYellow
    /// The Beautify background, a picture and a phone's screen.
    private static let picture = [NSColor(hex: 0x5B8CFF), NSColor(hex: 0x9277FF)]

    /// The size a feature tile is drawn at; it is scaled to fit the view.
    private var designSize: NSSize? {
        switch kind {
        case .welcome, .menuBar: return nil
        case .capture: return NSSize(width: 136, height: 64)
        default: return NSSize(width: 76, height: 64)
        }
    }
    /// Where a feature tile draws: its design size, scaled to the view.
    private var canvas = NSRect.zero

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if let design = designSize {
            let scale = min(bounds.width / design.width, bounds.height / design.height)
            let transform = NSAffineTransform()
            transform.translateX(by: (bounds.width - design.width * scale) / 2, yBy: (bounds.height - design.height * scale) / 2)
            transform.scale(by: scale)
            transform.concat()
            canvas = NSRect(origin: .zero, size: design)
        }
        switch kind {
        case .welcome: drawWelcome()
        case .capture: drawCapture()
        case .annotate: drawAnnotate()
        case .text: drawText()
        case .record: drawRecord()
        case .pin: drawPin()
        case .history: drawHistory()
        case .phone: drawPhone()
        case .menuBar: drawMenuBar()
        }
    }

    // MARK: Pieces

    @discardableResult
    private func box(_ rect: NSRect, radius: CGFloat, fill: NSColor? = nil, stroke: NSColor? = nil, width: CGFloat = 1,
                     dash: [CGFloat] = []) -> NSBezierPath {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        if let fill { fill.setFill(); path.fill() }
        if let stroke {
            path.lineWidth = width
            if !dash.isEmpty { path.setLineDash(dash, count: dash.count, phase: 0) }
            stroke.setStroke()
            path.stroke()
        }
        return path
    }

    /// A rounded rect with a soft shadow below it, then its outline.
    private func raised(_ rect: NSRect, radius: CGFloat, fill: NSColor, blur: CGFloat = 5, offset: CGFloat = 1.5, alpha: CGFloat = 0.14,
                        stroke: NSColor? = Theme.surfaceLine) {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = blur
        // Shadow offsets ignore the flipped coordinates: negative is down.
        shadow.shadowOffset = NSSize(width: 0, height: -offset)
        shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
        shadow.set()
        box(rect, radius: radius, fill: fill)
        NSGraphicsContext.restoreGraphicsState()
        if let stroke { box(rect.insetBy(dx: 0.25, dy: 0.25), radius: radius, stroke: stroke, width: 0.75) }
    }

    /// Lines of text, as rounded bars.
    private func bars(x: CGFloat, y: CGFloat, widths: [CGFloat], height: CGFloat = 3, gap: CGFloat = 4.5, color: NSColor = Theme.line) {
        var top = y
        for width in widths {
            box(NSRect(x: x, y: top, width: width, height: height), radius: height / 2, fill: color)
            top += height + gap
        }
    }

    /// The feature tile: the tint at the top fading toward the card, with rounded corners everything is clipped to.
    private func tile(_ tint: NSColor) {
        let path = NSBezierPath(roundedRect: canvas, xRadius: 10, yRadius: 10)
        NSGradient(starting: tint, ending: tint.blended(withFraction: 0.55, of: Theme.surface) ?? tint)?.draw(in: path, angle: 90)
        path.addClip()
    }

    private func gradient(_ rect: NSRect, radius: CGFloat, colors: [NSColor] = picture, angle: CGFloat = 35) {
        NSGradient(colors: colors)?.draw(in: NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius), angle: angle)
    }

    private func symbol(_ name: String, center: NSPoint, size: CGFloat, color: NSColor, weight: NSFont.Weight = .semibold) {
        guard let image = NSImage.symbol(name, size: size, weight: weight)?.tinted(color) else { return }
        let rect = NSRect(x: center.x - image.size.width / 2, y: center.y - image.size.height / 2, width: image.size.width, height: image.size.height)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// A small label on a filled pill, like the selection's size; returns the pill.
    @discardableResult
    private func pill(_ text: String, at origin: NSPoint, size: CGFloat, fill: NSColor, color: NSColor = .white) -> NSRect {
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.digits(size, .semibold), .foregroundColor: color]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let rect = NSRect(x: origin.x, y: origin.y, width: ceil(textSize.width) + size * 1.2, height: ceil(textSize.height) + size * 0.3)
        box(rect, radius: min(4, rect.height / 2), fill: fill)
        (text as NSString).draw(at: NSPoint(x: rect.minX + size * 0.6, y: rect.midY - textSize.height / 2), withAttributes: attributes)
        return rect
    }

    /// A selection as the capture overlay draws it: a dashed outline, a faint fill and square handles.
    private func selection(_ rect: NSRect, handle: CGFloat, width: CGFloat, dash: [CGFloat]) {
        box(rect, radius: 1, fill: Theme.brand.withAlphaComponent(0.1), stroke: Theme.brandMark, width: width, dash: dash)
        let points = [NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.minY), NSPoint(x: rect.minX, y: rect.maxY),
                      NSPoint(x: rect.maxX, y: rect.maxY), NSPoint(x: rect.midX, y: rect.minY), NSPoint(x: rect.midX, y: rect.maxY),
                      NSPoint(x: rect.minX, y: rect.midY), NSPoint(x: rect.maxX, y: rect.midY)]
        for point in points.prefix(handle > 4 ? 8 : 4) {
            box(NSRect(x: point.x - handle / 2, y: point.y - handle / 2, width: handle, height: handle), radius: 1, fill: Theme.surface,
                stroke: Theme.brandMark, width: 1)
        }
    }

    private func crosshair(at point: NSPoint, size: CGFloat) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: point.x - size, y: point.y)); path.line(to: NSPoint(x: point.x + size, y: point.y))
        path.move(to: NSPoint(x: point.x, y: point.y - size)); path.line(to: NSPoint(x: point.x, y: point.y + size))
        path.lineWidth = 1.2
        Theme.text.setStroke()
        path.stroke()
    }

    private func arrow(from start: NSPoint, to end: NSPoint, color: NSColor, width: CGFloat, head: CGFloat) {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let line = NSBezierPath()
        line.move(to: start)
        line.line(to: NSPoint(x: end.x - cos(angle) * head * 0.7, y: end.y - sin(angle) * head * 0.7))
        line.lineWidth = width
        line.lineCapStyle = .round
        color.setStroke()
        line.stroke()
        let tip = NSBezierPath()
        tip.move(to: end)
        tip.line(to: NSPoint(x: end.x - cos(angle - 0.45) * head, y: end.y - sin(angle - 0.45) * head))
        tip.line(to: NSPoint(x: end.x - cos(angle + 0.45) * head, y: end.y - sin(angle + 0.45) * head))
        tip.close()
        color.setFill()
        tip.fill()
    }

    private func qrCode(origin: NSPoint, side: CGFloat, color: NSColor) {
        let finder = side * 0.38
        for corner in [NSPoint(x: 0, y: 0), NSPoint(x: side - finder, y: 0), NSPoint(x: 0, y: side - finder)] {
            let rect = NSRect(x: origin.x + corner.x, y: origin.y + corner.y, width: finder, height: finder)
            box(rect.insetBy(dx: 0.5, dy: 0.5), radius: 0.8, stroke: color, width: 1)
            box(rect.insetBy(dx: finder * 0.32, dy: finder * 0.32), radius: 0.3, fill: color)
        }
        let dot = side * 0.14
        for (x, y) in [(0.62, 0.62), (0.82, 0.62), (0.62, 0.84), (0.84, 0.86), (0.45, 0.45)] {
            box(NSRect(x: origin.x + side * x, y: origin.y + side * y, width: dot, height: dot), radius: 0.3, fill: color)
        }
    }

    // MARK: Pictures

    /// A window, an area being selected over it, and the quick overlay a capture leaves in the corner.
    private func drawWelcome() {
        let frame = bounds.insetBy(dx: 0.5, dy: 0.5)
        let background = NSBezierPath(roundedRect: frame, xRadius: 14, yRadius: 14)
        NSGraphicsContext.saveGraphicsState()
        background.addClip()
        NSGradient(starting: Theme.brandTint, ending: Theme.surface)?.draw(in: background, angle: 90)
        Theme.brandMark.withAlphaComponent(0.13).setFill()
        for x in stride(from: CGFloat(14), to: bounds.width, by: 16) {
            for y in stride(from: CGFloat(12), to: bounds.height, by: 16) { NSBezierPath(ovalIn: NSRect(x: x, y: y, width: 1.6, height: 1.6)).fill() }
        }

        let window = NSRect(x: 34, y: 30, width: 300, height: bounds.height - 52)
        raised(window, radius: 9, fill: Theme.surface, blur: 18, offset: 6, alpha: 0.16)
        for index in 0..<3 {
            box(NSRect(x: window.minX + 11 + CGFloat(index) * 10, y: window.minY + 9, width: 6, height: 6), radius: 3, fill: Theme.strongLine)
        }
        box(NSRect(x: window.minX, y: window.minY + 23, width: window.width, height: 0.75), radius: 0, fill: Theme.surfaceLine)
        box(NSRect(x: window.minX + 68, y: window.minY + 23, width: 0.75, height: window.height - 23), radius: 0, fill: Theme.surfaceLine)
        bars(x: window.minX + 12, y: window.minY + 36, widths: [40, 30, 46, 26, 36], height: 4, gap: 9)
        box(NSRect(x: window.minX + 82, y: window.minY + 36, width: 118, height: 6), radius: 3, fill: Theme.strongLine)
        bars(x: window.minX + 82, y: window.minY + 52, widths: [196, 172], height: 4, gap: 7)
        gradient(NSRect(x: window.minX + 82, y: window.minY + 78, width: 100, height: window.height - 92), radius: 5)
        bars(x: window.minX + 194, y: window.minY + 82, widths: [92, 70, 84, 58], height: 4, gap: 8)

        let area = NSRect(x: window.minX + 74, y: window.minY + 70, width: 126, height: window.height - 78)
        selection(area, handle: 6, width: 1.5, dash: [5, 3])
        pill(Format.pixels(1280, 720), at: NSPoint(x: area.minX, y: area.minY - 19), size: 9.5, fill: Theme.brand)
        crosshair(at: NSPoint(x: area.maxX + 9, y: area.maxY + 2), size: 6)

        // The quick overlay: always dark, like the real one.
        let card = NSRect(x: bounds.width - 178, y: 46, width: 150, height: bounds.height - 74)
        raised(card, radius: 12, fill: NSColor(hex: 0x262626), blur: 16, offset: 6, alpha: 0.3, stroke: NSColor(white: 1, alpha: 0.12))
        let shot = NSRect(x: card.minX + 10, y: card.minY + 10, width: card.width - 20, height: card.height - 48)
        box(shot, radius: 6, fill: NSColor(hex: 0xF4F6FA))
        gradient(NSRect(x: shot.minX + 8, y: shot.minY + 8, width: shot.width * 0.42, height: shot.height - 16), radius: 3)
        bars(x: shot.minX + shot.width * 0.5 + 4, y: shot.minY + 10, widths: [44, 32, 40, 26], height: 3, gap: 6, color: NSColor(hex: 0xD3D8E2))
        let symbols = ["doc.on.doc", "square.and.arrow.down", "pencil", "pin"]
        let side: CGFloat = 22, gap = (card.width - 20 - side * 4) / 3
        for (index, name) in symbols.enumerated() {
            let button = NSRect(x: card.minX + 10 + CGFloat(index) * (side + gap), y: card.maxY - side - 9, width: side, height: side)
            box(button, radius: 6, fill: NSColor(hex: 0x353535))
            symbol(name, center: NSPoint(x: button.midX, y: button.midY), size: 9.5, color: NSColor(hex: 0xC8C8C8))
        }
        NSGraphicsContext.restoreGraphicsState()
        box(frame, radius: 14, stroke: Theme.surfaceLine)
    }

    private func drawCapture() {
        tile(Theme.brandTint)
        let window = NSRect(x: 10, y: 9, width: canvas.width - 20, height: canvas.height - 18)
        raised(window, radius: 5, fill: Theme.surface)
        for index in 0..<3 {
            box(NSRect(x: window.minX + 5 + CGFloat(index) * 5, y: window.minY + 4, width: 3, height: 3), radius: 1.5, fill: Theme.strongLine)
        }
        bars(x: window.minX + 6, y: window.minY + 12, widths: [36, 52, 28, 44])
        gradient(NSRect(x: window.maxX - 38, y: window.minY + 11, width: 31, height: 26), radius: 3)
        let area = NSRect(x: window.minX + 28, y: window.minY + 9, width: 60, height: 29)
        selection(area, handle: 4, width: 1.1, dash: [3, 2])
        crosshair(at: NSPoint(x: area.maxX + 5, y: area.maxY + 2), size: 3.5)
    }

    /// A capture marked up with a box and an arrow, on the Beautify background.
    private func drawAnnotate() {
        let path = NSBezierPath(roundedRect: canvas, xRadius: 10, yRadius: 10)
        NSGradient(colors: Self.picture)?.draw(in: path, angle: -40)
        path.addClip()
        let card = NSRect(x: 13, y: 12, width: canvas.width - 26, height: canvas.height - 24)
        raised(card, radius: 4, fill: .white, blur: 7, offset: 2.5, alpha: 0.25, stroke: nil)
        bars(x: card.minX + 6, y: card.minY + 7, widths: [24, 34, 18, 28], height: 2.5, gap: 4.5, color: NSColor(hex: 0xD7DAE0))
        box(NSRect(x: card.minX + 3.5, y: card.minY + 11.5, width: 39, height: 9), radius: 2, stroke: Self.annotationRed, width: 1.4)
        arrow(from: NSPoint(x: card.maxX + 5, y: card.maxY + 3), to: NSPoint(x: card.minX + 38, y: card.minY + 22),
              color: Self.annotationRed, width: 1.6, head: 5)
    }

    /// A page with its recognized lines marked, and a QR code.
    private func drawText() {
        tile(Theme.brandTint)
        let page = NSRect(x: 11, y: 8, width: canvas.width - 22, height: canvas.height - 16)
        raised(page, radius: 4, fill: Theme.surface)
        bars(x: page.minX + 6, y: page.minY + 7, widths: [30, 40, 36, 20])
        box(NSRect(x: page.minX + 3.5, y: page.minY + 12.5, width: 46, height: 14), radius: 2.5,
            fill: Theme.brand.withAlphaComponent(0.14), stroke: Theme.brandMark, width: 1.1)
        qrCode(origin: NSPoint(x: page.maxX - 17, y: page.maxY - 16), side: 12, color: Theme.text)
    }

    /// A recording: the zoom the editor made around a click, and that zoom on the timeline.
    private func drawRecord() {
        tile(Theme.recordTint)
        let screen = NSRect(x: 8, y: 9, width: canvas.width - 16, height: canvas.height - 18)
        raised(screen, radius: 5, fill: Theme.surface)
        box(NSRect(x: screen.minX + 5, y: screen.minY + 5, width: 4.5, height: 4.5), radius: 2.25, fill: Theme.recordMark)
        bars(x: screen.minX + 6, y: screen.minY + 15, widths: [18, 24, 14])
        let zoom = NSRect(x: screen.minX + 27, y: screen.minY + 8, width: 27, height: 22)
        box(zoom, radius: 3, fill: Theme.brand.withAlphaComponent(0.1), stroke: Theme.brandMark, width: 1.4)
        let click = NSPoint(x: zoom.midX + 1, y: zoom.midY)
        box(NSRect(x: click.x - 5, y: click.y - 5, width: 10, height: 10), radius: 5, stroke: Self.clickYellow, width: 1.6)
        box(NSRect(x: click.x - 1.6, y: click.y - 1.6, width: 3.2, height: 3.2), radius: 1.6, fill: Self.clickYellow)
        box(NSRect(x: screen.minX + 5, y: screen.maxY - 8, width: screen.width - 10, height: 3), radius: 1.5, fill: Theme.line)
        box(NSRect(x: screen.minX + 26, y: screen.maxY - 8, width: 15, height: 3), radius: 1.5, fill: Theme.brandMark)
    }

    /// A capture floating over a window, held by a pin.
    private func drawPin() {
        tile(Theme.brandTint)
        let behind = NSRect(x: 7, y: 17, width: 42, height: 34)
        box(behind, radius: 4, fill: Theme.fill, stroke: Theme.surfaceLine, width: 0.75)
        bars(x: behind.minX + 5, y: behind.minY + 6, widths: [22, 30, 16], height: 2.5, gap: 4)
        let card = NSRect(x: 25, y: 9, width: canvas.width - 33, height: 31)
        raised(card, radius: 4, fill: Theme.surface, blur: 8, offset: 3, alpha: 0.24)
        let picture = card.insetBy(dx: 3, dy: 3)
        gradient(picture, radius: 2.5)
        let hill = NSBezierPath()
        hill.move(to: NSPoint(x: picture.minX, y: picture.maxY))
        hill.line(to: NSPoint(x: picture.minX + picture.width * 0.38, y: picture.minY + picture.height * 0.45))
        hill.line(to: NSPoint(x: picture.minX + picture.width * 0.62, y: picture.minY + picture.height * 0.72))
        hill.line(to: NSPoint(x: picture.minX + picture.width * 0.78, y: picture.minY + picture.height * 0.55))
        hill.line(to: NSPoint(x: picture.maxX, y: picture.maxY))
        hill.close()
        NSColor.white.withAlphaComponent(0.45).setFill()
        hill.fill()
        box(NSRect(x: picture.maxX - 9, y: picture.minY + 3, width: 4.5, height: 4.5), radius: 2.25, fill: NSColor.white.withAlphaComponent(0.85))
        symbol("pin.fill", center: NSPoint(x: card.midX, y: card.minY), size: 9, color: Theme.brandMark, weight: .bold)
    }

    /// A search, the capture that matches it, and its menu with a link and sharing.
    private func drawHistory() {
        tile(Theme.brandTint)
        let field = NSRect(x: 8, y: 8, width: canvas.width - 16, height: 13)
        box(field, radius: 6.5, fill: Theme.surface, stroke: Theme.surfaceLine, width: 0.75)
        symbol("magnifyingglass", center: NSPoint(x: field.minX + 7, y: field.midY), size: 6.5, color: Theme.mutedText)
        box(NSRect(x: field.minX + 13, y: field.midY - 1.25, width: 22, height: 2.5), radius: 1.25, fill: Theme.brandMark)
        let tints = [Theme.readyMark.withAlphaComponent(0.25), Theme.brand.withAlphaComponent(0.2)]
        for index in 0..<2 {
            let thumb = NSRect(x: 8 + CGFloat(index) * 17, y: 27, width: 14, height: canvas.height - 35)
            box(thumb, radius: 3, fill: Theme.surface, stroke: index == 1 ? Theme.brandMark : Theme.surfaceLine, width: index == 1 ? 1.4 : 0.75)
            box(thumb.insetBy(dx: 3, dy: 3).offsetBy(dx: 0, dy: -4).insetBy(dx: 0, dy: 2), radius: 1.5, fill: tints[index])
            box(NSRect(x: thumb.minX + 3, y: thumb.maxY - 6, width: thumb.width * 0.6, height: 2), radius: 1, fill: Theme.line)
        }
        // The menu opens from the matching capture; its first item is chosen.
        let menu = NSRect(x: 35, y: 26, width: canvas.width - 41, height: 31)
        raised(menu, radius: 4, fill: Theme.surface, blur: 6, offset: 2, alpha: 0.2)
        for (index, name) in ["link", "square.and.arrow.up"].enumerated() {
            let chosen = index == 0
            let row = NSRect(x: menu.minX + 2.5, y: menu.minY + 2.5 + CGFloat(index) * 13, width: menu.width - 5, height: 13)
            if chosen { box(row, radius: 2.5, fill: Theme.brand.withAlphaComponent(0.14)) }
            symbol(name, center: NSPoint(x: row.minX + 6, y: row.midY), size: 6.5, color: chosen ? Theme.brandMark : Theme.mutedText)
            box(NSRect(x: row.minX + 12, y: row.midY - 1.25, width: row.width - 16, height: 2.5), radius: 1.25, fill: chosen ? Theme.brandMark : Theme.line)
        }
    }

    /// A phone, shown live in a window on the Mac.
    private func drawPhone() {
        tile(Theme.brandTint)
        let phone = NSRect(x: 12, y: 7, width: 25, height: canvas.height - 14)
        raised(phone, radius: 6, fill: NSColor(hex: 0x2A2E36), blur: 5, offset: 2, alpha: 0.22, stroke: nil)
        gradient(phone.insetBy(dx: 2.2, dy: 2.2), radius: 4, angle: -70)
        box(NSRect(x: phone.midX - 4, y: phone.minY + 4, width: 8, height: 1.6), radius: 0.8, fill: NSColor.white.withAlphaComponent(0.5))
        let window = NSRect(x: 45, y: 15, width: canvas.width - 52, height: 34)
        raised(window, radius: 4, fill: Theme.surface)
        gradient(NSRect(x: window.midX - 5, y: window.minY + 4, width: 10, height: window.height - 8), radius: 2, angle: -70)
        box(NSRect(x: window.maxX - 6, y: window.minY + 3, width: 3.5, height: 3.5), radius: 1.75, fill: Theme.recordMark)
        let link = NSBezierPath()
        link.move(to: NSPoint(x: phone.maxX + 2, y: phone.midY))
        link.line(to: NSPoint(x: window.minX - 2, y: phone.midY))
        link.lineWidth = 1
        link.setLineDash([2, 2], count: 2, phase: 0)
        Theme.brandMark.setStroke()
        link.stroke()
    }

    /// The menu bar, with NeatShot's icon pointed out.
    private func drawMenuBar() {
        let bar = NSRect(x: 0.5, y: 4, width: bounds.width - 1, height: 30)
        raised(bar, radius: 9, fill: Theme.surface, blur: 6, offset: 2, alpha: 0.08)
        var x: CGFloat = 16
        for (index, width) in [26, 30, 24, 34, 22].enumerated() {
            box(NSRect(x: x, y: bar.midY - 2.5, width: CGFloat(width), height: 5), radius: 2.5, fill: index == 0 ? Theme.strongLine : Theme.line)
            x += CGFloat(width) + 14
        }
        // Other apps' icons, as plain shapes; NeatShot's is the fourth from the right.
        var right = bar.maxX - 22
        var neatShot = NSPoint.zero
        for index in 0..<6 {
            let center = NSPoint(x: right, y: bar.midY)
            if index == 3 {
                neatShot = center
                box(NSRect(x: center.x - 13, y: bar.minY + 4, width: 26, height: bar.height - 8), radius: 6, fill: Theme.brandTint)
                symbol("viewfinder", center: center, size: 13, color: Theme.brandText)
            } else {
                let shape = index % 2 == 0 ? NSRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10) : NSRect(x: center.x - 6, y: center.y - 4, width: 12, height: 8)
                box(shape, radius: index % 2 == 0 ? 5 : 2, fill: Theme.mutedText.withAlphaComponent(0.45))
            }
            right -= 30
        }
        // A callout below the icon.
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(11.5, .semibold), .foregroundColor: Theme.onBrand]
        let text = L("NeatShot lives here") as NSString
        let size = text.size(withAttributes: attributes)
        let bubble = NSRect(x: min(bounds.width - size.width - 22, max(0.5, neatShot.x - size.width / 2 - 10)), y: bar.maxY + 9,
                            width: ceil(size.width) + 20, height: 24)
        let tip = NSBezierPath()
        tip.move(to: NSPoint(x: neatShot.x - 5, y: bubble.minY + 0.5))
        tip.line(to: NSPoint(x: neatShot.x, y: bubble.minY - 5))
        tip.line(to: NSPoint(x: neatShot.x + 5, y: bubble.minY + 0.5))
        tip.close()
        Theme.brand.setFill()
        tip.fill()
        box(bubble, radius: 7, fill: Theme.brand)
        text.draw(at: NSPoint(x: bubble.minX + 10, y: bubble.midY - size.height / 2), withAttributes: attributes)
    }
}
