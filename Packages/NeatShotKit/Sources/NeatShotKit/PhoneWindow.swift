import Cocoa
import AVFoundation

/// Colors of the phone window, from the phone board.
enum PhoneStyle {
    static let background = NSColor(hex: 0x17181C)
    static let stageCenter = NSColor(hex: 0x23252B)
    static let bottomBar = NSColor(hex: 0x1B1C21)
    static let rule = NSColor(white: 1, alpha: 0.07)
    static let connected = NSColor(hex: 0x4CC27A)
    static let waiting = NSColor(hex: 0x6B7280)
    static let accentTile = NSColor(srgbRed: 31 / 255, green: 91 / 255, blue: 1, alpha: 0.14)
    static let accentGlyph = NSColor(hex: 0x8FB0FF)
    static let stopFill = NSColor(hex: 0x3A3B41)
    static let timerFill = NSColor(srgbRed: 229 / 255, green: 72 / 255, blue: 77 / 255, alpha: 0.16)
    static let timerText = NSColor(hex: 0xFF8A8E)
    static let titleBarHeight: CGFloat = 52
    static let bottomBarHeight: CGFloat = 76
    /// The board's phone: a 306 pt wide screen in a 12 pt frame, 44 pt screen corners (30 on Android).
    static func screenRadius(width: CGFloat, kind: PhoneDevice.Kind, framed: Bool) -> CGFloat {
        let ratio: CGFloat = kind == .android ? (framed ? 30 : 28) / 306 : kind == .iPad ? 18 / 306 : (framed ? 44 : 40) / 306
        return width * ratio
    }
    static func bezel(width: CGFloat) -> CGFloat { width * 12 / 306 }
}

/// The phone window: pick a connected iPhone or iPad, see its screen live, take screenshots and record it.
final class PhoneCaptureWindowController: WorkWindowController, NSWindowDelegate {
    private static var current: PhoneCaptureWindowController?
    /// Whether the phone window is recording, here or on the phone.
    static var isRecordingNow: Bool { current?.isRecording == true }

