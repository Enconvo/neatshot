import Cocoa

/// Orders image and file copies across independent background queues. Main thread only.
/// Copies may finish in order, but an older result must never replace a newer result or an external copy.
struct ClipboardRequest {
    private static var nextSequence: UInt64 = 0
    private static var completedSequence: UInt64 = 0
    private static var completedChangeCount: Int?
    private let sequence: UInt64
    private let changeCount: Int

    init() {
        Self.nextSequence += 1
        sequence = Self.nextSequence
        changeCount = NSPasteboard.general.changeCount
    }

    var isCurrent: Bool {
        sequence > Self.completedSequence && (NSPasteboard.general.changeCount == changeCount
            || NSPasteboard.general.changeCount == Self.completedChangeCount)
    }

    func perform(_ write: () throws -> Void) throws {
        guard isCurrent else { throw CocoaError(.userCancelled) }
        try write()
        Self.completedSequence = sequence
        Self.completedChangeCount = NSPasteboard.general.changeCount
    }
}

/// The three feedback forms from the design system:
///  - `Toast`: brief confirmation that disappears by itself ("Copied").
///  - `NoticeCenter`: an actionable HUD card that names the problem and the next step.
///  - `NSAlert` sheets: confirmation before irreversible actions (delete).

// MARK: - Toast

enum Toast {
    private static var panel: HUDPanel?
    private static var label: NSTextField?
    private static var icon: NSImageView?
    private static var detail: NSTextField?
    /// Buttons after the detail, such as Text Copied's Show.
    private static var actionRow: NSStackView?
    private static var hideWork: DispatchWorkItem?
    /// Bumped by every `show`, so a fade-out started for an older toast never hides a newer one.
    private static var generation = 0
    /// When the toast on screen starts to fade.
    private static var hidesAt = Date.distantPast
    #if DEBUG
    static var lastMessageForTesting: String?
    static var levelForTesting: Int { panel?.level.rawValue ?? 0 }
    static var isVisibleForTesting: Bool { panel?.isVisible == true && (panel?.alphaValue ?? 0) > 0.99 }
    static var detailForTesting: String? { detail?.isHidden == false ? detail?.stringValue : nil }
    /// Bumped by every `show` and `hide`: unchanged when a toast was only updated.
    static var generationForTesting: Int { generation }
    /// The titles of the toast's buttons, while it's on screen.
    static var actionTitlesForTesting: [String] {
        guard panel?.isVisible == true else { return [] }
        return actionRow?.arrangedSubviews.compactMap { ($0 as? NSButton)?.title } ?? []
    }
    static func pressActionForTesting(_ title: String) {
        (actionRow?.arrangedSubviews.first { ($0 as? NSButton)?.title == title } as? NSButton)?.performClick(nil)
    }
    #endif

    /// Shows a short confirmation near the bottom of the screen with the pointer. Returns the toast, for `update`.
    /// `actions`: buttons after the detail; one clicked runs and hides the toast, which stays longer to be clicked.
    @discardableResult
    static func show(_ message: String, detail detailText: String? = nil, symbol: String = "checkmark", duration: TimeInterval = 2,
                     actions: [NoticeAction] = []) -> Int {
        #if DEBUG
        lastMessageForTesting = message
        #endif
        let panel = self.panel ?? makePanel()
        label?.stringValue = message
        detail?.stringValue = detailText ?? ""
        detail?.isHidden = detailText == nil
        icon?.image = NSImage.symbol(symbol, size: 11, weight: .bold)
        setActions(actions, on: panel)
        panel.contentView?.layoutSubtreeIfNeeded()
        let width = min(520, (panel.contentView?.fittingSize.width ?? 200))
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            // Above a pill showing how far videos are prepared or links uploaded, which stays until they're done.
            let pills = RecordingSharePill.progressPills.filter { $0 !== panel }.map(\.frame)
            panel.setFrame(RecordingSharePill.lifted(NSRect(x: frame.midX - width / 2, y: frame.minY + 72, width: width, height: 40), above: pills),
                           display: true)
        }
        // Over an open capture overlay (screen saver level), as the embedded overlay's "Press Esc again" note must be.
        panel.level = Self.levelAboveOverlays()
        generation += 1
        hideWork?.cancel()
        // Replaces a fade-out still in flight (countdowns show a toast every second).
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        if let window = panel.contentView {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        scheduleHide(panel, after: actions.isEmpty ? duration : max(duration, 6))
        return generation
    }

    /// Status bar level, or just above the highest capture overlay on screen.
    static func levelAboveOverlays() -> NSWindow.Level {
        let overlay = NSApp.windows.filter { $0 is OverlayPanel && $0.isVisible }.map(\.level.rawValue).max()
        return overlay.map { NSWindow.Level(rawValue: max($0 + 1, NSWindow.Level.statusBar.rawValue)) } ?? .statusBar
    }

