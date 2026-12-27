import Cocoa
import ApplicationServices

extension Notification.Name { static let tutorialChanged = Notification.Name("ENShot.TutorialChanged") }

/// Global mouse-up monitoring is read-only. No keyboard input or typed content is recorded.
final class StepRecorder: NSObject {
    static let shared = StepRecorder()
    private(set) var guide = TutorialDocument()
    private var monitor: Any?
    private var session = UUID()
    private var sequence = 0
    private var pending = 0
    private var paused = false
    /// The guide holds as many steps (or screenshot bytes) as it may: recording stays paused.
    private var full = false
    private var finishing = false
    /// Clicks before this system uptime aren't steps: the click that started or resumed recording
    /// may still be releasing in another app (a launcher that opens NeatShot on mouse-down).
    private var pairing = ClickPairing()
    /// The "Recording paused" notice, closed again when recording resumes or ends.
    private weak var problemNotice: HUDPanel?
    private var totalBytes = 0
    private var failures = 0
    /// The guide as it was before "Continue Recording", restored on discard.
    private var original: TutorialDocument?
    private var accumulated: TimeInterval = 0
    private var resumedAt: Date?
    private var ticker: Timer?
    /// Element names found after the screenshot finished, keyed by step.
    private var lateTitles: [UUID: String] = [:]
    private let lookupQueue = DispatchQueue(label: "com.lionheart.enshort.recorder.ax", qos: .userInitiated)
    /// Screenshots are encoded here so the next click is never held up by the last one.
    private let encodeQueue = DispatchQueue(label: "com.lionheart.enshort.recorder.encode", qos: .userInitiated)
    /// The newest guide waiting to be written on `TutorialDocument.saveQueue`. Guarded by `saveLock`.
    private var queuedSave: TutorialDocument?
    private let saveLock = NSLock()
    private var quitCompletions: [(Bool) -> Void] = []
    private var quitSaveInFlight = false
    /// The same capture and save path with injectable I/O for checks; callbacks arrive on main.
    var captureScreen: (NSScreen, @escaping (CGImage?) -> Void) -> Void = { screen, done in
        ScreenCaptureManager.shared.captureScreen(screen, allowsUnfilteredFallback: false) { _, image in done(image) }
    }
    var saveGuide: (TutorialDocument) throws -> Void = { try $0.save() }
    var showUnsavedGuide: (TutorialDocument) -> Void = { TutorialEditorWindow.openUnsaved($0) }
    private(set) lazy var hud: StepRecorderHUD = {
        let hud = StepRecorderHUD()
        hud.onPause = { [weak self] in self?.togglePause() }
        hud.onFinish = { [weak self] in self?.finish() }
        hud.onDiscard = { [weak self] in self?.discard() }
        return hud
    }()

    static let maxSteps = 200
    static let maxBytes = 256 * 1024 * 1024
    static let maxPending = 8

    var isRecording: Bool { monitor != nil }
    var isPaused: Bool { paused }
    var isFull: Bool { full }
    #if DEBUG
    var stateForDiagnostics: (pending: Int, failures: Int) { (pending, failures) }
    #endif

    override init() {
        super.init()
    }

    private var elapsed: TimeInterval { accumulated + (resumedAt.map { Date().timeIntervalSince($0) } ?? 0) }