    /// Opens the window (one at a time), creating the device source at first use. While it's open the app has a
    /// Dock icon, so the window can be found behind others and minimized like a normal app's.
    static func show() {
        let controller = current ?? PhoneCaptureWindowController(source: CombinedPhoneSource([PhoneDeviceSource(), AndroidPhoneSource()]))
        current = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Brings back the open window, minimized or not, when the Dock icon is clicked. False when it isn't open.
    static func reopen() -> Bool {
        guard let window = current?.window else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return true
    }

    /// The phone shown in the open window, for the command line and assistants: its frames come from the session
    /// already running, instead of opening the phone a second time.
    static var livePhone: (source: PhoneSource, device: PhoneDevice)? {
        guard let current, current.window?.isVisible == true, current.state == .live, let device = current.device else { return nil }
        return (current.source, device)
    }

    enum State: Equatable {
        /// No phone connected.
        case empty
        case connecting
        case live
        case failed(PhoneError)
    }

    let source: PhoneSource
    private let settings: AppSettings
    private(set) var state: State = .empty
    private(set) var device: PhoneDevice?
    private(set) var recorder: PhoneRecorder?
    /// An Android phone recording itself, and when it started.
    private(set) var deviceRecording: PhoneDeviceRecording?
    private var deviceRecordingStart: CFTimeInterval = 0
    var isRecording: Bool { recorder != nil || deviceRecording != nil }
    private var recordingElapsed: TimeInterval {
        if let recorder { return recorder.elapsed }
        return deviceRecording == nil ? 0 : CACurrentMediaTime() - deviceRecordingStart
    }
    /// Between Stop and the recording reaching history.
    private(set) var isFinishing = false
    private var capturing = false
    private var tick: Timer?
    private(set) var lastDocument: CaptureDocument?

    // Where results go; checks replace them.
    var library: RecordingLibrary = RecordingServices.library
    var deliverScreenshot: (CaptureDocument) -> Void = { document in _ = CaptureActions.deliver(document) }
    var deliverRecording: (CaptureEntry, AppSettings) -> Void = { entry, settings in
        if settings.recordingSavesToFolder {
            RecordingActions.saveToFolder(entry.id, settings: settings) { result in
                if case .failure(let error) = result { CaptureUI.show(error) }
            }
        }
        if settings.recordingCopiesToClipboard {
            RecordingActions.copy(entry.id, settings: settings) { error in if let error { CaptureUI.show(error) } }
        }
        if settings.recordingShowsQuickOverlay { QuickCapturePanel.shared.presentRecording(entry) } else {
            NotificationCenter.default.post(name: .captureCompleted, object: entry.id)
        }
        if settings.recordingOpensEditor, RecordingActions.canEdit { RecordingActions.edit(entry.id) }
    }
    var convertToGIF: (URL, @escaping (Result<URL, Error>) -> Void) -> Void = { url, done in
        VideoExport.gif(from: url, edit: VideoEdit(), framesPerSecond: 15, resolution: .original,
                        to: VideoExport.temporaryURL(extension: "gif"), progress: nil, completion: done)
    }
    /// Called with each recording added to history, or the error (checks).
    var onRecordingFinished: ((Result<CaptureEntry, Error>) -> Void)?

    private let root = PhoneRootView()
    private let picker = PhoneDevicePicker()
    private let subtitle = makeLabel("", size: 12, color: RecordingBarStyle.muted)
    private let timer = PhoneTimerChip()
    private let settingsButton = SymbolButton(symbol: "slider.horizontal.3", label: L("Capture Settings"), style: .hud, side: 32)
    private let stage = PhoneStageView()
    private let screen = PhoneScreenView()
    private let emptyView = PhoneEmptyView()
    private let failureView = PhoneFailureView()
    private let thumbnail = PhoneThumbnailCard()
    private lazy var panel = PhoneSettingsPanel(settings: settings)
    private let screenshotButton = PhoneBarButton(kind: .neutral, title: L("Screenshot"), symbol: "camera.viewfinder", key: "⌘S")
    private let recordButton = PhoneBarButton(kind: .record, title: L("Record"), symbol: nil, key: "⌘R")
    private let pauseButton = PhoneBarButton(kind: .neutral, title: L("Pause"), symbol: "pause.fill", key: nil)
    private let compactButton = PhoneCompactButton(style: .accent, symbol: "arrow.down.right.and.arrow.up.left", title: L("Compact"), label: L("Compact mode"))
    private let compactControls = PhoneCompactControls()
    private var thumbnailHide: DispatchWorkItem?
    /// Just the phone, in a borderless window.
    private(set) var isCompact = false
    /// Compact was left because the phone went away; it comes back when the phone does.
    private var resumesCompact = false
    /// The frame is moving between the two looks; neither look's frame is remembered until it's done.
    private var switchingLook = false
    private static let fullStyle: NSWindow.StyleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
    private static let fullMinimumSize = NSSize(width: 520, height: 600)

    init(source: PhoneSource, settings: AppSettings = .shared) {
        self.source = source
        self.settings = settings
        let window = PhoneWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 820), styleMask: Self.fullStyle, backing: .buffered, defer: false)
        window.title = L("Phone")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = PhoneStyle.background
        window.minSize = Self.fullMinimumSize
        window.isReleasedWhenClosed = false
        // Each look remembers its own frame; before that, the full window used the frame autosave.
        if let saved = settings.phoneFullFrame, Self.visibleFrame(for: saved) != nil { window.setFrame(saved, display: false) }
        else if !window.setFrameUsingName("ENShot.PhoneWindow") { window.center() }
        super.init(window: window)
        window.delegate = self
        window.onKey = { [weak self] key in self?.handleKey(key) ?? false }
        buildUI(in: window)
        source.onDevicesChanged = { [weak self] in self?.devicesChanged() }
        source.onVideoSizeChanged = { [weak self] in self?.videoSizeChanged() }
        source.onError = { [weak self] error in self?.sourceFailed(error) }
        devicesChanged()
        // Opens the way it was left: compact while a phone is there, or once one is.
        if settings.phoneCompact {
            if state == .live || state == .connecting { setCompact(true, animated: false, chosen: false) } else { resumesCompact = true }
        }
        render()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI(in window: NSWindow) {
        window.contentView = root
        root.addSubview(stage)
        stage.addSubview(screen)
        stage.addSubview(emptyView)
        stage.addSubview(failureView)
        stage.addSubview(thumbnail)
        compactControls.isHidden = true
        stage.addSubview(compactControls)
        compactControls.onScreenshot = { [weak self] in self?.takeScreenshot() }
        compactControls.onRecord = { [weak self] in self?.toggleRecording() }
        compactControls.onPause = { [weak self] in self?.togglePause() }
        compactControls.onKeepOnTop = { [weak self] in self?.toggleKeepOnTop() }
        compactControls.onFullWindow = { [weak self] in self?.setCompact(false, animated: true) }
        root.onMouseDown = { [weak self] event in self?.compactMouseDown(event) ?? false }
        root.onHover = { [weak self] inside in if self?.isCompact == true { self?.compactControls.setHovering(inside) } }
        screen.previewLayer = source.previewLayer
        picker.target = self
        picker.action = #selector(showDeviceMenu)
        root.addSubview(picker)
        root.addSubview(subtitle)
        root.addSubview(timer)
        settingsButton.target = self
        settingsButton.action = #selector(toggleSettings)
        settingsButton.animatesStates = true
        settingsButton.tint = RecordingBarStyle.cancelGlyph
        settingsButton.identifier = NSUserInterfaceItemIdentifier("phone.settings")
        root.addSubview(settingsButton)
        compactButton.target = self
        compactButton.action = #selector(toggleCompact)
        compactButton.identifier = NSUserInterfaceItemIdentifier("phone.compact")
        compactButton.toolTip = L("Compact mode") + "  ⇧⌘M"
        root.addSubview(compactButton)
        for (button, action, id) in [(screenshotButton, #selector(takeScreenshot), "phone.screenshot"), (recordButton, #selector(toggleRecording), "phone.record"),
                                     (pauseButton, #selector(togglePause), "phone.pause")] {
            button.target = self
            button.action = action
            button.identifier = NSUserInterfaceItemIdentifier(id)
            root.addSubview(button)
        }
        emptyView.onAndroidHelp = { [weak self] in self?.androidHelp() }
        failureView.onAction = { [weak self] in self?.failureAction() }
        thumbnail.onEdit = { [weak self] in if let id = self?.lastDocument?.id { CaptureActions.open(id) } }
        thumbnail.onCopy = { [weak self] in
            guard let document = self?.lastDocument else { return }
            CaptureActions.copy(document) { error in
                if let error { CaptureUI.show(error) } else { Toast.showCopied(nil, symbol: "doc.on.doc") }
            }
        }
        panel.onChange = { [weak self] in self?.layoutStage(animated: true) }
        panel.isHidden = true
        root.addSubview(panel)
        root.onLayout = { [weak self] in self?.layout() }
    }

    // MARK: Devices

    private func devicesChanged() {
        let devices = source.devices
        if let current = device {
            if let updated = devices.first(where: { $0.id == current.id }) {
                device = updated
                // An Android phone that just allowed this Mac.
                if state == .failed(.notAuthorized), updated.isReady, !current.isReady { connect(updated) }
            } else {
                // Unplugged: what was recorded is kept.
                lost()
            }
        }
        if device == nil, let first = devices.first { connect(first) }
        render()
    }

    private func connect(_ device: PhoneDevice) {
        if isRecording { finishRecording(reason: .user) }
        self.device = device
        state = .connecting
        render()
        source.start(device) { [weak self] error in
            guard let self, self.device?.id == device.id else { return }
            self.state = error.map { .failed($0) } ?? .live
            self.layoutStage(animated: false)
            self.render()
            if self.state == .live, self.resumesCompact, self.settings.phoneCompact, self.window?.isVisible == true { self.setCompact(true, animated: true, chosen: false) }
        }
    }

    private func lost() {
        if isRecording { finishRecording(reason: .displayDisconnected) }
        source.stop()
        device = nil
        state = .empty
    }

    private func sourceFailed(_ error: PhoneError) {
        if error == .disconnected {
            lost()
            devicesChanged()
            return
        }
        if isRecording { finishRecording(reason: .failed(error.title)) }
        state = .failed(error)
        render()
    }

    private func videoSizeChanged() {
        if var device, source.videoSize.width > 0 {
            device.pixelSize = source.videoSize
            self.device = device
        }
        // The compact window takes the phone's new shape (its first frame, or the phone turned).
        if isCompact, let window, !switchingLook, let visible = Self.visibleFrame(for: window.frame) {
            moveWindow(to: PhoneCompactGeometry.fitted(window.frame, aspect: phoneAspect, in: visible), animated: true)
        }
        layoutStage(animated: true)
        render()
    }

    @objc private func showDeviceMenu() {
        let menu = NSMenu()
        let devices = source.devices
        if devices.isEmpty {
            let item = NSMenuItem(title: L("No phone connected"), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        for candidate in devices {
            let item = NSMenuItem(title: candidate.name, action: #selector(chooseDevice(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = candidate.id
            item.state = candidate.id == device?.id ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let help = NSMenuItem(title: L("Android Setup…"), action: #selector(androidHelp), keyEquivalent: "")
        help.target = self
        menu.addItem(help)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: picker)
    }

    @objc private func chooseDevice(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String, id != device?.id, let chosen = source.devices.first(where: { $0.id == id }) else { return }
        source.stop()
        connect(chosen)
    }

    @objc private func androidHelp() { Self.showAndroidHelp(toolsMissing: source.androidToolsMissing) }

    /// How to turn on USB debugging, and how to install adb when it's missing.
    static func showAndroidHelp(toolsMissing: Bool) {
        let steps = L("On the Android phone, open Settings › About phone and tap Build number seven times. Then open Settings › System › Developer options, turn on USB debugging, connect the cable and allow this Mac.")
        guard toolsMissing else {
            NoticeCenter.shared.show(Notice(style: .info, title: L("Turn on USB debugging"), message: steps, autoDismiss: 20, key: "phone.android"))
            return
        }
        NoticeCenter.shared.show(Notice(style: .info, title: L("Install Android platform tools"),
            message: L("Android phones need adb from Google's platform tools. Install them with Homebrew (brew install android-platform-tools) or Android Studio's SDK Manager, then reopen this window.") + "\n\n" + steps,
            actions: [NoticeAction(title: L("Download Platform Tools"), isPrimary: true, handler: {
                NSWorkspace.shared.open(URL(string: "https://developer.android.com/tools/releases/platform-tools")!)
            })],
            key: "phone.android"))
    }

    private func failureAction() {
        guard case .failed(let error) = state else { return }
        if error == .permissionDenied { Permissions.open(.camera); return }
        if let device { source.stop(); connect(device) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // Back from System Settings with camera access on.
        if case .failed(.permissionDenied) = state, Permissions.camera, let device { connect(device) }
    }

    func windowDidMove(_ notification: Notification) { rememberFrame() }
    func windowDidResize(_ notification: Notification) {
        rememberFrame()
        if isCompact { window?.invalidateShadow() }
    }

    func windowWillClose(_ notification: Notification) {
        rememberFrame()
        compactControls.setShown(false, animated: false)
        if isRecording { finishRecording(reason: .user) }
        hideSettings()
        // The next window makes its own source; this one stops polling adb and showing the phone.
        source.invalidate()
        device = nil
        state = .empty
        if Self.current === self {
            Self.current = nil
        }
    }

    // MARK: Keys

    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53, !panel.isHidden { hideSettings(); return true }
        guard let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if flags == [.command, .shift], key == "m" { toggleCompact(); return true }
        guard flags == .command else { return false }
        switch key {
        case "s": takeScreenshot(); return true
        case "r": toggleRecording(); return true
        // The borderless window has no close button for the menu's Close to press.
        case "w" where isCompact: window?.close(); return true
        default: return false
        }
    }

    // MARK: Screenshot

    @objc func takeScreenshot() {
        guard state == .live, let device, !capturing else { NSSound.beep(); return }
        capturing = true
        let framed = settings.phoneDeviceFrame, color = settings.phoneFrameColor.color
        source.captureFrame { [weak self] image in
            guard let self else { return }
            self.capturing = false
            guard let image else {
                CaptureUI.show(CaptureError.imageUnavailable)
                return
            }
            self.screen.flash()
            // Framing, encoding and the thumbnail stay off the main thread: a phone screen is millions of pixels.
            DispatchQueue.global(qos: .userInitiated).async {
                let final = PhoneScreenshot.image(image, device: device, framed: framed, color: color)
                let preview = QuickDrag.previewCGImage(from: final, maxPixels: 480)
                let document = Result { try PhoneScreenshot.document(final, device: device) }
                DispatchQueue.main.async {
                    switch document {
                    case .success(let document):
                        self.lastDocument = document
                        self.deliverScreenshot(document)
                        self.showThumbnail(preview)
                    case .failure(let error):
                        CaptureUI.show(error)
                    }
                }
            }
        }
    }

    private func showThumbnail(_ image: CGImage?) {
        // The compact window is all phone; the flash is the confirmation there.
        guard !isCompact else { return }
        thumbnail.image = image
        layoutStage(animated: false)
        if thumbnail.isHidden {
            thumbnail.isHidden = false
            RecordingMotion.appear(thumbnail, rise: 8, scale: 0.96, duration: 0.24)
        }
        thumbnailHide?.cancel()
        let hide = DispatchWorkItem { [weak self] in self?.hideThumbnail() }
        thumbnailHide = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: hide)
    }

    private func hideThumbnail() {
        guard !thumbnail.isHidden, !thumbnail.isHovered else {
            if thumbnail.isHovered { showThumbnail(thumbnail.image) }
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = RecordingMotion.reduceMotion ? 0 : 0.2
            thumbnail.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.thumbnail.isHidden = true
            self?.thumbnail.alphaValue = 1
        })
    }

    // MARK: Recording

    @objc func toggleRecording() {
        if isRecording { finishRecording(reason: .user); return }
        guard state == .live, !isFinishing, let device else { NSSound.beep(); return }
        if let onPhone = source.deviceRecording {
            startDeviceRecording(onPhone)
            return
        }
        let phoneAudio = settings.phoneAudio && source.hasAudio && device.kind != .android
        var microphone = settings.phoneMicrophoneID
        if microphone != nil, !Permissions.microphone {
            Permissions.requestAccess(.microphone) { _ in }
            microphone = nil
        }
        let recorder = PhoneRecorder(fileURL: PhoneRecorder.temporaryURL(), phoneAudio: phoneAudio, microphoneID: microphone)
        self.recorder = recorder
        recorder.start()
        source.samples = recorder
        hideSettings()
        startTicking()
        render()
        screen.isRecording = true
    }

    /// Android: the phone records itself (no pause, no sound); the timer runs on the Mac.
    private func startDeviceRecording(_ onPhone: PhoneDeviceRecording) {
        isFinishing = true
        render()
        onPhone.startRecording { [weak self] error in
            guard let self else { return }
            self.isFinishing = false
            if let error {
                self.render()
                NoticeCenter.shared.show(Notice(style: .error, title: L("Recording couldn't start"), message: error.localizedDescription,
                                                autoDismiss: 10, key: "phone.recording.failed"))
                return
            }
            self.deviceRecording = onPhone
            self.deviceRecordingStart = CACurrentMediaTime()
            self.hideSettings()
            self.startTicking()
            self.render()
        }
    }

    @objc func togglePause() {
        guard let recorder else { return }
        if recorder.isPaused { recorder.resume() } else { recorder.pause() }
        render()
    }

    /// The timer keeps counting while the compact window is dragged.
    private func startTicking() {
        let tick = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tickTimer() }
        RunLoop.main.add(tick, forMode: .common)
        self.tick = tick
    }

    private func tickTimer() {
        guard isRecording else { return }
        let elapsed = recordingElapsed
        timer.seconds = elapsed
        compactControls.timer.seconds = elapsed
        if settings.phoneRecordsGIF, elapsed >= 30 { finishRecording(reason: .gifLimit) }
        // screenrecord stops itself at its limit; stop just before, so the Mac copies a finished file.
        else if let onPhone = deviceRecording, elapsed >= onPhone.maximumDuration - 0.5 { finishRecording(reason: .user) }
    }

    /// Ends the recording and hands it to history like a Mac recording.
    func finishRecording(reason: RecordingStopReason) {
        if let onPhone = deviceRecording {
            finishDeviceRecording(onPhone, reason: reason)
            return
        }
        guard let recorder else { return }
        self.recorder = nil
        source.samples = nil
        tick?.invalidate()
        tick = nil
        isFinishing = true
        screen.isRecording = false
        render()
        let gif = settings.phoneRecordsGIF
        let title = device?.name ?? L("Phone")
        recorder.finish(reason: reason) { [self] result in
            switch result {
            case .failure(let error):
                isFinishing = false
                render()
                NoticeCenter.shared.show(Notice(style: .error, title: L("The phone recording couldn't be saved"), message: error.localizedDescription,
                                                autoDismiss: 10, key: "phone.recording.failed"))
                onRecordingFinished?(.failure(error))
            case .success(let recording):
                recorded(recording, title: title, gif: gif)
            }
        }
    }

    private func finishDeviceRecording(_ onPhone: PhoneDeviceRecording, reason: RecordingStopReason) {
        let duration = recordingElapsed
        deviceRecording = nil
        tick?.invalidate()
        tick = nil
        isFinishing = true
        render()
        let gif = settings.phoneRecordsGIF
        let title = device?.name ?? L("Phone")
        let size = source.videoSize.width > 0 ? source.videoSize : (device?.pixelSize ?? .zero)
        onPhone.stopRecording { [self] result in
            switch result {
            case .failure(let error):
                isFinishing = false
                render()
                NoticeCenter.shared.show(Notice(style: .error, title: L("The phone recording couldn't be saved"), message: error.localizedDescription,
                                                autoDismiss: 10, key: "phone.recording.failed"))
                onRecordingFinished?(.failure(error))
            case .success(let file):
                recorded(RecordingResult(fileURL: file, duration: duration, pixelSize: size, hasMicrophone: false, hasSystemAudio: false, stopReason: reason),
                         title: title, gif: gif)
            }
        }
    }

    /// The MP4 on the Mac, converted to a GIF when chosen, then into history.
    private func recorded(_ recording: RecordingResult, title: String, gif: Bool) {
        guard gif else { add(recording, title: title, engineFile: recording.fileURL); return }
        let source = recording.fileURL
        convertToGIF(source) { [self] converted in
            var recording = recording
            if case .success(let file) = converted { recording.fileURL = file }
            // A failed conversion keeps the MP4, which can be exported as a GIF later.
            add(recording, title: title, engineFile: source)
        }
    }

    private func add(_ recording: RecordingResult, title: String, engineFile: URL) {
        isFinishing = false
        render()
        var recording = recording
        // An MP4 says which phone it shows, for the editor's device frame.
        if recording.eventsURL == nil, recording.fileURL.pathExtension.lowercased() == "mp4", let device {
            let url = recording.fileURL.deletingPathExtension().appendingPathExtension("events.json")
            let events = RecordingEvents.phone(device, frame: settings.phoneFrameColor, duration: recording.duration, pixelSize: recording.pixelSize)
            if (try? events.write(to: url)) != nil {
                recording.eventsURL = url
                // Handed out in the frame its screenshots get, as the editor first shows it.
                if settings.phoneDeviceFrame, recording.edit == nil, let framed = events.source.device {
                    recording.edit = RecordingResult.startingEdit(framing: framed, look: settings.defaultVideoLook)
                }
            }
        }
        do {
            let entry = try library.addRecording(recording, title: title, sourceApp: title)
            if engineFile != recording.fileURL { try? FileManager.default.removeItem(at: engineFile) }
            deliverRecording(entry, settings)
            RecordingServices.warmUpEditor()
            explain(recording, entryID: entry.id)
            onRecordingFinished?(.success(entry))
        } catch {
            // Nothing refers to the temporary files any more.
            for file in Set([recording.fileURL, engineFile] + [recording.eventsURL].compactMap { $0 }) { try? FileManager.default.removeItem(at: file) }
            CaptureUI.show(error)
            onRecordingFinished?(.failure(error))
        }
    }

    private func explain(_ recording: RecordingResult, entryID: UUID) {
        let message = L("The %@ recorded before it stopped is saved and can be edited and exported as usual.", Format.duration(recording.duration))
        switch recording.stopReason {
        case .gifLimit:
            Toast.show(L("GIF stopped at 30 seconds"), detail: L("Record a video for anything longer"), symbol: "timer", duration: 3)
        case .displayDisconnected:
            NoticeCenter.shared.show(Notice(style: .warning, title: L("The phone was disconnected, so recording stopped"), message: message,
                actions: [NoticeAction(title: L("Open Recording"), isPrimary: true, handler: { RecordingActions.edit(entryID) })],
                key: "phone.recording.stopped"))
        case .failed(let reason):
            NoticeCenter.shared.show(Notice(style: .warning, title: L("Recording stopped because of an error"),
                message: L("The %@ recorded before the error is saved. %@", Format.duration(recording.duration), reason),
                actions: [NoticeAction(title: L("Open Recording"), isPrimary: true, handler: { RecordingActions.edit(entryID) })],
                key: "phone.recording.stopped"))
        default: break
        }
    }

    // MARK: Settings

    @objc private func toggleSettings() {
        if panel.isHidden { showSettings() } else { hideSettings() }
    }

    private func showSettings() {
        panel.refresh()
        panel.isHidden = false
        settingsButton.isSelectedState = true
        layout()
        RecordingMotion.appear(panel, rise: 4, scale: 0.97, anchor: NSPoint(x: panel.bounds.maxX - 16, y: panel.bounds.maxY), duration: 0.18)
    }

    private func hideSettings() {
        guard !panel.isHidden else { return }
        panel.isHidden = true
        settingsButton.isSelectedState = false
    }

    // MARK: Layout and state

    private func layout() {
        let bounds = root.bounds
        if isCompact {
            stage.frame = bounds
            layoutStage(animated: false)
            return
        }
        let top = PhoneStyle.titleBarHeight, bottom = PhoneStyle.bottomBarHeight
        stage.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top - bottom))
        // Title bar: the picker after the traffic lights, settings at the right.
        let pickerSize = picker.intrinsicContentSize
        picker.frame = NSRect(x: 84, y: (top - pickerSize.height) / 2, width: pickerSize.width, height: pickerSize.height)
        let subtitleWidth = min(textWidth(subtitle), max(0, bounds.width - picker.frame.maxX - 170))
        subtitle.frame = NSRect(x: picker.frame.maxX + 10, y: (top - 16) / 2, width: subtitleWidth, height: 16)
        settingsButton.frame = NSRect(x: bounds.width - 14 - 32, y: (top - 32) / 2, width: 32, height: 32)
        let compactSize = compactButton.intrinsicContentSize
        compactButton.frame = NSRect(x: settingsButton.frame.minX - 8 - compactSize.width, y: (top - 32) / 2, width: compactSize.width, height: 32)
        let chip = timer.intrinsicContentSize
        timer.frame = NSRect(x: compactButton.frame.minX - 10 - chip.width, y: (top - chip.height) / 2, width: chip.width, height: chip.height)
        let subtitleEnd = (timer.isHidden ? compactButton.frame.minX : timer.frame.minX) - 12
        subtitle.frame.size.width = max(0, min(subtitle.frame.width, subtitleEnd - subtitle.frame.minX))
        // Bottom bar: the buttons centered.
        let buttons = [screenshotButton, recordButton, pauseButton].filter { !$0.isHidden }
        let widths = buttons.map { $0.intrinsicContentSize.width }
        var x = (bounds.width - widths.reduce(0, +) - CGFloat(max(0, buttons.count - 1)) * 10) / 2
        let y = bounds.height - bottom + (bottom - 44) / 2
        for (button, width) in zip(buttons, widths) {
            button.frame = NSRect(x: round(x), y: y, width: width, height: 44)
            x += width + 10
        }
        let panelSize = panel.fittingSize
        panel.frame = NSRect(x: bounds.width - 14 - panelSize.width, y: top + 8, width: panelSize.width, height: panelSize.height)
        layoutStage(animated: false)
    }

    /// The phone's screen in pixels, turned the way the phone is.
    private var phonePixelSize: CGSize {
        let size = source.videoSize.width > 0 ? source.videoSize : (device?.pixelSize ?? .zero)
        return size.width > 0 ? size : CGSize(width: 1206, height: 2622)
    }
    /// The width over the height of the phone as shown, with its frame when that's on.
    private var phoneAspect: CGFloat {
        let outer = PhoneCompactGeometry.outerSize(phonePixelSize, framed: settings.phoneDeviceFrame)
        return outer.width / outer.height
    }

    /// The phone fitted to the stage, turned the way the phone is. In the compact window it fills the window.
    private func layoutStage(animated: Bool) {
        let area = isCompact ? stage.bounds : stage.bounds.insetBy(dx: 24, dy: 18)
        guard area.width > 0, area.height > 0 else { return }
        let size = phonePixelSize
        let framed = settings.phoneDeviceFrame
        let kind = device?.kind ?? .iPhone
        let short = min(size.width, size.height)
        let outer = PhoneCompactGeometry.outerSize(size, framed: framed)
        let scale = min(area.width / outer.width, area.height / outer.height)
        let fitted = CGSize(width: floor(outer.width * scale), height: floor(outer.height * scale))
        let frame = NSRect(x: round(area.midX - fitted.width / 2), y: round(area.midY - fitted.height / 2), width: fitted.width, height: fitted.height)
        screen.configure(framed: framed, color: settings.phoneFrameColor.color, kind: kind, screenShort: short * scale)
        if isCompact {
            // The window itself animates between the looks; the phone follows it frame by frame.
            screen.frame = frame
            screen.layoutSubtreeIfNeeded()
            compactControls.frame = screen.screenRect.offsetBy(dx: frame.minX, dy: frame.minY)
            compactControls.radius = screen.screenRadius
            return
        }
        if animated, screen.frame != frame, !screen.isHidden, !RecordingMotion.reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                context.allowsImplicitAnimation = true
                screen.animator().frame = frame
            }
        } else {
            screen.frame = frame
        }
        let empty = emptyView.fittingSize
        emptyView.frame = NSRect(x: round(stage.bounds.midX - empty.width / 2), y: round(stage.bounds.midY - empty.height / 2), width: empty.width, height: empty.height)
        let failure = failureView.fittingSize
        failureView.frame = NSRect(x: round(stage.bounds.midX - failure.width / 2), y: round(stage.bounds.midY - failure.height / 2), width: failure.width, height: failure.height)
        let card = thumbnail.intrinsicContentSize
        thumbnail.frame = NSRect(x: stage.bounds.width - 22 - card.width, y: stage.bounds.height - 22 - card.height, width: card.width, height: card.height)
    }

    private func render() {
        // Compact needs a phone: without one the window is a normal window again, until the phone is back.
        if isCompact, state != .live, state != .connecting {
            setCompact(false, animated: true, chosen: false)
            resumesCompact = true
        }
        let live = state == .live
        let recording = isRecording
        if let device {
            picker.title = device.name
            picker.symbolName = device.kind == .iPad ? "ipad" : device.kind == .android ? "smartphone" : "iphone"
            picker.connected = live
        } else {
            picker.title = L("No device")
            picker.symbolName = "iphone"
            picker.connected = false
        }
        switch state {
        case .empty: subtitle.stringValue = L("Waiting for a phone…")
        case .connecting: subtitle.stringValue = L("Connecting…")
        case .failed(let error): subtitle.stringValue = error.title
        case .live:
            var detailed = device
            if source.videoSize.width > 0 { detailed?.pixelSize = source.videoSize }
            subtitle.stringValue = detailed?.detail ?? ""
        }
        stage.showsPhone = state == .live || state == .connecting
        screen.isHidden = !(state == .live || state == .connecting)
        screen.connecting = state == .connecting
        emptyView.isHidden = state != .empty
        failureView.isHidden = true
        if case .failed(let error) = state {
            failureView.isHidden = false
            failureView.show(error)
        }
        if state != .live { thumbnail.isHidden = true }
        timer.isHidden = !recording
        timer.paused = recorder?.isPaused ?? false
        if recording { timer.seconds = recordingElapsed }
        screenshotButton.isEnabled = live && !isFinishing
        recordButton.isEnabled = (live && !isFinishing) || recording
        recordButton.kind = recording ? .stop : .record
        recordButton.title = recording ? L("Stop") : L("Record")
        // A phone recording itself can't pause.
        pauseButton.isHidden = !recording || deviceRecording != nil
        let paused = recorder?.isPaused ?? false
        pauseButton.title = paused ? L("Resume") : L("Pause")
        pauseButton.symbolName = paused ? "play.fill" : "pause.fill"
        screen.isRecording = recording
        screen.isPaused = paused
        compactButton.isEnabled = live || isCompact
        for view in [picker, subtitle, settingsButton, compactButton, screenshotButton, recordButton] as [NSView] { view.isHidden = isCompact }
        if isCompact {
            timer.isHidden = true
            pauseButton.isHidden = true
            thumbnail.isHidden = true
        }
        compactControls.isHidden = !isCompact
        compactControls.update(name: device?.name ?? L("Phone"), connected: live, keepOnTop: settings.phoneKeepOnTop, enabled: live && !isFinishing,
                               recording: recording, paused: paused, canPause: deviceRecording == nil)
        if recording { compactControls.timer.seconds = recordingElapsed }
        layout()
    }

    // MARK: Compact

    @objc func toggleCompact() { setCompact(!isCompact, animated: true) }

    /// Switches between the full window and just the phone. The phone keeps streaming and a recording keeps going;
    /// `chosen` is false when the window switches by itself, which leaves the remembered look alone.
    func setCompact(_ compact: Bool, animated: Bool, chosen: Bool = true) {
        guard let window = window as? PhoneWindow, compact != isCompact else { return }
        if compact, !(state == .live || state == .connecting) || window.styleMask.contains(.fullScreen) { NSSound.beep(); return }
        if chosen {
            settings.phoneCompact = compact
            resumesCompact = false
        }
        rememberFrame()
        hideSettings()
        let target = compact ? compactFrame(from: window) : fullFrame(around: window.frame)
        let wasKey = window.isKeyWindow
        isCompact = compact
        if compact {
            window.styleMask = [.borderless]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.minSize = NSSize(width: 100, height: 100)
            window.level = settings.phoneKeepOnTop ? .floating : .normal
        } else {
            window.styleMask = Self.fullStyle
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isOpaque = true
            window.backgroundColor = PhoneStyle.background
            window.minSize = Self.fullMinimumSize
            window.level = .normal
        }
        root.compact = compact
        stage.drawsBackground = !compact
        compactControls.alwaysShown = compact && NSWorkspace.shared.isVoiceOverEnabled
        compactControls.setShown(false, animated: false)
        render()
        if wasKey { window.makeKeyAndOrderFront(nil) }
        moveWindow(to: target, animated: animated) { [weak self] in
            guard let self, self.isCompact, let window = self.window else { return }
            window.invalidateShadow()
            if window.frame.contains(NSEvent.mouseLocation) { self.compactControls.setHovering(true) }
        }
    }

    /// Where the compact window goes: where it was last, in the phone's current shape, or else where the phone is
    /// in the full window, so the window shrinks around it.
    private func compactFrame(from window: NSWindow) -> NSRect {
        let aspect = phoneAspect
        if let saved = settings.phoneCompactFrame, let visible = Self.visibleFrame(for: saved) {
            return PhoneCompactGeometry.fitted(saved, aspect: aspect, in: visible)
        }
        let phone = screen.isHidden ? NSRect(x: 0, y: 0, width: 300, height: 300 / aspect) : root.convert(screen.frame, to: nil)
        var frame = window.convertToScreen(phone)
        if screen.isHidden { frame.origin = NSPoint(x: window.frame.midX - frame.width / 2, y: window.frame.midY - frame.height / 2) }
        let visible = Self.visibleFrame(for: window.frame) ?? NSScreen.main?.visibleFrame ?? window.frame
        return PhoneCompactGeometry.fitted(frame, aspect: aspect, in: visible)
    }

    /// Where the full window goes: where it was last, or centered on the phone.
    private func fullFrame(around compact: NSRect) -> NSRect {
        if let saved = settings.phoneFullFrame, Self.visibleFrame(for: saved) != nil { return saved }
        let visible = Self.visibleFrame(for: compact) ?? NSScreen.main?.visibleFrame ?? compact
        let size = NSSize(width: min(760, visible.width), height: min(820, visible.height))
        return PhoneCompactGeometry.onScreen(NSRect(x: round(compact.midX - size.width / 2), y: round(compact.midY - size.height / 2), width: size.width, height: size.height),
                                             in: visible)
    }

    /// The visible part of the screen `frame` is mostly on; nil when it's on none (a display that was unplugged).
    static func visibleFrame(for frame: NSRect) -> NSRect? {
        let screens = NSScreen.screens.filter { $0.frame.intersects(frame) }
        let best = screens.max { $0.frame.intersection(frame).width * $0.frame.intersection(frame).height < $1.frame.intersection(frame).width * $1.frame.intersection(frame).height }
        return best?.visibleFrame
    }

    private func moveWindow(to frame: NSRect, animated: Bool, then done: (() -> Void)? = nil) {
        guard let window else { return }
        switchingLook = true
        let finish = { [weak self] in
            self?.switchingLook = false
            self?.rememberFrame()
            done?()
        }
        guard animated, !RecordingMotion.reduceMotion, window.isVisible, frame != window.frame else {
            window.setFrame(frame, display: true)
            finish()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window.animator().setFrame(frame, display: true)
        }, completionHandler: finish)
    }

    /// Each look keeps its own frame.
    private func rememberFrame() {
        guard let window, !switchingLook, window.isVisible, !window.styleMask.contains(.fullScreen) else { return }
        if isCompact { settings.phoneCompactFrame = window.frame } else { settings.phoneFullFrame = window.frame }
    }

    @objc func toggleKeepOnTop() {
        settings.phoneKeepOnTop.toggle()
        if isCompact { window?.level = settings.phoneKeepOnTop ? .floating : .normal }
        render()
    }

    /// In the compact window a press moves it, a corner resizes it in the phone's shape, and a double-click goes back to
    /// the full window. Edges snap to the screen's.
    private func compactMouseDown(_ event: NSEvent) -> Bool {
        guard isCompact, let window else { return false }
        if event.clickCount == 2 { setCompact(false, animated: true); return true }
        let corner = PhoneCompactGeometry.corner(at: root.convert(event.locationInWindow, from: nil), in: root.bounds)
        let start = NSEvent.mouseLocation, startFrame = window.frame
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let now = NSEvent.mouseLocation
            let visible = (NSScreen.screens.first { $0.frame.contains(now) } ?? window.screen)?.visibleFrame ?? startFrame
            let delta = CGVector(dx: now.x - start.x, dy: now.y - start.y)
            let frame = corner.map { PhoneCompactGeometry.resized(startFrame, corner: $0, by: delta, in: visible) }
                ?? PhoneCompactGeometry.snapped(startFrame.offsetBy(dx: delta.dx, dy: delta.dy), to: visible)
            if frame != window.frame { window.setFrame(frame, display: true) }
            if next.type == .leftMouseUp { break }
        }
        return true
    }

    #if DEBUG
    var rootViewForTesting: NSView { root }
    var screenViewForTesting: PhoneScreenView { screen }
    var thumbnailForTesting: PhoneThumbnailCard { thumbnail }
    var settingsPanelForTesting: PhoneSettingsPanel { panel }
    var subtitleForTesting: String { subtitle.stringValue }
    var pickerTitleForTesting: String { picker.title }
    var buttonsForTesting: (screenshot: PhoneBarButton, record: PhoneBarButton, pause: PhoneBarButton) { (screenshotButton, recordButton, pauseButton) }
    var isTimerShownForTesting: Bool { !timer.isHidden }
    var emptyViewForTesting: PhoneEmptyView { emptyView }
    var failureViewForTesting: PhoneFailureView { failureView }
    func showSettingsForTesting() { showSettings() }
    func hideSettingsForTesting() { hideSettings() }
    /// The screenshot state of the board: the flash held on the screen and the card shown.
    func showFlashForTesting(_ image: CGImage?) {
        screen.holdFlashForTesting(image != nil)
        thumbnail.image = image.flatMap { QuickDrag.previewCGImage(from: $0, maxPixels: 480) }
        thumbnail.isHidden = image == nil
        layoutStage(animated: false)
    }
    func handleKeyForTesting(_ event: NSEvent) -> Bool { handleKey(event) }
    func setTimerForTesting(_ seconds: TimeInterval) { timer.seconds = seconds; compactControls.timer.seconds = seconds }
    var compactControlsForTesting: PhoneCompactControls { compactControls }
    var compactButtonForTesting: PhoneCompactButton { compactButton }
    func hoverForTesting(_ inside: Bool) { root.onHover?(inside) }
    #endif
}

