import Cocoa

extension Notification.Name {
    /// Posted when pins are added, closed, locked or changed.
    static let pinsChanged = Notification.Name("ENShot.PinsChanged")
}

final class PinManager {
    static let shared = PinManager()
    private(set) var controllers: [PinWindowController] = []
    /// Show the unlock chip while the pointer is over a locked (click-through) pin. Mouse-move monitors rather
    /// than polling: pins stay locked for hours, and nothing then runs while the pointer rests.
    private var lockMonitors: [Any] = []

    var onPinCountChanged: ((Int) -> Void)?
    /// Hide All Pins: every pin out of sight at once, each kept as it was (place, zoom, opacity, lock) until Show All
    /// Pins. Pinning another capture, or showing one from the Pins page, brings them all back.
    private(set) var pinsHidden = false

    @discardableResult
    func pin(image: NSImage, screenRect: NSRect, documentID: UUID? = nil) -> PinWindowController {
        showAll()
        let controller = PinWindowController(image: image, screenRect: screenRect, documentID: documentID)
        controllers.append(controller)
        controller.showWindow(nil)
        changed()
        return controller
    }

    /// Pins the image on the clipboard, or explains that there is none.
    func pinClipboard() {
        let board = NSPasteboard.general
        // Checked before decoding: a small PNG can claim billions of pixels.
        guard let image = PastedImage.image(from: board), image.size.width >= 2, image.size.height >= 2 else {
            Toast.show(L("No image on the clipboard"), symbol: "doc.on.clipboard")
            return
        }
        let frame = (NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let scale = min(1, frame.width * 0.6 / image.size.width, frame.height * 0.6 / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let mouse = NSEvent.mouseLocation
        let origin = NSPoint(x: min(max(frame.minX, mouse.x - size.width / 2), frame.maxX - size.width),
                             y: min(max(frame.minY, mouse.y - size.height / 2), frame.maxY - size.height))
        pin(image: image, screenRect: NSRect(origin: origin, size: size))
    }

    func remove(_ controller: PinWindowController) {
        controllers.removeAll { $0 === controller }
        if controllers.isEmpty { pinsHidden = false }
        changed()
    }

    /// The Hide or Show All Pins shortcut, menu items and links. Hiding says how to bring them back, since hidden pins
    /// are easy to forget; with nothing pinned it says so rather than doing nothing.
    func setHidden(_ hidden: Bool) {
        guard !controllers.isEmpty else {
            Toast.show(L("Nothing is pinned"), symbol: "pin")
            return
        }
        guard hidden != pinsHidden else { return }
        pinsHidden = hidden
        for controller in controllers { if hidden { controller.hide() } else { controller.unhide() } }
        changed()
        if hidden { Toast.show(L("Pins hidden"), detail: L("Show All Pins in the menu bar brings them back."), symbol: "eye.slash") }
    }

    func toggleHidden() { setHidden(!pinsHidden) }

    func showAll() { if pinsHidden { setHidden(false) } }

    func closeAll() {
        for controller in controllers { controller.closePin() }
    }

    var lockedCount: Int { controllers.filter(\.isLocked).count }

    func unlockAll() {
        for controller in controllers where controller.isLocked { controller.isLocked = false }
    }

    /// Pins showing a history capture (for the "Pinned" badge in history).
    var pinnedDocumentIDs: Set<UUID> { Set(controllers.compactMap(\.documentID)) }

    private var changePending = false

    /// Coalesces rapid changes (the opacity slider) into one notification; history reloads on each one.
    func setNeedsChanged() {
        guard !changePending else { return }
        changePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.changePending else { return }
            self.changed()
        }
    }

    func changed() {
        changePending = false
        onPinCountChanged?(controllers.count)
        updateLockWatcher()
        NotificationCenter.default.post(name: .pinsChanged, object: self)
    }

    private func updateLockWatcher() {
        // Hidden pins have no unlock chip to show.
        if lockedCount == 0 || pinsHidden {
            lockMonitors.forEach(NSEvent.removeMonitor)
            lockMonitors = []
            return
        }
        guard lockMonitors.isEmpty else { return }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        lockMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] _ in self?.updateLockHints() },
            NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in self?.updateLockHints(); return event },
        ].compactMap { $0 }
    }

    func updateLockHints() {
        let mouse = NSEvent.mouseLocation
        for controller in controllers where controller.isLocked { controller.updateLockHint(mouse: mouse) }
    }

    var watchesLockedPinsForTesting: Bool { !lockMonitors.isEmpty }
}

