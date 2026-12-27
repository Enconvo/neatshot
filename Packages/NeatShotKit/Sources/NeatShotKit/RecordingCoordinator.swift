import Cocoa
import AVFoundation
import Carbon

/// Outstanding media exports and their follow-up file writes. Count through completion, so work started by a
/// completion belongs to the same drain. Enter/leave are thread-safe; idle callbacks always run on main.
enum MediaWork {
    private static let group = DispatchGroup()
    private static let lock = NSLock()
    private static var count = 0

    static var hasPending: Bool { lock.lock(); defer { lock.unlock() }; return count > 0 }

    /// The returned closure must be called once, after the caller's completion has returned.
    static func begin() -> () -> Void {
        lock.lock(); count += 1; group.enter(); lock.unlock()
        return {
            lock.lock(); count -= 1; group.leave(); lock.unlock()
        }
    }

    static func whenIdle(_ body: @escaping () -> Void) {
        group.notify(queue: .main) {
            if hasPending { whenIdle(body) } else { body() }
        }
    }
}

/// The ordinary Quit path. Recorders and a scrolling capture finish first, guide editors save next, then asynchronous deliveries drain.
/// Its seams let checks delay each phase without terminating the test application.
final class AppQuitPreparation {
    typealias Prepare = (@escaping (Bool) -> Void) -> Void
    private static var activeCount = 0
    static var isPreparing: Bool { activeCount > 0 }
    private let finishRecording: Prepare
    private let finishSteps: Prepare
    private let finishScrolling: Prepare
    private let saveGuides: Prepare
    private let projectsSaved: () -> Bool
    private var completions: [(Bool) -> Void] = []

    init(finishRecording: @escaping Prepare = { RecordingCoordinator.shared.prepareForQuit($0) },
         finishSteps: @escaping Prepare = { StepRecorder.shared.prepareForQuit($0) },
         finishScrolling: @escaping Prepare = { ScrollCaptureController.shared.prepareForQuit($0) },
         saveGuides: @escaping Prepare = { TutorialEditorWindow.prepareAllForQuit($0) },
         projectsSaved: @escaping () -> Bool = { !ProjectEditorController.hasUnsavedChanges && !TutorialEditorWindow.hasUnsavedChanges }) {
        self.finishRecording = finishRecording; self.finishSteps = finishSteps; self.finishScrolling = finishScrolling
        self.saveGuides = saveGuides; self.projectsSaved = projectsSaved
    }

    func prepare(_ completion: @escaping (Bool) -> Void) {
        completions.append(completion)
        guard completions.count == 1 else { return }
        Self.activeCount += 1
        var left = 3, allowed = true
        let recorderFinished: (Bool) -> Void = { [self] success in
            allowed = allowed && success
            left -= 1
            guard left == 0 else { return }
            saveGuides { [self] saved in waitForWork(allowed: allowed && saved) }
        }
        finishRecording(recorderFinished)
        finishSteps(recorderFinished)
        finishScrolling(recorderFinished)
    }

    private func waitForWork(allowed: Bool) {
        MediaWork.whenIdle { [self] in
            CaptureWork.whenIdle { [self] in
                // A completion or an earlier idle waiter may have queued more work on either pipeline.
                if MediaWork.hasPending || CaptureWork.pendingCount > 0 { waitForWork(allowed: allowed); return }
                let result = allowed && projectsSaved()
                let done = completions; completions = []
                Self.activeCount -= 1
                done.forEach { $0(result) }
            }
        }
    }
}

/// Shortcuts that work in any app while a screen recording runs. They are registered only then, so the keys are free
/// the rest of the time; a combination the system or another app holds is left out.
final class RecordingHotKeys {
    private static let signature = OSType(0x4E535248) // 'NSRH'
    private static var handler: EventHandlerRef?
    private static var actions: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 0
    #if DEBUG
    /// Checks register nothing with the system and press keys with `pressForTesting`.
    static var registersWithSystem = true
    /// Combinations "another app holds", refused as RegisterEventHotKey refuses them.
    static var refusedForTesting: Set<KeyCombo> = []
    #endif
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private(set) var registered: [KeyCombo: UInt32] = [:]

    /// The Record Screen shortcut stops; with ⇧ added it pauses and resumes. nil when that shortcut has ⇧ already, or
    /// another NeatShot action uses the combination.
    static func pauseShortcut(stop: KeyCombo?, others: [KeyCombo]) -> KeyCombo? {
        guard let stop, stop.modifiers & UInt32(shiftKey) == 0 else { return nil }
        let pause = KeyCombo(keyCode: stop.keyCode, modifiers: stop.modifiers | UInt32(shiftKey))
        return others.contains(pause) ? nil : pause
    }

    /// False when the system refused `combo`.
    @discardableResult
    func register(_ combo: KeyCombo, _ action: @escaping () -> Void) -> Bool {
        guard registered[combo] == nil else { return false }
        Self.nextID &+= 1
        let id = Self.nextID
        #if DEBUG
        if Self.refusedForTesting.contains(combo) { return false }
        if !Self.registersWithSystem {
            Self.actions[id] = action
            registered[combo] = id
            return true
        }
        #endif
        Self.installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        Self.actions[id] = action
        registered[combo] = id
        return true
    }

    func unregisterAll() {
        for (id, ref) in refs { UnregisterEventHotKey(ref); Self.actions[id] = nil }
        for id in registered.values { Self.actions[id] = nil }
        refs.removeAll()
        registered.removeAll()
    }

    deinit { unregisterAll() }

    #if DEBUG
    func pressForTesting(_ combo: KeyCombo) { registered[combo].flatMap { Self.actions[$0] }?() }
    #endif

    private static func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, eventRef, _ -> OSStatus in
            guard let eventRef else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(eventRef, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            // NeatShot's other shortcuts go on to `HotKeyManager`.
            guard status == noErr, hotKeyID.signature == RecordingHotKeys.signature else { return OSStatus(eventNotHandledErr) }
            let id = hotKeyID.id
            DispatchQueue.main.async { RecordingHotKeys.actions[id]?() }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, nil, &handler)
    }
}

/// Runs a screen recording from the selection to history: the selection overlay and its setup bar, the
/// countdown, the engine and everything on screen while it records, and what happens with the file.
///
/// Entry points: `begin(format:)` (menus, Home, the mode bar) and `toggle()` (the Record Screen shortcut, which
/// also stops a recording).
final class RecordingCoordinator {
    static let shared = RecordingCoordinator()

    enum State: Equatable {
        case idle
        /// The selection overlay is open.
        case selecting
        /// Seconds left before recording starts.
        case countdown(Int)
        /// Waiting for the engine to start.
        case starting
        case recording
        case paused
        /// Stopped; waiting for the file.
        case finishing
    }

    private(set) var state: State = .idle { didSet { if state != oldValue { stateChanged(from: oldValue) } } }
    /// Identifies the recording lifecycle currently running (from countdown/start through finishing); nil when idle.
    private(set) var operationID: UUID?
    /// A recording a host app opened (`EmbeddedCapture`): its pen and its finished-recording hand-off.
    var embedded: EmbeddedRecording?
    let settings: AppSettings
    /// The options of the recording being set up or made.
    private(set) var options: RecordingOptions
    private(set) var target: RecordingTarget?
    /// What was chosen in the selection overlay, kept for the next one once it is being recorded.
    private var chosenSource: RecordingLastSource?

    // MARK: Seams (replaced by checks, or by the parts that land later)