/// The window passes ⌘S, ⌘R, ⇧⌘M and Escape to the controller before the controls see them.
final class PhoneWindow: NSWindow {
    var onKey: ((NSEvent) -> Bool)?
    // Borderless while compact, and still takes the keys.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    /// The menus' Close: a borderless window has no close button to press.
    override func performClose(_ sender: Any?) {
        if styleMask.contains(.titled) { super.performClose(sender) } else { close() }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func cancelOperation(_ sender: Any?) {
        if let event = NSApp.currentEvent, event.type == .keyDown, onKey?(event) == true { return }
        super.cancelOperation(sender)
    }
}

// MARK: - Views

/// The window's background with the title bar and bottom bar; nothing in the compact window, which is just the phone.
final class PhoneRootView: NSView {
    var onLayout: (() -> Void)?
    /// A press that isn't on a control; true when it was handled.
    var onMouseDown: ((NSEvent) -> Bool)?
    /// The pointer came into or left the window.
    var onHover: ((Bool) -> Void)?
    var compact = false { didSet { if compact != oldValue { needsDisplay = true; window?.invalidateCursorRects(for: self) } } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        onLayout?()
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { compact }
    override func mouseDown(with event: NSEvent) {
        if onMouseDown?(event) != true { super.mouseDown(with: event) }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func resetCursorRects() {
        super.resetCursorRects()
        guard compact else { return }
        if #available(macOS 15.0, *) {
            let zone = PhoneCompactGeometry.cornerZone
            for (rect, position) in [(NSRect(x: 0, y: 0, width: zone, height: zone), NSCursor.FrameResizePosition.topLeft),
                                     (NSRect(x: bounds.maxX - zone, y: 0, width: zone, height: zone), .topRight),
                                     (NSRect(x: 0, y: bounds.maxY - zone, width: zone, height: zone), .bottomLeft),
                                     (NSRect(x: bounds.maxX - zone, y: bounds.maxY - zone, width: zone, height: zone), .bottomRight)] {
                addCursorRect(rect, cursor: .frameResize(position: position, directions: .all))
            }
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard !compact else { return }
        PhoneStyle.background.setFill()
        bounds.fill()
        PhoneStyle.rule.setFill()
        NSRect(x: 0, y: PhoneStyle.titleBarHeight - 1, width: bounds.width, height: 1).fill()
        PhoneStyle.bottomBar.setFill()
        NSRect(x: 0, y: bounds.height - PhoneStyle.bottomBarHeight, width: bounds.width, height: PhoneStyle.bottomBarHeight).fill()
        PhoneStyle.rule.setFill()
        NSRect(x: 0, y: bounds.height - PhoneStyle.bottomBarHeight, width: bounds.width, height: 1).fill()
    }
}

/// The middle of the window: a soft radial light behind the phone.
final class PhoneStageView: NSView {
    var showsPhone = true
    var drawsBackground = true { didSet { if drawsBackground != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard drawsBackground else { return }
        let gradient = NSGradient(colors: [PhoneStyle.stageCenter, PhoneStyle.background])
        let radius = max(bounds.width, bounds.height) * 0.7
        // 40% from the top, in a flipped view.
        let center = NSPoint(x: bounds.midX, y: bounds.minY + bounds.height * 0.4)
        gradient?.draw(fromCenter: center, radius: 0, toCenter: center, radius: radius, options: .drawsAfterEndingLocation)
    }
}

/// The phone: an optional drawn frame around the live screen, the recording ring and the screenshot flash.
final class PhoneScreenView: NSView {
    var previewLayer: CALayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            // Under the flash.
            if let previewLayer { host.layer?.insertSublayer(previewLayer, at: 0) }
            host.preview = previewLayer
            needsLayout = true
        }
    }
    var isRecording = false { didSet { if isRecording != oldValue { ring.isHidden = !isRecording; if isRecording { RecordingMotion.appear(ring, duration: 0.2) } } } }
    var isPaused = false { didSet { ring.alphaValue = isPaused ? 0.45 : 1 } }
    var connecting = false { didSet { spinner.isHidden = !connecting; connecting ? spinner.startAnimation(nil) : spinner.stopAnimation(nil) } }
    private(set) var framed = true
    private(set) var frameColor = PhoneFrameColor.graphite.color
    private var kind: PhoneDevice.Kind = .iPhone
    private var screenShort: CGFloat = 306
    private let host = PhoneScreenHost()
    private let ring = PhoneRingView()
    private let flashView = PhoneFlashView()
    private let spinner = NSProgressIndicator()
    #if DEBUG
    private(set) var flashesForTesting = 0
    #endif

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addSubview(host)
        addSubview(ring)
        host.addSubview(flashView)
        flashView.isHidden = true
        ring.isHidden = true
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isHidden = true
        spinner.appearance = NSAppearance(named: .darkAqua)
        addSubview(spinner)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Phone screen"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(framed: Bool, color: NSColor, kind: PhoneDevice.Kind, screenShort: CGFloat) {
        guard framed != self.framed || color != frameColor || kind != self.kind || abs(screenShort - self.screenShort) > 0.5 else { return }
        self.framed = framed; frameColor = color; self.kind = kind; self.screenShort = screenShort
        needsDisplay = true
        needsLayout = true
    }

