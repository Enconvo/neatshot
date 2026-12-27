import Cocoa

/// Pages reload when shown and when their data changes.
protocol MainPageRefreshable: AnyObject {
    func reload()
    /// The main window controller is going away: stop listening and drop pending work that would reach it.
    func detach()
}

// MARK: - Shared building blocks

/// A `MainUI.Grid` cell whose height depends on its width, e.g. because its text wraps.
protocol GridSizing: NSView {
    func gridHeight(forWidth width: CGFloat) -> CGFloat
}

/// Views shared by the main window, Settings and onboarding.
enum MainUI {
    static let contentBackground = Theme.windowBackground
    static let inspectorBackground = NSColor.dynamic(light: NSColor(hex: 0xFBFBFB), dark: NSColor(hex: 0x272727))
    static let settingsBackground = Theme.windowBackground
    static let settingsSidebar = Theme.windowSidebar
    static let selectedRow = Theme.brandTint
    /// A sidebar row under the pointer.
    static let hoveredRow = NSColor.dynamic(light: NSColor(hex: 0xE8EBF0), dark: NSColor(hex: 0x252931))
    /// The margins of every main-window page, so titles don't jump when switching pages.
    static let pageInsets = NSEdgeInsets(top: 26, left: 36, bottom: 32, right: 36)
    static let primaryCardFill = NSColor.dynamic(light: NSColor(hex: 0xF4F7FF), dark: NSColor(hex: 0x172038))
    static let primaryCardBorder = NSColor.dynamic(light: NSColor(hex: 0xC2D3FF), dark: NSColor(hex: 0x2A3F7A))

    /// Page titles keep their width; search fields and other flexible header controls give way first.
    static func pageTitle(_ text: String) -> NSTextField {
        let label = makeLabel(text, size: 26, weight: .bold)
        label.attributedStringValue = NSAttributedString(string: text, attributes: [.font: Theme.font(26, .bold), .foregroundColor: Theme.text, .kern: -0.5])
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return label
    }
    static func sectionTitle(_ text: String, size: CGFloat = 15) -> NSTextField { makeLabel(text, size: size, weight: .bold) }
    /// The small uppercase heading above a group of cards ("SCREENSHOT", "RECENT").
    static func sectionHeader(_ text: String) -> NSTextField {
        let label = makeLabel(text, size: 12, weight: .semibold, color: Theme.mutedText)
        label.attributedStringValue = NSAttributedString(string: text.localizedUppercase,
                                                         attributes: [.font: Theme.font(12, .semibold), .foregroundColor: Theme.mutedText, .kern: 0.7])
        label.setAccessibilityLabel(text)
        label.setAccessibilityRole(.staticText)
        return label
    }

    /// "23:13" for today, otherwise a short date and time.
    static func shortDate(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? Format.time(date) : Format.dateTime(date)
    }

