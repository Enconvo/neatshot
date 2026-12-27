import Cocoa
import Carbon
import AVFoundation

/// Grouped rows in the style of the design: an uppercase label above a rounded card, rows split by lines.
enum SettingsUI {
    static func group(_ title: String, accessory: NSView? = nil, rows: [NSView], footer: String? = nil) -> NSStackView {
        let heading = GroupHeading(title)
        var headerViews: [NSView] = [heading]
        if let accessory { headerViews += [Spacer(), accessory] }
        // Centered: buttons drawn in code report a baseline that sits a few points off their text.
        let header = NSStackView.horizontal(headerViews, spacing: 8, alignment: .centerY)
        header.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        header.identifier = SettingsGrid.headerIdentifier
        let card = CardView(fill: Theme.surface, border: Theme.surfaceLine, radius: Theme.radiusLarge)
        let column = NSStackView.vertical([], spacing: 0)
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let line = CardView(fill: Theme.surfaceLine, border: nil, radius: 0)
                line.size(height: 1)
                column.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            }
            column.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        card.addSubview(column)
        column.pinEdges(to: card)
        var views: [NSView] = [header, card]
        if let footer {
            let note = NSStackView.vertical([makeLabel(footer, size: 12, color: Theme.mutedText, lines: 3)], spacing: 0)
            note.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
            views.append(note)
        }
        let stack = NSStackView.vertical(views, spacing: 8)
        for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    /// Title (and optional explanation) on the left, a control on the right.
    static func row(_ title: String, detail: String? = nil, detailColor: NSColor = Theme.mutedText, control: NSView?, identifier: String? = nil) -> NSView {
        let titleLabel = makeLabel(title, size: 13.5, weight: .medium, lines: 2)
        var text: [NSView] = [titleLabel]
        if let detail { text.append(makeLabel(detail, size: 12, color: detailColor, lines: 0)) }
        let textStack = NSStackView.vertical(text, spacing: 2)
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var views: [NSView] = [textStack, Spacer()]
        if let control { views.append(control) }
        let stack = NSStackView.horizontal(views, spacing: 14)
        return padded(stack, identifier: identifier, minHeight: 52)
    }

    /// Dims a row's title while its control is disabled, like System Settings.
    static func setTitleDimmed(_ dimmed: Bool, in row: NSView) {
        (row.allSubviews.first { $0 is NSTextField } as? NSTextField)?.textColor = dimmed ? Theme.secondaryText : Theme.text
    }

    static func padded(_ content: NSView, identifier: String? = nil, vertical: CGFloat = 10, minHeight: CGFloat = 44) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(content)
        content.pinEdges(to: container, insets: NSEdgeInsets(top: vertical, left: 16, bottom: vertical, right: 16))
        container.heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight).isActive = true
        if let identifier { container.identifier = NSUserInterfaceItemIdentifier(identifier) }
        return container
    }

    /// An on/off choice as a row with a switch on the right, like the design. The switch keeps the identifier
    /// (and VoiceOver's on/off value) the checkbox it replaced had.
    static func checkbox(_ title: String, identifier: String, isOn: Bool, _ handler: @escaping (Bool) -> Void) -> NSView {
        row(title, control: toggle(identifier: identifier, label: title, isOn: isOn, handler))
    }

    static func toggle(identifier: String, label: String, isOn: Bool, _ handler: @escaping (Bool) -> Void) -> NSSwitch {
        let control = NSSwitch()
        control.state = isOn ? .on : .off
        control.controlSize = .regular
        control.identifier = NSUserInterfaceItemIdentifier(identifier)
        control.setAccessibilityLabel(label)
        ClosureTarget.shared.register(control) { [weak control] in control.map { handler($0.state == .on) } }
        return control
    }

    static func segmented(_ titles: [String], selected: Int, identifier: String, label: String, _ handler: @escaping (Int) -> Void) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: titles, trackingMode: .selectOne, target: nil, action: nil)
        control.selectedSegment = selected
        control.controlSize = .small
        control.identifier = NSUserInterfaceItemIdentifier(identifier)
        control.setAccessibilityLabel(label)
        ClosureTarget.shared.register(control) { [weak control] in control.map { handler($0.selectedSegment) } }
        return control
    }

    static func popup(_ titles: [String], selected: Int, identifier: String, label: String, _ handler: @escaping (Int) -> Void) -> NSPopUpButton {
        let control = NSPopUpButton()
        control.addItems(withTitles: titles)
        control.selectItem(at: selected)
        control.controlSize = .small
        control.identifier = NSUserInterfaceItemIdentifier(identifier)
        control.setAccessibilityLabel(label)
        ClosureTarget.shared.register(control) { [weak control] in control.map { handler($0.indexOfSelectedItem) } }
        return control
    }

    static func button(_ title: String, style: ENButton.Style = .secondary, identifier: String, _ handler: @escaping () -> Void) -> ENButton {
        let button = ENButton(title, style: style, size: .small)
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        ClosureTarget.shared.register(button, handler)
        return button
    }
}