/// A screenshot floating above other windows. Hover shows a toolbar; a locked
/// pin lets clicks pass through to the app underneath.
final class PinWindowController: NSWindowController, NSWindowDelegate {
    private let sourceImage: NSImage
    /// The history capture shown, if any.
    let documentID: UUID?
    var image: NSImage { sourceImage }
    /// A locked pin ignores the mouse so clicks reach the window below.
    var isLocked = false {
        didSet {
            guard isLocked != oldValue else { return }
            window?.ignoresMouseEvents = isLocked
            pinView?.isHovered = false
            hideToolbar(animated: false)
            if isLocked { showLockHint(for: 3) } else { hideLockHint() }
            PinManager.shared.changed()
        }
    }
    /// Kept apart from the window's alpha, which `reveal()` animates temporarily.
    private var storedOpacity: CGFloat = 1
    var opacity: CGFloat {
        get { storedOpacity }
        set {
            storedOpacity = Self.clampedOpacity(newValue)
            window?.alphaValue = storedOpacity
            toolbar?.refresh()
            PinManager.shared.setNeedsChanged()
        }
    }
    static func clampedOpacity(_ value: CGFloat) -> CGFloat { max(0.2, min(1, value.isFinite ? value : 1)) }

    static let minZoom: CGFloat = 0.25
    static let maxZoom: CGFloat = 4
    private let originalSize: NSSize
    private(set) var zoomScale: CGFloat = 1.0
    private var pinView: PinContentView!
    private var toolbar: PinToolbar?
    private var toolbarPanel: NSPanel?
    private var lockHintPanel: NSPanel?
    private var hideToolbarWork: DispatchWorkItem?
    private var lockHintUntil = Date.distantPast
    /// Hides the hint shown on locking once its time is up, if the pointer hasn't moved since.
    private var lockHintTimer: Timer?