    /// A vertical scroll view whose document follows the visible width.
    static func verticalScroll(_ content: NSView, insets: NSEdgeInsets = NSEdgeInsets()) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(content)
        content.pinEdges(to: document, insets: insets)
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor)
        ])
        return scroll
    }

    /// A custom view that behaves like a button: VoiceOver can press it, and with Full Keyboard Access
    /// Tab reaches it and Space or Return presses it.
    class PressableView: NSView {
        var focusRadius: CGFloat = 8
        /// Runs the view's action.
        func press() {}
        override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
        override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: focusRadius, yRadius: focusRadius).fill() }
        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 49, 36, 76: press() // Space, Return, keypad Enter
            default: super.keyDown(with: event)
            }
        }
        override func accessibilityPerformPress() -> Bool { press(); return true }
        /// VoiceOver's Show Menu opens the view's right-click menu, if it has one.
        override func accessibilityPerformShowMenu() -> Bool {
            let center = NSPoint(x: bounds.midX, y: bounds.midY)
            guard let window, let event = NSEvent.mouseEvent(with: .rightMouseDown, location: convert(center, to: nil), modifierFlags: [], timestamp: 0,
                                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
                  let menu = menu(for: event) else { return false }
            menu.popUp(positioning: nil, at: center, in: self)
            return true
        }
    }

    /// Sidebar navigation row: an optional icon, title and a trailing count or shortcut.
    final class NavRow: PressableView {
        var onClick: (() -> Void)?
        var isSelected = false { didSet { refresh() } }
        var trailingText: String? {
            didSet {
                trailing.stringValue = trailingText ?? ""
                trailing.isHidden = trailingText == nil
                // VoiceOver reads the count (or shortcut) with the title.
                setAccessibilityLabel(trailingText.map { title + ", " + $0 } ?? title)
            }
        }
        private let icon = NSImageView()
        private let label: NSTextField
        private let trailing = makeLabel("", size: 12, color: Theme.mutedText)
        private var hovering = false
        private let title: String

        init(symbol: String?, title: String, height: CGFloat = 36) {
            self.title = title
            label = makeLabel(title, size: 13.5)
            super.init(frame: .zero)
            wantsLayer = true
            translatesAutoresizingMaskIntoConstraints = false
            heightAnchor.constraint(equalToConstant: height).isActive = true
            icon.image = symbol.map { NSImage.symbol($0, size: 15) } ?? nil
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
            trailing.isHidden = true
            trailing.font = Theme.digits(12)
            let stack = NSStackView.horizontal((symbol == nil ? [] : [icon]) + [label, Spacer(), trailing], spacing: 10)
            addSubview(stack)
            stack.pinEdges(to: self, insets: NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10))
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(title)
            focusRadius = 8
            refresh()
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func press() { onClick?() }

        private func refresh() {
            label.font = Theme.font(13.5, isSelected ? .semibold : .regular)
            label.textColor = isSelected ? Theme.brandText : Theme.text
            icon.contentTintColor = isSelected ? Theme.brandText : Theme.text
            trailing.textColor = Theme.mutedText
            setAccessibilityValue(isSelected ? L("Selected") : nil)
            needsDisplay = true
        }
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            layer?.cornerRadius = 8
            layer?.backgroundColor = isSelected ? MainUI.selectedRow.cgColor : (hovering ? MainUI.hoveredRow.cgColor : nil)
        }
        override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
        override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
        }
    }

    /// The sidebar's permission card. With Screen Recording on: "Ready to capture", a button opening the
    /// Permissions settings. With it off: "One step left" and an Allow Access… button that asks for it.
    final class PermissionSummary: PressableView {
        var onClick: (() -> Void)?
        var onAllow: (() -> Void)?
        private let badge = CardView(fill: Theme.readyTint, border: nil, radius: 14)
        private let badgeIcon = NSImageView()
        private let attentionIcon = NSImageView()
        private let title = makeLabel("", size: 13, weight: .semibold)
        // Two lines: "Device Control and Data Access off" doesn't fit the sidebar on one.
        private let detail = makeLabel("", size: 11.5, color: Theme.mutedText, lines: 5)
        let allowButton = ENButton(L("Allow Access…"), style: .primary)
        /// Where `PermissionPrompt` remembers the system prompt, which only comes up once.
        var settings: AppSettings = .shared
        private var ready = true

        init() {
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            wantsLayer = true
            identifier = NSUserInterfaceItemIdentifier("main.permissions")
            badge.size(width: 28, height: 28)
            badgeIcon.image = NSImage.symbol("checkmark", size: 13, weight: .bold)
            badgeIcon.contentTintColor = Theme.readyMark
            badge.addSubview(badgeIcon)
            badgeIcon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([badgeIcon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
                                         badgeIcon.centerYAnchor.constraint(equalTo: badge.centerYAnchor)])
            attentionIcon.image = NSImage.symbol("display", size: 15)
            attentionIcon.contentTintColor = Theme.attentionMark
            attentionIcon.size(width: 18, height: 18)
            for view in [badge, badgeIcon, attentionIcon] as [NSView] { view.setAccessibilityElement(false) }
            allowButton.identifier = NSUserInterfaceItemIdentifier("main.permissions.allow")
            allowButton.target = self
            allowButton.action = #selector(allow)
            let text = NSStackView.vertical([title, detail], spacing: 2)
            let top = NSStackView.horizontal([badge, attentionIcon, text], spacing: 10, alignment: .top)
            let stack = NSStackView.vertical([top, allowButton], spacing: 10)
            addSubview(stack)
            stack.pinEdges(to: self, insets: NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
            NSLayoutConstraint.activate([top.widthAnchor.constraint(equalTo: stack.widthAnchor),
                                         allowButton.widthAnchor.constraint(equalTo: stack.widthAnchor)])
            focusRadius = 10
            update()
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        // Only the ready card is a button; the other one holds the Allow Access… button instead.
        override func press() { if ready { onClick?() } }
        override var acceptsFirstResponder: Bool { ready && super.acceptsFirstResponder }
        override var canBecomeKeyView: Bool { ready && super.canBecomeKeyView }
        @objc private func allow() { onAllow?() }

        override func layout() {
            super.layout()
            // The ready card's 28 pt badge or the other card's 18 pt icon, then 10 pt.
            let width = max(0, bounds.width - 24 - (ready ? 28 : 18) - 10)
            if detail.preferredMaxLayoutWidth != width { detail.preferredMaxLayoutWidth = width }
        }

        func update() { update(screenRecording: Permissions.screenRecording, eventControl: Permissions.eventControl) }

        /// Shows the card for these permissions (marketing pictures show it as it looks once both are granted).
        func update(screenRecording: Bool, eventControl: Bool) {
            ready = screenRecording
            badge.isHidden = !ready
            attentionIcon.isHidden = ready
            allowButton.isHidden = ready
            if ready {
                title.stringValue = L("Ready to capture")
                // Scrolling capture still works without event control, it just can't scroll for you.
                detail.stringValue = eventControl ? L("All permissions granted") : L("%@ off", Permissions.eventControlName)
                detail.font = Theme.font(11.5)
            } else {
                title.stringValue = L("One step left")
                detail.stringValue = L("Allow Screen Recording so NeatShot can see your screen.")
                detail.font = Theme.font(12)
                // Once the system prompt has come up, only System Settings can turn it on.
                allowButton.title = PermissionPrompt.action(.screenRecording, settings: settings) == .ask ? L("Allow Access…") : L("Open System Settings")
            }
            // The ready card is one button VoiceOver reads whole; the other lets VoiceOver reach its text and button.
            setAccessibilityElement(ready)
            setAccessibilityRole(ready ? .button : .group)
            setAccessibilityLabel(title.stringValue + ", " + detail.stringValue)
            toolTip = ready ? L("Open Permissions settings") : nil
            needsDisplay = true
        }

        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            layer?.cornerRadius = ready ? 10 : 12
            layer?.backgroundColor = (ready ? Theme.surface : Theme.attentionTint).cgColor
            layer?.borderColor = (ready ? Theme.surfaceLine : Theme.attentionLine).cgColor
            layer?.borderWidth = 1
        }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {
            if ready, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
        }
    }

    final class Dot: NSView {
        var color: NSColor = Theme.brand { didSet { needsDisplay = true } }
        var diameter: CGFloat = 7
        init(diameter: CGFloat = 7) {
            self.diameter = diameter
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            size(width: diameter, height: diameter)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func draw(_ dirtyRect: NSRect) { color.setFill(); NSBezierPath(ovalIn: bounds).fill() }
    }

    /// Lays out equal cells in as many columns as fit, like CSS auto-fill grids.
    final class Grid: NSView {
        var minColumnWidth: CGFloat
        /// The row height, or the least one when cells are `GridSizing`: then every row is as tall as the tallest cell.
        var rowHeight: CGFloat
        var spacing: CGFloat
        /// At most this many columns, however wide the grid is.
        var maxColumns = Int.max { didSet { lastWidth = -1; needsLayout = true; invalidateIntrinsicContentSize() } }
        var items: [NSView] = [] {
            didSet {
                oldValue.forEach { $0.removeFromSuperview() }
                // A cell starts at its least size, not zero, so its inner constraints hold until `layout` sizes it.
                let start = NSRect(x: 0, y: 0, width: minColumnWidth, height: max(rowHeight, 1))
                items.forEach { $0.translatesAutoresizingMaskIntoConstraints = true; $0.frame = start; addSubview($0) }
                lastWidth = -1
                needsLayout = true
                invalidateIntrinsicContentSize()
            }
        }
        private var lastWidth: CGFloat = -1

        init(minColumnWidth: CGFloat, rowHeight: CGFloat, spacing: CGFloat = 12) {
            self.minColumnWidth = minColumnWidth; self.rowHeight = rowHeight; self.spacing = spacing
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override var isFlipped: Bool { true }

        func columns(for width: CGFloat) -> Int { min(maxColumns, max(1, Int((width + spacing) / (minColumnWidth + spacing)))) }

        private func cellWidth(for width: CGFloat) -> CGFloat {
            let count = columns(for: width)
            return floor((width - CGFloat(count - 1) * spacing) / CGFloat(count))
        }

        private func rowHeight(for width: CGFloat) -> CGFloat {
            let cellWidth = cellWidth(for: width)
            return items.compactMap { ($0 as? GridSizing)?.gridHeight(forWidth: cellWidth) }.reduce(rowHeight) { max($0, ceil($1)) }
        }

        private func height(for width: CGFloat) -> CGFloat {
            guard !items.isEmpty else { return 0 }
            let rows = (items.count + columns(for: width) - 1) / columns(for: width)
            return CGFloat(rows) * rowHeight(for: width) + CGFloat(rows - 1) * spacing
        }

        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: height(for: max(bounds.width, minColumnWidth)))
        }

        override func layout() {
            super.layout()
            let width = bounds.width
            let count = columns(for: width)
            let cellWidth = cellWidth(for: width), rowHeight = rowHeight(for: width)
            for (index, item) in items.enumerated() {
                let row = index / count, column = index % count
                item.frame = NSRect(x: CGFloat(column) * (cellWidth + spacing), y: CGFloat(row) * (rowHeight + spacing), width: cellWidth, height: rowHeight)
            }
            if abs(width - lastWidth) > 0.5 {
                lastWidth = width
                invalidateIntrinsicContentSize()
            }
        }
    }

    /// A tinted message row with an action, e.g. a missing permission.
    final class Banner: NSView {
        enum Kind { case warning, danger, info }
        private let icon = NSImageView()
        private let message = makeLabel("", size: 13, lines: 3)
        private let action = ENButton("", style: .secondary, size: .small)
        private let close = SymbolButton(symbol: "xmark", label: L("Hide"), style: .plain, side: 26)
        private var kind: Kind = .warning
        private var onAction: (() -> Void)?
        private var onDismiss: (() -> Void)?

        init() {
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            wantsLayer = true
            icon.translatesAutoresizingMaskIntoConstraints = false
            message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            action.target = self; action.action = #selector(performAction)
            close.target = self; close.action = #selector(dismiss)
            close.toolTip = L("Hide")
            let stack = NSStackView.horizontal([icon, message, Spacer(), action, close], spacing: 12)
            addSubview(stack)
            stack.pinEdges(to: self, insets: NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 10))
            setAccessibilityElement(false)
            message.setAccessibilityRole(.staticText)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func configure(kind: Kind, symbol: String, message text: String, actionTitle: String, identifier: String,
                       action: @escaping () -> Void, dismiss: (() -> Void)?) {
            self.kind = kind
            onAction = action; onDismiss = dismiss
            icon.image = NSImage.symbol(symbol, size: 15)
            message.stringValue = text
            self.action.title = actionTitle
            self.action.identifier = NSUserInterfaceItemIdentifier(identifier)
            close.isHidden = dismiss == nil
            let textColor: NSColor = kind == .danger ? Theme.dangerText : (kind == .info ? Theme.infoText : Theme.warningText)
            icon.contentTintColor = textColor
            message.textColor = NSColor.dynamic(light: kind == .danger ? NSColor(hex: 0x5C1010) : (kind == .info ? NSColor(hex: 0x10305F) : NSColor(hex: 0x5C2D00)),
                                                dark: textColor)
            close.tint = textColor
            needsDisplay = true
        }

        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            layer?.cornerRadius = 10
            layer?.backgroundColor = (kind == .danger ? Theme.dangerTint : (kind == .info ? Theme.infoTint : Theme.warningTint)).cgColor
        }
        @objc private func performAction() { onAction?() }
        @objc private func dismiss() { onDismiss?() }
    }

    /// A clickable rounded card used by Home and onboarding.
    class ClickableCard: PressableView {
        var onClick: ((ClickableCard) -> Void)?
        var fill: NSColor = Theme.card { didSet { needsDisplay = true } }
        var hoverFill: NSColor = Theme.cardHover
        var border: NSColor = Theme.line { didSet { needsDisplay = true } }
        var dashed = false { didSet { needsDisplay = true } }
        var radius: CGFloat = 12 { didSet { focusRadius = radius } }
        var isEnabled = true
        private var hovering = false

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            focusRadius = radius
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func press() { if isEnabled { onClick?(self) } }

        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            (hovering && isEnabled ? hoverFill : fill).setFill()
            path.fill()
            border.setStroke()
            path.lineWidth = 1
            if dashed { path.setLineDash([4, 3], count: 2, phase: 0) }
            path.stroke()
        }
        override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
        override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {
            if isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?(self) }
        }
    }

    /// A capture thumbnail that opens on click and drags out as a PNG file.
    final class CaptureTile: PressableView, NSDraggingSource {
        let thumbnail = ThumbnailView(radius: 10)
        var fileURL: URL?
        /// Provides a nicely named copy right before a drag starts.
        var preparePasteboardWriter: (() -> NSPasteboardWriting?)?
        var onOpen: (() -> Void)?
        var menuProvider: (() -> NSMenu?)?
        private var downPoint: NSPoint?
        private let titleLabel: NSTextField
        private let metaLabel: NSTextField

        init(title: String, meta: String, image: NSImage?, thumbnailHeight: CGFloat = 92, badge: Chip? = nil) {
            titleLabel = makeLabel(title, size: 12.5, weight: .semibold)
            metaLabel = makeLabel(meta, size: 11.5, color: Theme.mutedText)
            super.init(frame: .zero)
            thumbnail.image = image
            thumbnail.accessibilityText = title
            let text = NSStackView.vertical([titleLabel, metaLabel], spacing: 1)
            text.edgeInsets = NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2)
            let stack = NSStackView.vertical([thumbnail, text], spacing: 8)
            addSubview(stack)
            stack.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor).withPriority(.init(999)),
                stack.topAnchor.constraint(equalTo: topAnchor),
                thumbnail.widthAnchor.constraint(equalTo: stack.widthAnchor),
                thumbnail.heightAnchor.constraint(equalToConstant: thumbnailHeight),
                text.widthAnchor.constraint(equalTo: stack.widthAnchor),
                titleLabel.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor, constant: -4).withPriority(.init(999)),
                metaLabel.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor, constant: -4).withPriority(.init(999))
            ])
            if let badge {
                thumbnail.addSubview(badge)
                NSLayoutConstraint.activate([badge.trailingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: -8),
                                             badge.bottomAnchor.constraint(equalTo: thumbnail.bottomAnchor, constant: -8)])
            }
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(title + ", " + meta)
            toolTip = L("Click to open in the editor. Drag to deliver a PNG.")
            focusRadius = 9
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func mouseDown(with event: NSEvent) { downPoint = event.locationInWindow }
        override func mouseDragged(with event: NSEvent) {
            guard let downPoint, hypot(event.locationInWindow.x - downPoint.x, event.locationInWindow.y - downPoint.y) > 4,
                  let writer = preparePasteboardWriter?() ?? fileURL.map({ $0 as NSURL }) else { return }
            self.downPoint = nil
            let item = NSDraggingItem(pasteboardWriter: writer)
            let frame = convert(thumbnail.bounds, from: thumbnail)
            item.setDraggingFrame(frame, contents: thumbnail.image)
            beginDraggingSession(with: [item], event: event, source: self)
        }
        override func mouseUp(with event: NSEvent) {
            defer { downPoint = nil }
            if downPoint != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() }
        }
        override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
        override func press() { onOpen?() }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }

    /// Menu items that run closures; the menu keeps its targets alive.
    final class ActionMenu: NSMenu {
        private var targets: [ClosureTarget] = []
        @discardableResult
        func add(_ title: String, symbol: String? = nil, identifier: String? = nil, _ handler: @escaping () -> Void) -> NSMenuItem {
            let target = ClosureTarget(handler)
            targets.append(target)
            let item = NSMenuItem(title: title, action: #selector(ClosureTarget.invoke(_:)), keyEquivalent: "")
            item.target = target
            if let symbol { item.image = NSImage.symbol(symbol, size: 13) }
            if let identifier { item.identifier = NSUserInterfaceItemIdentifier(identifier) }
            addItem(item)
            return item
        }
    }
}