    /// The screen inside the frame.
    var screenRect: NSRect {
        let bezel = framed ? round(PhoneStyle.bezel(width: screenShort)) : 0
        return bounds.insetBy(dx: bezel, dy: bezel)
    }
    var screenRadius: CGFloat { PhoneStyle.screenRadius(width: screenShort, kind: kind, framed: framed) }
    private var outerRadius: CGFloat { framed ? screenRadius + round(PhoneStyle.bezel(width: screenShort)) : screenRadius }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.frame = screenRect
        host.layer?.cornerRadius = screenRadius
        host.layer?.masksToBounds = true
        previewLayer?.frame = host.bounds
        flashView.frame = host.bounds
        ring.frame = screenRect.insetBy(dx: -1.5, dy: -1.5)
        ring.radius = screenRadius + 1.5
        CATransaction.commit()
        spinner.sizeToFit()
        spinner.frame.origin = NSPoint(x: round(bounds.midX - spinner.frame.width / 2), y: round(bounds.midY - spinner.frame.height / 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        let outer = NSBezierPath(roundedRect: bounds, xRadius: outerRadius, yRadius: outerRadius)
        if framed {
            frameColor.setFill()
            outer.fill()
            NSColor(white: 1, alpha: frameColor.perceivedBrightness < 0.5 ? 0.12 : 0.45).setStroke()
            let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: outerRadius - 0.5, yRadius: outerRadius - 0.5)
            edge.lineWidth = 1
            edge.stroke()
        }
        NSColor.black.setFill()
        NSBezierPath(roundedRect: screenRect, xRadius: screenRadius, yRadius: screenRadius).fill()
    }