/// A page's setting groups in columns, like the design's grid (`repeat(auto-fit, minmax(380px, 1fr))`, 24 pt
/// gaps): as many columns of at least `minColumnWidth` as the width and the number of groups allow, so one
/// column in a narrow window. Columns stop at `maxColumnWidth`, so a label and its control don't drift apart.
/// Each group goes to the column that is shortest so far, like the design's tall Shortcuts group facing two
/// shorter ones. Groups keep their order for VoiceOver; `onArrange` lets the owner follow the new Tab order.
final class SettingsGrid: NSView {
    static let minColumnWidth: CGFloat = 380
    static let spacing: CGFloat = 24
    /// Marks a group's title row, which side-by-side columns give one height so their cards line up.
    static let headerIdentifier = NSUserInterfaceItemIdentifier("settings.group.header")
    let groups: [NSView]
    let maxColumnWidth: CGFloat
    var onArrange: (() -> Void)?
    /// The groups of each column, top to bottom.
    private(set) var columns: [[NSView]] = []
    private var guides: [NSLayoutGuide] = []
    private var arrangement: [NSLayoutConstraint] = []

    init(groups: [NSView], maxColumnWidth: CGFloat) {
        self.groups = groups
        self.maxColumnWidth = maxColumnWidth
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        for group in groups {
            group.translatesAutoresizingMaskIntoConstraints = false
            addSubview(group)
        }
        // As tall as the tallest column.
        let hug = heightAnchor.constraint(equalToConstant: 0)
        hug.priority = .defaultLow
        hug.isActive = true
        arrange(columnCount: 1)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func columnCount(forWidth width: CGFloat, groups: Int) -> Int {
        max(1, min(groups, Int((width + spacing) / (minColumnWidth + spacing))))
    }

    override func layout() {
        let count = Self.columnCount(forWidth: bounds.width, groups: groups.count)
        if count != columns.count { arrange(columnCount: count) }
        super.layout()
    }

    private func arrange(columnCount count: Int) {
        NSLayoutConstraint.deactivate(arrangement)
        guides.forEach(removeLayoutGuide)
        let gaps = Self.spacing * CGFloat(count - 1)
        let width = min(maxColumnWidth, (bounds.width - gaps) / CGFloat(count))
        var heights = [CGFloat](repeating: 0, count: count)
        var columns = [[NSView]](repeating: [], count: count)
        for group in groups {
            let shortest = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            columns[shortest].append(group)
            if count > 1 { heights[shortest] += height(of: group, width: width) + Self.spacing }
        }
        var constraints: [NSLayoutConstraint] = []
        guides = columns.indices.map { _ in NSLayoutGuide() }
        for (index, guide) in guides.enumerated() {
            addLayoutGuide(guide)
            constraints.append(guide.leadingAnchor.constraint(equalTo: index == 0 ? leadingAnchor : guides[index - 1].trailingAnchor,
                                                              constant: index == 0 ? 0 : Self.spacing))
            if index > 0 { constraints.append(guide.widthAnchor.constraint(equalTo: guides[0].widthAnchor)) }
            var above: NSView?
            for group in columns[index] {
                constraints += [group.leadingAnchor.constraint(equalTo: guide.leadingAnchor), group.widthAnchor.constraint(equalTo: guide.widthAnchor),
                                group.topAnchor.constraint(equalTo: above?.bottomAnchor ?? topAnchor, constant: above == nil ? 0 : Self.spacing)]
                above = group
            }
            if let above { constraints.append(above.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)) }
        }
        // Side by side, a title row with a button (Restore Defaults) is taller than one without: every title row
        // gets the tallest one's height, so the cards line up across the columns.
        if count > 1 {
            let headers = groups.compactMap { ($0 as? NSStackView)?.arrangedSubviews.first { $0.identifier == Self.headerIdentifier } }
            let tallest = headers.map(\.fittingSize.height).max() ?? 0
            constraints += headers.map { $0.heightAnchor.constraint(greaterThanOrEqualToConstant: tallest) }
        }
        // Columns share the width. Below the page's own fill (window size − 10): once columns reach their cap, an
        // equal priority would let Auto Layout shrink the whole grid to one capped column instead of widening it.
        let fill = guides[0].widthAnchor.constraint(equalTo: widthAnchor, multiplier: 1 / CGFloat(count), constant: -gaps / CGFloat(count))
        fill.priority = NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.windowSizeStayPut.rawValue - 20)
        constraints += [fill, guides[0].widthAnchor.constraint(lessThanOrEqualToConstant: maxColumnWidth),
                        guides[count - 1].trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor)]
        NSLayoutConstraint.activate(constraints)
        arrangement = constraints
        self.columns = columns
        // VoiceOver reads the groups in the order Tab visits them: down one column, then the next.
        let order = columns.flatMap { $0 }
        if subviews != order { subviews = order }
        onArrange?()
    }

    /// A group's height at a column width, for balancing the columns.
    private func height(of group: NSView, width: CGFloat) -> CGFloat {
        let constraint = group.widthAnchor.constraint(equalToConstant: max(1, width))
        constraint.isActive = true
        defer { constraint.isActive = false }
        return group.fittingSize.height
    }
}

