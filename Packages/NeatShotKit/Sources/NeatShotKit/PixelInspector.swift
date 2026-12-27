import Cocoa
import UniformTypeIdentifiers

struct PixelMeasurement {
    let start: NSPoint
    let end: NSPoint
    let scale: CGFloat
    var width: Int { Int(abs(end.x - start.x) * scale) }
    var height: Int { Int(abs(end.y - start.y) * scale) }
    var distance: Double { Double(hypot(end.x - start.x, end.y - start.y) * scale) }

    enum Kind { case horizontal, vertical, box }
    /// Nearly flat drags measure one dimension; anything else measures a box.
    var kind: Kind {
        let dx = abs(end.x - start.x), dy = abs(end.y - start.y)
        if dy <= max(2, dx * 0.2) { return .horizontal }
        if dx <= max(2, dy * 0.2) { return .vertical }
        return .box
    }
    /// "320 px" for a line, "320 × 46 px" for a box.
    var value: String {
        switch kind {
        case .horizontal: return L("%d px", width)
        case .vertical: return L("%d px", height)
        case .box: return L("%d × %d px", width, height)
        }
    }
    var description: String { L("%d × %d px · distance %@ px", width, height, String(format: "%.1f", distance)) }
}

/// One color sample in sRGB.
struct PixelColor: Equatable {
    let red: UInt8, green: UInt8, blue: UInt8

    var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }
    /// "7, 193, 96"
    var rgb: String { "\(red), \(green), \(blue)" }
    var hsl: (h: Int, s: Int, l: Int) {
        let r = Double(red) / 255, g = Double(green) / 255, b = Double(blue) / 255
        let maxValue = max(r, g, b), minValue = min(r, g, b), delta = maxValue - minValue
        let lightness = (maxValue + minValue) / 2
        guard delta > 0.000_001 else { return (0, 0, Int((lightness * 100).rounded())) }
        let saturation = delta / (1 - abs(2 * lightness - 1))
        var hue: Double
        switch maxValue {
        case r: hue = 60 * ((g - b) / delta).truncatingRemainder(dividingBy: 6)
        case g: hue = 60 * ((b - r) / delta + 2)
        default: hue = 60 * ((r - g) / delta + 4)
        }
        if hue < 0 { hue += 360 }
        return (Int(hue.rounded()) % 360, Int((saturation * 100).rounded()), Int((lightness * 100).rounded()))
    }
    /// "149°, 93%, 39%"
    var hslText: String { let v = hsl; return "\(v.h)°, \(v.s)%, \(v.l)%" }
    var color: NSColor { NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1) }

    static let formatNames = ["HEX", "RGB", "HSL"]
    /// What the format rows display.
    func display(_ format: Int) -> String { [hex, rgb, hslText][min(max(format, 0), 2)] }
    /// What gets copied: ready to paste into CSS or design tools.
    func copyText(_ format: Int) -> String {
        switch format {
        case 1: return "rgb(\(red), \(green), \(blue))"
        case 2: let v = hsl; return "hsl(\(v.h), \(v.s)%, \(v.l)%)"
        default: return hex
        }
    }

    init(red: UInt8, green: UInt8, blue: UInt8) { self.red = red; self.green = green; self.blue = blue }
    init?(hex: String) {
        guard let color = NSColor(hexString: hex)?.usingColorSpace(.sRGB) else { return nil }
        self.init(red: UInt8((color.redComponent * 255).rounded()), green: UInt8((color.greenComponent * 255).rounded()),
                  blue: UInt8((color.blueComponent * 255).rounded()))
    }
}

enum PixelSampler {
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// The pixel at `x`, `y` counted from the top-left corner.
    static func color(_ cg: CGImage, x: Int, y: Int) -> PixelColor? {
        guard (0..<cg.width).contains(x), (0..<cg.height).contains(y),
              let pixel = cg.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
        var rgba: [UInt8] = [0, 0, 0, 0]
        // The context draws into the bytes: they must stay put for its whole life, not only for its init.
        let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        return PixelColor(red: rgba[0], green: rgba[1], blue: rgba[2])
    }

    static func hex(_ cg: CGImage, x: Int, y: Int) -> String? { color(cg, x: x, y: y)?.hex }
}

/// A measurement kept on the canvas and listed in the sidebar.
struct InspectorMeasurement {
    let id = UUID()
    var name: String
    var measurement: PixelMeasurement
    var color: NSColor
}

/// A reference line dragged out of a ruler. `position` is in image pixels from the bottom/left edge.
struct InspectorGuide: Equatable {
    enum Axis { case vertical, horizontal }
    var axis: Axis
    var position: CGFloat
}

enum InspectorMode: Int, CaseIterable {
    case measure, color, compare
    var title: String {
        switch self {
        case .measure: return L("Measure")
        case .color: return L("Pick Color")
        case .compare: return L("Overlay Compare")
        }
    }
    var identifier: String { ["inspector.mode.measure", "inspector.mode.color", "inspector.mode.compare"][rawValue] }
}

/// The screenshot at native pixels (1 unit = 1 pixel). Zoom is the enclosing scroll view's magnification.
final class PixelInspectorCanvas: NSView {
    let cg: CGImage
    let settings: AppSettings
    var mode: InspectorMode = .measure { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var onInfo: ((String) -> Void)?
    /// Pointer position in image pixels (top-left origin) and the color under it.
    var onHover: ((Int, Int, PixelColor?) -> Void)?
    var onMeasurementsChanged: (() -> Void)?
    var onColorPicked: ((PixelColor) -> Void)?
    var onOverlayChanged: (() -> Void)?

    private(set) var measurements: [InspectorMeasurement] = []
    private(set) var guides: [InspectorGuide] = []
    /// A guide being dragged out of a ruler or moved.
    var pendingGuide: InspectorGuide? { didSet { needsDisplay = true } }
    private var movingGuide: Int?
    private var drawing: PixelMeasurement?
    private var location = NSPoint.zero
    private(set) var currentColor: PixelColor?

    // Overlay compare.
    var overlay: CGImage? { didSet { needsDisplay = true; onOverlayChanged?() } }
    var overlayOpacity: CGFloat = 0.5 { didSet { needsDisplay = true } }
    var overlayDifference = false { didSet { needsDisplay = true } }
    var overlayMatchesWidth = true { didSet { needsDisplay = true } }
    var overlayOffset = NSPoint.zero { didSet { needsDisplay = true; onOverlayChanged?() } }
    private var overlayDragStart: (mouse: NSPoint, offset: NSPoint)?

    private static let lineColor = NSColor(hex: 0xD6336C)
    private static let boxColor = NSColor(hex: 0x1D4E9E)
    static let guideColor = NSColor(hex: 0x2F6FDB)
    override var acceptsFirstResponder: Bool { true }

    init(image: CGImage, settings: AppSettings = .shared) {
        cg = image
        self.settings = settings
        // Native pixels: no display-scale ambiguity; zoom changes presentation only.
        super.init(frame: NSRect(x: 0, y: 0, width: image.width, height: image.height))
        identifier = NSUserInterfaceItemIdentifier("inspector.canvas")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Screenshot for measuring and picking colors"))
        setAccessibilityHelp(L("Arrow keys move the point that is read out; Return picks its color and Tab copies it."))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
    }

    /// View units per screen point; keeps lines and labels a constant on-screen size.
    private var unit: CGFloat { 1 / max(enclosingScrollView?.magnification ?? 1, 0.01) }

    private func pixelY(_ y: CGFloat) -> Int { cg.height - 1 - Int(floor(y)) }
    private func clamp(_ point: NSPoint) -> NSPoint {
        NSPoint(x: max(0, min(bounds.width - 1, point.x)), y: max(0, min(bounds.height - 1, point.y)))
    }

    /// Endpoints snap to guides within a few screen points.
    private func snapped(_ point: NSPoint) -> NSPoint {
        var result = point
        let tolerance = 6 * unit
        for guide in guides {
            switch guide.axis {
            case .vertical where abs(point.x - guide.position) < tolerance: result.x = guide.position
            case .horizontal where abs(point.y - guide.position) < tolerance: result.y = guide.position
            default: break
            }
        }
        return result
    }

    private func guideIndex(near point: NSPoint) -> Int? {
        let tolerance = 3 * unit
        return guides.indices.first { index in
            let guide = guides[index]
            return guide.axis == .vertical ? abs(point.x - guide.position) < tolerance : abs(point.y - guide.position) < tolerance
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        // Drawn straight from the CGImage: no NSImage wrapper per redraw (every drag step redraws).
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.interpolationQuality = .none
            context.draw(cg, in: bounds)
            context.restoreGState()
        }
        if let overlay { drawOverlay(overlay) }
        if unit < 0.26 { drawPixelGrid(dirtyRect) }
        for guide in guides + (pendingGuide.map { [$0] } ?? []) { drawGuide(guide) }
        for item in measurements { draw(item.measurement, color: item.color) }
        if let drawing { draw(drawing, color: drawing.kind == .box ? Self.boxColor : Self.lineColor) }
    }

    private func overlayRect(_ overlay: CGImage) -> NSRect {
        let scale = overlayMatchesWidth ? bounds.width / CGFloat(max(overlay.width, 1)) : 1
        let size = NSSize(width: CGFloat(overlay.width) * scale, height: CGFloat(overlay.height) * scale)
        // Aligned to the top-left corner like the screenshot it is compared with.
        return NSRect(x: overlayOffset.x, y: bounds.height - size.height - overlayOffset.y, width: size.width, height: size.height)
    }

    private func drawOverlay(_ overlay: CGImage) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setAlpha(overlayDifference ? 1 : overlayOpacity)
        if overlayDifference { context.setBlendMode(.difference) }
        context.interpolationQuality = .high
        context.draw(overlay, in: overlayRect(overlay))
        context.restoreGState()
    }