    /// A white flash over the screen, as a screenshot is taken.
    func flash() {
        #if DEBUG
        flashesForTesting += 1
        #endif
        flashView.isHidden = false
        flashView.alphaValue = 1
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = RecordingMotion.reduceMotion ? 0.12 : 0.35
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            flashView.animator().alphaValue = 0
        }, completionHandler: { [weak self] in self?.flashView.isHidden = true })
    }

    #if DEBUG
    func holdFlashForTesting(_ held: Bool) { flashView.isHidden = !held; flashView.alphaValue = 1 }
    var isRingShownForTesting: Bool { !ring.isHidden }
    #endif
}

/// Holds the preview layer; draws a still preview's image too, so snapshots of the window include it.
private final class PhoneScreenHost: NSView {
    weak var preview: CALayer?
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        // A still preview (Android's screenshots, the checks' phone), directly or in the combined source's container.
        guard let contents = preview?.contents ?? preview?.sublayers?.first?.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return }
        let image = contents as! CGImage
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let size = CGSize(width: image.width, height: image.height)
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGRect(x: (bounds.width - size.width * scale) / 2, y: (bounds.height - size.height * scale) / 2, width: size.width * scale, height: size.height * scale)
        context.interpolationQuality = .medium
        context.draw(image, in: fitted)
    }
}

private final class PhoneFlashView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 1, alpha: 0.55).setFill()
        bounds.fill()
    }
}

/// The 3 pt red ring around the screen while recording.
private final class PhoneRingView: NSView {
    var radius: CGFloat = 40 { didSet { needsDisplay = true } }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        RecordingBarStyle.record.setStroke()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: radius - 1.5, yRadius: radius - 1.5)
        path.lineWidth = 3
        path.stroke()
    }
}

/// The device button of the title bar: icon, name, a connected dot and a chevron.
final class PhoneDevicePicker: NSButton {
    override var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var symbolName = "iphone" { didSet { needsDisplay = true } }
    var connected = false { didSet { if connected != oldValue { needsDisplay = true } } }
    private var hovering = false
    private var tracking: NSTrackingArea?
    private static let font = Theme.font(13, .semibold)

