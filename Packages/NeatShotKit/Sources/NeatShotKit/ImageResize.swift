import Cocoa

/// Resize…: a capture's new size in pixels, from a percentage or a width and a height, its proportions kept or not.
struct ResizeChoice: Equatable {
    let original: CGSize
    /// A side can't be shorter than two points (`CaptureDocument.validate`).
    let minimumSide: CGFloat
    private(set) var size: CGSize
    /// Width and height change together.
    var keepsProportions = true {
        didSet { if keepsProportions && !oldValue { setWidth(Int(size.width)) } }
    }

    init(original: CGSize, pixelsPerPoint: CGFloat) {
        self.original = original
        minimumSide = max(2, ceil(2 * pixelsPerPoint))
        size = original
    }

    /// The share of the original both sides have, as a percentage; nil when they differ.
    var percent: Double? {
        let share = size.width / max(1, original.width)
        return abs(size.height - (original.height * share).rounded()) <= 1 ? Double(share) * 100 : nil
    }

    mutating func setPercent(_ percent: Double) {
        let share = CGFloat(percent) / 100
        size = CGSize(width: max(1, (original.width * share).rounded()), height: max(1, (original.height * share).rounded()))
    }

    mutating func setWidth(_ width: Int) {
        size.width = CGFloat(max(1, width))
        if keepsProportions { size.height = max(1, (size.width * original.height / max(1, original.width)).rounded()) }
    }

    mutating func setHeight(_ height: Int) {
        size.height = CGFloat(max(1, height))
        if keepsProportions { size.width = max(1, (size.height * original.width / max(1, original.height)).rounded()) }
    }

    /// A size that changes the capture and that a capture may have.
    var isValid: Bool {
        size != original && size.width >= minimumSide && size.height >= minimumSide && size.width <= 60_000 && size.height <= 60_000
            && Double(size.width) * Double(size.height) <= CaptureDocument.maxPixels
    }
}

/// The Resize… sheet's fields: a percentage, a width and a height in pixels, and Keep Proportions. Typing in one fills
/// in the others.
final class ResizeFields: NSObject, NSTextFieldDelegate {
    private(set) var choice: ResizeChoice
    let view: NSView
    let percentField = NSTextField(), widthField = NSTextField(), heightField = NSTextField()
    let keepBox = NSButton(checkboxWithTitle: L("Keep Proportions"), target: nil, action: nil)
    /// The choice changed: whether it can be taken may have.
    var onChange: (() -> Void)?

    init(original: CGSize, pixelsPerPoint: CGFloat) {
        choice = ResizeChoice(original: original, pixelsPerPoint: pixelsPerPoint)
        func label(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.font = Theme.font(12)
            return label
        }
        var rows: [[NSView]] = []
        for (field, title, unit, identifier) in [(percentField, L("Percentage"), "%", "editor.resize.percent"),
                                                 (widthField, L("Width"), "px", "editor.resize.width"),
                                                 (heightField, L("Height"), "px", "editor.resize.height")] {
            field.font = Theme.mono(12)
            field.alignment = .right
            field.setAccessibilityLabel(title)
            field.identifier = NSUserInterfaceItemIdentifier(identifier)
            field.widthAnchor.constraint(equalToConstant: 90).isActive = true
            rows.append([label(title), field, label(unit)])
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        keepBox.identifier = NSUserInterfaceItemIdentifier("editor.resize.keep")
        keepBox.state = .on
        let stack = NSStackView.vertical([grid, keepBox], spacing: 12)
        stack.setFrameSize(stack.fittingSize)
        view = stack
        super.init()
        for field in [percentField, widthField, heightField] { field.delegate = self }
        keepBox.target = self
        keepBox.action = #selector(keepChanged)
        fill(except: nil)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        switch field {
        case percentField:
            guard let percent = Double(text.replacingOccurrences(of: ",", with: ".")), percent > 0, percent.isFinite else { return }
            choice.setPercent(percent)
        case widthField:
            guard let width = Int(text), width > 0 else { return }
            choice.setWidth(width)
        case heightField:
            guard let height = Int(text), height > 0 else { return }
            choice.setHeight(height)
        default:
            return
        }
        fill(except: field)
        onChange?()
    }

    @objc private func keepChanged() {
        choice.keepsProportions = keepBox.state == .on
        fill(except: nil)
        onChange?()
    }

    /// Shows the choice in every field but the one being typed in.
    private func fill(except typing: NSTextField?) {
        if typing !== percentField { percentField.stringValue = choice.percent.map { String(format: "%g", ($0 * 10).rounded() / 10) } ?? "" }
        if typing !== widthField { widthField.stringValue = "\(Int(choice.size.width))" }
        if typing !== heightField { heightField.stringValue = "\(Int(choice.size.height))" }
    }
}