// MARK: - History index

extension Notification.Name {
    /// Posted on the main thread when loading finishes or cached history changes.
    static let captureIndexChanged = Notification.Name("ENShot.CaptureIndexChanged")
}

/// History metadata for browsing, cached until the store changes. Reading and decoding every
/// metadata.json for each keystroke in search, sidebar refresh or menu open is slow with thousands
/// of captures. UI state is main-thread only; disk scans and their reconciliation run in the background.
/// Views render the current snapshot and observe `.captureIndexChanged` for the completed list.
final class CaptureIndex {
    static let shared = CaptureIndex(store: .shared)
    static func of(_ store: CaptureStore) -> CaptureIndex { store === CaptureStore.shared ? shared : CaptureIndex(store: store) }

    let store: CaptureStore
    private var cachedEntries: [CaptureEntry]?
    private var searchText: [UUID: SearchText] = [:]
    private var searchLocale = Locale.current
    private var cachedUsage: Int?
    private var generation = 0
    private var usageWaiters: [(Int) -> Void] = []
    private var usageInFlight = false
    private var observer: NSObjectProtocol?
    private var localeObserver: NSObjectProtocol?
    private let readEntries: () throws -> [CaptureEntry]
    private var scanOperation: Operation?
    private var scanGeneration = 0
    private var pendingChanges = Set<UUID>()
    private var loadWaiters: [(Result<[CaptureEntry], Error>) -> Void] = []
    private(set) var isLoading = false
    private(set) var loadError: Error?
    var hasLoaded: Bool { cachedEntries != nil }
    /// Changes whenever a snapshot or its metadata changes; consumers can reuse derived presentation data.
    private(set) var version = 0
    private static let scanQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "ENShot.HistoryMetadata"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private struct Snapshot {
        let entries: [CaptureEntry]
        let locale: Locale
        var searchText: [UUID: SearchText] = [:]
        init(_ entries: [CaptureEntry]) {
            self.entries = entries
            locale = .current
            for entry in entries { searchText[entry.id] = CaptureIndex.searchableText(entry, locale: locale) }
        }
    }

