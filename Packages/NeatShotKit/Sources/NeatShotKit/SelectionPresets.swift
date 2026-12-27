import Cocoa

/// The capture overlay's selection shapes (All-In-One): free, an aspect ratio, or an exact size in points. A ratio
/// shapes the drag; an exact size also snaps the drag to itself and is placed by a click.
enum SelectionPreset: Equatable {
    case free
    case ratio(CropRatio)
    case size(width: Int, height: Int)

    static let ratios: [CropRatio] = [.square, .standard, .wide, .story, .classic]
    static let sizes: [SelectionPreset] = [.size(width: 1280, height: 720), .size(width: 1920, height: 1080),
                                           .size(width: 1200, height: 630), .size(width: 1080, height: 1080)]
    /// What the size fields take, in points.
    static let sizeRange = 10...16384
    /// Custom sizes kept, most recent first.
    static let customLimit = 6
    /// A drag this close to an exact size, in points, takes it.
    static let snapDistance: CGFloat = 12

    /// As stored: "free", "ratio.wide", "size.1280x720".
    var key: String {
        switch self {
        case .free: return "free"
        case .ratio(let ratio): return "ratio.\(ratio)"
        case .size(let width, let height): return "size.\(width)x\(height)"
        }
    }

    init?(key: String) {
        if key == "free" { self = .free; return }
        if key.hasPrefix("ratio.") {
            guard let ratio = Self.ratios.first(where: { "ratio.\($0)" == key }) else { return nil }
            self = .ratio(ratio)
            return
        }
        let parts = key.hasPrefix("size.") ? key.dropFirst(5).split(separator: "x") : []
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]),
              Self.sizeRange.contains(width), Self.sizeRange.contains(height) else { return nil }
        self = .size(width: width, height: height)
    }

    var title: String {
        switch self {
        case .free: return CropRatio.free.title
        case .ratio(let ratio): return ratio.title
        case .size(let width, let height): return Format.pixels(width, height)
        }
    }

    /// What a size is for, after it in the list.
    var purpose: String? { self == .size(width: 1200, height: 630) ? L("Link preview") : nil }

    var isFree: Bool { self == .free }

    /// Width over height; nil when free.
    var aspect: CGFloat? {
        switch self {
        case .free: return nil
        case .ratio(let ratio): return ratio.value(for: .zero)
        case .size(let width, let height): return CGFloat(width) / CGFloat(height)
        }
    }

    /// The exact size in points.
    var pointSize: NSSize? {
        if case .size(let width, let height) = self { return NSSize(width: width, height: height) }
        return nil
    }

    /// What a drag from `origin` to `point` selects inside `bounds`. Free, it's the rectangle between them; otherwise it
    /// keeps this shape from `origin`, as large as the drag along its longer side and no larger than `bounds` allows, and
    /// within `snapDistance` of an exact size it takes that size.
    func dragRect(from origin: NSPoint, to point: NSPoint, in bounds: NSRect) -> NSRect {
        let dx = point.x - origin.x, dy = point.y - origin.y
        guard let aspect else {
            return NSRect(x: min(origin.x, point.x), y: min(origin.y, point.y), width: abs(dx), height: abs(dy)).intersection(bounds)
        }
        let roomX = dx < 0 ? origin.x - bounds.minX : bounds.maxX - origin.x
        let roomY = dy < 0 ? origin.y - bounds.minY : bounds.maxY - origin.y
        var width = max(abs(dx), abs(dy) * aspect)
        if let size = pointSize, abs(width - size.width) <= Self.snapDistance { width = size.width }
        width = max(0, min(width, roomX, roomY * aspect))
        let height = width / aspect
        return NSRect(x: dx < 0 ? origin.x - width : origin.x, y: dy < 0 ? origin.y - height : origin.y, width: width, height: height)
    }

    /// An exact size centered on `point` and moved inside `bounds`; nil for a ratio or a free selection.
    func placedRect(at point: NSPoint, in bounds: NSRect) -> NSRect? {
        pointSize.map { Self.centered($0, at: point, in: bounds) }
    }

    /// `rect` given this shape, about its center: an exact size as it is, a ratio with the same area.
    func applied(to rect: NSRect, in bounds: NSRect) -> NSRect {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        if let size = pointSize { return Self.centered(size, at: center, in: bounds) }
        guard let aspect else { return rect }
        let area = max(1, rect.width * rect.height)
        return Self.centered(NSSize(width: (area * aspect).squareRoot(), height: (area / aspect).squareRoot()), at: center, in: bounds)
    }

    /// `size` around `center`, shrunk with its shape to fit `bounds` when it's larger, and moved inside them.
    private static func centered(_ size: NSSize, at center: NSPoint, in bounds: NSRect) -> NSRect {
        var width = max(1, size.width), height = max(1, size.height)
        if width > bounds.width { height = height * bounds.width / width; width = bounds.width }
        if height > bounds.height { width = width * bounds.height / height; height = bounds.height }
        let x = min(max(center.x - width / 2, bounds.minX), bounds.maxX - width)
        let y = min(max(center.y - height / 2, bounds.minY), bounds.maxY - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }
}