    /// The toast takes clicks only while it has buttons; VoiceOver reaches them as it reaches a notice's.
    private static func setActions(_ actions: [NoticeAction], on panel: HUDPanel) {
        actionRow?.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for action in actions {
            let button = ENButton(action.title, style: action.isPrimary ? .hudPrimary : .hud, size: .small)
            ClosureTarget.shared.register(button) { hide(); action.handler() }
            actionRow?.addArrangedSubview(button)
        }
        actionRow?.isHidden = actions.isEmpty
        panel.ignoresMouseEvents = actions.isEmpty
        panel.allowsKey = !actions.isEmpty
    }

    /// Changes `toast` in place, without showing it again, while it's on screen and not fading: its detail, when
    /// given, and when it goes (`remaining` from now). False when it's gone or a newer toast replaced it.
    @discardableResult
    static func update(_ toast: Int, detail detailText: String?, remaining: TimeInterval) -> Bool {
        guard toast == generation, let panel, panel.isVisible, Date() < hidesAt else { return false }
        if let detailText {
            detail?.stringValue = detailText
            detail?.isHidden = false
            panel.contentView?.layoutSubtreeIfNeeded()
            let width = min(520, (panel.contentView?.fittingSize.width ?? 200))
            let frame = panel.frame
            panel.setFrame(NSRect(x: (frame.midX - width / 2).rounded(), y: frame.minY, width: width, height: frame.height), display: true)
            if let window = panel.contentView {
                NSAccessibility.post(element: window, notification: .announcementRequested,
                                     userInfo: [.announcement: detailText, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
        }
        hideWork?.cancel()
        scheduleHide(panel, after: remaining)
        return true
    }

    private static func scheduleHide(_ panel: HUDPanel, after duration: TimeInterval) {
        let current = generation
        hidesAt = Date(timeIntervalSinceNow: duration)
        let work = DispatchWorkItem {
            let remove = {
                // A newer toast was shown while this one faded: keep it on screen.
                guard generation == current else { panel.alphaValue = 1; return }
                panel.orderOut(nil)
            }
            // Reduce Motion: gone at once instead of fading.
            guard !Motion.isReduced else { remove(); return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.2
                panel.animator().alphaValue = 0
            }, completionHandler: remove)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// Hides the toast at once, e.g. when what it reports was cancelled.
    static func hide() {
        hideWork?.cancel()
        hideWork = nil
        // A fade-out in flight sees a newer generation and leaves the panel alone.
        generation += 1
        panel?.orderOut(nil)
    }

    private static func makePanel() -> HUDPanel {
        let panel = HUDPanel(size: NSSize(width: 240, height: 40), level: .statusBar)
        panel.ignoresMouseEvents = true
        let background = HUDView()
        background.cornerRadius = 20
        panel.contentView = background
        let badge = CardView(fill: Theme.brand, border: nil, radius: 10)
        badge.size(width: 20, height: 20)
        let image = NSImageView()
        image.contentTintColor = Theme.onBrand
        badge.addSubview(image)
        image.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([image.centerXAnchor.constraint(equalTo: badge.centerXAnchor), image.centerYAnchor.constraint(equalTo: badge.centerYAnchor)])
        let text = makeLabel("", size: 13, weight: .medium, color: Theme.hudText)
        let secondary = makeLabel("", size: 12, color: Theme.hudSecondaryText)
        secondary.font = Theme.digits(12)
        let buttons = NSStackView.horizontal([], spacing: 6)
        buttons.isHidden = true
        let row = NSStackView.horizontal([badge, text, secondary, buttons], spacing: 10)
        background.addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -16),
            row.centerYAnchor.constraint(equalTo: background.centerYAnchor)
        ])
        self.panel = panel; label = text; icon = image; detail = secondary; actionRow = buttons
        return panel
    }
}

// MARK: - Actionable notices

struct NoticeAction {
    let title: String
    var isPrimary = false
    let handler: () -> Void
}

struct Notice {
    enum Style { case info, warning, error, permission }
    var style: Style
    var title: String
    var message: String
    var actions: [NoticeAction] = []
    /// Notices without actions dismiss themselves after this delay.
    var autoDismiss: TimeInterval? = nil
    /// A notice with the same key replaces the previous one instead of stacking.
    var key: String? = nil
}

/// Stacks actionable HUD cards in the top-right corner of the active screen.
final class NoticeCenter {
    static let shared = NoticeCenter()
    /// More cards than this would run off the bottom of the screen; the oldest informational one goes first.
    static let maxVisible = 4
    private var cards: [(key: String?, panel: HUDPanel, hasActions: Bool)] = []
    #if DEBUG
    private(set) var lastNoticeForTesting: Notice?
    /// The notices shown since `forgetNoticesForTesting()`, oldest first, at most 50. A later notice (a slow step's
    /// "still working" one) can replace the last one before a check reads it.
    private(set) var shownNoticesForTesting: [Notice] = []
    var visibleCountForTesting: Int { cards.count }
    func forgetNoticesForTesting() { lastNoticeForTesting = nil; shownNoticesForTesting = [] }
    #endif