    init() {
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        identifier = NSUserInterfaceItemIdentifier("phone.device")
        setAccessibilityLabel(L("Phone"))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        title = ""
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 10 + 15 + 8 + RecordingBarButton.width(title, Self.font) + 8 + 7 + 8 + 9 + 10, height: 32)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; RecordingMotion.crossFade(self); needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; RecordingMotion.crossFade(self, duration: 0.18); needsDisplay = true }
    override func mouseDown(with event: NSEvent) {
        animatePressScale(self, pressed: true)
        super.mouseDown(with: event)
        animatePressScale(self, pressed: false)
    }
    override func draw(_ dirtyRect: NSRect) {
        (isHighlighted ? RecordingBarStyle.pressed : hovering ? RecordingBarStyle.hover : RecordingBarStyle.well).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        var x: CGFloat = 10
        if let icon = NSImage.symbol(symbolName, size: 13, weight: .medium) {
            icon.tinted(RecordingBarStyle.text).draw(in: NSRect(x: x + (15 - icon.size.width) / 2, y: (bounds.height - icon.size.height) / 2,
                                                                 width: icon.size.width, height: icon.size.height))
        }
        x += 15 + 8
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: RecordingBarStyle.text]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        x += ceil(size.width) + 8
        (connected ? PhoneStyle.connected : PhoneStyle.waiting).setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: (bounds.height - 7) / 2, width: 7, height: 7)).fill()
        x += 7 + 8
        if let chevron = NSImage.symbol("chevron.down", size: 8, weight: .bold) {
            chevron.tinted(RecordingBarStyle.secondary).draw(in: NSRect(x: x, y: (bounds.height - chevron.size.height) / 2, width: chevron.size.width, height: chevron.size.height))
        }
    }
}

/// The recording timer in the title bar, with a pulsing dot; in the compact window, a dark pill over the screen.
final class PhoneTimerChip: NSView {
    var seconds: TimeInterval = 0 {
        didSet {
            let text = Self.text(seconds)
            guard text != label.stringValue else { return }
            if text.count != label.stringValue.count { invalidateIntrinsicContentSize(); superview?.needsLayout = true }
            label.stringValue = text
            setAccessibilityValue(paused ? L("Paused") : text)
        }
    }
    var paused = false { didSet { if paused != oldValue { updatePulse() } } }
    private let label = makeLabel("00:00", size: 13, weight: .semibold, color: PhoneStyle.timerText)
    private let dot = NSView()
    private let compact: Bool
    private var dotSize: CGFloat { compact ? 7 : 8 }

    init(compact: Bool = false) {
        self.compact = compact
        super.init(frame: .zero)
        wantsLayer = true
        label.font = Theme.digits(compact ? 12 : 13, .semibold)
        addSubview(label)
        dot.wantsLayer = true
        dot.layer?.backgroundColor = RecordingBarStyle.record.cgColor
        dot.layer?.cornerRadius = dotSize / 2
        addSubview(dot)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func text(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) : String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// Wide enough for any minutes and seconds; digits are monospaced, so the chip keeps its width while counting.
    override var intrinsicContentSize: NSSize {
        let sample = seconds >= 3600 ? "0:00:00" : "00:00"
        let width = (sample as NSString).size(withAttributes: [.font: label.font!]).width
        return compact ? NSSize(width: 10 + 7 + 6 + ceil(width) + 4 + 10, height: 26) : NSSize(width: 10 + 8 + 7 + ceil(width) + 4 + 10, height: 28)
    }
    override var isHidden: Bool { didSet { if isHidden != oldValue { updatePulse() } } }
    override func layout() {
        super.layout()
        dot.frame = NSRect(x: 10, y: (bounds.height - dotSize) / 2, width: dotSize, height: dotSize)
        let height = label.intrinsicContentSize.height, x = 10 + dotSize + (compact ? 6 : 7)
        label.frame = NSRect(x: x, y: (bounds.height - height) / 2, width: max(0, bounds.width - x - 8), height: height)
    }
    override func draw(_ dirtyRect: NSRect) {
        (compact ? Theme.hudSurface(0x181A1F, alpha: 0.88) : PhoneStyle.timerFill).setFill()
        let radius = compact ? bounds.height / 2 : 8
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        RecordingBarStyle.record.setFill()
        // The dot is a layer too; drawn here as well so snapshots include it.
        NSBezierPath(ovalIn: NSRect(x: 10, y: (bounds.height - dotSize) / 2, width: dotSize, height: dotSize)).fill()
    }
    private func updatePulse() {
        dot.layer?.removeAnimation(forKey: "pulse")
        setAccessibilityValue(paused ? L("Paused") : label.stringValue)
        guard !isHidden, !paused, !RecordingMotion.reduceMotion else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1
        animation.toValue = 0.35
        animation.duration = 0.7
        animation.autoreverses = true
        animation.repeatCount = .infinity
        dot.layer?.add(animation, forKey: "pulse")
    }
}

/// Screenshot, Record / Stop and Pause in the bottom bar.
final class PhoneBarButton: NSButton {
    enum Kind { case neutral, record, stop }
    var kind: Kind { didSet { if kind != oldValue { RecordingMotion.crossFade(self, duration: 0.16); needsDisplay = true } } }
    override var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true; setAccessibilityLabel(title) } }
    var symbolName: String? { didSet { needsDisplay = true } }
    let key: String?
    private var hovering = false
    private var tracking: NSTrackingArea?
    private static let font = Theme.font(13.5, .semibold), keyFont = Theme.font(11, .medium)

    init(kind: Kind, title: String, symbol: String?, key: String?) {
        self.kind = kind; self.symbolName = symbol; self.key = key
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryPushIn)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool { didSet { if isEnabled != oldValue { needsDisplay = true } } }
    override var isHighlighted: Bool { didSet { if isHighlighted != oldValue { needsDisplay = true } } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var keyWidth: CGFloat { key.map { RecordingBarButton.width($0, Self.keyFont) + 12 } ?? 0 }
    override var intrinsicContentSize: NSSize {
        let lead: CGFloat = kind == .neutral ? (symbolName == nil ? 0 : 17 + 8) : 11 + 8
        return NSSize(width: (kind == .neutral ? 16 : 15) + lead + RecordingBarButton.width(title, Self.font) + (key == nil ? 0 : 8 + keyWidth) + (kind == .neutral ? 16 : 18),
                      height: 44)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }
    private func setHovering(_ value: Bool) {
        guard value != hovering else { return }
        hovering = value
        RecordingMotion.crossFade(self, duration: value ? 0.12 : 0.18)
        needsDisplay = true
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { hovering = false }
    }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return super.mouseDown(with: event) }
        animatePressScale(self, pressed: true)
        super.mouseDown(with: event)
        animatePressScale(self, pressed: false)
    }

    #if DEBUG
    var isHoveringForTesting: Bool { hovering }
    func setHoveringForTesting(_ value: Bool) { setHovering(value) }
    #endif

    override func draw(_ dirtyRect: NSRect) {
        let hot = isEnabled && hovering
        let fill: NSColor
        switch kind {
        case .neutral: fill = isHighlighted ? RecordingBarStyle.pressed : hot ? RecordingBarStyle.hover : NSColor(white: 1, alpha: 0.08)
        case .record: fill = isHighlighted ? RecordingBarStyle.record.blended(withFraction: 0.2, of: .black)! : hot ? RecordingBarStyle.record.blended(withFraction: 0.1, of: .white)! : RecordingBarStyle.record
        case .stop: fill = isHighlighted ? PhoneStyle.stopFill.blended(withFraction: 0.2, of: .black)! : hot ? PhoneStyle.stopFill.blended(withFraction: 0.12, of: .white)! : PhoneStyle.stopFill
        }
        let alpha: CGFloat = isEnabled ? 1 : 0.4
        fill.withAlphaComponent(fill.alphaComponent * alpha).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
        let text = (kind == .neutral ? RecordingBarStyle.text : NSColor.white).withAlphaComponent(alpha)
        var x: CGFloat = kind == .neutral ? 16 : 15
        switch kind {
        case .neutral:
            if let name = symbolName, let icon = NSImage.symbol(name, size: 14, weight: .semibold) {
                icon.tinted(text).draw(in: NSRect(x: x + (17 - icon.size.width) / 2, y: (bounds.height - icon.size.height) / 2, width: icon.size.width, height: icon.size.height))
                x += 17 + 8
            }
        case .record, .stop:
            text.setFill()
            let mark = NSRect(x: x, y: (bounds.height - 11) / 2, width: 11, height: 11)
            (kind == .record ? NSBezierPath(ovalIn: mark) : NSBezierPath(roundedRect: mark, xRadius: 2, yRadius: 2)).fill()
            x += 11 + 8
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: text]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        x += ceil(size.width) + 8
        if let key {
            let cap = NSRect(x: x, y: (bounds.height - 19) / 2, width: keyWidth, height: 19)
            (kind == .neutral ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 1, alpha: 0.2)).withAlphaComponent((kind == .neutral ? 0.08 : 0.2) * alpha).setFill()
            NSBezierPath(roundedRect: cap, xRadius: 5, yRadius: 5).fill()
            let keyAttributes: [NSAttributedString.Key: Any] = [.font: Self.keyFont,
                                                                 .foregroundColor: (kind == .neutral ? RecordingBarStyle.muted : NSColor.white).withAlphaComponent(alpha)]
            let keySize = (key as NSString).size(withAttributes: keyAttributes)
            (key as NSString).draw(at: NSPoint(x: cap.midX - keySize.width / 2, y: cap.midY - keySize.height / 2), withAttributes: keyAttributes)
        }
    }
}