/// A section in the Settings sidebar, like the design: a colored tile with a white glyph, the title, and a warning
/// dot while the section needs attention (a privacy switch is off).
final class SettingsSectionRow: MainUI.PressableView {
    var onClick: (() -> Void)?
    var isSelected = false { didSet { refresh() } }
    var needsAttention = false {
        didSet {
            dot.isHidden = !needsAttention
            setAccessibilityLabel(needsAttention ? title + ", " + L("Needs attention") : title)
        }
    }
    private let label: NSTextField
    private let dot = MainUI.Dot(diameter: 8)
    private var hovering = false
    private let title: String

    init(symbol: String, title: String, tint: NSColor) {
        self.title = title
        label = makeLabel(title, size: 13.5)
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 36).isActive = true
        let tile = IconTile(symbol: symbol, side: 24, radius: 6, symbolSize: 12, fill: tint, tint: .white)
        dot.color = Theme.attentionMark
        dot.isHidden = true
        let stack = NSStackView.horizontal([tile, label, Spacer(), dot], spacing: 10)
        addSubview(stack)
        stack.pinEdges(to: self, insets: NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 10))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        focusRadius = 8
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func press() { onClick?() }

    /// Up and Down Arrow move to the section above or below (-1 or 1), like a list.
    var onMove: ((Int) -> Void)?
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 126: onMove?(-1)
        case 125: onMove?(1)
        default: super.keyDown(with: event)
        }
    }

    private func refresh() {
        label.font = Theme.font(13.5, isSelected ? .semibold : .regular)
        label.textColor = isSelected ? Theme.brandText : Theme.text
        setAccessibilityValue(isSelected ? L("Selected") : nil)
        needsDisplay = true
    }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 8
        layer?.backgroundColor = isSelected ? Theme.brandTint.cgColor : (hovering ? Theme.keyFill.cgColor : nil)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

/// A group's label, drawn in capitals like the design. VoiceOver reads the title as written: all capitals can be
/// spelled out letter by letter.
private final class GroupHeading: NSTextField {
    private let title: String
    init(_ title: String) {
        self.title = title
        super.init(frame: .zero)
        isBordered = false; isEditable = false; isSelectable = false; drawsBackground = false
        translatesAutoresizingMaskIntoConstraints = false
        lineBreakMode = .byTruncatingTail
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        attributedStringValue = NSAttributedString(string: title.localizedUppercase, attributes: [
            .font: Theme.font(12, .semibold), .foregroundColor: Theme.mutedText, .kern: 0.7])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func accessibilityValue() -> String? { title }
}

/// Click, then press keys to change a global shortcut. Escape cancels and
/// Delete removes it. Global shortcuts are paused while recording so the keys
/// reach the recorder instead of starting a capture.
final class ShortcutRecorderButton: NSButton {
    let appAction: AppAction
    let hotKeys: HotKeyManager
    var onChange: (() -> Void)?
    private(set) var isRecording = false
    private var hint: String?
    private var windowObservers: [NSObjectProtocol] = []