    @discardableResult
    func show(_ notice: Notice) -> HUDPanel {
        #if DEBUG
        lastNoticeForTesting = notice
        shownNoticesForTesting = Array((shownNoticesForTesting + [notice]).suffix(50))
        #endif
        if let key = notice.key, let index = cards.firstIndex(where: { $0.key == key }) {
            cards[index].panel.orderOut(nil)
            cards.remove(at: index)
        }
        while cards.count >= Self.maxVisible {
            let index = cards.firstIndex { !$0.hasActions } ?? 0
            cards.remove(at: index).panel.orderOut(nil)
        }
        let panel = HUDPanel(size: NSSize(width: 360, height: 120), level: .statusBar)
        let background = HUDView()
        panel.contentView = background
        let (symbol, tint): (String, NSColor) = {
            switch notice.style {
            case .info: return ("info.circle.fill", NSColor(hex: 0x8DB4F5))
            case .warning: return ("exclamationmark.triangle.fill", Theme.hudWarningText)
            case .error: return ("xmark.octagon.fill", Theme.recording)
            case .permission: return ("lock.shield.fill", Theme.hudWarningText)
            }
        }()
        let icon = NSImageView(image: NSImage.symbol(symbol, size: 16, weight: .semibold) ?? NSImage())
        icon.contentTintColor = tint
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let title = makeLabel(notice.title, size: 13.5, weight: .bold, color: Theme.hudText, lines: 2)
        let message = makeLabel(notice.message, size: 12, color: NSColor(hex: 0xCECECE), lines: 6)
        message.preferredMaxLayoutWidth = 290; title.preferredMaxLayoutWidth = 270
        let close = SymbolButton(symbol: "xmark", label: L("Close"), style: .hud, side: 22)
        close.pointSize = 10
        let header = NSStackView.horizontal([icon, title, Spacer(), close], spacing: 8, alignment: .top)
        var rows: [NSView] = [header, message]
        weak let weakPanel = panel
        let dismiss: () -> Void = { [weak self] in
            guard let panel = weakPanel else { return }
            self?.dismiss(panel)
        }
        close.target = ClosureTarget.shared; close.action = #selector(ClosureTarget.fire(_:))
        close.keyEquivalent = "\u{1b}"
        ClosureTarget.shared.register(close, dismiss)
        if !notice.actions.isEmpty {
            var buttons: [NSView] = [Spacer()]
            for action in notice.actions.sorted(by: { !$0.isPrimary && $1.isPrimary }) {
                let button = ENButton(action.title, style: action.isPrimary ? .hudPrimary : .hud, size: .small)
                button.target = ClosureTarget.shared; button.action = #selector(ClosureTarget.fire(_:))
                if action.isPrimary { button.keyEquivalent = "\r" }
                ClosureTarget.shared.register(button) { dismiss(); action.handler() }
                buttons.append(button)
            }
            rows.append(NSStackView.horizontal(buttons, spacing: 8))
            // Without the mouse the card is reached like any floating window (Control-F6, or VoiceOver's
            // window chooser); Tab moves between its buttons, Return runs the main action and Escape closes it.
            panel.allowsKey = true
        }
        panel.title = notice.title
        let stack = NSStackView.vertical(rows, spacing: 8, alignment: .leading)
        for row in stack.arrangedSubviews where row is NSStackView { row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        background.addSubview(stack)
        stack.pinEdges(to: background, insets: NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 12))
        background.widthAnchor.constraint(equalToConstant: 360).isActive = true
        let height = max(80, background.fittingSize.height)
        panel.setContentSize(NSSize(width: 360, height: height))
        cards.append((notice.key, panel, !notice.actions.isEmpty))
        layout(on: NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main)
        panel.orderFrontRegardless()
        NSAccessibility.post(element: background, notification: .announcementRequested,
                             userInfo: [.announcement: notice.title + ". " + notice.message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        if notice.actions.isEmpty || notice.autoDismiss != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + (notice.autoDismiss ?? 6)) { dismiss() }
        }
        return panel
    }