    init(image: NSImage, screenRect: NSRect, documentID: UUID? = nil) {
        self.sourceImage = image
        self.documentID = documentID
        self.originalSize = screenRect.size

        let panel = PinPanel(contentRect: screenRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.title = L("Pinned Screenshot")

        super.init(window: panel)
        panel.delegate = self
        pinView = PinContentView(frame: NSRect(origin: .zero, size: screenRect.size), image: image, owner: self)
        panel.contentView = pinView
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The pin grows in where it was captured with a short spring; Reduce Motion fades it in.
    override func showWindow(_ sender: Any?) {
        let wasVisible = window?.isVisible == true
        super.showWindow(sender)
        if !wasVisible, let pinView { RecordingMotion.appear(pinView, scale: 0.96, duration: 0.3) }
    }

    var showsOnAllDesktops: Bool {
        get { window?.collectionBehavior.contains(.canJoinAllSpaces) == true }
        set {
            guard let window else { return }
            if newValue { window.collectionBehavior.insert(.canJoinAllSpaces); window.collectionBehavior.remove(.moveToActiveSpace) }
            else { window.collectionBehavior.remove(.canJoinAllSpaces) }
        }
    }

    // MARK: Zoom

    func zoom(by delta: CGFloat) {
        setZoom(zoomScale * (delta > 0 ? 1.08 : 1 / 1.08))
    }

    func zoomIn() { setZoom(zoomStep(up: true)) }
    func zoomOut() { setZoom(zoomStep(up: false)) }
    func resetZoom() { setZoom(1) }

    private func zoomStep(up: Bool) -> CGFloat {
        let steps: [CGFloat] = [0.25, 0.33, 0.5, 0.67, 0.75, 1, 1.25, 1.5, 2, 3, 4]
        if up { return steps.first { $0 > zoomScale + 0.001 } ?? Self.maxZoom }
        return steps.last { $0 < zoomScale - 0.001 } ?? Self.minZoom
    }

    /// Resizes around the window center (or `anchor`, in screen coordinates) and keeps it on screen.
    func setZoom(_ scale: CGFloat, anchor: NSPoint? = nil) {
        guard let window else { return }
        let newScale = max(Self.minZoom, min(scale, Self.maxZoom))
        guard abs(newScale - zoomScale) > 0.001 else { return }
        let old = window.frame
        let newSize = NSSize(width: max(24, round(originalSize.width * newScale)), height: max(24, round(originalSize.height * newScale)))
        let point = anchor ?? NSPoint(x: old.midX, y: old.midY)
        let fx = old.width > 0 ? (point.x - old.minX) / old.width : 0.5
        let fy = old.height > 0 ? (point.y - old.minY) / old.height : 0.5
        let frame = NSRect(x: round(point.x - newSize.width * fx), y: round(point.y - newSize.height * fy), width: newSize.width, height: newSize.height)
        zoomScale = newScale
        window.setFrame(frame, display: true, animate: false)
        pinView.needsDisplay = true
        toolbar?.refresh()
        positionAccessoryPanels()
    }

    // MARK: Actions

    /// Copies the pinned image. Encoding a large pin (a long capture) runs in the background.
    func copyImage() {
        guard let cg = sourceImage.cgImageValue else { CaptureUI.show(CaptureError.imageUnavailable); return }
        let clipboard = ClipboardRequest()
        let compression = AppSettings.shared.imageCompression
        CaptureWork.run(pixels: Double(cg.width) * Double(cg.height), title: L("Preparing screenshot…"), {
            NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
        }) { png in
            do {
                try clipboard.perform {
                    guard let png else { throw CaptureError.imageUnavailable }
                    let board = NSPasteboard.general
                    board.clearContents()
                    guard board.setData(png, forType: .png) else { throw CaptureError.imageUnavailable }
                    ImageCompressor.compressClipboard(png, with: compression)
                }
                Toast.showCopied(Format.pixels(NSSize(width: cg.width, height: cg.height)))
            } catch { CaptureUI.show(error) }
        }
    }

    /// A pin made right after its capture shows a history capture whose save may still be being written:
    /// until it is, loading it fails and the pin would be saved or imported as a copy of its own.
    static func historySavePending(for documentID: UUID?, store: CaptureStore = .shared) -> Bool {
        guard let documentID else { return false }
        return store.entry(documentID) == nil && CaptureWork.pendingCount > 0
    }

    func saveImage() {
        if Self.historySavePending(for: documentID) { CaptureWork.whenIdle { [weak self] in self?.saveImage() }; return }
        if let documentID, let document = try? CaptureStore.shared.load(documentID) {
            do { try CaptureActions.exportImage(document) } catch { CaptureUI.show(error) }
            return
        }
        let settings = AppSettings.shared
        let panel = NSSavePanel()
        let format = settings.imageFormat
        panel.allowedContentTypes = [format.type]
        let counter = FileNaming.usesCounter(settings.filenameTemplate) ? settings.nextFileCounter : nil
        panel.nameFieldStringValue = FileNaming.name(template: settings.filenameTemplate, title: L("Pinned Screenshot"), size: sourceImage.size,
                                                     counter: counter) + "." + format.fileExtension
        if FileManager.default.fileExists(atPath: settings.saveFolder.path) { panel.directoryURL = settings.saveFolder }
        panel.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url, let cg = sourceImage.cgImageValue else { return }
        settings.useFileCounter(counter, savedAs: url.deletingPathExtension().lastPathComponent)
        let compression = settings.imageCompression, sRGB = settings.convertsToSRGB
        CaptureWork.run(pixels: Double(cg.width) * Double(cg.height), title: L("Saving screenshot…"), {
            Result { () throws -> ImageCompressor.Outcome? in
                try ImageEncoder.data(from: cg, format: format, sRGB: sRGB).write(to: url, options: .atomic)
                return ImageCompressor.compressWritten(url, with: compression)
            }
        }) { result in
            switch result {
            case .success(let outcome):
                Toast.show(L("Saved"), detail: [url.lastPathComponent, outcome?.savingText].compactMap { $0 }.joined(separator: " · "), symbol: "square.and.arrow.down")
            case .failure(let error): CaptureUI.show(error)
            }
        }
    }

    func runOCR() {
        OCRWindowController.shared.recognizeAndShow(image: sourceImage, title: L("Pinned Screenshot"))
    }

    /// Opens the history capture, or imports the pinned image as a new project (encoded in the background when large).
    func openInEditor() {
        if Self.historySavePending(for: documentID) { CaptureWork.whenIdle { [weak self] in self?.openInEditor() }; return }
        if let documentID, let document = try? CaptureStore.shared.load(documentID) {
            ProjectEditorController.open(document)
            return
        }
        guard let cg = sourceImage.cgImageValue else { CaptureUI.show(CaptureError.imageUnavailable); return }
        let logical = NSSize(width: min(sourceImage.size.width, CGFloat(cg.width)), height: min(sourceImage.size.height, CGFloat(cg.height)))
        CaptureDocument.make(image: cg, logicalSize: logical, title: L("Pinned Screenshot"), kind: .imported) { result in
            switch result {
            case .success(let document):
                CaptureStore.shared.save(document) { error in
                    if let error { CaptureUI.show(error) } else { ProjectEditorController.open(document) }
                }
            case .failure(let error): CaptureUI.show(error)
            }
        }
    }

    func setWindowAlpha(_ alpha: CGFloat) {
        opacity = alpha
    }

    func toggleLock() { isLocked.toggle() }

    /// Brings the pin forward and flashes it so it can be found.
    func reveal() {
        PinManager.shared.showAll()
        window?.orderFrontRegardless()
        guard let window else { return }
        // Reduce Motion: one blink instead of a fade out and back.
        if Motion.isReduced {
            window.alphaValue = 0.3
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in window.alphaValue = self?.storedOpacity ?? 1 }
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15; window.animator().alphaValue = 0.3
        }, completionHandler: { [weak self] in
            // Back to the chosen opacity, not the alpha read mid-flash when "Show" is clicked twice.
            let target = self?.storedOpacity ?? 1
            NSAnimationContext.runAnimationGroup { context in context.duration = 0.2; window.animator().alphaValue = target }
        })
    }

    /// Out of sight for Hide All Pins (`PinManager.setHidden`), with its toolbar and unlock chip.
    private(set) var isHidden = false

    func hide() {
        guard !isHidden else { return }
        isHidden = true
        hideToolbar(animated: false)
        hideLockHint()
        pinView.isHovered = false
        window?.orderOut(nil)
    }

    /// Back where it was, growing in as when it was pinned.
    func unhide() {
        guard isHidden else { return }
        isHidden = false
        guard let window, !isDismissing else { return }
        window.orderFrontRegardless()
        RecordingMotion.appear(pinView, scale: 0.96, duration: 0.3)
    }