extension AppSettings {
    /// The overlay's selection shape, kept from one capture to the next. Free by default.
    var selectionPreset: SelectionPreset {
        get { defaults.string(forKey: "ENShot.SelectionPreset").flatMap(SelectionPreset.init(key:)) ?? .free }
        set { defaults.set(newValue.key, forKey: "ENShot.SelectionPreset"); NotificationCenter.default.post(name: .settingsChanged, object: self) }
    }

    /// Sizes typed into the overlay's size list, most recent first; never one of the built-in sizes.
    var customSelectionSizes: [SelectionPreset] {
        get {
            let sizes = (defaults.stringArray(forKey: "ENShot.CustomSelectionSizes") ?? []).compactMap(SelectionPreset.init(key:))
            return Array(sizes.filter { $0.pointSize != nil && !SelectionPreset.sizes.contains($0) }.prefix(SelectionPreset.customLimit))
        }
        set { defaults.set(newValue.prefix(SelectionPreset.customLimit).map(\.key), forKey: "ENShot.CustomSelectionSizes") }
    }

    /// Puts a typed size first among the custom sizes, unless it's a built-in one.
    func rememberSelectionSize(_ preset: SelectionPreset) {
        guard preset.pointSize != nil, !SelectionPreset.sizes.contains(preset) else { return }
        customSelectionSizes = [preset] + customSelectionSizes.filter { $0 != preset }
    }
}

/// A list row with secondary text at its trailing edge; its title starts after an icon's room (`leadingAligned`).
final class OverlayMenuRow: OverlayHUDButton {
    var note: String? { didSet { needsDisplay = true } }
    /// Room kept at the trailing edge, for a button over the row.
    var trailingInset: CGFloat = 10

    static let noteAttributes: [NSAttributedString.Key: Any] = [.font: Theme.font(11), .foregroundColor: RecordingBarStyle.secondary]

    /// How wide a row must be for `title` and `note` to keep a gap between them, with `trailing` room at its end.
    static func width(title: String, note: String?, trailing: CGFloat) -> CGFloat {
        // The title is measured semibold, as when the row is chosen.
        let titleWidth = (title as NSString).size(withAttributes: [.font: Theme.font(12, .semibold)]).width
        let noteWidth = note.map { ($0 as NSString).size(withAttributes: noteAttributes).width } ?? 0
        return ceil(10 + 16 + 6 + titleWidth + 12 + noteWidth + trailing)
    }

    #if DEBUG
    var noteFitsForTesting: Bool { bounds.width >= Self.width(title: text, note: note, trailing: trailingInset) }
    #endif

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let note else { return }
        let size = (note as NSString).size(withAttributes: Self.noteAttributes)
        (note as NSString).draw(at: NSPoint(x: bounds.maxX - trailingInset - size.width, y: (bounds.height - size.height) / 2), withAttributes: Self.noteAttributes)
    }
}