    init(action: AppAction, hotKeys: HotKeyManager) {
        self.appAction = action
        self.hotKeys = hotKeys
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryPushIn)
        focusRingType = .default
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("settings.shortcut." + action.rawValue)
        target = self
        self.action = #selector(toggleRecording)
        refreshAccessibility()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        if isRecording { hotKeys.resume() }
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var combo: KeyCombo? { hotKeys.shortcut(for: appAction) }
    var isConflicting: Bool { combo != nil && hotKeys.unavailable.contains(appAction) }

    private var displayText: String {
        if isRecording { return hint ?? L("Press shortcut…") }
        return combo?.displayString ?? L("Not Set")
    }
    private var textFont: NSFont { Theme.font(isRecording || combo == nil ? 12.5 : 13, combo == nil && !isRecording ? .regular : .semibold) }
    /// The keys of a shortcut sit a little apart, like on a key cap.
    private var textAttributes: [NSAttributedString.Key: Any] { [.font: textFont, .kern: isRecording || combo == nil ? 0 : 0.5] }

    override var intrinsicContentSize: NSSize {
        let width = (displayText as NSString).size(withAttributes: textAttributes).width
        return NSSize(width: max(86, ceil(width) + 24), height: 28)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: isRecording ? 1 : 0.5, dy: isRecording ? 1 : 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        let fill: NSColor, border: NSColor?, text: NSColor
        if isRecording {
            fill = Theme.card; border = Theme.brandMark; text = Theme.brandText
            path.lineWidth = 2
        } else if combo == nil {
            fill = Theme.card; border = Theme.strongLine; text = Theme.secondaryText
            path.setLineDash([3, 2], count: 2, phase: 0)
        } else if isConflicting {
            // The design's warning key: amber outline and text on a pale amber cap.
            fill = Theme.attentionTint; border = Theme.attentionMark; text = Theme.warningText
        } else {
            // A key cap: filled, no outline (Increase Contrast adds one).
            fill = Theme.keyFill; border = Theme.increasesContrast(effectiveAppearance) ? Theme.strongLine : nil; text = Theme.text
        }
        fill.setFill(); path.fill()
        if let border { border.setStroke(); path.stroke() }
        var attributes = textAttributes
        attributes[.foregroundColor] = text
        let size = (displayText as NSString).size(withAttributes: attributes)
        (displayText as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }

    @objc private func toggleRecording() {
        if isRecording { stopRecording() } else { startRecording() }
    }

    /// Global shortcuts stay paused only while this recorder can actually receive keys: it must be
    /// the first responder of a window, and it stops when it loses focus, the window resigns key or
    /// closes, or the recorder leaves the window. Otherwise shortcuts could stay off until relaunch.
    func startRecording() {
        guard !isRecording, let window, window.makeFirstResponder(self) else { return }
        isRecording = true
        hint = nil
        hotKeys.suspend()
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            windowObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in self?.stopRecording() })
        }
        windowObservers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.stopRecording()
        })
        refresh()
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        hint = nil
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        hotKeys.resume()
        refresh()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { stopRecording() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func refresh() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
        refreshAccessibility()
    }

    private func refreshAccessibility() {
        setAccessibilityLabel(L("%@ shortcut", appAction.title))
        setAccessibilityValue(isRecording ? L("Recording") : (combo?.displayString ?? L("Not Set")))
        toolTip = L("Click and press new keys. Delete removes the shortcut, Escape cancels.")
    }

    override func keyDown(with event: NSEvent) {
        if isRecording { handle(event) } else { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, window?.firstResponder === self, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        handle(event)
        return true
    }

    override func resignFirstResponder() -> Bool {
        stopRecording()
        return super.resignFirstResponder()
    }

    /// Applies a key press. Returns true when the shortcut changed.
    @discardableResult
    func handle(_ event: NSEvent) -> Bool {
        let code = Int(event.keyCode)
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if code == kVK_Escape, modifiers.isEmpty { stopRecording(); return false }
        if code == kVK_Delete || code == kVK_ForwardDelete, modifiers.isEmpty {
            hotKeys.setShortcut(nil, for: appAction)
            stopRecording()
            onChange?()
            return true
        }
        guard let combo = KeyCombo(event: event) else {
            hint = L("Add ⌘, ⌥ or ⌃")
            refresh()
            return false
        }
        let previousOwner = hotKeys.action(using: combo, except: appAction)
        hotKeys.setShortcut(combo, for: appAction)
        stopRecording()
        if let previousOwner {
            Toast.show(L("Moved from %@", previousOwner.title), detail: combo.displayString, symbol: "keyboard")
        }
        onChange?()
        return true
    }
}