    /// Only the folded copy of ASCII text is kept: a history of 20,000 captures with a page of text each held three
    /// copies of every text (113 MB). Everything else is matched against `original`, rebuilt from the entry.
    private struct SearchText {
        let folded: NSString?
        init(_ entry: CaptureEntry, locale: Locale) {
            let original = Self.original(entry)
            // Unicode case expansions and combining marks need Foundation's exact substring boundaries.
            folded = original.canBeConverted(to: .ascii) ? original.folding(options: .caseInsensitive, locale: locale) as NSString : nil
        }
        static func original(_ entry: CaptureEntry) -> String { [entry.title, entry.recognizedText, entry.sourceApp ?? ""].joined(separator: " ") }
    }
    private static func searchableText(_ entry: CaptureEntry, locale: Locale) -> SearchText { SearchText(entry, locale: locale) }

    private static let searchQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "ENShot.HistorySearch"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private static func matching(_ entries: [CaptureEntry], text: [UUID: SearchText], query: String, locale: Locale,
                                 cancelled: () -> Bool = { false }) -> [CaptureEntry] {
        let raw = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let asciiQuery = raw.allSatisfy { $0.canBeConverted(to: .ascii) }
        let terms = raw.map { $0.folding(options: .caseInsensitive, locale: locale).precomposedStringWithCanonicalMapping }
        guard !terms.isEmpty else { return entries }
        var matches: [CaptureEntry] = []
        for entry in entries {
            if cancelled() { return [] }
            guard let haystack = text[entry.id] else { continue }
            let match: Bool
            if asciiQuery, let folded = haystack.folded {
                match = terms.allSatisfy { folded.range(of: $0, options: .literal).location != NSNotFound }
            } else {
                let original = SearchText.original(entry)
                match = raw.allSatisfy { original.localizedCaseInsensitiveContains($0) }
            }
            if match { matches.append(entry) }
        }
        return matches
    }
    #if DEBUG
    private(set) var fullScanCountForTesting = 0
    #endif