/// The overlay's size list, under the mode bar's Size button or the selection's size badge: Freeform, the ratios, the
/// exact sizes with their pixels on a Retina display, the custom sizes, and fields for a new size.
final class OverlaySizeMenu: OverlayHUDBar, NSTextFieldDelegate {
    var onSelect: ((SelectionPreset) -> Void)?
    var onRemove: ((SelectionPreset) -> Void)?
    var onCancel: (() -> Void)?
    let widthField = NSTextField()
    let heightField = NSTextField()

    /// Wider when a language's titles and notes need it.
    static let minimumWidth: CGFloat = 252
    private static let removeRoom: CGFloat = 34

    /// `suggested`: the size the fields start with, in points.
    init(current: SelectionPreset, custom: [SelectionPreset], pixelScale: CGFloat, suggested: NSSize?) {
        let rows = [SelectionPreset.free] + SelectionPreset.sizes + custom
        let width = max(Self.minimumWidth, 8 + (rows.map {
            OverlayMenuRow.width(title: $0.title, note: Self.note(for: $0, pixelScale: pixelScale), trailing: custom.contains($0) ? Self.removeRoom : 10)
        }.max() ?? 0))
        super.init(frame: .zero)
        adoptRecordingBarLook(radius: 14, fill: RecSurfaceStyle.popoverFill)
        setOverlayIdentifier("overlay.sizeMenu")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Selection Size"))

        // Laid out from the top down, then flipped into AppKit's bottom-up frames.
        var items: [(view: NSView, x: CGFloat, top: CGFloat)] = []
        var top: CGFloat = 4
        let inner = width - 8
        func row(_ preset: SelectionPreset, removable: Bool = false) {
            let button = OverlayMenuRow(kind: .iconText, symbol: preset == current ? "checkmark" : nil, text: preset.title,
                                        label: [preset.title, Self.note(for: preset, pixelScale: pixelScale)].compactMap { $0 }.joined(separator: ", "),
                                        identifier: "overlay.size." + preset.key, target: self, action: #selector(choose(_:)))
            // Rows without the checkmark keep its room, so the titles line up.
            if preset != current { button.glyph = { _, _ in } }
            button.leadingAligned = true
            button.note = Self.note(for: preset, pixelScale: pixelScale)
            button.isOn = preset == current
            button.animatesStates = true
            button.fillRadius = 10
            button.frame.size = NSSize(width: inner, height: 30)
            presets[button] = preset
            items.append((button, 4, top))
            if removable {
                button.trailingInset = Self.removeRoom
                let remove = OverlayHUDButton(kind: .icon, symbol: "xmark", label: L("Remove %@", preset.title),
                                              identifier: "overlay.size.remove." + preset.key, target: self, action: #selector(remove(_:)))
                remove.animatesStates = true
                remove.fillRadius = 7
                remove.frame.size = NSSize(width: 24, height: 24)
                presets[remove] = preset
                items.append((remove, width - 8 - 3 - 24, top + 3))
            }
            top += 32
        }
        func heading(_ text: String) {
            let label = NSTextField(labelWithString: text)
            label.font = Theme.font(11, .semibold)
            label.textColor = RecordingBarStyle.muted
            label.frame.size = NSSize(width: inner - 20, height: 16)
            items.append((label, 14, top + 4))
            top += 22
        }

        row(.free)
        heading(L("Aspect Ratio"))
        let chipWidth = floor((inner - CGFloat(Self.ratios.count - 1) * 4) / CGFloat(Self.ratios.count))
        for (index, ratio) in Self.ratios.enumerated() {
            let preset = SelectionPreset.ratio(ratio)
            let chip = OverlayHUDButton(kind: .iconText, text: ratio.title, label: L("Aspect Ratio %@", ratio.title),
                                        identifier: "overlay.size." + preset.key, target: self, action: #selector(choose(_:)))
            chip.isOn = preset == current
            chip.animatesStates = true
            chip.fillRadius = 8
            chip.frame.size = NSSize(width: chipWidth, height: 28)
            presets[chip] = preset
            items.append((chip, 4 + CGFloat(index) * (chipWidth + 4), top))
        }
        top += 32
        heading(L("Size"))
        for preset in SelectionPreset.sizes { row(preset) }
        for preset in custom { row(preset, removable: true) }

        // A new size: width × height in points, applied with Return or the button.
        top += 4
        let divider = NSBox()
        divider.boxType = .custom
        divider.borderWidth = 0
        divider.fillColor = RecordingBarStyle.border
        divider.frame.size = NSSize(width: inner - 12, height: 1)
        items.append((divider, 10, top))
        top += 8
        let suggested = suggested ?? NSSize(width: 1280, height: 720)
        for (field, value, label, id) in [(widthField, suggested.width, L("Width"), "width"), (heightField, suggested.height, L("Height"), "height")] {
            field.stringValue = String(Int(value.rounded()))
            field.placeholderString = label
            field.font = Theme.mono(12, .medium)
            field.alignment = .center
            field.isBordered = false
            field.isBezeled = false
            field.drawsBackground = true
            field.backgroundColor = RecordingBarStyle.well
            field.textColor = RecordingBarStyle.text
            field.wantsLayer = true
            field.layer?.cornerRadius = 6
            field.layer?.masksToBounds = true
            field.delegate = self
            field.setAccessibilityLabel(L("%@ in points", label))
            field.setOverlayIdentifier("overlay.size." + id)
            field.frame.size = NSSize(width: 64, height: 22)
        }
        widthField.nextKeyView = heightField
        heightField.nextKeyView = widthField
        let times = NSTextField(labelWithString: "×"), unit = NSTextField(labelWithString: L("pt"))
        for label in [times, unit] {
            label.font = Theme.font(12)
            label.textColor = RecordingBarStyle.secondary
            label.sizeToFit()
        }
        let apply = OverlayHUDButton(kind: .iconText, text: L("Apply"), label: L("Apply Size"), identifier: "overlay.size.apply",
                                     target: self, action: #selector(applyFields))
        apply.animatesStates = true
        apply.fillRadius = 8
        apply.frame.size = NSSize(width: max(56, apply.intrinsicContentSize.width), height: 26)
        var x: CGFloat = 10
        for view in [widthField, times, heightField, unit] as [NSView] {
            items.append((view, x, top + (26 - view.frame.height) / 2))
            x += view.frame.width + 6
        }
        items.append((apply, width - 8 - apply.frame.width, top))
        top += 26 + 6

        let height = top
        setFrameSize(NSSize(width: width, height: height))
        for (view, x, itemTop) in items {
            view.frame.origin = NSPoint(x: x, y: height - itemTop - view.frame.height)
            addSubview(view)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static let ratios = SelectionPreset.ratios

    private var presets: [NSView: SelectionPreset] = [:]

    /// A size's pixels on a Retina display, after what it's for.
    private static func note(for preset: SelectionPreset, pixelScale: CGFloat) -> String? {
        guard let size = preset.pointSize else { return nil }
        let pixels = pixelScale > 1 ? Format.pixels(Int((size.width * pixelScale).rounded()), Int((size.height * pixelScale).rounded())) + " px" : nil
        let parts = [preset.purpose, pixels].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The size the fields hold, when both are whole points in range.
    var typedPreset: SelectionPreset? {
        guard let width = Int(widthField.stringValue), let height = Int(heightField.stringValue),
              SelectionPreset.sizeRange.contains(width), SelectionPreset.sizeRange.contains(height) else { return nil }
        return .size(width: width, height: height)
    }

    @objc private func choose(_ sender: NSView) { if let preset = presets[sender] { onSelect?(preset) } }
    @objc private func remove(_ sender: NSView) { if let preset = presets[sender] { onRemove?(preset) } }

    @objc func applyFields() {
        guard let preset = typedPreset else {
            NSSound.beep()
            let bad = Int(widthField.stringValue).map { SelectionPreset.sizeRange.contains($0) } == true ? heightField : widthField
            window?.makeFirstResponder(bad)
            return
        }
        onSelect?(preset)
    }

    // MARK: NSTextFieldDelegate

    /// Digits only.
    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        let digits = String(field.stringValue.filter(\.isASCIIDigit).prefix(5))
        if digits != field.stringValue { field.stringValue = digits }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): applyFields(); return true
        case #selector(NSResponder.cancelOperation(_:)): onCancel?(); return true
        default: return false
        }
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