/// "Connect your phone": the steps for an iPhone or iPad, and the Android row.
final class PhoneEmptyView: NSView {
    var onAndroidHelp: (() -> Void)?
    private let icon = PhoneIconTile(symbol: "iphone", fill: PhoneStyle.accentTile, tint: PhoneStyle.accentGlyph)
    private let title = makeLabel(L("Connect your phone"), size: 22, weight: .bold, color: NSColor(hex: 0xF4F5F8))
    private let body = makeLabel(L("Plug in an iPhone or iPad with a cable, unlock it and tap Trust. Its screen appears here, ready to capture or record."),
                                 size: 14, color: RecordingBarStyle.secondary, lines: 0)
    private let iPhoneRow = PhoneOptionRow(badge: "✓", badgeFill: NSColor(srgbRed: 76 / 255, green: 194 / 255, blue: 122 / 255, alpha: 0.18),
                                           badgeText: NSColor(hex: 0x6FD39A), title: L("iPhone / iPad over USB, no app needed"), link: nil)
    private let androidRow = PhoneOptionRow(badge: "A", badgeFill: NSColor(white: 1, alpha: 0.08), badgeText: RecordingBarStyle.cancelGlyph,
                                            title: L("Android with USB debugging"), link: L("How to enable"))
    static let width: CGFloat = 420

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        body.alignment = .center
        body.preferredMaxLayoutWidth = Self.width
        title.alignment = .center
        for view in [icon, title, body, iPhoneRow, androidRow] { addSubview(view) }
        androidRow.onLink = { [weak self] in self?.onAndroidHelp?() }
        identifier = NSUserInterfaceItemIdentifier("phone.empty")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    private var bodyHeight: CGFloat { ceil(body.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: Self.width, height: 400)).height ?? 44) }
    override var fittingSize: NSSize { NSSize(width: Self.width, height: 112 + 18 + 28 + 18 + bodyHeight + 18 + 4 + 48 + 8 + 48) }
    override func layout() {
        super.layout()
        var y: CGFloat = 0
        icon.frame = NSRect(x: (bounds.width - 112) / 2, y: y, width: 112, height: 112)
        y += 112 + 18
        title.frame = NSRect(x: 0, y: y, width: bounds.width, height: 28)
        y += 28 + 18
        body.frame = NSRect(x: 0, y: y, width: bounds.width, height: bodyHeight)
        y += bodyHeight + 18 + 4
        iPhoneRow.frame = NSRect(x: 0, y: y, width: bounds.width, height: 48)
        y += 48 + 8
        androidRow.frame = NSRect(x: 0, y: y, width: bounds.width, height: 48)
    }

    #if DEBUG
    var androidRowForTesting: PhoneOptionRow { androidRow }
    #endif
}

/// The rounded tile with a large symbol at the top of the empty and error states.
final class PhoneIconTile: NSView {
    var symbol: String { didSet { needsDisplay = true } }
    var fill: NSColor { didSet { needsDisplay = true } }
    var tint: NSColor { didSet { needsDisplay = true } }
    init(symbol: String, fill: NSColor, tint: NSColor) {
        self.symbol = symbol; self.fill = fill; self.tint = tint
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.width / 4, yRadius: bounds.width / 4).fill()
        if let image = NSImage.symbol(symbol, size: bounds.width * 0.4, weight: .light) {
            image.tinted(tint).draw(in: NSRect(x: (bounds.width - image.size.width) / 2, y: (bounds.height - image.size.height) / 2,
                                               width: image.size.width, height: image.size.height))
        }
    }
}

/// One way to connect: a round badge, what it is, and an optional link.
final class PhoneOptionRow: NSView {
    var onLink: (() -> Void)?
    private let badge: String, badgeFill: NSColor, badgeText: NSColor
    private let title: String
    private let link: String?
    private var linkButton: NSButton?

    init(badge: String, badgeFill: NSColor, badgeText: NSColor, title: String, link: String?) {
        self.badge = badge; self.badgeFill = badgeFill; self.badgeText = badgeText; self.title = title; self.link = link
        super.init(frame: .zero)
        if let link {
            let button = NSButton(title: link, target: nil, action: nil)
            button.isBordered = false
            button.attributedTitle = NSAttributedString(string: link, attributes: [.font: Theme.font(12), .foregroundColor: PhoneStyle.accentGlyph])
            button.setButtonType(.momentaryChange)
            button.identifier = NSUserInterfaceItemIdentifier("phone.androidHelp")
            ClosureTarget.shared.register(button) { [weak self] in self?.onLink?() }
            addSubview(button)
            linkButton = button
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        if let linkButton {
            linkButton.sizeToFit()
            linkButton.frame.origin = NSPoint(x: bounds.width - 14 - linkButton.frame.width, y: (bounds.height - linkButton.frame.height) / 2)
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 1, alpha: 0.05).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
        let circle = NSRect(x: 14, y: (bounds.height - 24) / 2, width: 24, height: 24)
        badgeFill.setFill()
        NSBezierPath(ovalIn: circle).fill()
        let badgeAttributes: [NSAttributedString.Key: Any] = [.font: Theme.font(12, .bold), .foregroundColor: badgeText]
        let badgeSize = (badge as NSString).size(withAttributes: badgeAttributes)
        (badge as NSString).draw(at: NSPoint(x: circle.midX - badgeSize.width / 2, y: circle.midY - badgeSize.height / 2), withAttributes: badgeAttributes)
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(13), .foregroundColor: NSColor(hex: 0xF4F5F8)]
        let size = (title as NSString).size(withAttributes: attributes)
        let room = bounds.width - 50 - 14 - (linkButton.map { $0.frame.width + 12 } ?? 0)
        (title as NSString).draw(with: NSRect(x: 50, y: (bounds.height - size.height) / 2, width: room, height: size.height),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }
}

/// Why the phone isn't shown, and what to do: open System Settings, or try again.
final class PhoneFailureView: NSView {
    var onAction: (() -> Void)?
    private let icon = PhoneIconTile(symbol: "exclamationmark.triangle", fill: NSColor(srgbRed: 229 / 255, green: 72 / 255, blue: 77 / 255, alpha: 0.14),
                                     tint: PhoneStyle.timerText)
    private let title = makeLabel("", size: 20, weight: .bold, color: NSColor(hex: 0xF4F5F8))
    private let message = makeLabel("", size: 13.5, color: RecordingBarStyle.secondary, lines: 0)
    private let button = PhoneBarButton(kind: .neutral, title: "", symbol: nil, key: nil)
    static let width: CGFloat = 400

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.alignment = .center
        message.alignment = .center
        message.preferredMaxLayoutWidth = Self.width
        for view in [icon, title, message, button] { addSubview(view) }
        button.identifier = NSUserInterfaceItemIdentifier("phone.failure.action")
        ClosureTarget.shared.register(button) { [weak self] in self?.onAction?() }
        identifier = NSUserInterfaceItemIdentifier("phone.failure")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    func show(_ error: PhoneError) {
        icon.symbol = error == .permissionDenied ? "lock" : error == .lockedOrUntrusted ? "lock.iphone" : "exclamationmark.triangle"
        if NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil) == nil { icon.symbol = "lock" }
        title.stringValue = error.title
        message.stringValue = error.message
        button.title = error == .permissionDenied ? L("Open System Settings") : L("Try Again")
        needsLayout = true
    }

    var buttonTitle: String { button.title }
    private var messageHeight: CGFloat { ceil(message.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: Self.width, height: 400)).height ?? 40) }
    private var titleHeight: CGFloat { ceil(title.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: Self.width, height: 200)).height ?? 26) }
    override var fittingSize: NSSize { NSSize(width: Self.width, height: 88 + 18 + titleHeight + 10 + messageHeight + 20 + 44) }
    override func layout() {
        super.layout()
        var y: CGFloat = 0
        icon.frame = NSRect(x: (bounds.width - 88) / 2, y: y, width: 88, height: 88)
        y += 88 + 18
        title.frame = NSRect(x: 0, y: y, width: bounds.width, height: titleHeight)
        y += titleHeight + 10
        message.frame = NSRect(x: 0, y: y, width: bounds.width, height: messageHeight)
        y += messageHeight + 20
        let size = button.intrinsicContentSize
        button.frame = NSRect(x: round((bounds.width - size.width) / 2), y: y, width: size.width, height: 44)
    }
}