    /// Asks before throwing away a recording longer than `discardConfirmationAfter`.
    var confirmDiscard: (TimeInterval) -> Bool = { _ in
        CaptureUI.confirm(L("Discard this recording?"), message: L("What was recorded so far will be deleted."), confirmTitle: L("Discard"))
    }
    static let discardConfirmationAfter: TimeInterval = 10
    /// Asks before Restart throws away a recording longer than `discardConfirmationAfter`.
    var confirmRestart: (TimeInterval) -> Bool = { _ in
        CaptureUI.confirm(L("Restart this recording?"), message: L("What was recorded so far will be deleted, and the countdown starts again."),
                          confirmTitle: L("Restart"))
    }
    /// Shows a recording that was just added to history.
    var presentRecording: (CaptureEntry) -> Void = { entry in
        QuickCapturePanel.shared.presentRecording(entry)
        NotificationCenter.default.post(name: .captureCompleted, object: entry.id)
    }
    /// Opens a recording in the video editor.
    var openRecording: (UUID) -> Void = { RecordingActions.edit($0) }
    /// Saves a copy into the recordings folder (Settings › Recording › after recording), from the history it was added to.
    var saveRecording: (UUID, AppSettings) -> Void = { id, settings in
        RecordingActions.saveToFolder(id, store: RecordingServices.history, settings: settings) { result in
            if case .failure(let error) = result { CaptureUI.show(error) }
        }
    }
    /// Puts the recording on the clipboard.
    var copyRecording: (UUID, AppSettings) -> Void = { id, settings in
        RecordingActions.copy(id, store: RecordingServices.history, settings: settings) { error in if let error { CaptureUI.show(error) } }
    }
    /// What the menu bar shows once this recording ends: a guide still being recorded.
    var otherActivity: () -> CaptureActivity? = { StepRecorder.shared.activity }
    /// Tells VoiceOver what changed: the controls never take focus, so it wouldn't hear it otherwise.
    var announce: (String) -> Void = { message in
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    /// Converts a finished MP4 into a GIF, reporting progress (0…1); nil uses `VideoExport.gif` at the recording's frame
    /// rate (at most 15 fps).
    var convertToGIF: ((URL, @escaping (Double) -> Void, @escaping (Result<URL, Error>) -> Void) -> Void)?
    /// How long saving may take before the finishing card shows: a quick save shows nothing.
    var finishingCardDelay: TimeInterval = 0.3
    /// Where a recorded window is now.
    var locateWindow: (CGWindowID) -> RecordedWindowState = { RecordedWindowState.locate($0) }
    /// Whether a password field has the keyboard, so keys aren't noted at all.
    var isSecureInput: () -> Bool = { IsSecureEventInputEnabled() }
    /// How often a recorded window is looked for: often enough that the video follows a drag closely.
    static let followInterval: TimeInterval = 0.05

    private func exportGIF(_ source: URL, progress: @escaping (Double) -> Void, done: @escaping (Result<URL, Error>) -> Void) {
        if let convertToGIF { convertToGIF(source, progress, done); return }
        let fps = options.framesPerSecond >= 30 ? 15 : options.framesPerSecond
        VideoExport.gif(from: source, edit: VideoEdit(), framesPerSecond: fps, resolution: .original,
                        to: VideoExport.temporaryURL(extension: "gif"), progress: progress, completion: done)
    }

    // MARK: Windows

    private var overlayPanel: OverlayPanel?
    private(set) var overlayView: RecordingSelectionView?
    private var screenObserver: NSObjectProtocol?
    /// While Full Screen is chosen, the pointer moving to another display takes the selection there.
    private var pointerMonitors: [Any] = []
    private var countdownPanel: HUDPanel?
    private(set) var countdownView: RecordingCountdownView?
    private var countdownTimer: Timer?
    private(set) var frameWindow: RecordingChromeWindow?
    private(set) var pillWindow: HUDPanel?
    private(set) var pill: RecordingControlPill?
    private(set) var clickRings: RecordingClickRings?
    private(set) var keystrokeHUD: RecordingKeystrokeHUD?
    private(set) var camera: RecordingCameraBubble?
    private var keyTap: KeystrokeTap?
    private var clickMonitor: Any?
    private var microphoneObserver: NSObjectProtocol?
    private var tick: Timer?
    private var hideNote: DispatchWorkItem?
    private var engine: RecordingEngine?
    private var quitCompletions: [(Bool) -> Void] = []
    private var finishingPanel: HUDPanel?
    private(set) var finishingView: RecordingFinishingView?
    private var finishingWork: DispatchWorkItem?
    /// Where the controls were when recording stopped: the finishing card takes their place.
    private var finishingAnchor: NSRect?
    /// The GIF's progress, for a card that shows after the conversion began.
    private var finishingProgress: Double?
    /// The pause shortcut while recording (`RecordingHotKeys`).
    let hotKeys = RecordingHotKeys()
    private(set) var pauseShortcut: KeyCombo?
    /// Markers added to the recording in progress.
    private(set) var markerCount = 0
    private var windowTimer: Timer?
    /// The recorded window's frame when it was first followed, and the recorded area then.
    private var followStart: (window: CGRect, area: CGRect)?

    init(settings: AppSettings = .shared) {
        self.settings = settings
        options = settings.recordingOptions
    }

    /// Time recorded so far, pauses excluded.
    var elapsed: TimeInterval { engine?.elapsed ?? 0 }
    var isActive: Bool { state != .idle }

    // MARK: Entry points

    /// Opens the selection overlay on `screen` (the display under the pointer when nil). `format` overrides the
    /// last used format. `restoringLastSource` chooses what the last recording recorded; Record Screen in the
    /// screenshot overlay passes false, so it opens in pick mode and a click picks a window as it did there.
    func begin(format: RecordingFormat? = nil, on screen: NSScreen? = nil, restoringLastSource: Bool = true) {
        guard !AppQuitPreparation.isPreparing, state == .idle, !ScreenshotCoordinator.shared.isCapturing else { return }
        guard RecordingAccess.screenRecording() else {
            CaptureUI.showScreenRecordingNeeded()
            return
        }
        guard let screen = screen.flatMap({ screen in NSScreen.screens.first { $0 == screen } })
                ?? ScreenshotCoordinator.screen(containing: NSEvent.mouseLocation) else { return }
        // A screenshot still counting down would open its overlay over this one.
        ScreenshotCoordinator.shared.cancelDelay()
        presentSelection(on: screen, windows: ScreenCaptureManager.shared.detectOnScreenWindows(for: screen), format: format,
                         restoringLastSource: restoringLastSource)
    }

    /// Records `target` without the selection overlay (an AI assistant asked, see `MCPToolbox`). The countdown, frame
    /// and controls are the usual ones, so the user always sees it and can stop it. False when anything else is underway.
    @discardableResult
    func start(_ target: RecordingTarget, options: RecordingOptions) -> Bool {
        guard !AppQuitPreparation.isPreparing, state == .idle, !ScreenshotCoordinator.shared.isCapturing else { return false }
        ScreenshotCoordinator.shared.cancelDelay()
        RecordingLatency.begin(.start)
        self.options = options
        self.target = target
        chosenSource = nil
        let opID = UUID()
        operationID = opID
        state = .countdown(max(0, options.countdown))
        showNotes(on: NSScreen.screens.first { $0.frame.intersects(target.rect) })
        checkDevice(.audio, operationID: opID) { [weak self] in
            self?.checkDevice(.video, operationID: opID) { [weak self] in
                guard let self, self.operationID == opID else { return }
                self.beginCountdown()
            }
        }
        return true
    }

    /// The Record Screen shortcut: opens the overlay, starts what is set up, or stops the recording.
    func toggle() {
        switch state {
        // Over the screenshot overlay the shortcut does what the mode bar's Record Screen does.
        case .idle where ScreenshotCoordinator.shared.isShowingOverlay: ScreenshotCoordinator.shared.switchToScreenRecording()
        case .idle: begin()
        case .selecting:
            if overlayView?.target != nil { overlayView?.start() } else { cancelSelection() }
        case .countdown: startNow()
        case .recording, .paused: stop()
        case .starting, .finishing: break
        }
    }

    // MARK: Selection

    func presentSelection(on screen: NSScreen, windows: [DetectedWindow], format: RecordingFormat? = nil,
                          restoringLastSource: Bool = true) {
        guard !AppQuitPreparation.isPreparing, state == .idle else { return }
        options = settings.recordingOptions
        if let format, format != options.format {
            options.format = format
            settings.recordingOptions = options
        }
        openSelection(on: screen, windows: windows)
        if restoringLastSource { overlayView?.restore(settings.recordingLastSource) }
        state = .selecting
        showNotes(on: screen)
        // Once the overlay is up: opening the camera and loading the encoder don't hold it up.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.state == .selecting else { return }
            self.refreshCameraPreview()
            RecordingServices.warmUp(self.options)
        }
    }