    init(store: CaptureStore, readEntries: (() throws -> [CaptureEntry])? = nil) {
        self.store = store
        self.readEntries = readEntries ?? { try store.entries() }
        observer = NotificationCenter.default.addObserver(forName: .captureStoreChanged, object: store, queue: .main) { [weak self] note in
            guard let self else { return }
            self.version += 1
            if let ids = note.userInfo?["changedIDs"] as? [UUID] {
                self.generation += 1
                self.cachedUsage = nil
                if let entries = self.cachedEntries {
                    let changed = Set(ids)
                    // Only changed metadata is read. OCR completion must not rescan thousands of captures.
                    let replacements = changed.compactMap(store.indexedEntry)
                    self.cachedEntries = (entries.filter { !changed.contains($0.id) } + replacements).sorted { $0.createdAt > $1.createdAt }
                    for id in changed { self.searchText[id] = nil }
                    for entry in replacements { self.searchText[entry.id] = Self.searchableText(entry, locale: self.searchLocale) }
                } else if self.isLoading {
                    // Replay changes after the scan; a snapshot must not resurrect deleted or older metadata.
                    self.pendingChanges.formUnion(ids)
                    return
                } else { self.invalidate() }
            } else { self.invalidate() }
            NotificationCenter.default.post(name: .captureIndexChanged, object: self)
        }
        localeObserver = NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.invalidate()
            NotificationCenter.default.post(name: .captureIndexChanged, object: self)
        }
    }
    deinit {
        scanOperation?.cancel()
        observer.map(NotificationCenter.default.removeObserver)
        localeObserver.map(NotificationCenter.default.removeObserver)
    }

    func invalidate() {
        version += 1
        generation += 1
        cachedEntries = nil
        searchText.removeAll()
        cachedUsage = nil
        scanGeneration += 1
        scanOperation?.cancel()
        scanOperation = nil
        isLoading = false
        loadError = nil
        pendingChanges.removeAll()
        if !loadWaiters.isEmpty { beginLoading() }
    }

    /// Current snapshot, newest first. A cold read starts one background scan and returns immediately.
    func entries() -> [CaptureEntry] {
        if let cachedEntries { return cachedEntries }
        if !isLoading && loadError == nil { beginLoading() }
        return []
    }

    /// Actions needing the complete list wait asynchronously. An explicit request also retries a failed read.
    func load(_ completion: @escaping (Result<[CaptureEntry], Error>) -> Void) {
        if let cachedEntries { completion(.success(cachedEntries)); return }
        if loadError != nil { invalidate() }
        loadWaiters.append(completion)
        if !isLoading { beginLoading() }
    }

    private func beginLoading() {
        isLoading = true
        #if DEBUG
        fullScanCountForTesting += 1
        #endif
        let read = readEntries
        runScan { try read() }
    }

    private func runScan(_ work: @escaping () throws -> [CaptureEntry]) {
        let generation = scanGeneration, operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard operation?.isCancelled == false else { return }
            let result = autoreleasepool { Result { Snapshot(try work()) } }
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self, self.scanGeneration == generation, operation?.isCancelled == false else { return }
                self.finishLoading(result)
            }
        }
        scanOperation = operation
        Self.scanQueue.addOperation(operation)
    }

    private func finishLoading(_ result: Result<Snapshot, Error>) {
        if case .success(let snapshot) = result, !pendingChanges.isEmpty {
            let changed = pendingChanges, store = store
            let entries = snapshot.entries
            pendingChanges.removeAll()
            runScan {
                let replacements = changed.compactMap(store.indexedEntry)
                return (entries.filter { !changed.contains($0.id) } + replacements).sorted { $0.createdAt > $1.createdAt }
            }
            return
        }
        scanOperation = nil
        isLoading = false
        version += 1
        switch result {
        case .success(let snapshot):
            cachedEntries = snapshot.entries
            searchText = snapshot.searchText
            searchLocale = snapshot.locale
        case .failure(let error): loadError = error
        }
        pendingChanges.removeAll()
        let waiters = loadWaiters
        loadWaiters.removeAll()
        NotificationCenter.default.post(name: .captureIndexChanged, object: self)
        waiters.forEach { $0(result.map(\.entries)) }
    }

    /// Captures whose name, recognized text or source app contain every word of `query`
    /// (the same rule as `CaptureStore.entries(matching:)`, without reading the disk again).
    func entries(matching query: String) -> [CaptureEntry] {
        Self.matching(entries(), text: searchText, query: query, locale: searchLocale)
    }

    /// Search an immutable snapshot without holding up typing or scrolling. The owner cancels obsolete queries.
    @discardableResult
    func search(_ query: String, completion: @escaping ([CaptureEntry]) -> Void) -> Operation {
        let entries = entries(), text = searchText, locale = searchLocale
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let result = autoreleasepool { Self.matching(entries, text: text, query: query, locale: locale, cancelled: { operation.isCancelled }) }
            DispatchQueue.main.async { if !operation.isCancelled { completion(result) } }
        }
        Self.searchQueue.addOperation(operation)
        return operation
    }

    /// Bytes used by the history. Calls back on the main thread: at once when known, otherwise
    /// after adding up the files in the background.
    func usage(_ completion: @escaping (Int) -> Void) {
        if let cachedUsage { completion(cachedUsage); return }
        usageWaiters.append(completion)
        computeUsageIfNeeded()
    }

    private func computeUsageIfNeeded() {
        guard !usageInFlight, !usageWaiters.isEmpty else { return }
        usageInFlight = true
        let generation = self.generation, store = self.store
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let bytes = store.usage()
            DispatchQueue.main.async {
                guard let self else { return }
                self.usageInFlight = false
                // The history changed while counting: count again rather than report a stale total.
                guard generation == self.generation else { self.computeUsageIfNeeded(); return }
                self.cachedUsage = bytes
                let waiters = self.usageWaiters
                self.usageWaiters = []
                waiters.forEach { $0(bytes) }
            }
        }
    }
}