/// The last screenshot, at the bottom right of the stage, with Edit and Copy.
final class PhoneThumbnailCard: NSView {
    var image: CGImage? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var onEdit: (() -> Void)?
    var onCopy: (() -> Void)?
    private(set) var isHovered = false
    private var tracking: NSTrackingArea?
    private let edit = RecPillButton(L("Edit"), kind: .plain, height: 26)
    private let copy = RecPillButton(L("Copy"), kind: .plain, height: 26)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true
        for (button, id) in [(edit, "phone.thumbnail.edit"), (copy, "phone.thumbnail.copy")] {
            button.pill = false
            button.identifier = NSUserInterfaceItemIdentifier(id)
            addSubview(button)
        }
        ClosureTarget.shared.register(edit) { [weak self] in self?.onEdit?() }
        ClosureTarget.shared.register(copy) { [weak self] in self?.onCopy?() }
        setLayerShadow(self, radius: 14, blur: 40, offset: 16, opacity: 0.5)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    private var imageHeight: CGFloat {
        guard let image, image.width > 0 else { return 200 }
        return min(220, round(116 * CGFloat(image.height) / CGFloat(image.width)))
    }
    override var intrinsicContentSize: NSSize { NSSize(width: 132, height: 8 + imageHeight + 8 + 26 + 8) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func layout() {
        super.layout()
        let y = 8 + imageHeight + 8
        let width = (bounds.width - 16 - 6) / 2
        edit.frame = NSRect(x: 8, y: y, width: width, height: 26)
        copy.frame = NSRect(x: 8 + width + 6, y: y, width: width, height: 26)
    }
    override func draw(_ dirtyRect: NSRect) {
        RecSurfaceStyle.popoverFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        RecordingBarStyle.border.setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 13.5, yRadius: 13.5)
        border.lineWidth = 1
        border.stroke()
        let rect = NSRect(x: 8, y: 8, width: bounds.width - 16, height: imageHeight)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).addClip()
        if let image, let context = NSGraphicsContext.current?.cgContext {
            let size = CGSize(width: image.width, height: image.height)
            let scale = min(rect.width / size.width, rect.height / size.height)
            let fitted = CGRect(x: rect.midX - size.width * scale / 2, y: rect.midY - size.height * scale / 2, width: size.width * scale, height: size.height * scale)
            // Flipped view: draw the image the right way up.
            context.saveGState()
            context.translateBy(x: 0, y: fitted.maxY + fitted.minY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: fitted)
            context.restoreGState()
        } else {
            RecordingBarStyle.well.setFill()
            rect.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// The settings popover: the device frame and its color, phone audio, a Mac microphone and the recording format.
final class PhoneSettingsPanel: NSView {
    var onChange: (() -> Void)?
    private let settings: AppSettings
    private let screenshotHeading = PhoneSettingsPanel.heading(L("Screenshot"))
    private let recordingHeading = PhoneSettingsPanel.heading(L("Recording"))
    private let frameRow = RecordingBarButton(style: .row, text: L("Device frame"), label: L("Device frame"), identifier: "phone.settings.frame")
    private let colorLabel = makeLabel(L("Frame color"), size: 13, color: RecordingBarStyle.text)
    private let swatches: [(PhoneFrameColor, PhoneSwatch)]
    private let audioRow = RecordingBarButton(style: .row, text: L("Phone audio"), label: L("Phone audio"), identifier: "phone.settings.audio")
    private let micLabel = makeLabel(L("Mac microphone"), size: 13, color: RecordingBarStyle.text)
    private let micButton = NSButton(title: "", target: nil, action: nil)
    private let formatLabel = makeLabel(L("Format"), size: 13, color: RecordingBarStyle.text)
    private let mp4 = RecordingBarButton(style: .segment, text: "MP4", label: L("MP4 Video"), identifier: "phone.settings.mp4")
    private let gif = RecordingBarButton(style: .segment, text: "GIF", label: L("GIF Animation"), identifier: "phone.settings.gif")
    private let knob = RecordingSlidingHighlight(color: RecordingBarStyle.segmentOn, radius: 6)
    private let backdrop = PhonePanelBackdrop()
    static let width: CGFloat = 270
    private static let row: CGFloat = 34

    init(settings: AppSettings) {
        self.settings = settings
        swatches = PhoneFrameColor.allCases.map { ($0, PhoneSwatch(color: $0.color, name: $0.title)) }
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        identifier = NSUserInterfaceItemIdentifier("phone.settings.panel")
        setAccessibilityElement(true)
        setAccessibilityRole(.popover)
        setAccessibilityLabel(L("Capture Settings"))
        addSubview(backdrop)
        backdrop.layer?.addSublayer(knob.layer)
        for view in [screenshotHeading, recordingHeading, frameRow, colorLabel, audioRow, micLabel, micButton, formatLabel, mp4, gif] as [NSView] { addSubview(view) }
        for (_, swatch) in swatches { addSubview(swatch) }
        frameRow.target = self; frameRow.action = #selector(toggleFrame)
        audioRow.target = self; audioRow.action = #selector(toggleAudio)
        mp4.target = self; mp4.action = #selector(chooseFormat(_:))
        gif.target = self; gif.action = #selector(chooseFormat(_:))
        for (color, swatch) in swatches {
            ClosureTarget.shared.register(swatch) { [weak self] in
                self?.settings.phoneFrameColor = color
                self?.refresh()
                self?.onChange?()
            }
        }
        micButton.isBordered = false
        micButton.identifier = NSUserInterfaceItemIdentifier("phone.settings.microphone")
        micButton.target = self
        micButton.action = #selector(showMicrophones)
        setLayerShadow(self, radius: 14, blur: 40, offset: 18, opacity: 0.5)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func heading(_ text: String) -> NSTextField {
        let label = makeLabel(text.localizedUppercase, size: 11, weight: .semibold, color: RecordingBarStyle.muted)
        return label
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}

    func refresh() {
        frameRow.isOn = settings.phoneDeviceFrame
        audioRow.isOn = settings.phoneAudio
        for (color, swatch) in swatches { swatch.isSelectedState = color == settings.phoneFrameColor; swatch.isEnabled = settings.phoneDeviceFrame }
        colorLabel.alphaValue = settings.phoneDeviceFrame ? 1 : 0.45
        let name = settings.phoneMicrophoneID.flatMap { id in RecordingDevices.cachedForSettings?.microphones.first { $0.id == id }?.name }
        let title = settings.phoneMicrophoneID == nil ? L("Off [microphone]") : (name ?? L("On [microphone]"))
        micButton.attributedTitle = NSAttributedString(string: title + " ⌄", attributes: [.font: Theme.font(13), .foregroundColor: RecordingBarStyle.secondary])
        mp4.isOn = !settings.phoneRecordsGIF
        gif.isOn = settings.phoneRecordsGIF
        needsLayout = true
        layoutSubtreeIfNeeded()
        knob.move(to: settings.phoneRecordsGIF ? gif.frame : mp4.frame, animated: window != nil)
    }

    override var fittingSize: NSSize { NSSize(width: Self.width, height: 8 + 26 + Self.row * 2 + 9 + 26 + Self.row * 3 + 8) }

    override func layout() {
        super.layout()
        backdrop.frame = bounds
        let inset: CGFloat = 8, row = Self.row, width = bounds.width - inset * 2
        var y: CGFloat = inset
        screenshotHeading.frame = NSRect(x: inset + 8, y: y + 8, width: width - 16, height: 14)
        y += 26
        frameRow.rowWidth = width
        frameRow.frame = NSRect(x: inset, y: y, width: width, height: row)
        y += row
        colorLabel.frame = NSRect(x: inset + 10, y: y + (row - 17) / 2, width: textWidth(colorLabel), height: 17)
        var x = bounds.width - inset - 10
        for (_, swatch) in swatches.reversed() {
            x -= 22
            swatch.frame = NSRect(x: x, y: y + (row - 22) / 2, width: 22, height: 22)
            x -= 2
        }
        y += row
        backdrop.rule = y + 4
        y += 9
        recordingHeading.frame = NSRect(x: inset + 8, y: y + 8, width: width - 16, height: 14)
        y += 26
        audioRow.rowWidth = width
        audioRow.frame = NSRect(x: inset, y: y, width: width, height: row)
        y += row
        micLabel.frame = NSRect(x: inset + 10, y: y + (row - 17) / 2, width: textWidth(micLabel), height: 17)
        micButton.sizeToFit()
        let micWidth = min(micButton.frame.width, width - micLabel.frame.width - 30)
        micButton.frame = NSRect(x: bounds.width - inset - 10 - micWidth, y: y + (row - micButton.frame.height) / 2, width: micWidth, height: micButton.frame.height)
        y += row
        formatLabel.frame = NSRect(x: inset + 10, y: y + (row - 17) / 2, width: textWidth(formatLabel), height: 17)
        let segment = NSSize(width: max(mp4.intrinsicContentSize.width, gif.intrinsicContentSize.width), height: 26)
        let well = NSRect(x: bounds.width - inset - 8 - segment.width * 2 - 4, y: y + (row - 30) / 2, width: segment.width * 2 + 4, height: 30)
        backdrop.well = well
        mp4.frame = NSRect(x: well.minX + 2, y: well.minY + 2, width: segment.width, height: segment.height)
        gif.frame = NSRect(x: mp4.frame.maxX, y: well.minY + 2, width: segment.width, height: segment.height)
        backdrop.needsDisplay = true
    }

    @objc private func toggleFrame() {
        settings.phoneDeviceFrame.toggle()
        refresh()
        onChange?()
    }
    @objc private func toggleAudio() {
        settings.phoneAudio.toggle()
        refresh()
    }
    @objc private func chooseFormat(_ sender: RecordingBarButton) {
        settings.phoneRecordsGIF = sender === gif
        refresh()
    }
    @objc private func showMicrophones() {
        let menu = NSMenu()
        let off = NSMenuItem(title: L("Off [microphone]"), action: #selector(chooseMicrophone(_:)), keyEquivalent: "")
        off.target = self
        off.state = settings.phoneMicrophoneID == nil ? .on : .off
        menu.addItem(off)
        menu.addItem(.separator())
        for device in RecordingDevices.microphones() {
            let item = NSMenuItem(title: device.name, action: #selector(chooseMicrophone(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device.id
            item.state = device.id == settings.phoneMicrophoneID ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: micButton.bounds.height + 4), in: micButton)
    }
    @objc private func chooseMicrophone(_ item: NSMenuItem) {
        settings.phoneMicrophoneID = item.representedObject as? String
        if settings.phoneMicrophoneID != nil, !Permissions.microphone { Permissions.requestAccess(.microphone) { _ in } }
        refresh()
    }

    #if DEBUG
    var frameRowForTesting: RecordingBarButton { frameRow }
    var audioRowForTesting: RecordingBarButton { audioRow }
    var gifForTesting: RecordingBarButton { gif }
    var swatchesForTesting: [PhoneSwatch] { swatches.map(\.1) }
    var microphoneTitleForTesting: String { micButton.attributedTitle.string }
    #endif
}

private final class PhonePanelBackdrop: NSView {
    var rule: CGFloat = 0
    var well: NSRect = .zero
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        RecSurfaceStyle.popoverFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        RecordingBarStyle.border.setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 13.5, yRadius: 13.5)
        border.lineWidth = 1
        border.stroke()
        NSColor(white: 1, alpha: 0.08).setFill()
        NSRect(x: 16, y: rule, width: bounds.width - 32, height: 1).fill()
        NSBezierPath(roundedRect: well, xRadius: 7, yRadius: 7).fill()
    }
}

/// A frame color choice: a round swatch, ringed when chosen.
final class PhoneSwatch: NSButton {
    let color: NSColor
    var isSelectedState = false { didSet { if isSelectedState != oldValue { RecordingMotion.crossFade(self); needsDisplay = true; setAccessibilityValue(isSelectedState) } } }
    init(color: NSColor, name: String) {
        self.color = color
        super.init(frame: .zero)
        isBordered = false
        title = ""
        bezelStyle = .regularSquare
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityLabel(name)
        setAccessibilityRole(.radioButton)
        toolTip = name
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.45 } }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        animatePressScale(self, pressed: true)
        super.mouseDown(with: event)
        animatePressScale(self, pressed: false)
    }
    override func draw(_ dirtyRect: NSRect) {
        let dot = NSRect(x: (bounds.width - 16) / 2, y: (bounds.height - 16) / 2, width: 16, height: 16)
        if isSelectedState {
            RecordingBarStyle.switchOn.setStroke()
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: -2, dy: -2))
            ring.lineWidth = 2
            ring.stroke()
        }
        color.setFill()
        NSBezierPath(ovalIn: dot).fill()
        NSColor(white: 1, alpha: 0.18).setStroke()
        let edge = NSBezierPath(ovalIn: dot.insetBy(dx: 0.5, dy: 0.5))
        edge.lineWidth = 1
        edge.stroke()
    }
}