    /// Full Screen follows the pointer to another display: the overlay moves there, with the whole of it selected.
    func moveFullScreenSelection(to screen: NSScreen) {
        guard state == .selecting, let view = overlayView, view.targetKind == .fullScreen, view.screenFrame != screen.frame else { return }
        closeOverlay()
        openSelection(on: screen, windows: ScreenCaptureManager.shared.detectOnScreenWindows(for: screen))
        overlayView?.choose(.fullScreen)
    }

    /// The display Full Screen should select for a pointer at `pointer`: nil while it's still on `current`.
    static func fullScreenDisplay(pointer: NSPoint, screens: [NSRect], current: NSRect) -> NSRect? {
        guard !NSMouseInRect(pointer, current, false), let next = screens.first(where: { NSMouseInRect(pointer, $0, false) }) else { return nil }
        return next
    }

    private func pointerMoved() {
        guard let view = overlayView, view.targetKind == .fullScreen,
              let frame = Self.fullScreenDisplay(pointer: NSEvent.mouseLocation, screens: NSScreen.screens.map(\.frame), current: view.screenFrame),
              let screen = NSScreen.screens.first(where: { $0.frame == frame }) else { return }
        moveFullScreenSelection(to: screen)
    }

    private func openSelection(on screen: NSScreen, windows: [DetectedWindow]) {
        let panel = OverlayPanel(screen: screen)
        // The screen stays live under the overlay, unlike a screenshot's frozen image.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        let view = RecordingSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size), screenFrame: screen.frame, displayID: displayID,
                                          backingScale: screen.backingScaleFactor, windows: windows, options: options,
                                          keystrokesAllowed: RecordingAccess.inputMonitoring())
        view.onStart = { [weak self] target in self?.prepare(target) }
        view.onCancel = { [weak self] in self?.cancelSelection() }
        view.onSelectionChange = { [weak self] in self?.refreshCameraPreview() }
        view.onSwitchMode = { [weak self] mode in
            self?.cancelSelection()
            NeatShotHost.capture(mode)
        }
        view.onRecordSteps = { [weak self] in
            self?.cancelSelection()
            StepRecorder.shared.start()
        }
        view.setupBar.onChange = { [weak self] options in
            guard let self else { return }
            self.options = options
            self.settings.recordingOptions = options
            self.refreshCameraPreview()
            RecordingServices.warmUp(options)
        }
        view.setupBar.opensEditor = settings.recordingOpensEditor
        view.setupBar.onToggleEditor = { [weak self] opens in self?.settings.recordingOpensEditor = opens }
        view.setupBar.showsNotes = settings.recordingNotes.isShown
        view.setupBar.onToggleNotes = { [weak self] shown in self?.setNotesShown(shown) }
        view.setupBar.onAllowKeystrokes = { [weak self] in self?.allowKeystrokes() }
        view.setupBar.onOpenSettings = { [weak self] in
            self?.cancelSelection()
            NeatShotHost.showRecordingSettings()
        }
        view.onAllowResizing = { [weak self] in self?.allowResizing() }
        panel.contentView = view
        overlayPanel = panel
        overlayView = view
        let frame = screen.frame, scale = screen.backingScaleFactor
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard !NSScreen.screens.contains(where: { $0.frame == frame && $0.backingScaleFactor == scale }) else { return }
            self?.cancelSelection()
        }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown]
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in self?.pointerMoved(); return event }) {
            pointerMonitors.append(local)
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in self?.pointerMoved() }) {
            pointerMonitors.append(global)
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        NSCursor.crosshair.set()
    }

    /// Showing keystrokes needs Input Monitoring: why first, then the macOS prompt (or System Settings) on Continue.
    /// Not Now turns keystrokes off again, since the setup bar turned them on to ask.
    func allowKeystrokes() {
        // The notice, the system prompt and System Settings would open under the overlay; Input Monitoring usually
        // needs NeatShot to be reopened anyway.
        cancelSelection()
        guard !PermissionPrompt.system.isGranted(.inputMonitoring) else { return }
        PermissionPrompt.explain(.inputMonitoring, title: L("Showing keystrokes needs Input Monitoring"),
            message: L("NeatShot reads the keys you press only to show them in the recording. You may need to reopen NeatShot after turning it on."),
            key: "permission.keystrokes") { [weak self] in
            guard let self, self.options.showsKeystrokes else { return }
            self.options.showsKeystrokes = false
            self.settings.recordingOptions = self.options
        }
    }

    /// Giving a window its size needs the event control switch: why first, then the macOS prompt (or System
    /// Settings) on Continue. Not Now leaves the window as it is.
    func allowResizing() {
        cancelSelection()
        PermissionPrompt.explain(.eventControl, title: L("Resizing windows needs %@", Permissions.eventControlName),
            message: L("NeatShot gives the window the size you picked, so the recording fits it. Turn it on, then record the window again."),
            key: "permission.resize")
    }

    func cancelSelection() {
        guard state == .selecting else { return }
        closeOverlay()
        state = .idle
    }

    private func closeOverlay() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        pointerMonitors.forEach(NSEvent.removeMonitor)
        pointerMonitors.removeAll()
        overlayView?.setupBar.tearDown()
        overlayPanel?.orderOut(nil)
        overlayPanel?.close()
        overlayPanel = nil
        overlayView = nil
        NSCursor.arrow.set()
    }

    // MARK: Permissions, then the countdown

    /// The selection is confirmed: check the microphone and camera, then count down.
    func prepare(_ target: RecordingTarget) {
        guard state == .selecting else { return }
        RecordingLatency.begin(.start)
        chosenSource = overlayView?.chosenSource
        closeOverlay()
        self.target = target
        let opID = UUID()
        operationID = opID
        state = .countdown(max(0, options.countdown))
        checkDevice(.audio, operationID: opID) { [weak self] in
            self?.checkDevice(.video, operationID: opID) { [weak self] in
                guard let self, self.operationID == opID else { return }
                self.beginCountdown()
            }
        }
    }

    /// Asks for the microphone or camera when it hasn't been asked; without it, offers to record without.
    private func checkDevice(_ media: AVMediaType, operationID opID: UUID, then next: @escaping () -> Void) {
        let wanted = media == .audio ? options.format == .video && options.microphoneID != nil : options.showsCamera
        guard wanted, RecordingAccess.authorization(media) != .authorized else { next(); return }
        let withoutIt: () -> Void = { [weak self] in
            guard let self, self.operationID == opID else { return }
            // Only this recording goes without; the setting stays for when access is given.
            if media == .audio { self.options.microphoneID = nil } else { self.options.showsCamera = false }
            next()
        }
        if RecordingAccess.authorization(media) == .notDetermined {
            RecordingAccess.requestAccess(media) { [weak self] granted in
                guard let self, self.operationID == opID, case .countdown = self.state else { return }
                granted ? next() : self.showDevicePermissionNeeded(media, operationID: opID, withoutIt: withoutIt)
            }
        } else {
            showDevicePermissionNeeded(media, operationID: opID, withoutIt: withoutIt)
        }
    }

    private func showDevicePermissionNeeded(_ media: AVMediaType, operationID opID: UUID, withoutIt: @escaping () -> Void) {
        let isAudio = media == .audio
        NoticeCenter.shared.show(Notice(style: .permission,
            title: isAudio ? L("Microphone permission needed") : L("Camera permission needed"),
            message: isAudio ? L("Without it, your voice won't be in the recording. Record without the microphone, or turn it on in System Settings and start again.")
                             : L("Without it, the camera won't be in the recording. Record without the camera, or turn it on in System Settings and start again."),
            actions: [NoticeAction(title: isAudio ? L("Record Without Microphone") : L("Record Without Camera"), handler: { [weak self] in
                          guard let self, self.operationID == opID, case .countdown = self.state else { return }
                          withoutIt()
                      }),
                      NoticeAction(title: L("Open System Settings"), isPrimary: true, handler: { [weak self] in
                          guard let self, self.operationID == opID else { return }
                          self.cancelCountdown()
                          Permissions.open(media == .audio ? .microphone : .camera)
                      })],
            key: "recording.permission"))
    }

    private func beginCountdown() {
        guard case .countdown = state else { return }
        startFollowing()
        guard let target else { return }
        showFrame(around: target.rect)
        let seconds = max(0, options.countdown)
        guard seconds > 0 else { startEngine(); return }
        state = .countdown(seconds)
        let view = RecordingCountdownView(seconds: seconds)
        view.onCancel = { [weak self] in self?.cancelCountdown() }
        view.onStartNow = { [weak self] in self?.startNow() }
        let panel = HUDPanel(size: view.frame.size, level: .screenSaver)
        panel.allowsKey = true
        panel.hasShadow = false
        // The view brings itself in.
        panel.animationBehavior = .none
        panel.contentView = view
        panel.setFrameOrigin(NSPoint(x: round(target.rect.midX - view.frame.width / 2), y: round(target.rect.midY - view.frame.height / 2)))
        countdownPanel = panel
        countdownView = view
        // The capture starts now, without the countdown and the controls, so recording begins the moment it ends.
        makeControls(for: target)
        let engine = makeEngine()
        let countdownWindow = panel.cgWindowID.map { [$0] } ?? []
        if let error = engine.warmUp(target: target, options: options, excludedWindows: excludedWindows + countdownWindow) {
            // Nothing could be recorded (a full disk, the display gone): said now, not after the countdown.
            engine.onFinish = nil
            self.engine = nil
            tearDownHUD()
            state = .idle
            RecordingLatency.cancel(.start)
            showStartFailure(error)
            return
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        view.animateIn()
        RecordingLatency.mark(.start, "countdown")
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.advanceCountdown() }
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    /// One second of the countdown has passed.
    func advanceCountdown() {
        guard case .countdown(let seconds) = state else { return }
        if seconds > 1 {
            state = .countdown(seconds - 1)
            countdownView?.seconds = seconds - 1
        } else {
            startNow()
        }
    }

    /// Space during the countdown, or the shortcut: start without waiting.
    func startNow() {
        guard case .countdown = state else { return }
        closeCountdown()
        startEngine()
    }

    func cancelCountdown() {
        guard case .countdown = state else { return }
        // The capture warmed up for it goes, with nothing recorded.
        engine?.onFinish = nil
        engine?.discard()
        engine = nil
        closeCountdown(animated: true)
        tearDownHUD(animated: true)
        state = .idle
        RecordingLatency.cancel(.start)
    }

    /// Cancels a recording that hasn't entered `.recording` yet (during countdown, permission prompt, or engine startup).
    func cancelStarting() {
        switch state {
        case .countdown:
            cancelCountdown()
        case .starting:
            engine?.onFinish = nil
            engine?.discard()
            engine = nil
            tearDownHUD(animated: true)
            state = .idle
            RecordingLatency.cancel(.start)
            finishQuit(true)
        default:
            break
        }
    }

    /// Fades out when cancelled; when recording starts it goes at once, so it is never in the video.
    private func closeCountdown(animated: Bool = false) {
        countdownTimer?.invalidate()
        countdownTimer = nil
        Self.dismiss(countdownPanel, duration: animated ? 0.16 : 0)
        countdownPanel = nil
        countdownView = nil
    }

    /// Fades a window of the recording chrome out (it also shrinks a little, without Reduce Motion), then closes it.
    private static func dismiss(_ window: NSWindow?, duration: TimeInterval = 0.16) {
        guard let window else { return }
        guard window.isVisible, duration > 0 else { window.orderOut(nil); window.close(); return }
        if !RecordingMotion.reduceMotion, let content = window.contentView, let layer = content.layer {
            let shrink = CABasicAnimation(keyPath: "transform")
            shrink.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            shrink.toValue = NSValue(caTransform3D: RecordingMotion.scale(0.97, of: content))
            shrink.duration = duration
            shrink.timingFunction = CAMediaTimingFunction(name: .easeIn)
            shrink.fillMode = .forwards
            shrink.isRemovedOnCompletion = false
            layer.add(shrink, forKey: "rec.dismiss")
        }
        window.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        }, completionHandler: {
            window.orderOut(nil)
            window.close()
        })
    }

    // MARK: Recording

    /// The dashed frame's window: just outside the recorded area, on its display.
    private static func frameWindowRect(around rect: NSRect) -> NSRect {
        let screen = NSScreen.screens.first { $0.frame.intersects(rect) }?.frame ?? rect
        return rect.insetBy(dx: -3, dy: -3).intersection(screen)
    }

    private func showFrame(around rect: NSRect) {
        guard frameWindow == nil else { return }
        let window = RecordingChromeWindow(frame: Self.frameWindowRect(around: rect), level: .statusBar)
        let view = RecordingFrameView(frame: NSRect(origin: .zero, size: window.frame.size))
        view.setOverlayIdentifier("rec.frame")
        window.contentView = view
        window.orderFrontRegardless()
        frameWindow = window
    }

    /// A new engine, reporting to this coordinator while it is the current one.
    private func makeEngine() -> RecordingEngine {
        let engine = RecordingServices.makeEngine()
        self.engine = engine
        engine.onFinish = { [weak self, weak engine] result in
            guard let self, let engine, self.engine === engine else { return }
            self.engineFinished(result)
        }
        return engine
    }

    private func startEngine() {
        guard let target else { state = .idle; return }
        RecordingLatency.mark(.start, "go")
        state = .starting
        markerCount = 0
        showFrame(around: target.rect)
        showControls(for: target)
        RecordingLatency.mark(.start, "controls")
        // Warmed up during the countdown, it is already capturing.
        let engine = self.engine ?? makeEngine()
        engine.start(target: target, options: options, excludedWindows: excludedWindows) { [weak self, weak engine] error in
            guard let self, let engine, self.engine === engine, self.state == .starting else { return }
            if let error {
                self.engine = nil
                self.tearDownHUD()
                self.state = .idle
                RecordingLatency.cancel(.start)
                self.showStartFailure(error)
                self.finishQuit(true)
                return
            }
            self.state = .recording
            RecordingLatency.mark(.start, "recording")
            if let camera = self.camera, self.options.recordsCameraTrack {
                camera.onFrame = engine.cameraFrames
                engine.placeCamera(camera.window.frame)
            }
            if let chosen = self.chosenSource { self.settings.recordingLastSource = chosen }
            self.registerHotKeys()
            self.updateControls()
            if !self.quitCompletions.isEmpty { self.stop(); return }
            self.startMonitors()
        }
        updateControls()
    }

    /// NeatShot's windows left out of the video: the frame, the controls, the speaker notes, and the camera's bubble
    /// when the camera is recorded beside the video. Click rings and keystrokes shown live are recorded.
    var excludedWindows: [CGWindowID] {
        [frameWindow, pillWindow, notes?.window, options.recordsCameraTrack ? camera?.window : nil,
         RecordingShareCache.pillWindow].compactMap { window -> CGWindowID? in
            window?.cgWindowID
        }
    }

    /// The windows that are meant to be in the video.
    var recordedWindows: [CGWindowID] {
        var windows: [NSWindow] = [keystrokeHUD?.window, options.recordsCameraTrack ? nil : camera?.window].compactMap { $0 }
        windows += (clickRings?.windowNumbers ?? []).compactMap { number in NSApp.window(withWindowNumber: number) }
        return windows.compactMap(\.cgWindowID)
    }

    /// The camera's bubble, in `area`'s bottom-right corner. It is made while setting up (`refreshCameraPreview`) once
    /// the camera may be used, else with the controls, before the capture starts, so the capture can leave it out
    /// when it is recorded beside the video.
    @discardableResult
    private func makeCamera(in area: NSRect) -> RecordingCameraBubble {
        let camera = RecordingCameraBubble(options: options, area: area)
        camera.onMove = { [weak self, weak camera] in
            guard let self, let camera, self.camera === camera else { return }
            self.engine?.placeCamera(camera.window.frame)
        }
        self.camera = camera
        return camera
    }

    /// The controls' window, made before the capture starts so the capture can leave it out; shown as recording starts.
    private func makeControls(for target: RecordingTarget) {
        if options.recordsCameraTrack, camera == nil { makeCamera(in: target.rect) }
        guard pillWindow == nil else { return }
        let screen = (NSScreen.screens.first { $0.frame.intersects(target.rect) } ?? NSScreen.main)?.visibleFrame ?? target.rect
        let pill = RecordingControlPill(options: options, stopShortcut: settings.shortcut(for: .recordScreen)?.displayString, board: embedded != nil)
        pill.onPause = { [weak self] in self?.togglePause() }
        pill.onRestart = { [weak self] in self?.restart() }
        pill.onDiscard = { [weak self] in self?.discard() }
        pill.onStop = { [weak self] in self?.stop() }
        pill.onMarker = { [weak self] in self?.addMarker() }
        embedded?.controlsMade(pill)
        pill.markerShortcut = settings.shortcut(for: .addRecordingMarker)?.displayString
        let panel = HUDPanel(size: pill.frame.size, level: .statusBar)
        panel.hasShadow = false
        panel.contentView = pill
        // By what shows: the window also holds the shadow around it.
        let place = { [weak self, weak panel, weak pill] in
            guard let panel, let pill else { return }
            // Under the area as it is now: a recorded window that moves takes the controls along.
            let area = self?.target?.rect ?? target.rect
            let controls = pill.controlsFrame, content = pill.contentFrame
            var origin = NSPoint(x: round(area.midX - controls.midX), y: area.minY - 12 - controls.maxY)
            // The area reaches the bottom of the screen: inside it.
            if origin.y + content.minY < screen.minY + 8 { origin.y = max(screen.minY + 8, area.minY + 16) - content.minY }
            origin.x = max(screen.minX + 8 - content.minX, min(origin.x, screen.maxX - 8 - content.maxX))
            panel.setFrame(NSRect(origin: origin, size: pill.frame.size), display: true)
            self?.placeKeystrokes()
        }
        pill.onResize = place
        place()
        pillWindow = panel
        self.pill = pill
    }

    private func showControls(for target: RecordingTarget) {
        makeControls(for: target)
        guard let panel = pillWindow, let pill else { return }
        BackgroundCursor.isAllowed = true
        panel.orderFrontRegardless()
        panel.animationBehavior = .none
        pill.animateIn()
        pill.showsNote = true
        let work = DispatchWorkItem { [weak pill] in pill?.showsNote = false }
        hideNote = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)

        if options.showsCamera {
            let camera = self.camera ?? makeCamera(in: target.rect)
            camera.show()
        }
        if options.drawsClicks { clickRings = RecordingClickRings(color: NSColor(hexString: options.clickColor) ?? Theme.palette[1].color) }
        if options.drawsKeystrokes, RecordingAccess.inputMonitoring() {
            keystrokeHUD = RecordingKeystrokeHUD(area: target.rect)
            placeKeystrokes()
        }
        let tick = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.updateControls() }
        RunLoop.main.add(tick, forMode: .common)
        self.tick = tick
    }

    /// The keystrokes near the bottom of the recorded area, above the controls when those sit inside it: placed with
    /// the controls, so neither covers the other wherever the area goes.
    private func placeKeystrokes() {
        guard let keystrokeHUD, let area = target?.rect else { return }
        let controlsTop = pillWindow.flatMap { panel in pill.map { panel.frame.minY + $0.controlsFrame.maxY } }
        keystrokeHUD.place(in: area, above: controlsTop)
    }

    private func startMonitors() {
        guard target != nil else { return }
        if clickRings != nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                let point = NSEvent.mouseLocation
                guard let self, self.state == .recording, let area = self.target?.rect.insetBy(dx: -32, dy: -32), area.contains(point) else { return }
                self.clickRings?.show(at: point)
            }
        }
        if let microphoneID = options.microphoneID, options.format == .video {
            microphoneObserver = NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil,
                                                                        queue: .main) { [weak self] note in
                guard let device = note.object as? AVCaptureDevice, device.uniqueID == microphoneID else { return }
                self?.microphoneDisconnected()
            }
        }
        // Keys are listened to only when they are to be shown, live or by the editor.
        if options.showsKeystrokes, RecordingAccess.inputMonitoring() {
            keyTap = KeystrokeTap { [weak self] event in
                DispatchQueue.main.async { self?.handleKey(event) }
            }
        }
    }

    func handleKey(_ event: NSEvent) {
        guard state == .recording, options.showsKeystrokes else { return }
        // What is typed into the speaker notes is NeatShot's, not the recorded app's.
        guard notes?.hasKeyboard != true else { return }
        // NeatShot's own recording shortcuts aren't part of what is shown.
        let combo = KeyCombo(Int(event.keyCode), event.modifierFlags)
        guard combo != pauseShortcut, combo != settings.shortcut(for: .recordScreen), combo != settings.shortcut(for: .addRecordingMarker) else { return }
        // Nothing at all while a password is typed.
        let secureInput = isSecureInput()
        guard !secureInput else { return }
        let isShortcut = !event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        // Typing is noted as a time only, never which key; a held key counts once.
        if !isShortcut, !event.isARepeat { engine?.logTyping() }
        guard let text = KeystrokeFormatter.text(keyCode: Int(event.keyCode), modifiers: event.modifierFlags, characters: event.charactersIgnoringModifiers,
                                                 scope: options.keystrokeScope, secureInput: secureInput) else { return }
        keystrokeHUD?.show(text, isPlainCharacter: !isShortcut && text.count == 1)
        engine?.logKey(text)
    }

    private func updateControls() {
        guard let engine, let pill else { return }
        let phase: RecordingControlPill.Phase = state == .paused ? .paused : state == .starting ? .starting : .recording
        pill.update(phase: phase, elapsed: engine.elapsed, level: options.microphoneID == nil ? 0 : engine.microphoneLevel)
        embedded?.tick(elapsed: engine.elapsed, paused: phase == .paused)
    }

    /// The microphone was unplugged while recording: the recording goes on without it, and says so. The setting is kept.
    func microphoneDisconnected() {
        guard state == .recording || state == .paused, options.microphoneID != nil else { return }
        options.microphoneID = nil
        updateControls()
        NoticeCenter.shared.show(Notice(style: .warning, title: L("The microphone was disconnected"),
            message: L("Recording goes on without it. Reconnect it and start a new recording to record your voice."), autoDismiss: 10,
            key: "recording.microphone"))
    }

    /// The Record Screen shortcut with ⇧ pauses and resumes, in any app; the controls' Pause names it. None (Pause
    /// still works, and names no shortcut) when that is no new combination, another action uses it, or another app
    /// holds it.
    private func registerHotKeys() {
        let others = AppAction.allCases.compactMap { settings.shortcut(for: $0) }
        guard let combo = RecordingHotKeys.pauseShortcut(stop: settings.shortcut(for: .recordScreen), others: others),
              hotKeys.register(combo, { [weak self] in self?.togglePause() }) else { return }
        pauseShortcut = combo
        pill?.pauseShortcut = combo.displayString
    }

    /// Flags this moment for the editor: Add Marker on the controls, or its shortcut from any app. Only while recording;
    /// with no recording, the shortcut says what it's for.
    func addMarker() {
        guard state == .recording, let engine else {
            if state == .paused { NSSound.beep() }
            if state == .idle {
                Toast.show(L("Not recording"), detail: L("Add Recording Marker flags a moment while you record the screen."), symbol: "flag")
            }
            return
        }
        engine.logMarker()
        markerCount += 1
        pill?.showMarkerAdded()
        announce(L("Marker added"))
    }

    func togglePause() {
        guard let engine else { return }
        switch state {
        case .recording:
            engine.pause()
            state = .paused
        case .paused:
            engine.resume()
            state = .recording
        default: return
        }
        (frameWindow?.contentView as? RecordingFrameView)?.paused = state == .paused
        updateControls()
    }

    /// Ends the recording; the file arrives through the engine's `onFinish`.
    func stop() { stop(because: .user) }

    private func stop(because reason: RecordingStopReason) {
        guard state == .recording || state == .paused, let engine else { return }
        RecordingLatency.begin(.stop)
        state = .finishing
        finishingAnchor = controlsOnScreen
        if let camera { engine.placeCamera(camera.window.frame) }
        tearDownHUD(animated: true)
        if reason == .user { engine.stop() } else { engine.stop(because: reason) }
        scheduleFinishingCard()
    }

    // MARK: A recorded window

    /// A recorded window is followed from the countdown on: when it moves, what is recorded and everything around it
    /// moves along (at the size recording started with); when it closes, the recording ends and is kept.
    private func startFollowing() {
        guard windowTimer == nil, let target, let id = target.windowID, case .at(let frame) = locateWindow(id) else { return }
        // On its display: the video's size is fixed from here.
        let display = NSScreen.screens.first { $0.frame.intersects(target.rect) }?.frame ?? target.rect
        let area = target.rect.intersection(display)
        self.target?.rect = area
        followStart = (frame, area)
        let timer = Timer(timeInterval: Self.followInterval, repeats: true) { [weak self] _ in self?.followWindow() }
        RunLoop.main.add(timer, forMode: .common)
        windowTimer = timer
    }

    private func stopFollowing() {
        windowTimer?.invalidate()
        windowTimer = nil
        followStart = nil
    }

    func followWindow() {
        guard let target, let id = target.windowID, let followStart else { return }
        switch locateWindow(id) {
        case .hidden:
            return
        case .closed:
            switch state {
            case .countdown:
                cancelCountdown()
                Toast.show(L("The window was closed, so recording didn't start"), symbol: "macwindow")
            case .recording, .paused:
                stop(because: .windowClosed)
            default:
                break
            }
        case .at(let frame):
            // The window's top-left corner leads, as the pointer drags it by its title bar.
            let moved = followStart.area.offsetBy(dx: frame.minX - followStart.window.minX, dy: frame.maxY - followStart.window.maxY)
            let display = NSScreen.screens.first { $0.frame.intersects(target.rect) }?.frame ?? moved
            moveArea(to: RecordingGeometry.fit(moved, in: display))
        }
    }

    /// The capture, the frame, the controls and the windows recorded with the area (camera, keystrokes) go to `area`.
    private func moveArea(to area: CGRect) {
        guard let old = target?.rect, area != old else { return }
        target?.rect = area
        engine?.follow(area)
        frameWindow?.setFrame(Self.frameWindowRect(around: area), display: true)
        let dx = area.minX - old.minX, dy = area.minY - old.minY
        for window in [camera?.window, countdownPanel] as [NSWindow?] {
            guard let window else { continue }
            window.setFrameOrigin(NSPoint(x: window.frame.minX + dx, y: window.frame.minY + dy))
        }
        // The controls, and the keystrokes with them.
        pill?.onResize?()
    }

    /// Stops an active recording and waits until its complete file has reached history. Starting and GIF
    /// conversion can also still be pending when Quit is pressed; neither is treated as an idle recorder.
    func prepareForQuit(_ completion: @escaping (Bool) -> Void) {
        switch state {
        case .idle: completion(true)
        case .selecting: cancelSelection(); completion(true)
        case .countdown: cancelCountdown(); completion(true)
        case .starting, .finishing: quitCompletions.append(completion)
        case .recording, .paused:
            quitCompletions.append(completion)
            stop()
        }
    }

    private func finishQuit(_ allowed: Bool) {
        let done = quitCompletions; quitCompletions = []
        done.forEach { $0(allowed) }
    }

    /// Throws away what was recorded and counts down again, after asking when it is longer than a few seconds.
    func restart() {
        guard state == .recording || state == .paused, let engine else { return }
        if engine.elapsed > Self.discardConfirmationAfter {
            // As with Discard: stopped while asking, the recording is kept.
            guard confirmRestart(engine.elapsed), self.engine === engine, state == .recording || state == .paused else { return }
        }
        engine.onFinish = nil
        engine.discard()
        self.engine = nil
        tearDownHUD()
        // Said again from the start.
        notes?.backToTop()
        state = .countdown(max(0, options.countdown))
        beginCountdown()
    }

    /// Throws away what was recorded, after asking when it is longer than a few seconds.
    func discard() {
        guard state == .recording || state == .paused, let engine else { return }
        if engine.elapsed > Self.discardConfirmationAfter {
            // The recording keeps running while the question is asked. Stopped meanwhile (the shortcut, or Quit, which
            // waits for the file), it is kept: discarding it now would drop the file Quit is waiting for.
            guard confirmDiscard(engine.elapsed), self.engine === engine, state == .recording || state == .paused else { return }
        }
        engine.onFinish = nil
        engine.discard()
        self.engine = nil
        tearDownHUD(animated: true)
        state = .idle
        Toast.show(L("Recording discarded"), symbol: "trash")
    }

    /// Animated, the frame and the controls fade out (they're never in the video); the rest goes at once.
    private func tearDownHUD(animated: Bool = false) {
        stopFollowing()
        hotKeys.unregisterAll()
        pauseShortcut = nil
        closeCountdown(animated: animated)
        tick?.invalidate(); tick = nil
        hideNote?.cancel(); hideNote = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        keyTap?.invalidate(); keyTap = nil
        if let microphoneObserver { NotificationCenter.default.removeObserver(microphoneObserver) }
        microphoneObserver = nil
        let duration: TimeInterval = animated ? 0.16 : 0
        Self.dismiss(frameWindow, duration: duration); frameWindow = nil
        pill?.onResize = nil
        Self.dismiss(pillWindow, duration: duration); pillWindow = nil; pill = nil
        BackgroundCursor.isAllowed = false
        camera?.close(); camera = nil
        clickRings?.close(); clickRings = nil
        keystrokeHUD?.close(); keystrokeHUD = nil
    }

    private func stateChanged(from old: State) {
        if state == .idle { operationID = nil }
        embedded?.stateChanged(from: old, to: state)
        let monitor = ActivityMonitor.shared
        switch state {
        case .starting, .recording: monitor.current = .screenRecording(paused: false)
        case .paused: monitor.current = .screenRecording(paused: true)
        default:
            // A guide recorded meanwhile gets the menu bar back.
            if case .screenRecording = monitor.current { monitor.current = otherActivity() ?? .idle }
        }
        updateNotes()
        // The camera shown while setting up goes with the overlay, or stays for the recording at the controls' level.
        if old == .selecting, state == .idle { closeCameraPreview() } else if old == .selecting { camera?.window.level = .statusBar }
        switch (old, state) {
        case (.paused, .recording): announce(L("Recording resumed"))
        case (_, .recording): announce(L("Recording started"))
        case (_, .paused): announce(L("Recording paused"))
        default: break
        }
    }

    // MARK: Camera preview

    /// While setting up, the camera's bubble shows where it will be in the recording, over the selection overlay: the
    /// picture can be checked and the bubble dragged into place before recording starts. It follows the selection until
    /// it's dragged, and the recording keeps it where it is. Only once the camera may be used: else Start asks, as before.
    private func refreshCameraPreview() {
        guard state == .selecting, let view = overlayView else { return }
        guard options.showsCamera, RecordingAccess.authorization(.video) == .authorized else { closeCameraPreview(); return }
        let area = view.target?.rect ?? view.visibleFrame
        if let old = camera, !old.matches(options) {
            // Another camera, size or shape: made again, where the old one was dragged to.
            let dragged = old.wasMoved ? old.window.frame : nil
            closeCameraPreview()
            let made = makeCamera(in: area)
            if let dragged {
                let side = made.window.frame.width
                made.window.setFrameOrigin(NSPoint(x: (dragged.midX - side / 2).rounded(), y: (dragged.midY - side / 2).rounded()))
            }
        }
        let camera = self.camera ?? makeCamera(in: area)
        // Left where it was dragged, unless that is outside what is recorded now.
        if !camera.wasMoved || !camera.window.frame.intersects(area) { camera.place(in: area) }
        camera.window.level = Self.notesOverSelection
        camera.show()
    }

    private func closeCameraPreview() {
        camera?.close()
        camera = nil
    }

    // MARK: Speaker notes

    /// The speaker notes, while they're turned on: made with the selection, before any capture starts, so every capture
    /// leaves them out (`excludedWindows`), and kept until the recording ends.
    private(set) var notes: RecordingNotesWindow?
    /// Over the selection overlay while setting up, so they can be typed into.
    static let notesOverSelection = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)

    /// The options' Speaker Notes switch, or the notes' close button.
    func setNotesShown(_ shown: Bool) {
        var saved = settings.recordingNotes
        saved.isShown = shown
        settings.recordingNotes = saved
        overlayView?.setupBar.showsNotes = shown
        if shown { showNotes(on: overlayPanel?.screen) } else { closeNotes() }
    }

    private func showNotes(on screen: NSScreen?) {
        guard notes == nil, settings.recordingNotes.isShown, state != .idle, state != .finishing else { return }
        let notes = RecordingNotesWindow(settings: settings, screen: screen)
        notes.onClose = { [weak self] in self?.setNotesShown(false) }
        // Esc in the notes: the keyboard goes back to the selection, for Return or Esc there.
        notes.onDoneTyping = { [weak self] in
            guard let self, let panel = self.overlayPanel, let view = self.overlayView else { return }
            panel.makeKey()
            panel.makeFirstResponder(view)
        }
        self.notes = notes
        updateNotes()
    }

    private func closeNotes() {
        notes?.close()
        notes = nil
    }

    /// Over the selection, then over everything; scrolling while recording, not while paused. Gone once it's done.
    private func updateNotes() {
        guard let notes else { return }
        switch state {
        case .idle, .finishing:
            closeNotes()
        case .selecting:
            notes.isScrolling = false
            notes.show(level: Self.notesOverSelection)
        case .countdown, .starting, .recording, .paused:
            notes.isScrolling = state == .recording
            notes.show(level: .statusBar)
        }
    }

    // MARK: Finishing

    private func engineFinished(_ result: Result<RecordingResult, Error>) {
        engine = nil
        // A capture that broke during the countdown (the display unplugged) ends it: nothing was recorded yet.
        var notStarted = false
        if case .countdown = state { notStarted = true }
        // Stopped by itself (the GIF limit, a full disk), the card takes the controls' place as well.
        if finishingAnchor == nil { finishingAnchor = controlsOnScreen }
        tearDownHUD()
        state = .finishing
        switch result {
        case .failure(let error):
            hideFinishingCard()
            state = .idle
            RecordingLatency.cancel(.start)
            RecordingLatency.cancel(.stop)
            if notStarted {
                showStartFailure(error)
            } else {
                NoticeCenter.shared.show(Notice(style: .error, title: L("Recording failed"), message: error.localizedDescription, autoDismiss: 10,
                                                key: "recording.failed"))
            }
            finishQuit(false)
        case .success(let recording):
            RecordingLatency.mark(.stop, "finished")
            let source = recording.fileURL
            guard options.format == .gif else { add(recording, engineFile: source); return }
            finishingProgressed(0)
            scheduleFinishingCard()
            exportGIF(source, progress: { [weak self] in self?.finishingProgressed($0) }) { [weak self] converted in
                var recording = recording
                if case .success(let gif) = converted {
                    recording.fileURL = gif
                }
                // A failed conversion keeps the MP4, which can be exported as a GIF later.
                self?.add(recording, engineFile: source)
            }
        }
    }

    /// `engineFile` is the file the engine wrote; once history has the recording, its in-progress folder goes.
    private func add(_ recording: RecordingResult, engineFile: URL) {
        let title = target?.title ?? L("Screen recording")
        let sourceApp = target?.sourceApp
        hideFinishingCard()
        state = .idle
        do {
            let entry = try RecordingServices.library.addRecording(recording, title: title, sourceApp: sourceApp)
            RecordingLatency.mark(.stop, "added")
            RecordingRecovery.finished(engineFile)
            if engineFile != recording.fileURL { try? FileManager.default.removeItem(at: engineFile) }
            if quitCompletions.isEmpty { deliver(entry) }
            // Anything else is explained by a notice, which is read out.
            if recording.stopReason == .user { announce(L("Recording saved")) }
            explain(recording, entryID: entry.id)
            finishQuit(true)
        } catch {
            RecordingLatency.cancel(.stop)
            // The file is kept where the engine wrote it, and shown.
            let url = recording.fileURL
            NoticeCenter.shared.show(Notice(style: .error, title: L("The recording couldn't be added to history"),
                message: L("It is saved as a file: %@", url.lastPathComponent),
                actions: [NoticeAction(title: L("Show in Finder"), isPrimary: true, handler: { NSWorkspace.shared.activateFileViewerSelecting([url]) })],
                key: "recording.failed"))
            finishQuit(false)
        }
    }

    /// The after-recording actions of Settings › Recording.
    private func deliver(_ entry: CaptureEntry) {
        if let embedded {
            self.embedded = nil
            embedded.finished(entry)
        }
        if settings.recordingSavesToFolder { saveRecording(entry.id, settings) }
        if settings.recordingCopiesToClipboard { copyRecording(entry.id, settings) }
        // When the editor opens, the quick overlay would only be one more thing to close.
        let opensEditor = settings.recordingOpensEditor && RecordingActions.canEdit
        if settings.recordingShowsQuickOverlay && !opensEditor {
            presentRecording(entry)
            RecordingLatency.mark(.stop, "card")
        } else {
            NotificationCenter.default.post(name: .captureCompleted, object: entry.id)
        }
        if opensEditor {
            openRecording(entry.id)
            RecordingLatency.mark(.stop, "editor")
        }
        RecordingLatency.end(.stop, "delivered")
        RecordingServices.warmUpEditor()
    }

    /// Recordings that stopped without the user get a word on why; what was recorded is always kept.
    private func explain(_ recording: RecordingResult, entryID: UUID) {
        let duration = Format.duration(recording.duration)
        let title: String, message: String
        switch recording.stopReason {
        case .user: return
        case .gifLimit:
            Toast.show(L("GIF stopped at 30 seconds"), detail: L("Record a video for anything longer"), symbol: "timer", duration: 3)
            return
        case .lowDiskSpace:
            title = L("The disk is almost full, so recording stopped")
            message = L("The %@ recorded before it stopped is saved and can be edited and exported as usual.", duration)
        case .displayDisconnected:
            title = L("The display was disconnected, so recording stopped")
            message = L("The %@ recorded before it stopped is saved and can be edited and exported as usual.", duration)
        case .windowClosed:
            title = L("The window was closed, so recording stopped")
            message = L("The %@ recorded before it stopped is saved and can be edited and exported as usual.", duration)
        case .failed(let reason):
            title = L("Recording stopped because of an error")
            message = L("The %@ recorded before the error is saved. %@", duration, reason)
        }
        let file = RecordingServices.library.videoURL(for: entryID) ?? recording.fileURL
        NoticeCenter.shared.show(Notice(style: .warning, title: title, message: message,
            actions: [NoticeAction(title: L("Show in Finder"), handler: { NSWorkspace.shared.activateFileViewerSelecting([file]) }),
                      NoticeAction(title: L("Open Recording"), isPrimary: true, handler: { [weak self] in self?.openRecording(entryID) })],
            key: "recording.stopped"))
    }

    /// The visible controls on screen, while they show.
    private var controlsOnScreen: NSRect? {
        guard let panel = pillWindow, let pill, panel.isVisible else { return nil }
        return pill.controlsFrame.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY)
    }

    /// Shows the finishing card if saving still goes on after `finishingCardDelay`.
    private func scheduleFinishingCard() {
        guard finishingWork == nil, finishingPanel == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.finishingWork = nil
            if self.state == .finishing { self.showFinishingCard() }
        }
        finishingWork = work
        if finishingCardDelay > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + finishingCardDelay, execute: work) } else { work.perform() }
    }

    private func showFinishingCard() {
        let view = RecordingFinishingView()
        view.progress = finishingProgress
        let panel = HUDPanel(size: view.frame.size, level: .statusBar)
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.contentView = view
        let screen = (NSScreen.screens.first { $0.frame.intersects(finishingAnchor ?? target?.rect ?? .zero) } ?? NSScreen.main)?.visibleFrame ?? .zero
        // Centered where the controls were; without them, low on the recorded display.
        let center = finishingAnchor.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSPoint(x: screen.midX, y: screen.minY + 60)
        let place = { [weak panel, weak view] in
            guard let panel, let view else { return }
            let card = view.cardFrame
            var origin = NSPoint(x: round(center.x - card.midX), y: round(center.y - card.midY))
            origin.x = max(screen.minX + 8 - card.minX, min(origin.x, screen.maxX - 8 - card.maxX))
            origin.y = max(screen.minY + 8 - card.minY, origin.y)
            panel.setFrame(NSRect(origin: origin, size: view.frame.size), display: true)
        }
        view.onResize = place
        place()
        panel.orderFrontRegardless()
        panel.animationBehavior = .none
        view.animateIn()
        finishingPanel = panel
        finishingView = view
    }

    private func finishingProgressed(_ progress: Double) {
        finishingProgress = progress
        finishingView?.progress = progress
    }

    private func hideFinishingCard() {
        finishingWork?.cancel(); finishingWork = nil
        finishingAnchor = nil
        finishingProgress = nil
        finishingView?.onResize = nil
        Self.dismiss(finishingPanel)
        finishingPanel = nil
        finishingView = nil
    }

    private func showStartFailure(_ error: Error) {
        let message = (error as? RecordingError) == .unavailable ? L("Screen recording isn't available in this version of NeatShot.") : error.localizedDescription
        NoticeCenter.shared.show(Notice(style: .error, title: L("Recording couldn't start"), message: message, autoDismiss: 10, key: "recording.failed"))
    }

    // MARK: Recovered recordings

    /// A recording left unfinished when NeatShot last quit, already made playable and added to history.
    func showRecovered(entryID: UUID, duration: TimeInterval, delete: @escaping () -> Void) {
        NoticeCenter.shared.show(Notice(style: .info, title: L("Found an unfinished recording"),
            message: L("NeatShot was recording when it last quit. The %@ recorded was repaired into a playable video and added to your history.", Format.duration(duration)),
            actions: [NoticeAction(title: L("Delete"), handler: delete),
                      NoticeAction(title: L("Open"), isPrimary: true, handler: { [weak self] in self?.openRecording(entryID) })],
            key: "recording.recovered"))
    }

    #if DEBUG
    /// Ends whatever is on screen without a result (checks).
    func resetForTesting() {
        closeNotes()
        closeOverlay()
        engine?.onFinish = nil
        engine?.discard()
        engine = nil
        tearDownHUD()
        hideFinishingCard()
        target = nil
        chosenSource = nil
        state = .idle
        finishQuit(false)
    }
    #endif
}