    private func drawPixelGrid(_ rect: NSRect) {
        let path = NSBezierPath()
        let minX = Int(floor(rect.minX)), maxX = Int(ceil(rect.maxX)), minY = Int(floor(rect.minY)), maxY = Int(ceil(rect.maxY))
        for x in minX...maxX { path.move(to: NSPoint(x: CGFloat(x), y: rect.minY)); path.line(to: NSPoint(x: CGFloat(x), y: rect.maxY)) }
        for y in minY...maxY { path.move(to: NSPoint(x: rect.minX, y: CGFloat(y))); path.line(to: NSPoint(x: rect.maxX, y: CGFloat(y))) }
        path.lineWidth = unit
        NSColor(white: 0, alpha: 0.08).setStroke()
        path.stroke()
    }

    private func drawGuide(_ guide: InspectorGuide) {
        let path = NSBezierPath()
        if guide.axis == .vertical {
            path.move(to: NSPoint(x: guide.position, y: 0)); path.line(to: NSPoint(x: guide.position, y: bounds.height))
        } else {
            path.move(to: NSPoint(x: 0, y: guide.position)); path.line(to: NSPoint(x: bounds.width, y: guide.position))
        }
        // A light underlay keeps the dashed line visible on busy screenshots.
        path.lineWidth = 3 * unit
        NSColor(white: 1, alpha: 0.6).setStroke()
        path.stroke()
        path.lineWidth = unit
        path.setLineDash([4 * unit, 3 * unit], count: 2, phase: 0)
        Self.guideColor.setStroke()
        path.stroke()
    }

    private func draw(_ m: PixelMeasurement, color: NSColor) {
        let u = unit
        color.setStroke(); color.setFill()
        let cap = 9 * u
        switch m.kind {
        case .horizontal:
            let y = m.start.y, x0 = min(m.start.x, m.end.x), x1 = max(m.start.x, m.end.x)
            NSRect(x: x0, y: y - u, width: x1 - x0, height: 2 * u).fill()
            NSRect(x: x0 - u, y: y - cap, width: 2 * u, height: cap * 2).fill()
            NSRect(x: x1 - u, y: y - cap, width: 2 * u, height: cap * 2).fill()
            drawLabel(m.value, at: NSPoint(x: (x0 + x1) / 2, y: y - cap - 4 * u), color: color, anchorTop: true, otherSide: y + cap + 4 * u)
        case .vertical:
            let x = m.start.x, y0 = min(m.start.y, m.end.y), y1 = max(m.start.y, m.end.y)
            NSRect(x: x - u, y: y0, width: 2 * u, height: y1 - y0).fill()
            NSRect(x: x - cap, y: y0 - u, width: cap * 2, height: 2 * u).fill()
            NSRect(x: x - cap, y: y1 - u, width: cap * 2, height: 2 * u).fill()
            drawLabel(m.value, at: NSPoint(x: x + cap + 4 * u, y: (y0 + y1) / 2), color: color, anchorLeft: true, otherSide: x - cap - 4 * u)
        case .box:
            let rect = NSRect(x: min(m.start.x, m.end.x), y: min(m.start.y, m.end.y), width: abs(m.end.x - m.start.x), height: abs(m.end.y - m.start.y))
            color.withAlphaComponent(0.08).setFill(); rect.fill()
            let path = NSBezierPath(rect: rect)
            path.lineWidth = 2 * u
            color.setStroke(); path.stroke()
            drawLabel(m.value, at: NSPoint(x: rect.midX, y: rect.minY - 4 * u), color: color, anchorTop: true, otherSide: rect.maxY + 4 * u)
        }
    }