    /// Starts a new guide, or adds steps to `existing` ("Continue Recording").
    func start(appendingTo existing: TutorialDocument? = nil) {
        guard !AppQuitPreparation.isPreparing else { return }
        if isRecording { hud.show(); return }
        guard !finishing else { return }
        // Why first; the macOS prompt only once the notice's Continue is pressed.
        guard PermissionPrompt.system.isGranted(.screenRecording) else {
            CaptureUI.showScreenRecordingNeeded(asked: false); return
        }
        session = UUID()
        guide = existing ?? TutorialDocument()
        original = existing
        sequence = (guide.steps.map(\.sequence).max() ?? -1) + 1
        pending = 0; failures = 0; paused = false; full = false
        totalBytes = guide.steps.reduce(0) { $0 + $1.imagePNG.count }
        accumulated = 0; resumedAt = Date(); lateTitles = [:]
        pairing.arm()
        // The monitor only sees clicks that went to other apps: clicks on the HUD reach NeatShot instead.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp]) { [weak self] event in
            guard let self, !self.finishing else { return }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if !self.paused { self.pairing.down(button: event.buttonNumber) }
                return
            }
            guard !self.paused, self.pairing.up(button: event.buttonNumber, clickCount: event.clickCount) else { return }
            let location = event.cgEvent.map { ScreenGeometry.flipped($0.location, primaryHeight: ScreenGeometry.primaryHeight) } ?? NSEvent.mouseLocation
            guard !Self.ownWindowTakesClick(at: location) else { return }
            self.recordClick(at: location, style: ClickStyle(type: event.type, flags: event.modifierFlags))
        }
        guard monitor != nil else { CaptureUI.show(CaptureError.captureFailed); return }
        hud.show()
        hud.showHint(appending: existing != nil)
        // Common modes: the timer keeps counting while a menu of NeatShot's is open.
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh(publish: false) }
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
        refresh()
        // "Continue Recording" on a guide that is already full.
        if isOverLimit { becomeFull() }
    }

    @objc func togglePause() {
        guard isRecording, !finishing else { return }
        // A full guide can't take more steps; the notice explains and offers Stop & Edit.
        if full { showFullNotice(); return }
        if paused {
            resumedAt = Date()
            pairing.arm()
            closeProblemNotice()
        } else { accumulated = elapsed; resumedAt = nil }
        paused.toggle()
        refresh()
    }

    /// Pairs the mouse-ups the global monitor sees with their mouse-downs. A click is a step only when
    /// it was pressed after recording was armed (started or resumed): the click that started or resumed
    /// recording, or one held through a pause, isn't. Neither is the second click of a double-click.
    struct ClickPairing {
        private var pressed: Set<Int> = []
        mutating func arm() { pressed.removeAll() }
        mutating func down(button: Int) { pressed.insert(button) }
        /// Whether this mouse-up completes a step.
        mutating func up(button: Int, clickCount: Int) -> Bool {
            pressed.remove(button) != nil && clickCount < 2
        }
    }

    /// Whether NeatShot's own window (the HUD, a pin, a notice) took a click at `point` (AppKit global).
    /// The global monitor shouldn't see those at all; this keeps them out even if it does. Another app's
    /// window in front (a menu over the HUD) took the click, and click-through windows (the ripple) don't count.
    static func ownWindowTakesClick(at point: NSPoint) -> Bool {
        let candidates = NSApp.windows.filter { $0.isVisible && !$0.ignoresMouseEvents && $0.alphaValue > 0.01 && NSMouseInRect(point, $0.frame, false) }
        guard !candidates.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        let ours = Dictionary(NSApp.windows.map { ($0.windowNumber, $0) }, uniquingKeysWith: { first, _ in first })
        let quartz = ScreenGeometry.flipped(point, primaryHeight: ScreenGeometry.primaryHeight)
        // Front to back: the first window under the point that takes clicks got this one.
        for info in list {
            guard let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) }),
                  bounds.contains(quartz) else { continue }
            // Owned by NeatShot's process: also its menus and status item, which aren't in NSApp.windows.
            guard info[kCGWindowOwnerPID as String] as? Int32 == ProcessInfo.processInfo.processIdentifier else { return false }
            if let number = info[kCGWindowNumber as String] as? Int, ours[number]?.ignoresMouseEvents == true { continue }
            return true
        }
        return false
    }

    /// Updates the HUD and, on state changes, the menu bar icon.
    private func refresh(publish: Bool = true) {
        hud.update(elapsed: elapsed, steps: guide.steps.count, paused: paused, saving: pending, finishing: finishing, full: full)
        // A screen recording made meanwhile has the menu bar until it ends; it then asks for `activity` again.
        guard publish, let activity else { return }
        if case .screenRecording = ActivityMonitor.shared.current { return }
        ActivityMonitor.shared.current = activity
    }

    /// What the menu bar shows for this recording; nil when none is running.
    var activity: CaptureActivity? {
        guard isRecording || finishing else { return nil }
        // A shifted start keeps the menu bar timer equal to the recorded time, excluding pauses.
        return .recording(startedAt: Date(timeIntervalSinceNow: -elapsed), steps: guide.steps.count, paused: paused)
    }

    private func pauseForProblem(_ title: String, _ message: String) {
        if !paused { accumulated = elapsed; resumedAt = nil; paused = true }
        refresh()
        problemNotice = NoticeCenter.shared.show(Notice(style: .warning, title: title, message: message,
            actions: [NoticeAction(title: L("Finish"), handler: { [weak self] in self?.finish() }),
                      NoticeAction(title: L("Resume"), isPrimary: true, handler: { [weak self] in if self?.paused == true { self?.togglePause() } })],
            key: "recorder.problem"))
    }

    private func closeProblemNotice() {
        if let problemNotice { NoticeCenter.shared.dismiss(problemNotice) }
        problemNotice = nil
    }

    /// The guide can't take another step: the steps recorded and still being saved fill it.
    private var isOverLimit: Bool { guide.steps.count + pending >= Self.maxSteps || totalBytes >= Self.maxBytes }

    /// Stops taking clicks for good: the HUD shows "Guide full" and only Stop & Edit remains.
    private func becomeFull() {
        guard !full else { return }
        if !paused { accumulated = elapsed; resumedAt = nil; paused = true }
        full = true
        refresh()
        showFullNotice()
    }

    private func showFullNotice() {
        // Large screenshots can fill a guide before it has the most steps.
        let message = guide.steps.count + pending >= Self.maxSteps
            ? L("A guide holds up to %d steps. Stop and edit this one, then start a new recording to keep going.", Self.maxSteps)
            : L("This guide's screenshots have reached the size limit. Stop and edit this one, then start a new recording to keep going.")
        problemNotice = NoticeCenter.shared.show(Notice(style: .warning, title: L("This guide is full"), message: message,
            actions: [NoticeAction(title: L("Stop & Edit"), isPrimary: true, handler: { [weak self] in self?.finish() })],
            key: "recorder.problem"))
    }

    private func recordClick(at globalPoint: NSPoint, style: ClickStyle) {
        // A click on a display's top row (a menu at the top edge) lies on the frame's top edge.
        let screens = NSScreen.screens
        guard let index = ScreenGeometry.displayIndex(containing: globalPoint, in: screens.map(\.frame)) else { return }
        let screen = screens[index]
        if isOverLimit { becomeFull(); return }
        guard pending < Self.maxPending else {
            pauseForProblem(L("Recording paused"), L("Clicks came faster than screenshots could be saved, so your last click wasn't recorded. Resume when you're ready."))
            return
        }
        ClickRipple.show(at: globalPoint, color: guide.markerNSColor, number: guide.steps.count + pending + 1, rightClick: style.rightClick)
        let local = NSPoint(x: globalPoint.x - screen.frame.minX, y: globalPoint.y - screen.frame.minY)
        // Window 0 is the whole-screen fallback, not an app's window (menu bar, Dock, desktop).
        let target = ScreenCaptureManager.shared.detectOnScreenWindows(for: screen).first { $0.windowID != 0 && NSMouseInRect(local, $0.frame, false) }
        let region = target?.frame ?? NSRect(origin: .zero, size: screen.frame.size)
        let displaySize = screen.frame.size
        let appName = target.flatMap { $0.ownerName.isEmpty ? nil : $0.ownerName }
        let windowTitle = target?.title.isEmpty == false ? target?.title : nil
        let screenPoint = NSPoint(x: local.x, y: screen.frame.height - local.y)
        let fallback = Self.title(style: style, app: appName, point: screenPoint)
        let stepID = UUID()
        let number = sequence; sequence += 1; pending += 1
        let id = session; let date = Date()
        refresh(publish: false)
        lookUpElementName(at: globalPoint, for: stepID, fallback: fallback, session: id) { name, role in
            Self.title(style: style, name: name, role: role, app: appName, point: screenPoint)
        }
        // The HUD, the ripple and the step card are on screen: a capture that can't leave them out is a failed step.
        captureScreen(screen) { [weak self] cg in
            guard let self, self.session == id else { return }
            let image = cg.flatMap { ScreenGeometry.crop($0, to: region, displaySize: displaySize) }
            // Encoding a large window takes a while; the main thread stays free for the next click.
            self.encodeQueue.async {
                let png = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
                // The step card's thumbnail, made here rather than by decoding the PNG again on the main thread.
                let thumbnail = image.flatMap { TutorialThumbnails.downscaled($0) }
                DispatchQueue.main.async {
                    guard self.session == id else { return }
                    defer {
                        self.pending -= 1
                        if self.finishing && self.pending == 0 { self.presentFinished() } else {
                            // The step just saved may have filled the guide: say so now, not after a click that is lost.
                            if !self.finishing, self.isOverLimit { self.becomeFull() }
                            self.refresh()
                        }
                    }
                    guard let png else {
                        self.lateTitles.removeValue(forKey: stepID)
                        self.failures += 1
                        if !self.finishing {
                            self.pauseForProblem(L("A step couldn't be captured"), L("NeatShot couldn't save the screenshot for your last click. Check Screen Recording permission, then resume."))
                        }
                        return
                    }
                    let title = self.lateTitles.removeValue(forKey: stepID) ?? fallback
                    let step = TutorialStep(id: stepID, sequence: number, createdAt: date, title: title, imagePNG: png, logicalSize: region.size,
                        clickPoint: NSPoint(x: local.x - region.minX, y: local.y - region.minY), isRightClick: style.rightClick,
                        modifiers: style.modifiers.isEmpty ? nil : style.modifiers, appName: appName, windowTitle: windowTitle, screenPoint: screenPoint)
                    self.totalBytes += png.count
                    self.guide.steps.append(step); self.guide.steps.sort { $0.sequence < $1.sequence }
                    self.saveInBackground()
                    let index = self.guide.steps.firstIndex { $0.id == stepID } ?? self.guide.steps.count - 1
                    self.hud.showStep(number: index + 1, title: step.title, source: appName,
                                      thumbnail: TutorialThumbnails.image(for: step, color: self.guide.markerNSColor, downscaled: thumbnail))
                }
            }
        }
    }

    // MARK: Saving

    /// Writes the guide off the main thread; saves asked for while one is waiting are merged into it.
    /// Encoding a guide with many screenshots takes long enough to delay the next click's screenshot.
    private func saveInBackground() {
        saveLock.lock()
        let waiting = queuedSave != nil
        queuedSave = guide
        saveLock.unlock()
        guard !waiting else { return }
        let id = session
        TutorialDocument.saveQueue.async { [weak self] in
            guard let self else { return }
            self.saveLock.lock()
            let snapshot = self.queuedSave
            self.queuedSave = nil
            self.saveLock.unlock()
            do { if let snapshot { try self.saveGuide(snapshot) } } catch {
                DispatchQueue.main.async { self.saveFailed(error, session: id) }
            }
        }
    }

    /// Drops saves that haven't started and waits for one being written, so nothing is written after this.
    private func cancelPendingSaves() {
        saveLock.lock(); queuedSave = nil; saveLock.unlock()
        TutorialDocument.saveQueue.sync {}
    }

    private func saveFailed(_ error: Error, session id: UUID) {
        guard session == id, isRecording else { CaptureUI.show(error); return }
        failures += 1
        pauseForProblem(L("A step couldn't be captured"), error.localizedDescription)
    }

    /// How a step was clicked: its button and the modifier keys held.
    struct ClickStyle: Equatable {
        var rightClick: Bool
        /// Keys held during a left click, as glyphs in the menu order ("⌥⇧⌘"). Control-click is a right click.
        var modifiers = ""

        init(rightClick: Bool, modifiers: String = "") {
            self.rightClick = rightClick; self.modifiers = modifiers
        }

        init(type: NSEvent.EventType, flags: NSEvent.ModifierFlags) {
            let flags = flags.intersection(.deviceIndependentFlagsMask)
            // Control-click opens the context menu, like a right click.
            rightClick = type == .rightMouseUp || type == .rightMouseDown || flags.contains(.control)
            var glyphs = ""
            if !rightClick {
                if flags.contains(.option) { glyphs += "⌥" }
                if flags.contains(.shift) { glyphs += "⇧" }
                if flags.contains(.command) { glyphs += "⌘" }
            }
            modifiers = glyphs
        }
    }

    static func fallbackTitle(rightClick: Bool, app: String?, point: NSPoint) -> String {
        title(style: ClickStyle(rightClick: rightClick), app: app, point: point)
    }

    /// A step's title: the clicked control's name ("Click “New Account”"), else its kind in the app
    /// ("Click the text field in Safari"), else the app or the position. Modifier keys are named ("⌘-click").
    static func title(style: ClickStyle, name: String? = nil, role: String? = nil, app: String?, point: NSPoint) -> String {
        let keys = style.modifiers
        if let name, !name.isEmpty {
            if style.rightClick { return L("Right-click “%@”", name) }
            return keys.isEmpty ? L("Click “%@”", name) : L("%@-click “%@”", keys, name)
        }
        if let app, !app.isEmpty {
            if let role, !role.isEmpty {
                if style.rightClick { return L("Right-click the %@ in %@", role, app) }
                return keys.isEmpty ? L("Click the %@ in %@", role, app) : L("%@-click the %@ in %@", keys, role, app)
            }
            if style.rightClick { return L("Right-click in %@", app) }
            return keys.isEmpty ? L("Click in %@", app) : L("%@-click in %@", keys, app)
        }
        let x = Int(point.x.rounded()), y = Int(point.y.rounded())
        if style.rightClick { return L("Right-click at (%d, %d)", x, y) }
        return keys.isEmpty ? L("Click at (%d, %d)", x, y) : L("%@-click at (%d, %d)", keys, x, y)
    }

    // MARK: Element names

    /// Names the clicked control ("Click “New Account”") or its kind when NeatShot may read the interface.
    /// The lookup runs in the background; `title` composes the result on the main thread (it reads localized text).
    private func lookUpElementName(at globalPoint: NSPoint, for stepID: UUID, fallback: String, session id: UUID,
                                   title: @escaping (_ name: String?, _ role: String?) -> String) {
        guard AXIsProcessTrusted() else { return }
        let point = ScreenGeometry.flipped(globalPoint, primaryHeight: ScreenGeometry.primaryHeight)
        lookupQueue.async { [weak self] in
            let element = Self.element(at: point)
            guard element.name != nil || element.role != nil else { return }
            DispatchQueue.main.async {
                guard let self, self.session == id else { return }
                let title = title(element.name, element.role)
                guard title != fallback else { return }
                if let index = self.guide.steps.firstIndex(where: { $0.id == stepID }) {
                    guard self.guide.steps[index].title == fallback else { return }
                    self.guide.steps[index].title = title
                    self.saveInBackground()
                } else if self.pending > 0 {
                    self.lateTitles[stepID] = title
                }
            }
        }
    }

    /// One element on the accessibility path from the clicked element up to (not including) its window.
    struct AXNode {
        var role: String
        var subrole = ""
        /// Inside editable web content (contenteditable), where any text may have been typed.
        var inEditableContent = false
        /// A short, trimmed string attribute, or nil.
        var text: (String) -> String? = { _ in nil }
    }

    /// The visible name and the kind ("button", localized by the system) of the accessibility element at `point`
    /// (global, top-left origin).
    static func element(at point: CGPoint) -> (name: String?, role: String?) {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, var element = hit else { return (nil, nil) }
        func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
            var result: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
        }
        func string(_ element: AXUIElement, _ attribute: String) -> String? {
            guard let text = value(element, attribute) as? String else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
            return trimmed.isEmpty || trimmed.count > 80 ? nil : trimmed
        }
        var chain: [AXNode] = []
        for _ in 0..<8 {
            let role = string(element, kAXRoleAttribute) ?? ""
            if role == kAXWindowRole || role == kAXApplicationRole { break }
            let current = element
            chain.append(AXNode(role: role, subrole: string(element, kAXSubroleAttribute) ?? "",
                                inEditableContent: value(element, "AXEditableAncestor") != nil, text: { string(current, $0) }))
            guard let parent = value(element, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
        }
        return (name(along: chain), role(along: chain))
    }

    /// Names the clicked control from its accessibility path. Never reads text the user typed into
    /// fields or editable content, or anything from a secure field; a window's title isn't what was clicked.
    static func name(along chain: [AXNode]) -> String? {
        if chain.contains(where: { $0.subrole == kAXSecureTextFieldSubrole }) { return nil }
        // Text in or under a field may have been typed (web text areas expose it as static text):
        // name the field by its label only.
        let fields: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
        if let field = chain.first(where: { fields.contains($0.role) }) {
            return [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute].lazy.compactMap(field.text).first
        }
        if chain.contains(where: \.inEditableContent) { return nil }
        for node in chain.prefix(4) {
            var candidates = [kAXTitleAttribute, kAXDescriptionAttribute]
            if node.role == kAXStaticTextRole { candidates.append(kAXValueAttribute) }
            candidates.append(kAXHelpAttribute)
            if let name = candidates.lazy.compactMap(node.text).first { return name }
        }
        return nil
    }

    /// What kind of control was clicked, for a step without a name: the system's description of its role
    /// ("button", "text field"), which never contains what was typed. Containers name nothing.
    static func role(along chain: [AXNode]) -> String? {
        let controls: Set<String> = [kAXButtonRole, "AXLink", kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, kAXCheckBoxRole,
                                     kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXMenuItemRole, kAXMenuBarItemRole,
                                     kAXSliderRole, kAXIncrementorRole, kAXDisclosureTriangleRole, kAXColorWellRole]
        let content: Set<String> = [kAXImageRole, kAXCellRole, kAXRowRole]
        let near = chain.prefix(3)
        let node = near.first { controls.contains($0.role) } ?? near.first { content.contains($0.role) }
        return node.flatMap { $0.text(kAXRoleDescriptionAttribute) }
    }

    // MARK: Finishing

    func finish() { stop() }

    /// Stops accepting clicks, then waits for every accepted screenshot to be encoded and the complete guide to
    /// be written. Nothing waits synchronously on main: capture and encode completions also arrive there.
    func prepareForQuit(_ completion: @escaping (Bool) -> Void) {
        guard isRecording || finishing || pending > 0 else { completion(true); return }
        quitCompletions.append(completion)
        guard !quitSaveInFlight else { return }
        stop()
    }

    #if DEBUG
    /// Exercises a real delayed capture and encoder without requesting permissions or installing a global monitor.
    func recordClickForTesting(at point: NSPoint) { recordClick(at: point, style: ClickStyle(rightClick: false)) }
    #endif

    @objc func stop() {
        guard isRecording || finishing || pending > 0 else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        accumulated = elapsed; resumedAt = nil
        ticker?.invalidate(); ticker = nil
        finishing = true
        closeProblemNotice()
        if pending == 0 { presentFinished() } else { refresh() }
    }

    /// Stops and deletes this session's steps after confirmation.
    func discard() {
        guard isRecording else { return }
        let added = guide.steps.count - (original?.steps.count ?? 0) + pending
        if added > 0 {
            let confirmed = CaptureUI.confirm(L("Discard this recording?"),
                message: L("The steps recorded in this session will be deleted. This can't be undone."), confirmTitle: L("Discard"))
            guard confirmed, isRecording else { return }
        }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        ticker?.invalidate(); ticker = nil
        session = UUID(); pending = 0; finishing = false; full = false; lateTitles = [:]
        closeProblemNotice()
        // A save still being written would otherwise bring the discarded steps back.
        cancelPendingSaves()
        let original = self.original
        if let original { try? original.save() } else if FileManager.default.fileExists(atPath: guide.fileURL.path) {
            try? TutorialLibrary.delete(guide.id)
        }
        guide = original ?? TutorialDocument()
        self.original = nil
        hud.hide()
        endActivity()
        Toast.show(L("Recording discarded"), symbol: "trash")
        // Continue Recording hid this guide's editor; bring it back as it was.
        if let original { TutorialEditorWindow.open(original, reload: true) }
    }

    private func endActivity() {
        if case .recording = ActivityMonitor.shared.current { ActivityMonitor.shared.current = .idle }
    }

    private func presentFinished() {
        guard quitCompletions.isEmpty else {
            guard !quitSaveInFlight else { return }
            quitSaveInFlight = true
            // The queued autosaves run first; this last snapshot includes all captures that were still pending
            // when Quit was pressed. Keep the recorder finishing until its result has reached main.
            session = UUID(); lateTitles = [:]
            hud.hide(); endActivity()
            let snapshot = guide, save = saveGuide
            TutorialDocument.saveQueue.async {
                let result = Result { if !snapshot.steps.isEmpty { try save(snapshot) } }
                DispatchQueue.main.async {
                    self.finishing = false; self.full = false; self.original = nil
                    self.quitSaveInFlight = false
                    let allowed: Bool
                    switch result {
                    case .success: allowed = true
                    case .failure(let error):
                        allowed = false
                        self.showUnsavedGuide(snapshot)
                        CaptureUI.show(error)
                    }
                    let done = self.quitCompletions; self.quitCompletions = []
                    done.forEach { $0(allowed) }
                }
            }
            return
        }
        finishing = false
        full = false
        // The editor owns the guide from here: element names that arrive later must not change or save it.
        session = UUID(); lateTitles = [:]
        TutorialDocument.saveQueue.sync {}
        hud.hide()
        endActivity()
        original = nil
        if guide.steps.isEmpty {
            Toast.show(L("No steps were recorded"), symbol: "record.circle")
        } else {
            TutorialEditorWindow.open(guide, reload: true)
        }
    }
}