    func closePin() {
        hideToolbar(animated: false)
        hideLockHint()
        window?.close()
        PinManager.shared.remove(self)
    }

    private var isDismissing = false

    /// Closes the pin from its own controls (double-click, Esc, ⌘W, the toolbar or menu): a quick fade and shrink
    /// first. Reduce Motion: a shorter fade only.
    func dismiss() {
        guard !isDismissing, let window, window.isVisible else { return closePin() }
        isDismissing = true
        hideToolbar(animated: false)
        hideLockHint()
        window.ignoresMouseEvents = true
        if let layer = pinView.layer, !RecordingMotion.reduceMotion {
            RecordingMotion.animate(layer, "transform", to: NSValue(caTransform3D: RecordingMotion.scale(0.96, of: pinView)), duration: 0.14)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = RecordingMotion.scale(0.96, of: pinView)
            CATransaction.commit()
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = RecordingMotion.reduceMotion ? 0.1 : 0.14
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in self?.closePin() })
    }

    func nudge(dx: CGFloat, dy: CGFloat) {
        guard let window else { return }
        window.setFrameOrigin(NSPoint(x: window.frame.minX + dx, y: window.frame.minY + dy))
        positionAccessoryPanels()
    }

    func windowDidMove(_ notification: Notification) { positionAccessoryPanels() }

    // MARK: Hover toolbar

    func pointerEntered() {
        hideToolbarWork?.cancel()
        guard !isLocked else { return }
        showToolbar()
    }

    func pointerExited() {
        hideToolbarWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let mouse = NSEvent.mouseLocation
            let overPin = self.window.map { NSMouseInRect(mouse, $0.frame, false) } ?? false
            let overToolbar = self.toolbarPanel.map { $0.isVisible && NSMouseInRect(mouse, $0.frame.insetBy(dx: -4, dy: -10), false) } ?? false
            if overPin || overToolbar { return }
            self.hideToolbar(animated: true)
        }
        hideToolbarWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func showToolbar() {
        guard let window else { return }
        if toolbarPanel == nil {
            let bar = PinToolbar(owner: self)
            let panel = PinAccessoryPanel(contentRect: NSRect(origin: .zero, size: bar.fittingSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
            panel.level = window.level
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.contentView = bar
            panel.onExit = { [weak self] in self?.pointerExited() }
            panel.onEnter = { [weak self] in self?.hideToolbarWork?.cancel() }
            toolbar = bar
            toolbarPanel = panel
        }
        toolbar?.refresh()
        positionAccessoryPanels()
        guard let toolbarPanel else { return }
        // Cancels a fade-out still running; a toolbar fading out comes back from where it is.
        toolbarGeneration += 1
        let wasShown = toolbarPanel.isVisible && toolbarPanel.alphaValue > 0.5
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            toolbarPanel.animator().alphaValue = 1
        }
        toolbarPanel.alphaValue = 1
        if toolbarPanel.parent == nil { window.addChildWindow(toolbarPanel, ordered: .above) }
        toolbarPanel.orderFront(nil)
        if !wasShown, let toolbar { RecordingMotion.appear(toolbar, rise: 4, scale: 0.98, duration: 0.24) }
    }

    /// Identifies the toolbar being shown, so an earlier fade-out never hides it again.
    private var toolbarGeneration = 0

    /// `animated`: when the pointer leaves, the toolbar fades out (Reduce Motion too: it's a fade).
    private func hideToolbar(animated: Bool) {
        guard let toolbarPanel, toolbarPanel.isVisible else { return }
        toolbarGeneration += 1
        let generation = toolbarGeneration
        let remove = { [weak self, weak toolbarPanel] in
            guard let self, let toolbarPanel, self.toolbarGeneration == generation else { return }
            self.window?.removeChildWindow(toolbarPanel)
            toolbarPanel.orderOut(nil)
            toolbarPanel.alphaValue = 1
        }
        guard animated else { return remove() }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            toolbarPanel.animator().alphaValue = 0
        }, completionHandler: remove)
    }

    /// Below the pin when there is room, otherwise above it.
    private func positionAccessoryPanels() {
        guard let window else { return }
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        for panel in [toolbarPanel, lockHintPanel].compactMap({ $0 }) {
            // Sized when made (its content doesn't change width): moving the pin lays nothing out.
            let size = panel.frame.size
            var x = window.frame.midX - size.width / 2
            x = max(visible.minX + 4, min(x, visible.maxX - size.width - 4))
            var y = window.frame.minY - 8 - size.height
            if y < visible.minY + 4 { y = min(window.frame.maxY + 8, visible.maxY - size.height - 4) }
            let origin = NSPoint(x: round(x), y: round(y))
            if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        }
    }

    // MARK: Lock hint

    /// Called by the manager while the pin is locked: shows "Locked · Unlock" near a hovered pin.
    func updateLockHint(mouse: NSPoint) {
        guard isLocked, !isHidden, let window else { return }
        let overPin = NSMouseInRect(mouse, window.frame, false)
        // The hint sits 8 pt from the pin; the margin covers that gap so it doesn't vanish on the way to "Unlock".
        let overHint = lockHintPanel.map { $0.isVisible && NSMouseInRect(mouse, $0.frame.insetBy(dx: -6, dy: -10), false) } ?? false
        if overPin || overHint || Date() < lockHintUntil { showLockHint(for: 0) } else { hideLockHint() }
    }

    private func showLockHint(for seconds: TimeInterval) {
        guard let window else { return }
        if seconds > 0 {
            lockHintUntil = Date().addingTimeInterval(seconds)
            lockHintTimer?.invalidate()
            let timer = Timer(timeInterval: seconds + 0.05, repeats: false) { [weak self] _ in
                self?.lockHintTimer = nil
                self?.updateLockHint(mouse: NSEvent.mouseLocation)
            }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            lockHintTimer = timer
        } else if lockHintPanel?.isVisible == true {
            return
        }
        if lockHintPanel == nil {
            let hint = PinLockHint(owner: self)
            let panel = PinAccessoryPanel(contentRect: NSRect(origin: .zero, size: hint.fittingSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
            panel.level = window.level
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            // The pointer over the hint is over NeatShot: its moves reach the local monitor only if the panel asks for them.
            panel.acceptsMouseMovedEvents = true
            panel.contentView = hint
            lockHintPanel = panel
        }
        positionAccessoryPanels()
        if let lockHintPanel, lockHintPanel.parent == nil { window.addChildWindow(lockHintPanel, ordered: .above) }
        lockHintPanel?.orderFront(nil)
    }

    private func hideLockHint() {
        lockHintTimer?.invalidate()
        lockHintTimer = nil
        guard let lockHintPanel, lockHintPanel.isVisible else { return }
        window?.removeChildWindow(lockHintPanel)
        lockHintPanel.orderOut(nil)
    }

    // MARK: Menu

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: L("Pin"))
        menu.autoenablesItems = false
        func add(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [.command], state: NSControl.StateValue = .off,
                 action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            item.state = state
            menu.addItem(item)
            return item
        }
        _ = add(L("Copy Image"), key: "c", action: #selector(menuCopy))
        _ = add(L("Save As…"), key: "s", action: #selector(menuSave))
        shareMenuItems().forEach(menu.addItem)
        _ = add(L("Recognize Text & QR Codes"), action: #selector(menuOCR))
        _ = add(L("Open in Editor"), key: "e", action: #selector(menuEdit))
        menu.addItem(.separator())
        _ = add(L("Actual Size (100%)"), key: "0", action: #selector(menuResetZoom))
        let opacityItem = NSMenuItem(title: L("Opacity"), action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu(title: L("Opacity"))
        for value in [1.0, 0.8, 0.6, 0.4] as [CGFloat] {
            let item = NSMenuItem(title: "\(Int(value * 100))%", action: #selector(menuOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = abs(opacity - value) < 0.01 ? .on : .off
            opacityMenu.addItem(item)
        }
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)
        let lock = add(L("Lock and Click Through"), key: "l", state: isLocked ? .on : .off, action: #selector(menuLock))
        lock.identifier = NSUserInterfaceItemIdentifier("pin.menu.lock")
        _ = add(L("Show on All Desktops"), state: showsOnAllDesktops ? .on : .off, action: #selector(menuAllDesktops))
        menu.addItem(.separator())
        let hideAll = add(L("Hide All Pins"), action: #selector(menuHideAll))
        hideAll.identifier = NSUserInterfaceItemIdentifier("pin.menu.hideAll")
        _ = add(L("Close Pin"), key: "\u{1b}", modifiers: [], action: #selector(menuClose))
        let count = PinManager.shared.controllers.count
        let closeAll = add(L("Close All Pins (%d)", count), action: #selector(menuCloseAll))
        closeAll.isEnabled = count > 0
        return menu
    }

    /// Copy Link and Share…, from `Sharing`: the history capture the pin shows, or the pinned image. The popover comes
    /// up under the pin, with NeatShot forward so it takes clicks and keys.
    private func shareMenuItems() -> [NSMenuItem] {
        let session = ShareActivation()
        let shared: ShareItem = documentID.flatMap { CaptureStore.shared.entry($0) != nil ? .capture($0) : nil }
            ?? .image(sourceImage, title: L("Pinned Screenshot"), captureID: documentID)
        return ShareHost.menuItems(for: { [shared] }, anchor: { [weak self] in
            guard let view = self?.window?.contentView else { return nil }
            session.begin()
            return (view, view.bounds)
        }, onClose: { session.end($0) })
    }

    @objc private func menuCopy() { copyImage() }
    @objc private func menuSave() { saveImage() }
    @objc private func menuOCR() { runOCR() }
    @objc private func menuEdit() { openInEditor() }
    @objc private func menuResetZoom() { resetZoom() }
    @objc private func menuOpacity(_ sender: NSMenuItem) { if let value = sender.representedObject as? CGFloat { opacity = value } }
    @objc private func menuLock() { toggleLock() }
    @objc private func menuAllDesktops() { showsOnAllDesktops.toggle() }
    @objc private func menuClose() { dismiss() }
    @objc private func menuCloseAll() { PinManager.shared.closeAll() }
    @objc private func menuHideAll() { PinManager.shared.setHidden(true) }

    #if DEBUG
    var toolbarVisibleForTesting: Bool { toolbarPanel?.isVisible == true }
    var lockHintVisibleForTesting: Bool { lockHintPanel?.isVisible == true }
    var toolbarWindowForTesting: NSWindow? { toolbarPanel }
    var lockHintWindowForTesting: NSWindow? { lockHintPanel }
    func showToolbarForTesting() { showToolbar() }
    func hideToolbarForTesting(animated: Bool) { hideToolbar(animated: animated) }
    var isHoverRingShownForTesting: Bool { pinView.isHoverRingShown }
    var pinDrawsForTesting: Int { pinView.drawsForTesting }
    func setHoveredForTesting(_ hovered: Bool) { pinView.isHovered = hovered }
    /// Pixel size of what the pin draws.
    var displayPixelsForTesting: Int {
        PinContentView.displayImage(for: sourceImage, pinSize: originalSize).cgImageValue.map { $0.width * $0.height } ?? 0
    }
    #endif
}

private final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Toolbar and lock hint windows; they report the pointer so the toolbar can stay while used.
private final class PinAccessoryPanel: NSPanel {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var contentView: NSView? {
        didSet {
            guard let contentView else { return }
            contentView.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
    }
    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
}

/// The recording bar's dark surface, used by the pin toolbar and lock hint. The live look is the layer's;
/// `draw(_:)` paints the same for snapshots. `radius` nil: a capsule.
private class PinHUDSurface: NSView {
    private let radius: CGFloat?

    init(radius: CGFloat?) {
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        layer?.borderWidth = 1
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var cornerRadius: CGFloat { radius.map { min($0, bounds.height / 2) } ?? bounds.height / 2 }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        guard let layer else { return }
        // Resolved here, so Reduce Transparency applies when the surface is drawn again.
        layer.backgroundColor = RecSurfaceStyle.fill.cgColor
        layer.borderColor = RecordingBarStyle.border.cgColor
        layer.cornerRadius = cornerRadius
    }
    override func layout() {
        super.layout()
        layer?.cornerRadius = cornerRadius
    }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: cornerRadius, yRadius: cornerRadius)
        RecSurfaceStyle.fill.setFill(); path.fill()
        RecordingBarStyle.border.setStroke(); path.lineWidth = 1; path.stroke()
    }
}

/// Zoom, opacity, lock, copy, OCR and close, on the dark HUD surface.
private final class PinToolbar: PinHUDSurface {
    private weak var owner: PinWindowController?
    private let zoomLabel = makeLabel("100%", size: 12, color: Theme.hudText)
    private let opacityLabel = makeLabel("100%", size: 12, color: Theme.hudText)
    private let slider = NSSlider(value: 1, minValue: 0.2, maxValue: 1, target: nil, action: nil)
    private var lockButton: SymbolButton!
    private var zoomOutButton: SymbolButton!
    private var zoomInButton: SymbolButton!

    init(owner: PinWindowController) {
        self.owner = owner
        super.init(radius: 14)
        func button(_ symbol: String, _ label: String, _ id: String, _ action: Selector, tint: NSColor? = nil) -> SymbolButton {
            let button = SymbolButton(symbol: symbol, label: label, style: .hud, side: 28, target: self, action: action)
            button.identifier = NSUserInterfaceItemIdentifier(id)
            button.tint = tint
            button.pointSize = 13
            button.animatesStates = true
            return button
        }
        zoomLabel.font = Theme.mono(12)
        zoomLabel.alignment = .center
        zoomLabel.size(width: 44)
        zoomLabel.identifier = NSUserInterfaceItemIdentifier("pin.zoomLevel")
        opacityLabel.font = Theme.mono(12)
        opacityLabel.alignment = .right
        opacityLabel.size(width: 38)
        slider.target = self
        slider.action = #selector(opacityChanged)
        slider.controlSize = .small
        slider.isContinuous = true
        slider.size(width: 76)
        slider.identifier = NSUserInterfaceItemIdentifier("pin.opacity")
        slider.setAccessibilityLabel(L("Opacity"))
        let opacityTitle = makeLabel(L("Opacity"), size: 12, color: Theme.hudSecondaryText)
        lockButton = button("lock", L("Lock and Click Through (⌘L)"), "pin.lock", #selector(lock))
        // − and + like the design; magnifying glasses read as "search".
        zoomOutButton = button("minus", L("Zoom Out (⌘−)"), "pin.zoomOut", #selector(zoomOut))
        zoomInButton = button("plus", L("Zoom In (⌘+)"), "pin.zoomIn", #selector(zoomIn))
        let views: [NSView] = [
            zoomOutButton, zoomLabel, zoomInButton, divider(),
            opacityTitle, slider, opacityLabel, divider(),
            lockButton,
            button("doc.on.doc", L("Copy (⌘C)"), "pin.copy", #selector(copyImage)),
            button("text.viewfinder", L("Recognize Text"), "pin.ocr", #selector(recognize)),
            button("xmark", L("Close Pin (Esc)"), "pin.close", #selector(close), tint: NSColor(hex: 0xFF8A8A))
        ]
        let stack = NSStackView.horizontal(views, spacing: 2)
        stack.setCustomSpacing(6, after: opacityTitle)
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        addSubview(stack)
        stack.pinEdges(to: self)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(L("Pin toolbar"))
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func divider() -> NSView {
        let view = CardView(fill: Theme.hudDivider, border: nil, radius: 0)
        view.size(width: 1, height: 18)
        let wrapper = NSView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(view)
        NSLayoutConstraint.activate([
            wrapper.widthAnchor.constraint(equalToConstant: 13), wrapper.heightAnchor.constraint(equalToConstant: 18),
            view.centerXAnchor.constraint(equalTo: wrapper.centerXAnchor), view.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor)
        ])
        return wrapper
    }

    func refresh() {
        guard let owner else { return }
        zoomLabel.stringValue = "\(Int((owner.zoomScale * 100).rounded()))%"
        zoomOutButton.isEnabled = owner.zoomScale > PinWindowController.minZoom + 0.001
        zoomInButton.isEnabled = owner.zoomScale < PinWindowController.maxZoom - 0.001
        slider.doubleValue = Double(owner.opacity)
        opacityLabel.stringValue = "\(Int((owner.opacity * 100).rounded()))%"
        lockButton.isSelectedState = owner.isLocked
    }

    @objc private func zoomOut() { owner?.zoomOut() }
    @objc private func zoomIn() { owner?.zoomIn() }
    @objc private func opacityChanged() { owner?.opacity = CGFloat(slider.doubleValue) }
    @objc private func lock() { owner?.toggleLock() }
    @objc private func copyImage() { owner?.copyImage() }
    @objc private func recognize() { owner?.runOCR() }
    @objc private func close() { owner?.dismiss() }
}

/// "Locked · Click-through" chip with an unlock button, shown near a locked pin.
private final class PinLockHint: PinHUDSurface {
    private weak var owner: PinWindowController?
    init(owner: PinWindowController) {
        self.owner = owner
        super.init(radius: nil)
        let icon = NSImageView(image: NSImage.symbol("lock.fill", size: 11, weight: .semibold) ?? NSImage())
        icon.contentTintColor = Theme.hudText
        // The text says it; VoiceOver doesn't need to read "lock" first.
        icon.setAccessibilityElement(false)
        let label = makeLabel(L("Locked · Clicks pass through"), size: 12, color: Theme.hudText)
        let unlock = ENButton(L("Unlock"), style: .hudPrimary, size: .small, target: self, action: #selector(unlock))
        unlock.identifier = NSUserInterfaceItemIdentifier("pin.unlock")
        let stack = NSStackView.horizontal([icon, label, unlock], spacing: 8)
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 4)
        addSubview(stack)
        stack.pinEdges(to: self)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func unlock() { owner?.isLocked = false }
}

/// The pin's hover ring: a layer border over the image, so hovering never redraws the image. `draw(_:)` paints
/// the same ring for snapshots.
private final class PinHoverRing: NSView {
    static let radius: CGFloat = 6
    private(set) var isShown = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        layer?.borderWidth = 2
        layer?.cornerRadius = Self.radius
        layer?.opacity = 0
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.borderColor = Theme.brand.withAlphaComponent(0.8).cgColor }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Fades in quickly and out a little slower; Reduce Motion keeps the fades.
    func setShown(_ shown: Bool, animated: Bool) {
        guard shown != isShown, let layer else { return }
        isShown = shown
        if animated && window != nil { RecordingMotion.animate(layer, "opacity", to: shown ? 1 : 0, duration: shown ? 0.12 : 0.18) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = shown ? 1 : 0
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isShown else { return }
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: Self.radius - 1, yRadius: Self.radius - 1)
        ring.lineWidth = 2
        Theme.brand.withAlphaComponent(0.8).setStroke()
        ring.stroke()
    }
}

private final class PinContentView: NSView {
    private let image: NSImage
    private weak var owner: PinWindowController?
    private let hoverRing: PinHoverRing
    var isHovered = false { didSet { hoverRing.setShown(isHovered, animated: true) } }
    var isHoverRingShown: Bool { hoverRing.isShown }
    #if DEBUG
    private(set) var drawsForTesting = 0
    #endif
    /// What is drawn: the image itself, or a smaller copy when it has far more pixels than the pin
    /// can show even at maximum zoom (a long capture pinned small), so hover and zoom redraws stay fast.
    private lazy var displayImage: NSImage = PinContentView.displayImage(for: image, pinSize: pinnedSize)
    /// The size at 100% zoom.
    private let pinnedSize: NSSize

    static func displayImage(for image: NSImage, pinSize: NSSize) -> NSImage {
        guard let cg = image.cgImageValue, pinSize.width > 0, pinSize.height > 0 else { return image }
        let limit = PinWindowController.maxZoom * 2
        let ratio = min(pinSize.width * limit / CGFloat(cg.width), pinSize.height * limit / CGFloat(cg.height))
        guard ratio < 0.5 else { return image }
        let width = max(1, Int(CGFloat(cg.width) * ratio)), height = max(1, Int(CGFloat(cg.height) * ratio))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().map { NSImage(cgImage: $0, size: image.size) } ?? image
    }

    init(frame frameRect: NSRect, image: NSImage, owner: PinWindowController) {
        self.image = image
        self.pinnedSize = frameRect.size
        self.owner = owner
        hoverRing = PinHoverRing(frame: NSRect(origin: .zero, size: frameRect.size))
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]
        // Layer-backed: the image is drawn once per size, and the appear and close motion run on the layer.
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addSubview(hoverRing)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Pinned screenshot"))
        identifier = NSUserInterfaceItemIdentifier("pin.image")
        // The toolbar shows only while the pointer is over the pin; VoiceOver reaches its actions here
        // (the keyboard has the shortcuts in `keyDown`).
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: L("Copy Image")) { [weak owner] in owner?.copyImage(); return owner != nil },
            NSAccessibilityCustomAction(name: L("Save As…")) { [weak owner] in owner?.saveImage(); return owner != nil },
            NSAccessibilityCustomAction(name: L("Recognize Text & QR Codes")) { [weak owner] in owner?.runOCR(); return owner != nil },
            NSAccessibilityCustomAction(name: L("Open in Editor")) { [weak owner] in owner?.openInEditor(); return owner != nil },
            NSAccessibilityCustomAction(name: L("Zoom In")) { [weak owner] in owner?.zoomIn(); return owner != nil },
            NSAccessibilityCustomAction(name: L("Zoom Out")) { [weak owner] in owner?.zoomOut(); return owner != nil },
            NSAccessibilityCustomAction(name: L("Actual Size (100%)")) { [weak owner] in owner?.resetZoom(); return owner != nil },
            NSAccessibilityCustomAction(name: L("Lock and Click Through")) { [weak owner] in owner?.toggleLock(); return owner != nil },
            NSAccessibilityCustomAction(name: L("Close Pin")) { [weak owner] in owner?.closePin(); return owner != nil }
        ])
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = owner?.makeMenu() else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.midX, y: bounds.midY), in: self)
        return true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func draw(_ dirtyRect: NSRect) {
        #if DEBUG
        drawsForTesting += 1
        #endif
        let radius = PinHoverRing.radius
        let shape = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSGraphicsContext.current?.imageInterpolation = .high
        displayImage.draw(in: bounds)
        NSGraphicsContext.restoreGraphicsState()
        // The hover ring, a layer of its own, covers this hairline.
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        border.lineWidth = 1
        NSColor(white: 0, alpha: 0.15).setStroke()
        border.stroke()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        owner?.pointerEntered()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        owner?.pointerExited()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            owner?.dismiss()
            return
        }
        window?.performDrag(with: event)
    }

    /// A middle click closes the pin, as in CleanShot: pressed and released over it.
    private var middleClickStarted = false

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseDown(with: event) }
        middleClickStarted = true
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, middleClickStarted else { return super.otherMouseUp(with: event) }
        middleClickStarted = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { owner?.dismiss() }
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.deltaY
        guard abs(delta) > 0.1 else { return }
        let anchor = window.map { $0.convertPoint(toScreen: event.locationInWindow) }
        guard let owner else { return }
        owner.setZoom(owner.zoomScale * (delta > 0 ? 1.06 : 1 / 1.06), anchor: anchor)
    }

    override func magnify(with event: NSEvent) {
        guard let owner else { return }
        let anchor = window.map { $0.convertPoint(toScreen: event.locationInWindow) }
        owner.setZoom(owner.zoomScale * (1 + event.magnification), anchor: anchor)
    }

    override func keyDown(with event: NSEvent) {
        let command = event.modifierFlags.contains(.command)
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch (command, event.charactersIgnoringModifiers?.lowercased() ?? "", event.keyCode) {
        case (_, _, 53): owner?.dismiss()
        case (true, "c", _): owner?.copyImage()
        case (true, "s", _): owner?.saveImage()
        case (true, "w", _): owner?.dismiss()
        case (true, "l", _): owner?.toggleLock()
        case (true, "e", _): owner?.openInEditor()
        case (true, "0", _): owner?.resetZoom()
        case (true, "=", _), (true, "+", _): owner?.zoomIn()
        case (true, "-", _): owner?.zoomOut()
        case (false, _, 123): owner?.nudge(dx: -step, dy: 0)
        case (false, _, 124): owner?.nudge(dx: step, dy: 0)
        case (false, _, 125): owner?.nudge(dx: 0, dy: -step)
        case (false, _, 126): owner?.nudge(dx: 0, dy: step)
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { owner?.makeMenu() }
}