/// Decodes history thumbnails off the main thread and keeps recent ones in memory, so the
/// History grid scrolls smoothly through thousands of captures.
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()
    private let cache = NSCache<NSString, NSImage>()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "ENShot.Thumbnails"
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init() {
        cache.totalCostLimit = 48 << 20
        // Small list images have cheap pixels but still carry image, provider and drawing-cache overhead.
        cache.countLimit = 256
    }

    private func key(_ url: URL, _ version: Date, _ maxPixelSize: Int?) -> NSString {
        "\(url.path)|\(version.timeIntervalSinceReferenceDate)|\(maxPixelSize ?? 0)" as NSString
    }

    /// Loads at once; only for the few small thumbnails on Home and in the menu.
    func image(_ url: URL, version: Date) -> NSImage? {
        let key = key(url, version, nil)
        if let image = cache.object(forKey: key) { return image }
        guard let decoded = Self.decode(url) else { return nil }
        cache.setObject(decoded.image, forKey: key, cost: decoded.cost)
        return decoded.image
    }

    /// Calls `completion` on the main thread: right away when cached, otherwise once decoded.
    /// `maxPixelSize` downsamples (for full-size images). Cancel the returned operation when the
    /// view moves on to another capture.
    @discardableResult
    func load(_ url: URL, version: Date, maxPixelSize: Int? = nil, completion: @escaping (NSImage?) -> Void) -> Operation? {
        let key = key(url, version, maxPixelSize)
        if let image = cache.object(forKey: key) { completion(image); return nil }
        let cache = self.cache
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak operation] in
            guard let operation, !operation.isCancelled else { return }
            // Drain ImageIO/AppKit temporaries for each decode even while this worker stays busy scrolling.
            let decoded = autoreleasepool { Self.decode(url, maxPixelSize: maxPixelSize) }
            if let decoded { cache.setObject(decoded.image, forKey: key, cost: decoded.cost) }
            DispatchQueue.main.async {
                if !operation.isCancelled { completion(decoded?.image) }
            }
        }
        queue.addOperation(operation)
        return operation
    }

    /// A fully decoded image, so drawing it later doesn't decode on the main thread.
    static func decode(_ url: URL, maxPixelSize: Int? = nil) -> (image: NSImage, cost: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let image: CGImage?
        if let maxPixelSize {
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ] as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        guard let image else { return nil }
        return (NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)), image.bytesPerRow * image.height)
    }
}
