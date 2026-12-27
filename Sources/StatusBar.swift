import Cocoa

/// The menu bar icon and its menu. The icon shows recording and scrolling progress.
final class StatusBarController: NSObject, NSMenuDelegate {
    static let shared = StatusBarController()
    private var statusItem: NSStatusItem!
    private var menu: NSMenu?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    func install() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.setAccessibilityIdentifier("statusItem")
        OpenImage.acceptDrops(on: statusItem.button)
        let menu = NSMenu(title: "NeatShot")
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        self.menu = menu
        for name in [Notification.Name.captureActivityChanged, .shortcutsChanged, .settingsChanged, .permissionsChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.updateButton() })
        }
        updateButton()
    }

    // MARK: Icon

    private func updateButton() {
        guard let button = statusItem?.button else { return }
        timer?.invalidate(); timer = nil
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        // While the screen is recorded, a click on the time stops it instead of opening the menu.
        if case .screenRecording = ActivityMonitor.shared.current {
            statusItem.menu = nil
            button.target = self
            button.action = #selector(stopScreenRecording)
        } else if statusItem.menu == nil {
            statusItem.menu = menu
            button.target = nil
            button.action = nil
        }
        switch ActivityMonitor.shared.current {
        case .idle:
            let needsAttention = !Permissions.screenRecording
            let image = NSImage(systemSymbolName: needsAttention ? "viewfinder.trianglebadge.exclamationmark" : "viewfinder", accessibilityDescription: "NeatShot")?
                .withSymbolConfiguration(config) ?? NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "NeatShot")
            image?.isTemplate = true
            button.image = image
            button.title = ""
            button.imagePosition = .imageOnly
            button.contentTintColor = nil
            let shortcut = HotKeyManager.shared.shortcut(for: .captureArea)?.displayString
            button.toolTip = needsAttention ? L("NeatShot needs Screen Recording permission")
                : shortcut.map { L("NeatShot — Capture Area %@", $0) } ?? "NeatShot"
        case let .recording(startedAt, steps, paused):
            let image = NSImage(systemSymbolName: paused ? "pause.circle.fill" : "record.circle.fill", accessibilityDescription: L("Recording"))?.withSymbolConfiguration(config)
            // Paused is drawn by the menu bar like the idle icon: a tint picked here can't follow a dark menu bar
            // over a light app (or a tinted wallpaper). The recording red reads on either.
            image?.isTemplate = paused
            button.image = paused ? image : image?.tinted(Theme.recording)
            button.imagePosition = .imageLeading
            let stepText = steps == 1 ? L("1 step") : L("%d steps", steps)
            let render = { [weak button] in
                button?.attributedTitle = NSAttributedString(string: " " + Format.duration(Date().timeIntervalSince(startedAt)) + " · " + stepText,
                                                            attributes: [.font: Theme.digits(12, .medium)])
            }
            render()
            if !paused {
                // Common modes keep the clock running while the menu is open.
                let clock = Timer(timeInterval: 1, repeats: true) { _ in render() }
                RunLoop.main.add(clock, forMode: .common)
                timer = clock
            }
            button.toolTip = paused ? L("Recording paused") : L("Recording steps")
        case let .screenRecording(paused):
            let image = NSImage(systemSymbolName: paused ? "pause.circle.fill" : "stop.circle.fill", accessibilityDescription: L("Stop Recording"))?
                .withSymbolConfiguration(config)
            image?.isTemplate = paused
            button.image = paused ? image : image?.tinted(Theme.recording)
            button.imagePosition = .imageLeading
            let render = { [weak button] in
                var attributes: [NSAttributedString.Key: Any] = [.font: Theme.digits(12, .semibold)]
                if !paused { attributes[.foregroundColor] = Theme.recording }
                button?.attributedTitle = NSAttributedString(string: " " + Format.duration(RecordingCoordinator.shared.elapsed), attributes: attributes)
            }
            render()
            let clock = Timer(timeInterval: 0.5, repeats: true) { _ in render() }
            RunLoop.main.add(clock, forMode: .common)
            timer = clock
            button.toolTip = paused ? L("Recording paused. Click to stop.") : L("Recording the screen. Click to stop.")
            button.setAccessibilityLabel(L("Stop Recording"))
        case let .scrolling(frames):
            let image = NSImage(systemSymbolName: "arrow.down.to.line.compact", accessibilityDescription: L("Scrolling Capture"))?.withSymbolConfiguration(config)
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeading
            button.attributedTitle = NSAttributedString(string: " " + L("%d frames", frames), attributes: [.font: Theme.digits(12, .medium)])
            button.toolTip = L("Scrolling capture in progress")
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if case .recording(_, _, let paused) = ActivityMonitor.shared.current {
            menu.addItem(item(paused ? L("Resume Recording") : L("Pause Recording"), symbol: paused ? "play.fill" : "pause.fill") { StepRecorder.shared.togglePause() })
            menu.addItem(item(L("Finish Recording"), symbol: "stop.fill") { StepRecorder.shared.finish() })
            menu.addItem(.separator())
        }
        if !Permissions.screenRecording {
            // Why first, in a notice; its button then brings up the system prompt or, once it has come up, System Settings.
            menu.addItem(item(L("Grant Screen Recording…"), symbol: "lock.shield") { CaptureUI.showScreenRecordingNeeded(asked: false) })
            menu.addItem(.separator())
        }

        // Cached: opening the menu must not read every capture's metadata from disk.
        let recent = Array(CaptureIndex.shared.entries().prefix(3))
        if !recent.isEmpty {
            let strip = NSMenuItem()
            strip.view = RecentStripView(entries: recent, store: .shared, onSelect: { [weak menu] id in
                menu?.cancelTracking()
                CaptureActions.open(id)
            }, onShowAll: { [weak menu] in
                menu?.cancelTracking()
                MainWindowController.shared.show(.library)
            })
            menu.addItem(strip)
            menu.addItem(.separator())
        } else if CaptureIndex.shared.isLoading {
            let loading = NSMenuItem(title: L("Loading…"), action: nil, keyEquivalent: "")
            loading.isEnabled = false
            menu.addItem(loading)
            menu.addItem(.separator())
        }

        menu.addItem(.sectionHeader(title: L("Capture")))
        for action in [AppAction.captureArea, .captureWindow, .captureFullscreen] { menu.addItem(actionItem(action)) }
        let previous = actionItem(.capturePreviousArea)
        previous.isEnabled = AppSettings.shared.lastCaptureArea != nil
        menu.addItem(previous)
        let delay = NSMenuItem(title: L("Capture After Delay"), action: nil, keyEquivalent: "")
        delay.image = NSImage.symbol("timer", size: 13)
        let delayMenu = NSMenu()
        for seconds in [3, 5, 10] {
            delayMenu.addItem(item(L("Capture in %d Seconds", seconds), symbol: nil) { AppActions.capture(.area, delay: TimeInterval(seconds)) })
        }
        delayMenu.addItem(.separator())
        let cursor = item(L("Show Cursor in Captures"), symbol: nil) { AppSettings.shared.showCursor.toggle() }
        cursor.state = AppSettings.shared.showCursor ? .on : .off
        delayMenu.addItem(cursor)
        delay.submenu = delayMenu
        menu.addItem(delay)
        for action in [AppAction.captureScrolling, .captureText, .recordSteps] { menu.addItem(actionItem(action)) }

        menu.addItem(.separator())
        // Named like the Settings tab; "Screen Recording" is the permission ("录屏与系统录音" in zh-Hans).
        menu.addItem(.sectionHeader(title: L("Video Recording")))
        let record = actionItem(.recordScreen)
        record.title = L("Record Screen…")
        record.action = #selector(ClosureTarget.invoke(_:))
        let recordTarget = ClosureTarget { RecordingCoordinator.shared.begin(format: .video) }
        handlers.append(recordTarget)
        record.target = recordTarget
        menu.addItem(record)
        let gif = item(L("Record GIF…"), symbol: "photo.stack") { RecordingCoordinator.shared.begin(format: .gif) }
        gif.setAccessibilityIdentifier("menu.recordGIF")
        menu.addItem(gif)
        let busy = RecordingCoordinator.shared.isActive
        record.isEnabled = !busy; gif.isEnabled = !busy
        let phone = actionItem(.phone)
        phone.title = L("Phone…")
        menu.addItem(phone)
        if let latest = CaptureIndex.shared.entries().first(where: { $0.isRecording }) {
            let title = latest.title.isEmpty ? L("Screen recording") : latest.title
            let recent = item(title + " · " + Format.relative(latest.createdAt), symbol: "play.rectangle") {
                RecordingCoordinator.shared.openRecording(latest.id)
            }
            recent.setAccessibilityIdentifier("menu.latestRecording")
            menu.addItem(recent)
        }

        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: L("Tools")))
        for action in [AppAction.pickColor, .pinClipboard, .openImage, .openClipboard] { menu.addItem(actionItem(action)) }
        let pins = PinManager.shared.controllers.count
        if pins > 0 {
            let toggle = actionItem(.togglePins)
            if PinManager.shared.pinsHidden {
                toggle.title = L("Show All Pins (%d)", pins)
                toggle.image = NSImage.symbol("eye", size: 13)
            } else {
                toggle.title = L("Hide All Pins")
            }
            menu.addItem(toggle)
            menu.addItem(item(L("Close All Pins (%d)", pins), symbol: "pin.slash") { PinManager.shared.closeAll() })
            if PinManager.shared.lockedCount > 0 {
                menu.addItem(item(L("Unlock All Pins"), symbol: "lock.open") { PinManager.shared.unlockAll() })
            }
        }
        menu.addItem(item(L("History…"), symbol: "clock.arrow.circlepath") { MainWindowController.shared.show(.library) })
        let restore = actionItem(.restoreRecentlyClosed)
        restore.isEnabled = QuickCapturePanel.shared.canRestore
        menu.addItem(restore)
        menu.addItem(item(L("Tutorials…"), symbol: "list.number") { MainWindowController.shared.show(.tutorials) })

        menu.addItem(.separator())
        menu.addItem(item(L("Open NeatShot"), symbol: nil) { MainWindowController.shared.show(.home) })
        let settings = item(L("Settings…"), symbol: nil) { SettingsWindowController.shared.show(.general) }
        settings.keyEquivalent = ","
        menu.addItem(settings)
        if AppUpdater.shared.isAvailable {
            let update = item(L("Check for Updates…"), symbol: nil) { AppUpdater.shared.checkForUpdates() }
            update.setAccessibilityIdentifier("menu.checkForUpdates")
            update.isEnabled = AppUpdater.shared.canCheckForUpdates
            menu.addItem(update)
        }
        menu.addItem(Community.menuItem())
        menu.addItem(NSMenuItem(title: L("Quit NeatShot"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func actionItem(_ action: AppAction) -> NSMenuItem {
        let menuItem = item(action.title, symbol: action.symbolName) { AppActions.perform(action) }
        menuItem.setAccessibilityIdentifier("menu." + action.rawValue)
        if let combo = HotKeyManager.shared.shortcut(for: action), !HotKeyManager.shared.unavailable.contains(action) {
            menuItem.keyEquivalent = combo.menuKeyEquivalent
            menuItem.keyEquivalentModifierMask = combo.modifierFlags
        }
        if action == .recordSteps, case .recording = ActivityMonitor.shared.current { menuItem.isEnabled = false }
        return menuItem
    }

    private var handlers: [ClosureTarget] = []

    private func item(_ title: String, symbol: String?, _ handler: @escaping () -> Void) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: #selector(ClosureTarget.invoke(_:)), keyEquivalent: "")
        let target = ClosureTarget(handler)
        handlers.append(target)
        menuItem.target = target
        menuItem.representedObject = target
        if let symbol { menuItem.image = NSImage.symbol(symbol, size: 13) }
        return menuItem
    }

    @objc private func stopScreenRecording() { RecordingCoordinator.shared.stop() }

    func menuDidClose(_ menu: NSMenu) {
        // Targets stay alive until the action dispatched from the closing menu has run.
        DispatchQueue.main.async { [weak self] in self?.handlers.removeAll() }
    }
}

/// The three latest captures at the top of the menu. Click opens the editor;
/// dragging a thumbnail out delivers the PNG file.
final class RecentStripView: NSView, NSDraggingSource {
    private let entries: [CaptureEntry]
    private let store: CaptureStore
    private let onSelect: (UUID) -> Void
    private let onShowAll: () -> Void
    private var hovered: Int?
    private var images: [NSImage?] = []
    private var mouseDownPoint: NSPoint?
    private let showAll = NSButton()

    init(entries: [CaptureEntry], store: CaptureStore, onSelect: @escaping (UUID) -> Void, onShowAll: @escaping () -> Void) {
        self.entries = entries
        self.store = store
        self.onSelect = onSelect
        self.onShowAll = onShowAll
        // The design's menu width; the hint below the thumbnails fits on one line.
        super.init(frame: NSRect(x: 0, y: 0, width: 340, height: 124))
        images = entries.map { ThumbnailLoader.shared.image(store.thumbnailURL($0.id), version: $0.updatedAt) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Recent captures"))

        let title = makeLabel(L("Recent"), size: 12, weight: .semibold, color: .secondaryLabelColor)
        title.frame = NSRect(x: 20, y: 98, width: 160, height: 16)
        addSubview(title)
        showAll.isBordered = false
        showAll.attributedTitle = NSAttributedString(string: L("All History"), attributes: [.font: Theme.font(12, .semibold), .foregroundColor: Theme.brandText])
        showAll.sizeToFit()
        showAll.frame.origin = NSPoint(x: bounds.width - 14 - showAll.frame.width, y: 96)
        showAll.setAccessibilityIdentifier("menu.allHistory")
        ClosureTarget.shared.register(showAll) { [weak self] in self?.onShowAll() }
        addSubview(showAll)
        let hint = makeLabel(L("Click to open in the editor, drag out to deliver the PNG"), size: 11, color: .secondaryLabelColor)
        hint.frame = NSRect(x: 20, y: 4, width: bounds.width - 34, height: 15)
        hint.lineBreakMode = .byTruncatingTail
        addSubview(hint)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func frame(at index: Int) -> NSRect {
        let gap: CGFloat = 8, inset: CGFloat = 20
        let width = (bounds.width - inset - 14 - gap * 2) / 3
        return NSRect(x: inset + CGFloat(index) * (width + gap), y: 26, width: width, height: 62)
    }

    override func draw(_ dirtyRect: NSRect) {
        for (index, image) in images.enumerated() {
            let rect = frame(at: index)
            let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
            NSColor.quaternaryLabelColor.setFill(); path.fill()
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            if let image {
                let scale = max(rect.width / image.size.width, rect.height / image.size.height)
                let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
                // Long captures show their top, like the history grid.
                let y = entries[index].kind == .scrolling ? rect.maxY - size.height : rect.midY - size.height / 2
                image.draw(in: NSRect(x: rect.midX - size.width / 2, y: y, width: size.width, height: size.height))
            }
            if entries[index].kind == .scrolling || entries[index].isRecording {
                // A recording shows its length, a long capture says so.
                let badge = (entries[index].isRecording ? entries[index].duration.map(Format.duration) ?? entries[index].mediaBadge : L("Long")) as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(11, .semibold), .foregroundColor: NSColor.white]
                let size = badge.size(withAttributes: attributes)
                let badgeRect = NSRect(x: rect.minX + 5, y: rect.minY + 5, width: size.width + 10, height: size.height + 2)
                NSColor(white: 0.09, alpha: 0.82).setFill()
                NSBezierPath(roundedRect: badgeRect, xRadius: 4, yRadius: 4).fill()
                badge.draw(at: NSPoint(x: badgeRect.minX + 5, y: badgeRect.minY + 1), withAttributes: attributes)
            }
            NSGraphicsContext.restoreGraphicsState()
            (hovered == index ? Theme.brandMark : NSColor.separatorColor).setStroke()
            path.lineWidth = hovered == index ? 2 : 1
            path.stroke()
        }
    }

    private func index(at point: NSPoint) -> Int? { entries.indices.first { frame(at: $0).contains(point) } }

    override func mouseMoved(with event: NSEvent) {
        let next = index(at: convert(event.locationInWindow, from: nil))
        if next != hovered {
            hovered = next
            toolTip = next.map { entries[$0].title }
            needsDisplay = true
        }
    }
    override func mouseExited(with event: NSEvent) { hovered = nil; needsDisplay = true }

    override func mouseDown(with event: NSEvent) { mouseDownPoint = convert(event.locationInWindow, from: nil) }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint, let index = index(at: start) else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) > 4 else { return }
        mouseDownPoint = nil
        // A copy named with the file name template, like every other drag, not "image.png".
        let writer = QuickDrag.pasteboardWriter(for: entries[index].id, store: store, settings: .shared)
        let item = NSDraggingItem(pasteboardWriter: writer)
        item.setDraggingFrame(frame(at: index), contents: images[index] ?? NSImage.symbol("photo", size: 24))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownPoint = nil }
        guard mouseDownPoint != nil, let index = index(at: convert(event.locationInWindow, from: nil)) else { return }
        onSelect(entries[index].id)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    /// The file has been delivered; close the menu instead of leaving it open over the target app.
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation != [] { enclosingMenuItem?.menu?.cancelTracking() }
    }
}