    func dismiss(_ panel: HUDPanel) {
        guard let index = cards.firstIndex(where: { $0.panel === panel }) else { return }
        cards.remove(at: index)
        panel.orderOut(nil)
        // Close the gap on the screen the stack is on, even if the pointer moved to another display.
        layout(on: cards.last?.panel.screen ?? NSScreen.main)
    }

    func dismissAll() {
        cards.forEach { $0.panel.orderOut(nil) }
        cards.removeAll()
    }

    private func layout(on screen: NSScreen?) {
        guard let frame = (screen ?? NSScreen.main)?.visibleFrame else { return }
        var top = frame.maxY - 12
        for card in cards.reversed() {
            let size = card.panel.frame.size
            card.panel.setFrameOrigin(NSPoint(x: frame.maxX - size.width - 12, y: top - size.height))
            top -= size.height + 10
        }
    }
}

/// Lets AppKit target/action call Swift closures.
final class ClosureTarget: NSObject {
    static let shared = ClosureTarget()
    private struct Entry {
        weak var control: NSControl?
        let handler: () -> Void
    }
    private var handlers: [ObjectIdentifier: Entry] = [:]
    private let handler: (() -> Void)?

    /// The shared instance dispatches by control; standalone instances (menu items) own one closure.
    override init() { handler = nil }
    init(_ handler: @escaping () -> Void) { self.handler = handler }

    func register(_ control: NSControl, _ handler: @escaping () -> Void) {
        // Closures of controls that are gone (closed notices, rebuilt settings rows) can hold
        // large captures; drop them instead of keeping them for the life of the app.
        handlers = handlers.filter { $0.value.control != nil }
        handlers[ObjectIdentifier(control)] = Entry(control: control, handler: handler)
        control.target = self; control.action = #selector(fire(_:))
    }
    @objc func fire(_ sender: NSControl) {
        // The identity check ignores a stale entry whose control address was reused.
        guard let entry = handlers[ObjectIdentifier(sender)], entry.control === sender else { return }
        entry.handler()
    }
    @objc func invoke(_ sender: Any?) { handler?() }
    #if DEBUG
    var registeredCountForTesting: Int { handlers.values.filter { $0.control != nil }.count }
    var storedCountForTesting: Int { handlers.count }
    #endif
}

// MARK: - Errors

enum CaptureUI {
    /// Reports a failure without blocking the user's work.
    static func show(_ error: Error) {
        if (error as NSError).domain == NSCocoaErrorDomain, (error as NSError).code == NSUserCancelledError { return }
        if (error as? VideoExportError) == .cancelled { return }
        NeatShotHost.reportError(error)
        if isOutOfSpace(error) {
            // History, the save folder and an export can each fail for the same reason: one notice says it.
            NoticeCenter.shared.show(Notice(style: .error, title: L("Not enough disk space"),
                                            message: L("There isn't enough space to save it. Free up some space on the disk, then try again."),
                                            autoDismiss: 12, key: "disk.full"))
            return
        }
        NoticeCenter.shared.show(Notice(style: .error, title: L("Something went wrong"), message: error.localizedDescription, autoDismiss: 8))
    }

    /// Whether the error, or one it wraps, says the disk is full.
    static func isOutOfSpace(_ error: Error) -> Bool {
        var next: NSError? = error as NSError
        while let current = next {
            if current.domain == NSCocoaErrorDomain, current.code == NSFileWriteOutOfSpaceError { return true }
            if current.domain == NSPOSIXErrorDomain, current.code == Int(ENOSPC) { return true }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Asks before an irreversible action. Returns true when confirmed.
    static func confirm(_ title: String, message: String, confirmTitle: String, window: NSWindow? = nil) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: L("Cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Screen recording is missing: explain why, then ask as `PermissionPrompt` does. `asked`: what needed it just
    /// brought up the system prompt (or would have, had it not come up before), so the button opens System Settings.
    static func showScreenRecordingNeeded(asked: Bool = true) {
        if asked { PermissionPrompt.noteAsked(.screenRecording) }
        PermissionPrompt.explain(.screenRecording, title: L("Screen Recording permission needed"),
                                 message: L("Without it NeatShot can only capture the desktop background. Turn it on, then reopen NeatShot."),
                                 key: "permission.screen")
    }

    /// The capture produced no image; nothing was copied or saved.
    static func showCaptureFailed(retry: (() -> Void)? = nil) {
        var actions = [NoticeAction(title: L("Close"), handler: {})]
        if let retry { actions.append(NoticeAction(title: L("Try Again"), isPrimary: true, handler: retry)) }
        NoticeCenter.shared.show(Notice(style: .error, title: L("Couldn't capture this screen"),
            message: L("The display may have changed while capturing. Your clipboard and history were not changed."),
            actions: actions, key: "capture.failed"))
    }
}