    /// `otherSide` is where the label goes instead (above or left of the line) when it would leave the image.
    private func drawLabel(_ text: String, at point: NSPoint, color: NSColor, anchorTop: Bool = false, anchorLeft: Bool = false,
                           otherSide: CGFloat? = nil) {
        let u = unit
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.mono(13 * u, .bold), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attributes)
        let pill = NSSize(width: size.width + 16 * u, height: 24 * u)
        var origin = NSPoint(x: point.x - pill.width / 2, y: point.y - pill.height / 2)
        if anchorTop { origin.y = point.y - pill.height }
        if anchorLeft { origin.x = point.x }
        if let otherSide, !bounds.contains(NSRect(origin: origin, size: pill)) {
            if anchorTop && origin.y < bounds.minY { origin.y = otherSide }
            if anchorLeft && origin.x + pill.width > bounds.maxX { origin.x = otherSide - pill.width }
        }
        // Along the line, keep the label inside the image too.
        if anchorTop && pill.width <= bounds.width { origin.x = min(max(origin.x, bounds.minX), bounds.maxX - pill.width) }
        if anchorLeft && pill.height <= bounds.height { origin.y = min(max(origin.y, bounds.minY), bounds.maxY - pill.height) }
        let rect = NSRect(origin: origin, size: pill)
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6 * u, yRadius: 6 * u).fill()
        (text as NSString).draw(at: NSPoint(x: rect.minX + 8 * u, y: rect.midY - size.height / 2), withAttributes: attributes)
    }

    // MARK: Cursor

    override func cursorUpdate(with event: NSEvent) { updateCursor(at: convert(event.locationInWindow, from: nil)) }

    private func updateCursor(at point: NSPoint) {
        if mode != .compare, let index = guideIndex(near: point) {
            (guides[index].axis == .vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
        } else if mode == .compare && overlay != nil {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    // MARK: Events

    private func updateLocation(_ point: NSPoint) {
        location = clamp(point)
        currentColor = PixelSampler.color(cg, x: Int(floor(location.x)), y: pixelY(location.y))
        onHover?(Int(floor(location.x)), pixelY(location.y), currentColor)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateLocation(point)
        updateCursor(at: point)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        updateLocation(point)
        switch mode {
        case .compare:
            if overlay != nil { overlayDragStart = (point, overlayOffset); NSCursor.closedHand.set() }
        case .color:
            if let index = guideIndex(near: point) { movingGuide = index; return }
            pickColor()
        case .measure:
            if let index = guideIndex(near: point) { movingGuide = index; return }
            let start = snapped(location)
            drawing = PixelMeasurement(start: start, end: start, scale: 1)
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let index = movingGuide, guides.indices.contains(index) {
            let wasPending = pendingGuide != nil
            // Its didSet redraws everything: only when there is one to clear.
            if wasPending { pendingGuide = nil }
            let old = guides[index]
            guides[index].position = guides[index].axis == .vertical ? round(point.x) : round(point.y)
            // Only the strips under the old and new line, unless a pending guide also has to go.
            if !wasPending { [old, guides[index]].forEach(invalidate) }
            updateLocation(point)
            return
        }
        if let start = overlayDragStart {
            overlayOffset = NSPoint(x: round(start.offset.x + point.x - start.mouse.x), y: round(start.offset.y - (point.y - start.mouse.y)))
            return
        }
        guard let start = drawing?.start else { return }
        updateLocation(point)
        var end = snapped(NSPoint(x: max(0, min(bounds.width, point.x)), y: max(0, min(bounds.height, point.y))))
        if event.modifierFlags.contains(.shift) {
            if abs(end.x - start.x) >= abs(end.y - start.y) { end.y = start.y } else { end.x = start.x }
        }
        let previous = drawing
        drawing = PixelMeasurement(start: start, end: end, scale: 1)
        onInfo?(drawing?.description ?? "")
        // Each drag step redraws around the old and the new line and their labels, not the whole screenshot.
        invalidate(previous)
        invalidate(drawing)
    }

    private func invalidate(_ guide: InspectorGuide) {
        let width = 4 * unit
        setNeedsDisplay(guide.axis == .vertical ? NSRect(x: guide.position - width, y: 0, width: width * 2, height: bounds.height)
                                                : NSRect(x: 0, y: guide.position - width, width: bounds.width, height: width * 2))
    }

    /// The area a measurement, its end caps and its value label (on either side) can cover.
    private func invalidate(_ measurement: PixelMeasurement?) {
        guard let measurement else { return }
        let u = unit
        let rect = NSRect(x: min(measurement.start.x, measurement.end.x), y: min(measurement.start.y, measurement.end.y),
                          width: abs(measurement.end.x - measurement.start.x), height: abs(measurement.end.y - measurement.start.y))
        let dirty = rect.insetBy(dx: -220 * u, dy: -60 * u).intersection(bounds)
        #if DEBUG
        dragInvalidationsForTesting.append(dirty)
        #endif
        setNeedsDisplay(dirty)
    }
    #if DEBUG
    var dragInvalidationsForTesting: [NSRect] = []
    #endif

    override func mouseUp(with event: NSEvent) {
        if let index = movingGuide {
            movingGuide = nil
            // Dragging a guide off the image removes it.
            let point = convert(event.locationInWindow, from: nil)
            if !bounds.contains(point), guides.indices.contains(index) { guides.remove(at: index) }
            needsDisplay = true
            return
        }
        if overlayDragStart != nil {
            overlayDragStart = nil
            NSCursor.openHand.set()
            return
        }
        guard let finished = drawing else { return }
        drawing = nil
        if finished.width >= 1 || finished.height >= 1 { addMeasurement(finished) }
        needsDisplay = true
    }

    func addMeasurement(_ measurement: PixelMeasurement, name: String? = nil) {
        let fallback: String
        switch measurement.kind {
        case .horizontal: fallback = L("Width")
        case .vertical: fallback = L("Height")
        case .box: fallback = L("Area")
        }
        measurements.append(InspectorMeasurement(name: name ?? fallback, measurement: measurement,
                                                 color: measurement.kind == .box ? Self.boxColor : Self.lineColor))
        needsDisplay = true
        onMeasurementsChanged?()
    }

    func renameMeasurement(_ id: UUID, to name: String) {
        guard let index = measurements.firstIndex(where: { $0.id == id }) else { return }
        measurements[index].name = name
    }

    func removeMeasurement(_ id: UUID) {
        measurements.removeAll { $0.id == id }
        needsDisplay = true
        onMeasurementsChanged?()
    }

    func addGuide(_ guide: InspectorGuide) {
        guard guide.position >= 0, guide.axis == .vertical ? guide.position <= bounds.width : guide.position <= bounds.height else { return }
        guides.append(guide)
        needsDisplay = true
    }

    /// Clears measurements and guides.
    func clearRulers() {
        measurements.removeAll()
        guides.removeAll()
        movingGuide = nil
        drawing = nil
        needsDisplay = true
        onMeasurementsChanged?()
    }

    func pickColor() {
        guard let color = currentColor else { return }
        settings.rememberColor(color.hex)
        copyColor(format: settings.colorFormat)
        onColorPicked?(color)
    }

    func copyColor(format: Int) {
        guard let color = currentColor else { return }
        let text = color.copyText(format)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        onInfo?(L("Copied %@", text))
    }

    override func keyDown(with event: NSEvent) {
        let command = event.modifierFlags.contains(.command)
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        if event.keyCode == 48 {
            copyColor(format: settings.colorFormat)
        } else if command, event.charactersIgnoringModifiers == "c", let last = measurements.last {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(last.measurement.value, forType: .string)
            onInfo?(L("Copied %@", last.measurement.value))
        } else if !command, [51, 117].contains(event.keyCode), let last = measurements.last {
            removeMeasurement(last.id)
        } else if mode == .compare, overlay != nil, (123...126).contains(event.keyCode) {
            switch event.keyCode {
            case 123: overlayOffset.x -= step
            case 124: overlayOffset.x += step
            case 125: overlayOffset.y += step
            default: overlayOffset.y -= step
            }
        } else if !command, event.keyCode == 36, mode == .color {
            pickColor()
        } else if !command, (123...126).contains(event.keyCode) {
            // Without a mouse the arrows move the point the status bar and color panel read (Shift: 10 px).
            var point = location
            switch event.keyCode {
            case 123: point.x -= step
            case 124: point.x += step
            case 125: point.y -= step
            default: point.y += step
            }
            updateLocation(point)
            scrollToVisible(NSRect(x: location.x - 8, y: location.y - 8, width: 16, height: 16))
            needsDisplay = true
        } else {
            super.keyDown(with: event)
        }
    }
}

/// A clip view that keeps a document smaller than the viewport centered.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        if rect.width > document.frame.width { rect.origin.x = (document.frame.width - rect.width) / 2 }
        if rect.height > document.frame.height { rect.origin.y = (document.frame.height - rect.height) / 2 }
        return rect
    }
}

/// Pixel rulers along the top and left of the canvas. Dragging out of one adds a guide.
private final class InspectorRuler: NSView {
    enum Orientation { case horizontal, vertical }
    let orientation: Orientation
    weak var scrollView: NSScrollView?
    weak var canvas: PixelInspectorCanvas?

    init(orientation: Orientation) {
        self.orientation = orientation
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier(orientation == .horizontal ? "inspector.ruler.top" : "inspector.ruler.left")
        toolTip = orientation == .horizontal ? L("Drag down to add a horizontal guide") : L("Drag right to add a vertical guide")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func step(for magnification: CGFloat) -> CGFloat {
        let candidates: [CGFloat] = [1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000, 2000, 5000, 10000]
        return candidates.first { $0 * magnification >= 50 } ?? 10000
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.sidebar.setFill(); bounds.fill()
        Theme.line.setFill()
        if orientation == .horizontal { NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() }
        else { NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill() }
        guard let scrollView, let canvas else { return }
        let magnification = scrollView.magnification
        let visible = scrollView.contentView.bounds
        let step = step(for: magnification)
        let minor = step / (step >= 10 && Int(step) % 5 == 0 ? 5 : 2)
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.mono(orientation == .horizontal ? 10.5 : 10), .foregroundColor: Theme.secondaryText]
        let tick = Theme.strongLine
        if orientation == .horizontal {
            var value = floor(max(0, visible.minX) / minor) * minor
            while value <= min(canvas.bounds.width, visible.maxX) {
                let x = (value - visible.minX) * magnification
                let major = value.truncatingRemainder(dividingBy: step) == 0
                tick.setFill()
                NSRect(x: round(x), y: 1, width: 1, height: major ? bounds.height - 1 : 5).fill()
                if major { ("\(Int(value))" as NSString).draw(at: NSPoint(x: round(x) + 3, y: bounds.height - 14), withAttributes: attributes) }
                value += minor
            }
        } else {
            // Rows count from the top of the image. Numbers stand upright under their tick, like the design;
            // long ones shrink to fit the 24 pt ruler, and no minor tick runs through them.
            let height = canvas.bounds.height
            let available = bounds.width - 3
            let labelHeight = ceil(("0" as NSString).size(withAttributes: attributes).height) + 1
            var value = floor(max(0, height - visible.maxY) / minor) * minor
            while value <= min(height, height - visible.minY) {
                let y = (height - value - visible.minY) * magnification
                let offset = value.truncatingRemainder(dividingBy: step)
                let major = offset == 0
                tick.setFill()
                if major {
                    NSRect(x: 0, y: round(y), width: bounds.width - 1, height: 1).fill()
                    let label = "\(Int(value))" as NSString
                    var fitted = attributes
                    var size = label.size(withAttributes: fitted)
                    if size.width > available {
                        fitted[.font] = Theme.mono(max(6.5, 10 * available / size.width))
                        size = label.size(withAttributes: fitted)
                    }
                    label.draw(at: NSPoint(x: round((bounds.width - 1 - size.width) / 2), y: round(y) - 1 - size.height), withAttributes: fitted)
                } else if offset * magnification > labelHeight {
                    NSRect(x: bounds.width - 6, y: round(y), width: 5, height: 1).fill()
                }
                value += minor
            }
        }
    }

    private func guide(for event: NSEvent) -> InspectorGuide? {
        guard let canvas else { return nil }
        let point = canvas.convert(event.locationInWindow, from: nil)
        return orientation == .horizontal ? InspectorGuide(axis: .horizontal, position: round(point.y)) : InspectorGuide(axis: .vertical, position: round(point.x))
    }

    override func mouseDragged(with event: NSEvent) { canvas?.pendingGuide = guide(for: event) }
    override func mouseUp(with event: NSEvent) {
        guard let canvas else { return }
        canvas.pendingGuide = nil
        guard let guide = guide(for: event), let scrollView else { return }
        let inside = scrollView.convert(event.locationInWindow, from: nil)
        if scrollView.bounds.contains(inside) { canvas.addGuide(guide) }
    }
}

/// A row of three toggle buttons: Measure · Pick Color · Overlay Compare.
private final class ModeSwitcher: CardView {
    private var buttons: [ModeButton] = []
    var onChange: ((InspectorMode) -> Void)?
    var mode: InspectorMode = .measure { didSet { buttons.forEach { $0.isOn = $0.mode == mode } } }

    init() {
        super.init(frame: .zero)
        fillColor = Theme.fill; borderColor = nil; cornerRadius = 8
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(L("Mode"))
        let stack = NSStackView.horizontal([], spacing: 2)
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 2)
        for mode in InspectorMode.allCases {
            let button = ModeButton(mode: mode, target: self, action: #selector(choose(_:)))
            buttons.append(button)
            stack.addArrangedSubview(button)
        }
        addSubview(stack)
        stack.pinEdges(to: self)
        buttons.first?.isOn = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func choose(_ sender: ModeButton) { mode = sender.mode; onChange?(sender.mode) }

    final class ModeButton: NSButton {
        let mode: InspectorMode
        // A radio button's value is 1 when chosen: VoiceOver then says "selected" in the user's language.
        var isOn = false {
            didSet {
                guard isOn != oldValue else { return }
                // The chosen segment's lift cross-fades from one mode to the next.
                RecordingMotion.crossFade(self, duration: 0.16)
                needsDisplay = true
                setAccessibilityValue(NSNumber(value: isOn ? 1 : 0))
            }
        }
        init(mode: InspectorMode, target: AnyObject, action: Selector) {
            self.mode = mode
            super.init(frame: .zero)
            title = mode.title
            self.target = target; self.action = action
            isBordered = false
            wantsLayer = true
            identifier = NSUserInterfaceItemIdentifier(mode.identifier)
            setAccessibilityRole(.radioButton)
            setAccessibilityValue(NSNumber(value: 0))
            translatesAutoresizingMaskIntoConstraints = false
            heightAnchor.constraint(equalToConstant: 26).isActive = true
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override var intrinsicContentSize: NSSize {
            NSSize(width: ceil((title as NSString).size(withAttributes: [.font: Theme.font(12, .semibold)]).width) + 24, height: 26)
        }
        override func draw(_ dirtyRect: NSRect) {
            if isOn {
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor(white: 0, alpha: 0.12); shadow.shadowBlurRadius = 2; shadow.shadowOffset = NSSize(width: 0, height: -1)
                shadow.set()
                NSColor.dynamic(light: Theme.card, dark: Theme.strongLine).setFill()
                NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 0.5), xRadius: 6, yRadius: 6).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(12, isOn ? .semibold : .regular),
                                                             .foregroundColor: isOn ? Theme.text : Theme.secondaryText]
            let size = (title as NSString).size(withAttributes: attributes)
            (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
    }
}

/// A clickable color format row: "HEX   #1F5BFF".
private final class FormatRow: NSButton {
    let format: Int
    // Set on every pointer move: only a change redraws.
    var value = "" { didSet { if value != oldValue { needsDisplay = true } } }
    var isDefault = false { didSet { if isDefault != oldValue { needsDisplay = true } } }
    init(format: Int, target: AnyObject, action: Selector) {
        self.format = format
        super.init(frame: .zero)
        self.target = target; self.action = action
        title = ""; isBordered = false
        identifier = NSUserInterfaceItemIdentifier("inspector.format.\(PixelColor.formatNames[format].lowercased())")
        setAccessibilityLabel(L("Copy %@", PixelColor.formatNames[format]))
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 26).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        (isDefault ? Theme.brandTint : (isHighlighted ? Theme.fill : Theme.card)).setFill(); path.fill()
        (isDefault ? Theme.brandMark : Theme.line).setStroke(); path.lineWidth = 1; path.stroke()
        let name: [NSAttributedString.Key: Any] = [.font: Theme.mono(12), .foregroundColor: Theme.text]
        let valueAttributes: [NSAttributedString.Key: Any] = [.font: Theme.mono(12, isDefault ? .bold : .regular), .foregroundColor: Theme.text]
        let nameSize = (PixelColor.formatNames[format] as NSString).size(withAttributes: name)
        (PixelColor.formatNames[format] as NSString).draw(at: NSPoint(x: 8, y: (bounds.height - nameSize.height) / 2), withAttributes: name)
        let valueSize = (value as NSString).size(withAttributes: valueAttributes)
        (value as NSString).draw(at: NSPoint(x: bounds.width - 8 - valueSize.width, y: (bounds.height - valueSize.height) / 2), withAttributes: valueAttributes)
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
}

/// Flipped sidebar document view that reports its clip-view width before layout so wrapping labels and the
/// 8-column recent-color grid adapt when a 17 pt legacy scroll bar appears or hides.
private final class SidebarDocumentView: NSView {
    var onLayout: ((CGFloat) -> Void)?
    override var isFlipped: Bool { true }
    override func layout() {
        onLayout?(bounds.width)
        super.layout()
    }
}

final class PixelInspectorWindow: WorkWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private static var windows: [UUID: PixelInspectorWindow] = [:]
    private let id = UUID()
    let canvas: PixelInspectorCanvas
    private let settings: AppSettings
    private let store: CaptureStore
    private lazy var historyIndex = CaptureIndex.of(store)
    private let scroll = NSScrollView()
    private let sidebarScroll = NSScrollView()
    private let topRuler = InspectorRuler(orientation: .horizontal)
    private let leftRuler = InspectorRuler(orientation: .vertical)
    private let modeSwitcher = ModeSwitcher()
    private let zoomButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let positionLabel = makeLabel("X 0 · Y 0", size: 12)
    private let statusSwatch = CardView(fill: .clear, border: Theme.line, radius: 3)
    private let statusHex = makeLabel("", size: 12)
    private let hintLabel = makeLabel("", size: 12, color: Theme.secondaryText)
    private let swatch = CardView(fill: .clear, border: Theme.line, radius: 10)
    private let colorHint = makeLabel(L("Click a format to copy it and make it the default. Tab copies the default."), size: 12, color: Theme.secondaryText, lines: 3)
    private var formatRows: [FormatRow] = []
    private let recentGrid = NSGridView()
    private var recentSwatchSide: CGFloat = 0
    private let measurementList = NSStackView()
    private let compareBox = NSStackView()
    private var compareWrappingLabels: [NSTextField] = []
    private var observers: [NSObjectProtocol] = []

    static func open(_ image: NSImage, title: String? = nil) {
        guard let cg = image.cgImageValue else { return }
        let controller = PixelInspectorWindow(image: cg, title: title)
        windows[controller.id] = controller
        controller.showWindow(nil); NSApp.activate(ignoringOtherApps: true)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    init(image: CGImage, title: String? = nil, settings: AppSettings = .shared, store: CaptureStore = .shared) {
        canvas = PixelInspectorCanvas(image: image, settings: settings)
        self.settings = settings
        self.store = store
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = title.map { L("Measure & Pick Colors · %@", $0) } ?? L("Measure & Pick Colors")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 900, height: 560)
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        buildUI(in: window)
        bindCanvas()
        window.acceptsMouseMovedEvents = true
        window.makeFirstResponder(canvas)
        observers.append(NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification, object: scroll, queue: .main) { [weak self] _ in
            self?.magnificationChanged()
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            self?.topRuler.needsDisplay = true
            self?.leftRuler.needsDisplay = true
        })
        observers.append(NotificationCenter.default.addObserver(forName: .settingsChanged, object: settings, queue: .main) { [weak self] _ in
            self?.refreshRecentColors()
            self?.refreshColor()
        })
        fitToWindow()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    // MARK: Layout

    private func buildUI(in window: NSWindow) {
        let content = NSView()
        window.contentView = content

        let header = CardView(fill: Theme.sidebar, border: nil, radius: 0)
        let headerLine = CardView(fill: Theme.line, border: nil, radius: 0)
        let titleLabel = makeLabel(window.title, size: 13, weight: .semibold)
        modeSwitcher.onChange = { [weak self] mode in self?.setMode(mode) }
        zoomButton.identifier = NSUserInterfaceItemIdentifier("inspector.zoom")
        zoomButton.setAccessibilityLabel(L("Zoom"))
        zoomButton.addItem(withTitle: "100%")
        for (title, value) in [(L("Fit"), 0.0), ("50%", 0.5), ("100%", 1), ("200%", 2), ("400%", 4), ("800%", 8), ("1600%", 16)] {
            let item = NSMenuItem(title: title, action: #selector(zoomChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            zoomButton.menu?.addItem(item)
        }
        let clear = ENButton(L("Clear Rulers"), style: .secondary, size: .small, target: self, action: #selector(clearRulers))
        clear.identifier = NSUserInterfaceItemIdentifier("inspector.clear")
        let headerRow = NSStackView.horizontal([titleLabel, Spacer(), modeSwitcher, zoomButton, clear], spacing: 12)
        header.addSubview(headerRow)
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        // Canvas area: rulers, scroll view and status bar.
        let corner = CardView(fill: Theme.fill, border: nil, radius: 0)
        scroll.contentView = CenteringClipView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.allowsMagnification = true; scroll.minMagnification = 0.05; scroll.maxMagnification = 32
        scroll.backgroundColor = Theme.canvas
        scroll.documentView = canvas
        scroll.contentView.postsBoundsChangedNotifications = true
        for ruler in [topRuler, leftRuler] { ruler.scrollView = scroll; ruler.canvas = canvas }

        let status = CardView(fill: Theme.sidebar, border: nil, radius: 0)
        let statusLine = CardView(fill: Theme.line, border: nil, radius: 0)
        positionLabel.font = Theme.mono(12)
        positionLabel.identifier = NSUserInterfaceItemIdentifier("inspector.position")
        statusSwatch.size(width: 12, height: 12)
        statusHex.font = Theme.mono(12)
        hintLabel.alignment = .right
        hintLabel.lineBreakMode = .byTruncatingHead
        // The long hint gives way first; the readouts stay whole ("#07C1…" in Japanese before).
        for label in [positionLabel, statusHex] { label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal) }
        let statusRow = NSStackView.horizontal([positionLabel, statusSwatch, statusHex, Spacer(), hintLabel], spacing: 8)
        statusRow.setCustomSpacing(16, after: positionLabel)
        status.addSubview(statusRow)
        statusRow.translatesAutoresizingMaskIntoConstraints = false

        // Sidebar.
        let divider = CardView(fill: Theme.line, border: nil, radius: 0)
        let sidebarBackground = CardView(fill: Theme.card, border: nil, radius: 0)
        sidebarScroll.translatesAutoresizingMaskIntoConstraints = false
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.autohidesScrollers = true
        sidebarScroll.drawsBackground = false
        sidebarScroll.contentView.postsFrameChangedNotifications = true
        let sidebar = SidebarDocumentView()
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebar.onLayout = { [weak self] width in self?.updateSidebarLayoutWidth(forClipWidth: width) }
        let sections = buildSidebarSections()
        let sidebarStack = NSStackView.vertical(sections, spacing: 20)
        sidebarStack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false
        for section in sections {
            section.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor, constant: -40).isActive = true
        }
        sidebar.addSubview(sidebarStack)
        sidebarScroll.documentView = sidebar
        observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: sidebarScroll.contentView, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.updateSidebarLayoutWidth(forClipWidth: self.sidebarScroll.contentView.bounds.width)
        })

        for view in [header, headerLine, corner, topRuler, leftRuler, scroll, statusLine, status, divider, sidebarBackground, sidebarScroll] as [NSView] {
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 52),
            headerRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 84),
            headerRow.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            headerRow.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            headerLine.topAnchor.constraint(equalTo: header.bottomAnchor),
            headerLine.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            headerLine.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            headerLine.heightAnchor.constraint(equalToConstant: 1),

            corner.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            corner.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            corner.widthAnchor.constraint(equalToConstant: 24), corner.heightAnchor.constraint(equalToConstant: 24),
            topRuler.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            topRuler.leadingAnchor.constraint(equalTo: corner.trailingAnchor),
            topRuler.trailingAnchor.constraint(equalTo: divider.leadingAnchor),
            topRuler.heightAnchor.constraint(equalToConstant: 24),
            leftRuler.topAnchor.constraint(equalTo: corner.bottomAnchor),
            leftRuler.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            leftRuler.bottomAnchor.constraint(equalTo: statusLine.topAnchor),
            leftRuler.widthAnchor.constraint(equalToConstant: 24),
            scroll.topAnchor.constraint(equalTo: topRuler.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leftRuler.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: divider.leadingAnchor),
            scroll.bottomAnchor.constraint(equalTo: statusLine.topAnchor),
            statusLine.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            statusLine.trailingAnchor.constraint(equalTo: divider.leadingAnchor),
            statusLine.heightAnchor.constraint(equalToConstant: 1),
            statusLine.bottomAnchor.constraint(equalTo: status.topAnchor),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: divider.leadingAnchor),
            status.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            status.heightAnchor.constraint(equalToConstant: 32),
            statusRow.leadingAnchor.constraint(equalTo: status.leadingAnchor, constant: 14),
            statusRow.trailingAnchor.constraint(equalTo: status.trailingAnchor, constant: -14),
            statusRow.centerYAnchor.constraint(equalTo: status.centerYAnchor),

            divider.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            sidebarBackground.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            sidebarBackground.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            sidebarBackground.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            sidebarBackground.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebarScroll.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            sidebarScroll.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            sidebarScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            sidebarScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebarScroll.widthAnchor.constraint(equalToConstant: 320),
            sidebar.leadingAnchor.constraint(equalTo: sidebarScroll.contentView.leadingAnchor),
            sidebar.trailingAnchor.constraint(equalTo: sidebarScroll.contentView.trailingAnchor),
            sidebar.topAnchor.constraint(equalTo: sidebarScroll.contentView.topAnchor),
            sidebarStack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sidebarStack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarStack.topAnchor.constraint(equalTo: sidebar.topAnchor),
            sidebarStack.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor)
        ])
        updateHint()
    }

    private static let sidebarHorizontalInsets: CGFloat = 40

    private var currentSidebarWidth: CGFloat {
        let clipWidth = sidebarScroll.contentView.bounds.width
        return clipWidth > 0 ? max(1, floor(clipWidth - Self.sidebarHorizontalInsets)) : 280
    }

    private func swatchSide(for width: CGFloat) -> CGFloat {
        max(16, floor((width - 7 * 6) / 8))
    }

    private func updateSidebarLayoutWidth(forClipWidth clipWidth: CGFloat) {
        guard clipWidth > 0 else { return }
        let width = max(1, floor(clipWidth - Self.sidebarHorizontalInsets))
        if abs(colorHint.preferredMaxLayoutWidth - width) > 0.5 {
            colorHint.preferredMaxLayoutWidth = width
            colorHint.invalidateIntrinsicContentSize()
        }
        let inner = max(1, width - 28)
        for label in compareWrappingLabels where abs(label.preferredMaxLayoutWidth - inner) > 0.5 {
            label.preferredMaxLayoutWidth = inner
            label.invalidateIntrinsicContentSize()
        }
        if swatchSide(for: width) != recentSwatchSide {
            refreshRecentColors()
        }
    }

    private func buildSidebarSections() -> [NSView] {
        // Color under the pointer.
        swatch.size(width: 64)
        swatch.identifier = NSUserInterfaceItemIdentifier("inspector.swatch")
        let rows = NSStackView.vertical([], spacing: 4)
        for format in 0..<3 {
            let row = FormatRow(format: format, target: self, action: #selector(copyFormat(_:)))
            formatRows.append(row)
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        let colorRow = NSStackView.horizontal([swatch, rows], spacing: 12, alignment: .top)
        swatch.heightAnchor.constraint(equalTo: rows.heightAnchor).isActive = true
        rows.widthAnchor.constraint(equalTo: colorRow.widthAnchor, constant: -76).isActive = true
        colorHint.preferredMaxLayoutWidth = currentSidebarWidth
        let colorSection = NSStackView.vertical([makeLabel(L("Color at Pointer"), size: 13, weight: .bold), colorRow, colorHint], spacing: 10)
        colorRow.widthAnchor.constraint(equalTo: colorSection.widthAnchor).isActive = true
        colorHint.widthAnchor.constraint(equalTo: colorSection.widthAnchor).isActive = true

        // Recent colors.
        let copyAllColors = ENButton(L("Copy All"), style: .link, size: .small, target: self, action: #selector(copyRecentColors))
        copyAllColors.identifier = NSUserInterfaceItemIdentifier("inspector.copyRecent")
        let recentHeader = NSStackView.horizontal([makeLabel(L("Recent Colors"), size: 13, weight: .bold), Spacer(), copyAllColors], spacing: 8)
        recentGrid.rowSpacing = 6
        recentGrid.columnSpacing = 6
        recentGrid.translatesAutoresizingMaskIntoConstraints = false
        let recentSection = NSStackView.vertical([recentHeader, recentGrid], spacing: 10)
        recentHeader.widthAnchor.constraint(equalTo: recentSection.widthAnchor).isActive = true

        // Measurements.
        measurementList.orientation = .vertical
        measurementList.spacing = 0
        measurementList.alignment = .width
        let listCard = CardView(fill: nil, border: Theme.line, radius: 10)
        listCard.addSubview(measurementList)
        measurementList.translatesAutoresizingMaskIntoConstraints = false
        measurementList.pinEdges(to: listCard)
        let copySizes = ENButton(L("Copy All Sizes"), style: .secondary, size: .small, target: self, action: #selector(copyAllSizes))
        copySizes.identifier = NSUserInterfaceItemIdentifier("inspector.copySizes")
        let measureSection = NSStackView.vertical([makeLabel(L("Measurements"), size: 13, weight: .bold), listCard, copySizes], spacing: 10)
        listCard.widthAnchor.constraint(equalTo: measureSection.widthAnchor).isActive = true
        copySizes.widthAnchor.constraint(equalTo: measureSection.widthAnchor).isActive = true

        // Overlay compare.
        compareBox.orientation = .vertical
        compareBox.alignment = .leading
        compareBox.spacing = 10
        compareBox.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        let compareCard = CardView(fill: Theme.cardHover, border: nil, radius: 10)
        compareCard.addSubview(compareBox)
        compareBox.translatesAutoresizingMaskIntoConstraints = false
        compareBox.pinEdges(to: compareCard)

        refreshRecentColors()
        refreshMeasurements()
        refreshCompare()
        refreshColor()
        return [colorSection, recentSection, measureSection, compareCard]
    }

    private func bindCanvas() {
        canvas.onHover = { [weak self] x, y, _ in
            self?.positionLabel.stringValue = L("X %d · Y %d", x, y)
            self?.refreshColor()
        }
        canvas.onInfo = { [weak self] text in self?.hintLabel.stringValue = text }
        canvas.onMeasurementsChanged = { [weak self] in self?.refreshMeasurements() }
        canvas.onColorPicked = { color in Toast.show(L("Copied"), detail: color.hex, symbol: "eyedropper") }
        canvas.onOverlayChanged = { [weak self] in self?.refreshCompareOffset() }
    }

    // MARK: Refresh

    /// What the swatches show, so a pointer move over the same color redraws nothing.
    private var shownColor: PixelColor??

    private func refreshColor() {
        let color = canvas.currentColor
        if shownColor != .some(color) {
            shownColor = .some(color)
            swatch.fillColor = color?.color ?? Theme.fill
            statusSwatch.fillColor = color?.color ?? .clear
            statusHex.stringValue = color?.hex ?? ""
        }
        for row in formatRows {
            row.value = color?.display(row.format) ?? "—"
            row.isDefault = row.format == settings.colorFormat
        }
    }

    private func refreshRecentColors() {
        // NSGridView.removeRow keeps the row's views as subviews, so remove them too.
        while recentGrid.numberOfRows > 0 {
            let row = recentGrid.row(at: 0)
            let views = (0..<row.numberOfCells).compactMap { row.cell(at: $0).contentView }
            recentGrid.removeRow(at: 0)
            views.forEach { $0.removeFromSuperview() }
        }
        let side = swatchSide(for: currentSidebarWidth)
        recentSwatchSide = side
        let colors = settings.recentColors.prefix(16).compactMap { hex in NSColor(hexString: hex).map { (hex, $0) } }
        if colors.isEmpty {
            let empty = makeLabel(L("Colors you pick appear here."), size: 12, color: Theme.secondaryText)
            recentGrid.addRow(with: [empty])
            return
        }
        var row: [NSView] = []
        for (hex, color) in colors {
            let swatch = SwatchButton(color: color, name: hex, side: side, target: self, action: #selector(copyRecentColor(_:)))
            swatch.squared = true
            swatch.identifier = NSUserInterfaceItemIdentifier("inspector.recent.\(hex)")
            row.append(swatch)
            if row.count == 8 { recentGrid.addRow(with: row); row = [] }
        }
        if !row.isEmpty { recentGrid.addRow(with: row) }
    }

    private func refreshMeasurements() {
        measurementList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if canvas.measurements.isEmpty {
            let empty = makeLabel(L("Drag on the image to measure."), size: 12, color: Theme.secondaryText)
            let wrapper = NSStackView.horizontal([empty], spacing: 0)
            wrapper.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
            measurementList.addArrangedSubview(wrapper)
            return
        }
        for (index, item) in canvas.measurements.enumerated() {
            if index > 0 {
                let line = CardView(fill: Theme.line, border: nil, radius: 0)
                line.size(height: 1)
                measurementList.addArrangedSubview(line)
            }
            let dot = CardView(fill: item.color, border: nil, radius: 2)
            dot.size(width: 10, height: 10)
            let name = NSTextField(string: item.name)
            name.isBordered = false; name.drawsBackground = false; name.focusRingType = .none
            name.font = Theme.font(12)
            name.delegate = self
            name.identifier = NSUserInterfaceItemIdentifier("inspector.measurement.\(item.id.uuidString)")
            name.setAccessibilityLabel(L("Measurement name"))
            name.setContentHuggingPriority(.defaultLow, for: .horizontal)
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let value = makeLabel(item.measurement.value, size: 12, weight: .semibold)
            value.font = Theme.mono(12, .semibold)
            value.setContentCompressionResistancePriority(.required, for: .horizontal)
            let remove = SymbolButton(symbol: "xmark", label: L("Remove Measurement"), style: .plain, side: 20, target: self, action: #selector(removeMeasurement(_:)))
            remove.pointSize = 10
            remove.identifier = NSUserInterfaceItemIdentifier("inspector.removeMeasurement.\(item.id.uuidString)")
            let row = NSStackView.horizontal([dot, name, value, remove], spacing: 8)
            row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 6)
            row.heightAnchor.constraint(equalToConstant: 36).isActive = true
            measurementList.addArrangedSubview(row)
        }
    }

    private let offsetLabel = makeLabel("", size: 12, color: Theme.secondaryText)

    private func refreshCompare() {
        compareBox.arrangedSubviews.forEach { $0.removeFromSuperview() }
        compareWrappingLabels = []
        compareBox.addArrangedSubview(makeLabel(L("Overlay Compare"), size: 13, weight: .bold))
        let innerWidth = max(1, currentSidebarWidth - 28)
        if canvas.overlay == nil {
            let message = makeLabel(L("Lay another screenshot over this one, half transparent, to find differences between a design and the build."),
                                    size: 12, color: Theme.secondaryText, lines: 4)
            message.preferredMaxLayoutWidth = innerWidth
            compareWrappingLabels.append(message)
            let choose = ENButton(L("Choose from History…"), style: .secondary, size: .small, target: self, action: #selector(chooseOverlay(_:)))
            choose.identifier = NSUserInterfaceItemIdentifier("inspector.compare.choose")
            compareBox.addArrangedSubview(message)
            compareBox.addArrangedSubview(choose)
            message.widthAnchor.constraint(equalTo: compareBox.widthAnchor, constant: -28).isActive = true
            return
        }
        let slider = NSSlider(value: Double(canvas.overlayOpacity), minValue: 0.05, maxValue: 1, target: self, action: #selector(overlayOpacityChanged(_:)))
        slider.controlSize = .small
        slider.identifier = NSUserInterfaceItemIdentifier("inspector.compare.opacity")
        slider.setAccessibilityLabel(L("Overlay opacity"))
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let opacityLabel = makeLabel(L("Opacity"), size: 12)
        opacityLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let opacityRow = NSStackView.horizontal([opacityLabel, slider], spacing: 8)
        let difference = NSButton(checkboxWithTitle: L("Show differences"), target: self, action: #selector(overlayDifferenceChanged(_:)))
        difference.state = canvas.overlayDifference ? .on : .off
        difference.identifier = NSUserInterfaceItemIdentifier("inspector.compare.difference")
        let match = NSButton(checkboxWithTitle: L("Scale to the same width"), target: self, action: #selector(overlayMatchChanged(_:)))
        match.state = canvas.overlayMatchesWidth ? .on : .off
        match.identifier = NSUserInterfaceItemIdentifier("inspector.compare.matchWidth")
        offsetLabel.font = Theme.mono(12)
        let remove = ENButton(L("Remove Overlay"), style: .secondary, size: .small, target: self, action: #selector(removeOverlay))
        remove.identifier = NSUserInterfaceItemIdentifier("inspector.compare.remove")
        let change = ENButton(L("Change…"), style: .link, size: .small, target: self, action: #selector(chooseOverlay(_:)))
        let hint = makeLabel(L("Drag the image or use the arrow keys to align."), size: 12, color: Theme.secondaryText, lines: 2)
        hint.preferredMaxLayoutWidth = innerWidth
        compareWrappingLabels.append(hint)
        for view in [opacityRow, difference, match, offsetLabel, hint, NSStackView.horizontal([remove, change], spacing: 8)] as [NSView] {
            compareBox.addArrangedSubview(view)
        }
        opacityRow.widthAnchor.constraint(equalTo: compareBox.widthAnchor, constant: -28).isActive = true
        hint.widthAnchor.constraint(equalTo: compareBox.widthAnchor, constant: -28).isActive = true
        refreshCompareOffset()
    }

    private func refreshCompareOffset() {
        offsetLabel.stringValue = L("Offset X %d · Y %d", Int(canvas.overlayOffset.x), Int(canvas.overlayOffset.y))
    }

    private func updateHint() {
        switch canvas.mode {
        case .measure: hintLabel.stringValue = L("Drag to measure · Drag from a ruler to add a guide · Tab copies color · ⌘C copies size · Pinch to zoom")
        case .color: hintLabel.stringValue = L("Click to pick a color · Tab copies color · Pinch to zoom")
        case .compare: hintLabel.stringValue = L("Drag or use the arrow keys to align the overlay · Pinch to zoom")
        }
    }

    // MARK: Zoom

    private func fitToWindow() {
        window?.contentView?.layoutSubtreeIfNeeded()
        let available = scroll.contentSize
        guard available.width > 0, available.height > 0 else { return }
        let fit = min(available.width / CGFloat(canvas.cg.width), available.height / CGFloat(canvas.cg.height))
        // A long capture (up to 60 000 px) needs less than the usual 5% to fit.
        scroll.minMagnification = min(0.05, max(0.002, fit * 0.96))
        setMagnification(max(scroll.minMagnification, min(1, fit * 0.96)))
    }

    private func setMagnification(_ value: CGFloat) {
        scroll.magnification = max(scroll.minMagnification, min(scroll.maxMagnification, value))
        magnificationChanged()
    }

    private func magnificationChanged() {
        zoomButton.item(at: 0)?.title = "\(Int((scroll.magnification * 100).rounded()))%"
        topRuler.needsDisplay = true
        leftRuler.needsDisplay = true
        canvas.needsDisplay = true
    }

    @objc private func zoomChosen(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }
        if value == 0 { fitToWindow() } else { setMagnification(CGFloat(value)) }
    }

    // MARK: Actions

    func setMode(_ mode: InspectorMode) {
        canvas.mode = mode
        modeSwitcher.mode = mode
        updateHint()
        window?.makeFirstResponder(canvas)
        if mode == .compare && canvas.overlay == nil, let button = compareBox.descendant("inspector.compare.choose", as: ENButton.self) {
            chooseOverlay(button)
        }
    }

    @objc private func clearRulers() { canvas.clearRulers() }

    @objc private func copyFormat(_ sender: FormatRow) {
        settings.colorFormat = sender.format
        canvas.copyColor(format: sender.format)
        refreshColor()
        if let color = canvas.currentColor { Toast.show(L("Copied"), detail: color.copyText(sender.format), symbol: "eyedropper") }
    }

    @objc private func copyRecentColor(_ sender: SwatchButton) {
        let color = PixelColor(hex: sender.color.hexString) ?? PixelColor(red: 0, green: 0, blue: 0)
        let text = color.copyText(settings.colorFormat)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        Toast.show(L("Copied"), detail: text, symbol: "eyedropper")
    }

    @objc private func copyRecentColors() {
        let text = settings.recentColors.compactMap { PixelColor(hex: $0)?.copyText(settings.colorFormat) }.joined(separator: "\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        Toast.show(L("Copied"), detail: L("%d colors", settings.recentColors.count), symbol: "eyedropper")
    }

    /// "Width: 320 px" per line.
    var allSizesText: String { canvas.measurements.map { "\($0.name): \($0.measurement.value)" }.joined(separator: "\n") }

    @objc private func copyAllSizes() {
        let text = allSizesText
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        Toast.show(L("Copied"), detail: L("%d measurements", canvas.measurements.count), symbol: "ruler")
    }

    @objc private func removeMeasurement(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue.components(separatedBy: ".").last, let id = UUID(uuidString: raw) else { return }
        canvas.removeMeasurement(id)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField,
              let raw = field.identifier?.rawValue.components(separatedBy: ".").last, let id = UUID(uuidString: raw) else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { canvas.renameMeasurement(id, to: name) }
    }

    @objc private func chooseOverlay(_ sender: NSView) {
        let menu = NSMenu(title: L("Overlay Compare"))
        // The cached history list: reading every capture's metadata on each click is slow with thousands of captures.
        // Recordings have no image to compare against.
        let entries = historyIndex.entries().lazy.filter { !$0.isRecording }.prefix(12)
        if historyIndex.isLoading {
            let loading = NSMenuItem(title: L("Loading…"), action: nil, keyEquivalent: "")
            loading.isEnabled = false
            menu.addItem(loading)
        }
        for entry in entries {
            let item = NSMenuItem(title: entry.title + "  " + Format.pixels(entry.pixelWidth, entry.pixelHeight), action: #selector(overlayFromHistory(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.id
            if let thumbnail = store.thumbnail(entry.id) {
                let scale = 36 / max(thumbnail.size.width, thumbnail.size.height, 1)
                thumbnail.size = NSSize(width: thumbnail.size.width * scale, height: thumbnail.size.height * scale)
                item.image = thumbnail
            }
            menu.addItem(item)
        }
        if !entries.isEmpty { menu.addItem(.separator()) }
        let file = NSMenuItem(title: L("Choose File…"), action: #selector(overlayFromFile), keyEquivalent: "")
        file.target = self
        menu.addItem(file)
        let paste = NSMenuItem(title: L("Paste from Clipboard"), action: #selector(overlayFromClipboard), keyEquivalent: "")
        paste.target = self
        // Whether there is an image, without decoding it.
        paste.isEnabled = NSImage.canInit(with: .general)
        menu.autoenablesItems = false
        menu.addItem(paste)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    func setOverlay(_ image: CGImage?) {
        canvas.overlay = image
        canvas.overlayOffset = .zero
        refreshCompare()
        if image != nil { canvas.mode = .compare; modeSwitcher.mode = .compare; updateHint() }
        window?.makeFirstResponder(canvas)
    }

    @objc private func overlayFromHistory(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, store.entry(id)?.isRecording != true else { return }
        let url = store.imageURL(id)
        let pixels = store.entry(id).map { Double($0.pixelWidth) * Double($0.pixelHeight) } ?? 0
        // Decoding a large capture takes seconds; it happens in the background.
        CaptureWork.run(pixels: pixels, title: L("Preparing screenshot…"), { QuickDrag.decodedImage(at: url)?.image }) { [weak self] image in
            if let image { self?.setOverlay(image) }
        }
    }

    @objc private func overlayFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let image = PastedImage.image(at: url) else { return }
            self?.setOverlay(image.cgImageValue)
        }
    }

    @objc private func overlayFromClipboard() {
        // Size-checked before decoding, like every image from outside ENShot.
        guard let image = PastedImage.image(from: .general) else { return }
        setOverlay(image.cgImageValue)
    }

    @objc private func overlayOpacityChanged(_ sender: NSSlider) { canvas.overlayOpacity = CGFloat(sender.doubleValue) }
    @objc private func overlayDifferenceChanged(_ sender: NSButton) { canvas.overlayDifference = sender.state == .on }
    @objc private func overlayMatchChanged(_ sender: NSButton) { canvas.overlayMatchesWidth = sender.state == .on }
    @objc private func removeOverlay() { setOverlay(nil) }

    func windowWillClose(_ notification: Notification) { Self.windows.removeValue(forKey: id) }

    #if DEBUG
    func setMagnificationForTesting(_ value: CGFloat) { setMagnification(value) }
    var magnificationForTesting: CGFloat { scroll.magnification }
    var formatRowValuesForTesting: [String] { formatRows.map(\.value) }
    #endif
}