/// Microphones and cameras a recording can use, by `AVCaptureDevice.uniqueID` (what `RecordingOptions` stores).
enum RecordingDevices {
    struct Device: Equatable {
        let id: String
        let name: String
    }

    /// Replaces the system's devices in tests, so snapshots don't depend on the Mac.
    static var overrideForTesting: (microphones: [Device], cameras: [Device])?

    struct Snapshot {
        let microphones: [Device]
        let cameras: [Device]
    }
    private static var settingsSnapshot: Snapshot?
    private static var pendingSettingsLoads: [(Snapshot) -> Void] = []
    #if DEBUG
    static var settingsDiscoveryForTesting: (() -> Snapshot)? { didSet { settingsSnapshot = nil } }
    #endif
    /// Main-thread snapshot for the menus; hardware discovery can block on external devices.
    static var cachedForSettings: Snapshot? {
        if let overrideForTesting { return Snapshot(microphones: overrideForTesting.microphones, cameras: overrideForTesting.cameras) }
        return settingsSnapshot
    }

    static func loadForSettings(_ completion: @escaping (Snapshot) -> Void) {
        if let overrideForTesting {
            completion(Snapshot(microphones: overrideForTesting.microphones, cameras: overrideForTesting.cameras))
            return
        }
        pendingSettingsLoads.append(completion)
        guard pendingSettingsLoads.count == 1 else { return }
        #if DEBUG
        let discover = settingsDiscoveryForTesting
        #else
        let discover: (() -> Snapshot)? = nil
        #endif
        DispatchQueue.global(qos: .userInitiated).async {
            let snapshot = discover?() ?? Snapshot(
                microphones: devices(AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)),
                cameras: devices(AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external], mediaType: .video, position: .unspecified)))
            DispatchQueue.main.async {
                settingsSnapshot = snapshot
                let completions = pendingSettingsLoads
                pendingSettingsLoads = []
                completions.forEach { $0(snapshot) }
            }
        }
    }

    static func microphones() -> [Device] {
        if let overrideForTesting { return overrideForTesting.microphones }
        return devices(AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified))
    }

    static func cameras() -> [Device] {
        if let overrideForTesting { return overrideForTesting.cameras }
        return devices(AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
                                                        mediaType: .video, position: .unspecified))
    }

    private static func devices(_ session: AVCaptureDevice.DiscoverySession) -> [Device] {
        var seen = Set<String>()
        return session.devices.compactMap { device in
            guard seen.insert(device.uniqueID).inserted else { return nil }
            return Device(id: device.uniqueID, name: device.localizedName)
        }
    }

    /// Popup titles for a device list, the choice that means "none" or "default" first. A stored device that isn't
    /// connected now stays listed (and chosen) as unavailable, so opening Settings doesn't change the choice.
    static func menu(_ devices: [Device], first: String, selectedID: String?) -> (titles: [String], ids: [String?], selected: Int) {
        var titles = [first] + devices.map(\.name)
        var ids: [String?] = [nil] + devices.map(\.id)
        if let selectedID, !devices.contains(where: { $0.id == selectedID }) {
            titles.append(L("Unavailable device"))
            ids.append(selectedID)
        }
        // Two devices of the same model would otherwise be one menu item: NSPopUpButton merges equal titles.
        var counts: [String: Int] = [:]
        for index in titles.indices {
            counts[titles[index], default: 0] += 1
            if let count = counts[titles[index]], count > 1 { titles[index] += " (\(count))" }
        }
        return (titles, ids, ids.firstIndex(of: selectedID) ?? 0)
    }
}
