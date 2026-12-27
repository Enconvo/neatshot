import Cocoa
import AVFoundation
import Carbon

/// An engine that records nothing: checks drive its time and its end.
private final class FakeRecordingEngine: RecordingEngine {
    var elapsed: TimeInterval = 0
    var microphoneLevel: Float = 0.6
    var isPaused = false
    var onFinish: ((Result<RecordingResult, Error>) -> Void)?
    var startError: Error?
    var warmUpError: Error?
    /// Keeps the start completion until `completeStart()`, like a capture that takes a moment to start.
    var holdsStart = false
    private var pendingStart: ((Error?) -> Void)?
    private(set) var started: (target: RecordingTarget, options: RecordingOptions, excluded: [CGWindowID])?
    private(set) var warmedUp: (target: RecordingTarget, options: RecordingOptions, excluded: [CGWindowID])?
    private(set) var calls: [String] = []
    private(set) var keys: [String] = []
    private(set) var follows: [CGRect] = []
    private(set) var stopReason: RecordingStopReason?

    func start(target: RecordingTarget, options: RecordingOptions, excludedWindows: [CGWindowID], completion: @escaping (Error?) -> Void) {
        started = (target, options, excludedWindows)
        calls.append("start")
        if holdsStart { pendingStart = completion } else { completion(startError) }
    }
    func completeStart() { let completion = pendingStart; pendingStart = nil; completion?(startError) }
    func warmUp(target: RecordingTarget, options: RecordingOptions, excludedWindows: [CGWindowID]) -> Error? {
        warmedUp = (target, options, excludedWindows)
        return warmUpError
    }
    func pause() { isPaused = true; calls.append("pause") }
    func resume() { isPaused = false; calls.append("resume") }
    func stop() { calls.append("stop") }
    func stop(because reason: RecordingStopReason) { calls.append("stop"); stopReason = reason }
    func discard() { calls.append("discard") }
    func follow(_ area: CGRect) { follows.append(area) }
    func logKey(_ text: String) { keys.append(text) }
    private(set) var typed = 0
    func logTyping() { typed += 1 }
    private(set) var markers = 0
    func logMarker() { markers += 1 }
    var cameraFrames: ((CVPixelBuffer, CMTime) -> Void)?
    private(set) var cameraPlaces: [CGRect] = []
    func placeCamera(_ frame: CGRect) { cameraPlaces.append(frame) }

    func finish(_ reason: RecordingStopReason, file: URL = URL(fileURLWithPath: "/tmp/enshot-fake.mp4")) {
        onFinish?(.success(RecordingResult(fileURL: file, duration: elapsed, pixelSize: CGSize(width: 800, height: 600),
                                           hasMicrophone: false, hasSystemAudio: true, stopReason: reason)))
    }
}

private final class FakeRecordingLibrary: RecordingLibrary {
    private(set) var added: [(result: RecordingResult, title: String, sourceApp: String?)] = []
    func addRecording(_ result: RecordingResult, title: String, sourceApp: String?) throws -> CaptureEntry {
        added.append((result, title, sourceApp))
        return CaptureEntry(id: UUID(), title: title, createdAt: Date(), updatedAt: Date(), pixelWidth: 800, pixelHeight: 600,
                            recognizedText: "", kind: .recording)
    }
    func removeLast() { added.removeLast() }
    func videoURL(for id: UUID) -> URL? { nil }
    func videoEdit(for id: UUID) -> VideoEdit { VideoEdit() }
    func setVideoEdit(_ edit: VideoEdit, for id: UUID) throws {}
}

/// Hosts a HUD view on a plain backdrop, as it would sit over a desktop, and writes a snapshot.
private func hudSnapshot(_ content: NSView, name: String, light: Bool = false, size: NSSize? = nil, layers: Bool = false) throws {
    let size = size ?? NSSize(width: content.frame.width + 48, height: content.frame.height + 48)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
    window.isReleasedWhenClosed = false
    let host = NSView(frame: NSRect(origin: .zero, size: size))
    host.wantsLayer = true
    host.layer?.backgroundColor = (light ? NSColor(hex: 0xE9ECEA) : NSColor(hex: 0x2B2F2D)).cgColor
    if size == content.frame.size {
        // The view is its own backdrop (a bar with its menu open).
        window.contentView = content
    } else {
        content.removeFromSuperview()
        content.setFrameOrigin(NSPoint(x: round((size.width - content.frame.width) / 2), y: size.height - 24 - content.frame.height))
        host.addSubview(content)
        window.contentView = host
    }
    if layers { try layerSnapshot(window: window, name: name) } else { try snapshot(window: window, name: name, maxHeight: 2000) }
}

/// Renders the window's layer tree, for views whose fills, highlights and icons are layers (the recording setup bar):
/// a view snapshot draws only what `draw(_:)` paints. Model values, so a running animation shows its end state.
private func layerSnapshot(window: NSWindow, name: String) throws {
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    defer { window.orderOut(nil) }
    guard let content = window.contentView, let layer = content.layer else { return check(false, "\(name): the window's content has a layer") }
    content.layoutSubtreeIfNeeded()
    func display(_ view: NSView) {
        view.displayIfNeeded()
        view.layer?.displayIfNeeded()
        view.subviews.forEach(display)
    }
    display(content)
    CATransaction.flush()
    let scale: CGFloat = 2
    guard let context = CGContext(data: nil, width: Int(content.bounds.width * scale), height: Int(content.bounds.height * scale), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return }
    context.scaleBy(x: scale, y: scale)
    layer.render(in: context)
    guard let image = context.makeImage() else { return check(false, "\(name): snapshot renders") }
    check(TestRaster(image)?.hasVisiblePixels == true, "\(name): snapshot contains rendered pixels")
    let bitmap = NSBitmapImageRep(cgImage: image)
    bitmap.size = content.bounds.size
    try bitmap.representation(using: .png, properties: [:])!.write(to: TestEnv.output.appendingPathComponent(name + ".png"))
}

func runRecordingHUDChecks() throws {
    let originalEngine = RecordingServices.makeEngine
    let originalLibrary = RecordingServices.library
    let originalAuthorization = RecordingAccess.authorization
    let originalInputMonitoring = RecordingAccess.inputMonitoring
    let originalOpensDevices = RecordingAccess.opensDevices
    let originalDevices = RecordingDevices.overrideForTesting
    let originalHotKeys = RecordingHotKeys.registersWithSystem
    let originalFrameRate = RecordingOptions.displaysMaximumFrameRate
    RecordingHotKeys.registersWithSystem = false
    // The options offer 30 and 60 fps whatever displays the Mac running the checks has.
    RecordingOptions.displaysMaximumFrameRate = { 60 }
    defer {
        RecordingOptions.displaysMaximumFrameRate = originalFrameRate
        RecordingHotKeys.registersWithSystem = originalHotKeys
        RecordingServices.makeEngine = originalEngine
        RecordingServices.library = originalLibrary
        RecordingAccess.authorization = originalAuthorization
        RecordingAccess.inputMonitoring = originalInputMonitoring
        RecordingAccess.opensDevices = originalOpensDevices
        RecordingDevices.overrideForTesting = originalDevices
        if case .screenRecording = ActivityMonitor.shared.current { ActivityMonitor.shared.current = .idle }
    }
    RecordingAccess.opensDevices = false
    RecordingAccess.authorization = { _ in .authorized }
    RecordingAccess.inputMonitoring = { true }
    // The overlays opened here start with nothing chosen.
    RecordingCoordinator.shared.settings.recordingLastSource = nil
    TestEnv.settings.recordingLastSource = nil
    RecordingDevices.overrideForTesting = (microphones: [RecordingDevices.Device(id: "mic.builtin", name: "MacBook Pro Microphone"),
                                                         RecordingDevices.Device(id: "mic.usb", name: "USB Audio CODEC")], cameras: [])

    try checkActionAndModeBar()
    try checkKeystrokesAndLevels()
    try checkSetupBar()
    try checkSetupBarMotion()
    try checkControlPill()
    try checkFinishingCard()
    try checkStateMachine()
    checkOverlaysAsData()
    checkCameraAsTrack()
    checkCameraPreview()
    checkEncoderWarmUp()
    checkScreenshotHandOff()
    checkCameraReconnect()
    checkResizeWindow()
    checkFrameRates()
    checkSpeakerNotes()
}

/// Speaker notes: a window beside what is recorded, left out of the video and of other apps' screen sharing. They scroll
/// while recording, keep their text and look, and what is typed into them is never the recorded app's.
private func checkSpeakerNotes() {
    var model = RecordingNotes()
    check(!model.isShown && model.speed == 4 && model.fontSize == 22 && abs(model.pointsPerSecond - 22 * 1.3 * 0.4) < 0.001,
          "speaker notes are off until turned on, and scroll about 0.4 lines a second")
    model.speed = 40
    model.fontSize = 3
    model.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
    check(model.validated().speed == 10 && model.validated().fontSize == 14 && model.validated().frame == nil, "notes' speed, size and frame are kept in range")
    let older = try? JSONDecoder().decode(RecordingNotes.self, from: Data(#"{"text":"Hi"}"#.utf8))
    check(older?.text == "Hi" && older?.speed == 4 && older?.isShown == false, "notes saved with fewer settings keep the rest at their defaults")
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let placed = RecordingNotes.frame(saved: nil, visible: visible, screens: [visible])
    let moved = CGRect(x: 100, y: 120, width: 400, height: 200)
    check(placed == CGRect(x: 500, y: 639, width: 440, height: 220) && RecordingNotes.frame(saved: moved, visible: visible, screens: [visible]) == moved
          && RecordingNotes.frame(saved: moved.offsetBy(dx: 5000, dy: 0), visible: visible, screens: [visible]) == placed,
          "notes open at the top of the screen, centered, or where they were while that is on a screen")

    let settings = TestEnv.settings
    let savedNotes = settings.recordingNotes, savedOptions = settings.recordingOptions
    var engines: [FakeRecordingEngine] = []
    RecordingServices.makeEngine = { let engine = FakeRecordingEngine(); engines.append(engine); return engine }
    RecordingServices.library = FakeRecordingLibrary()
    let coordinator = RecordingCoordinator(settings: settings)
    coordinator.presentRecording = { _ in }
    coordinator.saveRecording = { _, _ in }
    coordinator.copyRecording = { _, _ in }
    coordinator.announce = { _ in }
    defer {
        coordinator.resetForTesting()
        settings.recordingNotes = savedNotes
        settings.recordingOptions = savedOptions
    }
    guard let screen = NSScreen.screens.first else { return }
    settings.recordingNotes = RecordingNotes()
    var options = RecordingOptions()
    options.countdown = 3
    options.showsCamera = false
    options.microphoneID = nil
    options.showsClicks = false
    options.showsKeystrokes = true
    settings.recordingOptions = options
    coordinator.presentSelection(on: screen, windows: [])
    guard let bar = coordinator.overlayView?.setupBar else { return check(false, "the selection opens for speaker notes") }
    check(coordinator.notes == nil && !bar.showsNotes, "speaker notes turned off don't show")
    bar.openMenuForTesting(.options)
    let row = { bar.optionsPopover?.descendant("rec.setup.notes", as: RecordingBarButton.self) }
    check(row()?.isOn == false, "the recording options offer speaker notes")
    row()?.performClick(nil)
    guard let notes = coordinator.notes else { return check(false, "turning speaker notes on shows them") }
    check(settings.recordingNotes.isShown && bar.showsNotes && row()?.isOn == true && notes.window.isVisible
          && notes.window.level.rawValue > NSWindow.Level.screenSaver.rawValue && notes.window.sharingType == .none
          && notes.window.frame.maxY <= screen.visibleFrame.maxY,
          "turned on, speaker notes show over the selection, hidden from screen sharing")
    bar.closeMenu()

    notes.textView.string = "What to say first.\nThen this."
    notes.textDidChange(Notification(name: NSText.didChangeNotification, object: notes.textView))
    notes.saveNow()
    check(settings.recordingNotes.text == "What to say first.\nThen this.", "what is typed into the notes is kept")
    notes.faster.performClick(nil)
    notes.larger.performClick(nil)
    check(notes.notes.speed == 5 && notes.speedLabel.stringValue == "5" && notes.notes.fontSize == 24 && notes.textView.font?.pointSize == 24
          && settings.recordingNotes.speed == 5 && settings.recordingNotes.fontSize == 24, "the notes' speed and type size change, and are kept")
    while notes.faster.isEnabled { notes.scrollFaster() }
    while notes.larger.isEnabled { notes.makeLarger() }
    let fastest = (notes.notes.speed, notes.notes.fontSize)
    while notes.slower.isEnabled { notes.scrollSlower() }
    while notes.smaller.isEnabled { notes.makeSmaller() }
    check(fastest == (10, 48) && notes.notes.speed == 1 && notes.notes.fontSize == 14, "the notes' speed goes from 1 to 10 and their type from 14 to 48 points")
    for _ in 0..<3 { notes.scrollFaster() }
    for _ in 0..<4 { notes.makeLarger() }

    coordinator.overlayView?.select(NSRect(x: 40, y: 40, width: 300, height: 200))
    coordinator.overlayView?.start()
    let number = CGWindowID(notes.window.windowNumber)
    check(coordinator.notes === notes && engines.last?.warmedUp?.excluded.contains(number) == true && notes.window.level == .statusBar && !notes.isScrolling,
          "during the countdown the notes stay, left out of the capture warming up, and wait")
    coordinator.startNow()
    guard coordinator.state == .recording, let engine = engines.last else { return check(false, "a recording with speaker notes starts") }
    check(engine.started?.excluded.contains(number) == true && coordinator.excludedWindows.contains(number) && notes.isScrolling,
          "the recording leaves the notes out, and they scroll")

    notes.textView.string = (1...80).map { "Line \($0) of what to say" }.joined(separator: "\n")
    notes.textDidChange(Notification(name: NSText.didChangeNotification, object: notes.textView))
    notes.textView.sizeToFit()
    notes.backToTop()
    notes.advance(by: 1)
    let step = notes.notes.pointsPerSecond
    check(notes.maximumOffset > 100 && abs(notes.scrollOffset - step) <= 1, "the notes scroll at their speed (\(notes.scrollOffset) of \(step) points in a second, \(notes.maximumOffset) to scroll)")
    notes.advance(by: 1000)
    check(abs(notes.scrollOffset - notes.maximumOffset) <= 1, "and stop at their end")
    coordinator.togglePause()
    check(!notes.isScrolling, "paused, the notes stop")
    coordinator.togglePause()
    check(notes.isScrolling, "resumed, they go on")

    let letter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                  characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: UInt16(kVK_ANSI_A))!
    notes.window.makeKey()
    notes.window.makeFirstResponder(notes.textView)
    // A panel that doesn't activate the app becomes key once the window server has it.
    let keyBy = Date(timeIntervalSinceNow: 2)
    while !notes.window.isKeyWindow && Date() < keyBy { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    if !notes.window.isKeyWindow {
        // Another app has the keyboard on this machine and keeps it: the rest is checked as if the notes had it.
        print("NOTE: the notes window didn't become key (app active \(NSApp.isActive), key window \(NSApp.keyWindow?.windowNumber ?? 0))")
        notes.keyForTesting = true
    }
    check(notes.window.canBecomeKey && notes.hasKeyboard && notes.isTyping, "the notes can be typed into while recording")
    let before = notes.scrollOffset
    notes.backToTop()
    notes.advance(by: 1)
    coordinator.handleKey(letter)
    check(notes.scrollOffset == 0 && engine.typed == 0 && engine.keys.isEmpty && before > 0,
          "being typed into, the notes stay where they are, and the keys aren't shown or noted")
    notes.window.orderOut(nil)
    notes.window.orderFrontRegardless()
    if notes.keyForTesting != nil { notes.keyForTesting = false }
    coordinator.handleKey(letter)
    check(!notes.hasKeyboard && engine.typed == 1, "keys typed elsewhere are noted again")
    notes.keyForTesting = nil

    notes.advance(by: 2)
    coordinator.restart()
    check(coordinator.notes === notes && notes.scrollOffset == 0 && !notes.isScrolling, "starting over takes the notes back to their top")
    coordinator.startNow()
    coordinator.discard()
    check(coordinator.notes == nil && !notes.window.isVisible && settings.recordingNotes.isShown, "the notes go with the recording, and stay turned on")

    coordinator.presentSelection(on: screen, windows: [])
    guard let again = coordinator.notes else { return check(false, "speaker notes left on show with the next selection") }
    check(again.textView.string.hasPrefix("Line 1 of") && again.notes.speed == 4 && again.notes.fontSize == 22 && again.window.frame == notes.window.frame,
          "the next selection shows them as they were left")
    again.window.performClose(nil)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    check(coordinator.notes == nil && !again.window.isVisible && !settings.recordingNotes.isShown && coordinator.overlayView?.setupBar.showsNotes == false,
          "the notes' close button turns them off")
    coordinator.cancelSelection()
}

/// 120 fps in the options where a display shows it (ProMotion).
private func checkFrameRates() {
    defer { RecordingOptions.displaysMaximumFrameRate = { 60 } }
    var options = RecordingOptions()
    options.framesPerSecond = 120
    func rate(_ popover: RecordingOptionsPopover, _ fps: Int) -> RecordingBarButton? { popover.descendant("rec.menu.fps.\(fps)", as: RecordingBarButton.self) }
    RecordingOptions.displaysMaximumFrameRate = { 120 }
    let fast = RecordingOptionsPopover()
    fast.update(options: options, keystrokesAllowed: true, opensEditor: false)
    check(rate(fast, 120)?.isOn == true && rate(fast, 60)?.isOn == false && rate(fast, 120)?.accessibilityLabel() == L("%d fps", 120),
          "on a ProMotion display the recording options offer 120 fps")
    let bar = RecordingSetupBar(options: options, keystrokesAllowed: true)
    let host = NSView(frame: NSRect(x: 0, y: 0, width: 1600, height: 900))
    host.addSubview(bar)
    bar.selectionPixelSize = CGSize(width: 3024, height: 1964)
    bar.openMenuForTesting(.options)
    let large = bar.optionsPopover
    check(large.map { rate($0, 120)?.isEnabled == false && rate($0, 60)?.isOn == true && $0.showsFrameRateNote
                      && $0.descendant("rec.setup.fpsNote", as: NSTextField.self)?.stringValue == L("120 fps needs a smaller area") } == true,
          "a selection too large to encode at 120 fps dims it, records at 60 and says why")
    bar.selectionPixelSize = CGSize(width: 1920, height: 1080)
    check(bar.optionsPopover.map { rate($0, 120)?.isOn == true && rate($0, 120)?.isEnabled == true && !$0.showsFrameRateNote } == true,
          "a smaller one records at 120 fps")
    bar.closeMenu()
    bar.removeFromSuperview()

    RecordingOptions.displaysMaximumFrameRate = { 60 }
    let plain = RecordingOptionsPopover()
    plain.update(options: options, keystrokesAllowed: true, opensEditor: false)
    check(rate(plain, 120) == nil && rate(plain, 60)?.isOn == true, "without one they offer 30 and 60, a chosen 120 fps showing as 60")
}

/// Resize Window, under Start Recording on a picked window: 16:9 sizes that fit the screen, set through Accessibility
/// (replaced here), the window picked again where it ended up.
private func checkResizeWindow() {
    let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)
    check(RecordingWindowSize.frame(CGRect(x: 200, y: 150, width: 800, height: 500), resizedTo: CGSize(width: 1280, height: 720), in: visible)
          == CGRect(x: 160, y: 0, width: 1280, height: 720)
          && RecordingWindowSize.frame(CGRect(x: 100, y: 100, width: 600, height: 400), resizedTo: CGSize(width: 1280, height: 720), in: visible)
          == CGRect(x: 100, y: 0, width: 1280, height: 720)
          && RecordingWindowSize.frame(CGRect(x: 100, y: 100, width: 600, height: 400), resizedTo: CGSize(width: 1920, height: 1080), in: visible) == nil,
          "a resized window keeps its top-left corner, moved as little as it takes to stay on the screen; a size larger than the screen isn't offered")

    let originalAllowed = RecordingWindowSize.isAllowed, originalResize = RecordingWindowSize.resize
    defer { RecordingWindowSize.isAllowed = originalAllowed; RecordingWindowSize.resize = originalResize }
    var allowed = true
    var asked: [(CGWindowID, CGSize, CGRect)] = []
    var answer: (CGSize) -> Result<CGRect, RecordingWindowSize.Failure> = { size in
        .success(RecordingWindowSize.frame(CGRect(x: 200, y: 150, width: 800, height: 500), resizedTo: size, in: visible) ?? .zero)
    }
    RecordingWindowSize.isAllowed = { allowed }
    RecordingWindowSize.resize = { id, size, within in asked.append((id, size, within)); return answer(size) }

    let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let window = DetectedWindow(windowID: 4545, ownerName: "Safari", title: "Docs", frame: NSRect(x: 200, y: 150, width: 800, height: 500))
    let view = RecordingSelectionView(frame: screen, screenFrame: screen, displayID: 0, backingScale: 2, windows: [window],
                                      options: RecordingOptions(), keystrokesAllowed: true)
    view.visibleFrame = visible
    var allowAsked = 0
    view.onAllowResizing = { allowAsked += 1 }
    view.select(window.frame, window: window)
    check(view.windowSizes == RecordingWindowSize.presets.prefix(1).map { $0 } && view.startBadge.offersSizes && !view.startBadge.sizeButton.isHidden
          && view.startBadge.sizeButton.identifier?.rawValue == "rec.overlay.windowSize",
          "a picked window's size under Start Recording opens Resize Window, with the sizes that fit the screen")
    view.showWindowSizes()
    let menu = view.setupBar.openMenu
    check(view.setupBar.openMenuKind == .windowSize && menu?.superview === view && menu?.rows.map(\.identifier) == ["rec.menu.windowSize.1280x720"]
          && menu?.rows.first?.isChecked == false && (menu.map { $0.frame.maxY <= view.startBadge.frame.maxY } ?? false),
          "Resize Window opens under the size, the window's own size unchecked")
    view.setupBar.pressForTesting("rec.menu.windowSize.1280x720")
    let resized = NSRect(x: 160, y: 0, width: 1280, height: 720)
    check(asked.count == 1 && asked.first?.0 == 4545 && asked.first?.1 == CGSize(width: 1280, height: 720) && asked.first?.2 == visible
          && view.setupBar.openMenu == nil && view.selection == resized && view.target?.windowID == 4545 && view.target?.rect == resized
          && view.noteForTesting == nil && view.makeWindowSizeMenu()?.rows.first?.isChecked == true,
          "choosing a size resizes the window within the screen and picks it again where it is now")
    answer = { _ in .success(CGRect(x: 160, y: 1, width: 1277, height: 719)) }
    view.resizeWindow(to: CGSize(width: 1280, height: 720))
    check(view.selection == NSRect(x: 160, y: 1, width: 1277, height: 719) && view.noteForTesting?.contains("1277 × 719") == true,
          "a window whose app rounds its size is picked at the size it took, and says so")
    answer = { _ in .failure(.fixedSize) }
    view.resizeWindow(to: CGSize(width: 1280, height: 720))
    check(view.selection == NSRect(x: 160, y: 1, width: 1277, height: 719) && view.noteForTesting == L("This window can't be resized"),
          "a window that keeps its size stays picked as it is, and says why")
    allowed = false
    let before = asked.count
    view.resizeWindow(to: CGSize(width: 1280, height: 720))
    check(asked.count == before && allowAsked == 1, "without the permission, nothing is resized and it's asked for")
    view.visibleFrame = NSRect(x: 0, y: 0, width: 1200, height: 700)
    view.select(window.frame, window: window)
    check(view.windowSizes.isEmpty && !view.startBadge.offersSizes && view.startBadge.sizeButton.isHidden, "a screen too small for the sizes offers none")
    view.visibleFrame = visible
    view.choose(.area)
    check(view.windowSizes.isEmpty && view.makeWindowSizeMenu() == nil, "an area has no window to resize")
}

/// Once the editor draws them, an MP4's click rings and keystrokes aren't shown live, only noted beside the video; a GIF
/// still shows them. Keys are listened to only when they are to be shown.
private func checkOverlaysAsData() {
    let settings = TestEnv.settings
    let savedOptions = settings.recordingOptions, savedSwitch = RecordingOptions.keepsOverlaysAsData
    var engines: [FakeRecordingEngine] = []
    RecordingServices.makeEngine = { let engine = FakeRecordingEngine(); engines.append(engine); return engine }
    RecordingServices.library = FakeRecordingLibrary()
    let coordinator = RecordingCoordinator(settings: settings)
    coordinator.presentRecording = { _ in }
    coordinator.saveRecording = { _, _ in }
    coordinator.copyRecording = { _, _ in }
    coordinator.announce = { _ in }
    defer {
        coordinator.resetForTesting()
        settings.recordingOptions = savedOptions
        RecordingOptions.keepsOverlaysAsData = savedSwitch
    }
    guard let screen = NSScreen.screens.first else { return }
    RecordingOptions.keepsOverlaysAsData = true
    func record(_ format: RecordingFormat, keys: Bool = true) -> FakeRecordingEngine? {
        var options = RecordingOptions()
        options.format = format
        options.countdown = 3
        options.showsCamera = false
        options.showsClicks = true
        options.showsKeystrokes = keys
        settings.recordingOptions = options
        coordinator.presentSelection(on: screen, windows: [])
        coordinator.overlayView?.select(NSRect(x: 40, y: 40, width: 300, height: 200))
        coordinator.overlayView?.start()
        coordinator.startNow()
        return coordinator.state == .recording ? engines.last : nil
    }
    let shortcut = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: 0, context: nil,
                                    characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: UInt16(kVK_ANSI_S))!
    let letter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                  characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: UInt16(kVK_ANSI_A))!
    guard let video = record(.video) else { return check(false, "an MP4 recording starts with clicks and keys kept as data") }
    coordinator.handleKey(shortcut)
    coordinator.handleKey(letter)
    check(coordinator.clickRings == nil && coordinator.keystrokeHUD == nil && coordinator.recordedWindows.isEmpty
          && video.started?.options.drawsClicks == false && video.started?.options.drawsKeystrokes == false,
          "an MP4 shows no click rings or keystrokes live")
    check(video.keys == ["⌘S"] && video.typed == 1, "an MP4's shortcuts and typing are still noted for the editor")
    coordinator.discard()
    guard let gif = record(.gif) else { return check(false, "a GIF recording starts") }
    coordinator.handleKey(shortcut)
    check(coordinator.clickRings != nil && coordinator.keystrokeHUD?.text == "⌘S" && gif.keys == ["⌘S"], "a GIF still shows click rings and keystrokes live")
    coordinator.discard()
    guard let quiet = record(.video, keys: false) else { return check(false, "an MP4 recording without keystrokes starts") }
    coordinator.handleKey(shortcut)
    coordinator.handleKey(letter)
    check(quiet.keys.isEmpty && quiet.typed == 0, "without Show Keystrokes nothing about keys is noted")
    coordinator.discard()
}

/// Once the editor draws it, an MP4's camera bubble is a preview left out of the video: made before the capture starts
/// so the capture leaves it out, it hands its pictures to the engine and says where it is.
private func checkCameraAsTrack() {
    let settings = TestEnv.settings
    let savedOptions = settings.recordingOptions, savedSwitch = RecordingOptions.keepsCameraAsTrack, savedFeed = RecordingCameraBubble.openFeed
    var engines: [FakeRecordingEngine] = []
    RecordingServices.makeEngine = { let engine = FakeRecordingEngine(); engines.append(engine); return engine }
    RecordingServices.library = FakeRecordingLibrary()
    var records: [Bool] = []
    RecordingCameraBubble.openFeed = { id, _, recordsFrames in
        records.append(recordsFrames)
        return RecordingCameraFeed(layer: CALayer(), deviceID: id ?? "cam.builtin") {}
    }
    let coordinator = RecordingCoordinator(settings: settings)
    coordinator.presentRecording = { _ in }
    coordinator.saveRecording = { _, _ in }
    coordinator.copyRecording = { _, _ in }
    coordinator.announce = { _ in }
    defer {
        coordinator.resetForTesting()
        settings.recordingOptions = savedOptions
        RecordingOptions.keepsCameraAsTrack = savedSwitch
        RecordingCameraBubble.openFeed = savedFeed
    }
    guard let screen = NSScreen.screens.first else { return }
    RecordingOptions.keepsCameraAsTrack = true
    var options = RecordingOptions()
    options.countdown = 3
    options.showsCamera = true
    settings.recordingOptions = options
    coordinator.presentSelection(on: screen, windows: [])
    coordinator.overlayView?.select(NSRect(x: 40, y: 40, width: 400, height: 300))
    coordinator.overlayView?.start()
    guard case .countdown = coordinator.state, let engine = engines.last, let bubble = coordinator.camera else {
        return check(false, "a recording with the camera beside it counts down with its bubble made")
    }
    let bubbleNumber = CGWindowID(bubble.window.windowNumber)
    check(engine.warmedUp?.excluded.contains(bubbleNumber) == true && !coordinator.recordedWindows.contains(bubbleNumber)
          && bubble.window.isVisible && bubble.window.level == .statusBar && records == [true],
          "the camera's bubble, shown while setting up, is made before the capture warms up, which leaves it out")
    var pictures = 0
    engine.cameraFrames = { _, _ in pictures += 1 }
    coordinator.startNow()
    var picture: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_32BGRA, nil, &picture)
    if let picture { bubble.onFrame?(picture, CMClockGetTime(CMClockGetHostTimeClock())) }
    check(coordinator.state == .recording && bubble.window.isVisible && pictures == 1 && engine.cameraPlaces == [bubble.window.frame]
          && engine.started?.excluded.contains(bubbleNumber) == true, "while recording, the bubble hands the camera's pictures to the engine and says where it is")
    bubble.window.setFrameOrigin(NSPoint(x: bubble.window.frame.minX - 50, y: bubble.window.frame.minY + 20))
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    check(engine.cameraPlaces.last == bubble.window.frame, "a dragged bubble says where it went")
    let moved = bubble.window.frame
    coordinator.stop()
    check(engine.cameraPlaces.last == moved && coordinator.camera == nil, "stopping notes where the bubble was last")
}

/// While setting up, the camera's bubble shows over the overlay where it will be recorded: in the selection's corner,
/// following it until dragged, made again for another camera or size, gone with the camera or the overlay. Recording
/// keeps it where it was left. Without camera access it waits for Start to ask, as before.
private func checkCameraPreview() {
    let settings = TestEnv.settings
    let savedOptions = settings.recordingOptions, savedFeed = RecordingCameraBubble.openFeed, savedAuthorization = RecordingAccess.authorization
    var engines: [FakeRecordingEngine] = []
    RecordingServices.makeEngine = { let engine = FakeRecordingEngine(); engines.append(engine); return engine }
    RecordingServices.library = FakeRecordingLibrary()
    var opened = 0
    RecordingCameraBubble.openFeed = { id, _, _ in opened += 1; return RecordingCameraFeed(layer: CALayer(), deviceID: id ?? "cam.builtin") {} }
    let coordinator = RecordingCoordinator(settings: settings)
    coordinator.announce = { _ in }
    defer {
        coordinator.resetForTesting()
        settings.recordingOptions = savedOptions
        RecordingCameraBubble.openFeed = savedFeed
        RecordingAccess.authorization = savedAuthorization
    }
    guard let screen = NSScreen.screens.first else { return }
    func settle() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
    var options = RecordingOptions()
    options.countdown = 3
    options.showsCamera = true
    settings.recordingOptions = options
    coordinator.presentSelection(on: screen, windows: [], restoringLastSource: false)
    settle()
    guard let view = coordinator.overlayView, let first = coordinator.camera else { return check(false, "the camera's bubble shows while setting up") }
    let side = first.window.frame.width
    check(first.window.isVisible && first.window.level.rawValue > NSWindow.Level.screenSaver.rawValue
          && first.window.frame == RecordingCameraBubble.frame(side: side, in: view.visibleFrame),
          "with the camera on, its bubble shows over the selection overlay before anything is selected (\(first.window.frame))")

    let local = NSRect(x: 60, y: 80, width: 640, height: 400)
    view.select(local)
    guard let area = view.target?.rect else { return check(false, "an area is selected") }
    check(first.window.frame == RecordingCameraBubble.frame(side: side, in: area), "the bubble moves into the selection's corner")
    let dragged = NSPoint(x: area.minX + 40, y: area.maxY - side - 40)
    first.window.setFrameOrigin(dragged)
    view.select(local.insetBy(dx: -20, dy: -10))
    check(first.window.frame.origin == dragged && first.wasMoved, "a bubble dragged inside the selection stays where it was put")
    view.select(NSRect(x: local.maxX + 40, y: local.minY, width: 300, height: 200))
    check(view.target.map { first.window.frame == RecordingCameraBubble.frame(side: side, in: $0.rect) } == true,
          "a bubble left outside the new selection goes back into its corner")
    first.window.setFrameOrigin(NSPoint(x: first.window.frame.minX - 30, y: first.window.frame.minY + 20))
    let center = NSPoint(x: first.window.frame.midX, y: first.window.frame.midY)

    options.cameraSize = .large
    view.setupBar.onChange?(options)
    guard let larger = coordinator.camera else { return check(false, "a larger bubble") }
    check(larger !== first && !first.window.isVisible && larger.window.frame.width == RecordingCameraBubble.side(for: .large)
          && abs(larger.window.frame.midX - center.x) <= 1 && abs(larger.window.frame.midY - center.y) <= 1 && larger.window.isVisible,
          "another size makes the bubble again, centered where it was dragged")
    options.showsCamera = false
    view.setupBar.onChange?(options)
    check(coordinator.camera == nil && !larger.window.isVisible, "turning the camera off takes its bubble away")
    options.showsCamera = true
    view.setupBar.onChange?(options)
    guard let kept = coordinator.camera else { return check(false, "the bubble comes back with the camera") }
    let keptFrame = kept.window.frame
    view.start()
    guard case .countdown = coordinator.state, let engine = engines.last else { return check(false, "Start counts down") }
    check(coordinator.camera === kept && kept.window.isVisible && kept.window.frame == keptFrame && kept.window.level == .statusBar
          && engine.warmedUp?.excluded.contains(CGWindowID(kept.window.windowNumber)) == true,
          "the recording keeps the bubble shown while setting up, where it was, and leaves it out of the capture")
    coordinator.cancelCountdown()
    check(coordinator.camera == nil, "cancelling the countdown takes the bubble away")

    coordinator.presentSelection(on: screen, windows: [], restoringLastSource: false)
    settle()
    let cancelled = coordinator.camera
    coordinator.cancelSelection()
    check(cancelled != nil && coordinator.camera == nil && cancelled?.window.isVisible == false, "closing the overlay takes the bubble away")

    RecordingAccess.authorization = { _ in .notDetermined }
    let openedBefore = opened
    coordinator.presentSelection(on: screen, windows: [], restoringLastSource: false)
    settle()
    check(coordinator.camera == nil && opened == openedBefore, "without camera access no bubble shows while setting up: Start asks first")
    coordinator.cancelSelection()
}

/// The selection overlay has the encoder loaded while an area is chosen, and again for another codec or format.
private func checkEncoderWarmUp() {
    let settings = TestEnv.settings
    let savedOptions = settings.recordingOptions, savedWarmUp = RecordingServices.warmUp
    var warmed: [RecordingOptions] = []
    RecordingServices.warmUp = { warmed.append($0) }
    RecordingServices.makeEngine = { FakeRecordingEngine() }
    RecordingServices.library = FakeRecordingLibrary()
    let coordinator = RecordingCoordinator(settings: settings)
    coordinator.announce = { _ in }
    defer {
        coordinator.resetForTesting()
        settings.recordingOptions = savedOptions
        RecordingServices.warmUp = savedWarmUp
    }
    guard let screen = NSScreen.screens.first else { return }
    var options = RecordingOptions()
    options.showsCamera = false
    options.codec = .h264
    settings.recordingOptions = options
    coordinator.presentSelection(on: screen, windows: [], restoringLastSource: false)
    check(warmed.isEmpty, "the overlay shows before the encoder is loaded")
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    check(warmed.map(\.codec) == [.h264], "once the overlay is up, the encoder it will record with is loaded")
    options.codec = .hevc
    coordinator.overlayView?.setupBar.onChange?(options)
    check(warmed.last?.codec == .hevc, "choosing another codec loads that one")
    coordinator.cancelSelection()
}

/// A camera unplugged while recording shows the placeholder instead of its frozen picture, and comes back when plugged in.
private func checkCameraReconnect() {
    let originalFeed = RecordingCameraBubble.openFeed
    defer { RecordingCameraBubble.openFeed = originalFeed }
    var connected: Set<String> = ["cam.usb"], opened = 0, stopped = 0
    var picture: CALayer?
    RecordingCameraBubble.openFeed = { id, _, _ in
        guard let id = id ?? connected.sorted().first, connected.contains(id) else { return nil }
        opened += 1
        picture = CALayer()
        return RecordingCameraFeed(layer: picture!, deviceID: id) { stopped += 1 }
    }
    var options = RecordingOptions()
    options.cameraID = "cam.usb"
    let bubble = RecordingCameraBubble(options: options, area: NSRect(x: 0, y: 0, width: 800, height: 600))
    let placeholder = { bubble.window.contentView?.subviews.first { $0 is NSImageView }?.isHidden == false }
    check(bubble.showsCamera && !placeholder() && opened == 1 && picture?.superlayer != nil, "the camera bubble shows the chosen camera")
    bubble.cameraDisconnected("cam.other")
    check(bubble.showsCamera && stopped == 0, "unplugging another camera leaves the bubble alone")
    connected = []
    bubble.cameraDisconnected("cam.usb")
    check(!bubble.showsCamera && placeholder() && stopped == 1 && picture?.superlayer == nil,
          "an unplugged camera gives way to the placeholder instead of freezing")
    connected = ["cam.usb", "cam.other"]
    bubble.cameraConnected("cam.other")
    check(!bubble.showsCamera && opened == 1, "plugging in a camera that wasn't chosen doesn't replace the chosen one")
    bubble.cameraConnected("cam.usb")
    check(bubble.showsCamera && !placeholder() && opened == 2, "plugging the chosen camera back in resumes it")
    bubble.close()
    check(stopped == 2, "closing the bubble stops the camera")
    bubble.cameraConnected("cam.usb")
    check(opened == 2, "a closed bubble doesn't reopen a camera")
}

/// The Record Screen shortcut over the screenshot overlay switches to recording, as the mode bar's button does; a
/// recording opened during a screenshot countdown stops that countdown, so its overlay doesn't open on top.
private func checkScreenshotHandOff() {
    guard let screen = NSScreen.screens.first else { print("NOTE: no screen; screenshot hand-off checks skipped"); return }
    let originalScreenRecording = RecordingAccess.screenRecording
    RecordingAccess.screenRecording = { true }
    defer { RecordingAccess.screenRecording = originalScreenRecording }
    let shot = ScreenshotCoordinator.shared, coordinator = RecordingCoordinator.shared
    let panel = OverlayPanel(screen: screen)
    panel.setFrame(NSRect(x: -20000, y: -20000, width: 800, height: 600), display: false)
    panel.contentView = ScreenshotCanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), screenImage: NSImage(size: NSSize(width: 800, height: 600)),
                                             screenCGImage: nil, detectedWindows: [], mode: .area, settings: TestEnv.settings)
    shot.adoptForTesting(panel, then: nil)
    // The last recording was of an area: the hand-off still opens fresh, so the click that picked a window in the
    // screenshot overlay picks one here.
    let lastArea = NSRect(x: 100, y: 100, width: 400, height: 300)
    coordinator.settings.recordingLastSource = RecordingLastSource(kind: .area, rect: lastArea.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY))
    coordinator.toggle()
    check(!shot.isCapturing && !shot.isShowingOverlay && coordinator.state == .selecting,
          "the Record Screen shortcut over the screenshot overlay switches to the recording overlay")
    check(coordinator.overlayView?.targetKind == .window && coordinator.overlayView?.selection == nil && coordinator.overlayView?.isRestored == false,
          "Record Screen from the screenshot overlay starts in pick mode, not with the last recording's area")
    coordinator.resetForTesting()
    // Opened directly (the shortcut, the menu bar, Home), the overlay chooses the last area again.
    coordinator.begin(on: screen)
    check(coordinator.state == .selecting && coordinator.overlayView?.targetKind == .area && coordinator.overlayView?.selection == lastArea
          && coordinator.overlayView?.isRestored == true, "Record Screen opened directly chooses the last recording's area again")
    coordinator.resetForTesting()
    coordinator.settings.recordingLastSource = nil
    checkSelectionAfterHandOff(screen: screen)

    shot.start(.area, delay: 3)
    check(shot.isCountingDown, "a delayed screenshot counts down")
    let recorder = RecordingCoordinator(settings: TestEnv.settings)
    recorder.begin()
    check(recorder.state == .selecting && !shot.isCountingDown && !shot.isCapturing,
          "opening the recording overlay during a screenshot countdown cancels that screenshot")
    recorder.resetForTesting()
    Toast.hide()
}

/// After the screenshot overlay's Record Screen, the recording overlay takes a click on a window, F and a drag, through
/// its window as AppKit delivers them, and Enter then starts the countdown.
private func checkSelectionAfterHandOff(screen: NSScreen) {
    let shot = ScreenshotCoordinator.shared, coordinator = RecordingCoordinator.shared
    func handOff() -> RecordingSelectionView? {
        let panel = OverlayPanel(screen: screen)
        panel.setFrame(NSRect(x: -20000, y: -20000, width: 800, height: 600), display: false)
        panel.contentView = ScreenshotCanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), screenImage: NSImage(size: NSSize(width: 800, height: 600)),
                                                 screenCGImage: nil, detectedWindows: [], mode: .area, settings: TestEnv.settings)
        shot.adoptForTesting(panel, then: nil)
        shot.switchToScreenRecording()
        // The screenshot panel leaves the screen on the next turn.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        return coordinator.overlayView
    }
    func send(_ type: NSEvent.EventType, _ point: NSPoint, in view: NSView) {
        guard let window = view.window else { return }
        let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        window.sendEvent(event)
    }
    func key(_ chars: String, _ code: Int, in view: NSView) {
        guard let window = view.window else { return }
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                          isARepeat: false, keyCode: UInt16(code))!)
    }
    var options = TestEnv.settings.recordingOptions
    let savedOptions = options
    options.countdown = 3; options.microphoneID = nil; options.showsCamera = false
    TestEnv.settings.recordingOptions = options
    defer { TestEnv.settings.recordingOptions = savedOptions; coordinator.resetForTesting() }

    // The window server's view after the hand-off, with the screenshot overlay really on screen first.
    let shotPanel = OverlayPanel(screen: screen)
    shotPanel.contentView = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: screen.frame.size), screenImage: NSImage(size: screen.frame.size),
                                                 screenCGImage: nil, detectedWindows: [], mode: .area, settings: TestEnv.settings)
    shotPanel.makeKeyAndOrderFront(nil)
    shot.adoptForTesting(shotPanel, then: nil)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    let screenshotWasKey = shotPanel.isKeyWindow
    shot.switchToScreenRecording()
    // The window server's list follows once the ordering is committed.
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    if let view = coordinator.overlayView, let panel = view.window as? OverlayPanel {
        let mine = ProcessInfo.processInfo.processIdentifier
        let listed = ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [])
            .filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == mine }
        // Front to back; windows of earlier checks above the overlay level (menus, pop-ups) don't count.
        let overlayLayer = Int(CGWindowLevelForKey(.screenSaverWindow))
        let ordered = listed.filter { ($0[kCGWindowLayer as String] as? Int ?? 0) <= overlayLayer }.compactMap { $0[kCGWindowNumber as String] as? Int }
        print("NOTE: hand-off windows " + listed.prefix(6).map { "\($0[kCGWindowNumber as String] ?? 0)@\($0[kCGWindowLayer as String] ?? 0)" }.joined(separator: " "))
        let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        print("NOTE: hand-off screenshot key before \(screenshotWasKey), key window \(panel.isKeyWindow), app active \(NSApp.isActive), front windows \(ordered.prefix(3)), recording \(panel.windowNumber), screenshot \(shotPanel.windowNumber)")
        check(!shotPanel.isVisible && !ordered.contains(shotPanel.windowNumber), "the screenshot overlay is off screen as soon as Record Screen is chosen")
        // Kept and dormant overlay windows are off screen: none can take a click meant for the overlay in use.
        let otherOverlays = NSApp.windows.filter { $0 is OverlayPanel && $0 !== panel && ordered.contains($0.windowNumber) }
        check(otherOverlays.isEmpty, "no other overlay window is on screen to take its clicks (\(otherOverlays.map(\.windowNumber)))")
        check(panel.isVisible && ordered.first == panel.windowNumber && panel.level == .screenSaver,
              "the recording overlay is the front window at the overlay level")
        // The test application may not be frontmost; the overlay takes the keyboard whenever the screenshot overlay had it.
        check((panel.isKeyWindow || !screenshotWasKey) && panel.firstResponder === view && !shotPanel.isKeyWindow,
              "the recording overlay takes the keyboard from the screenshot overlay, with its view taking keys")
        check(!panel.ignoresMouseEvents && panel.contentView?.hitTest(center) === view,
              "clicks on the recording overlay, also where it is transparent, reach its view")
    } else {
        check(false, "Record Screen over an on-screen screenshot overlay opens the recording overlay")
    }
    coordinator.resetForTesting()
    shotPanel.close()

    guard let view = handOff() else { return check(false, "Record Screen over the screenshot overlay opens the recording overlay") }
    check(coordinator.state == .selecting && view.window?.canBecomeKey == true,
          "the recording overlay can take the keyboard after the hand-off")
    key("f", kVK_ANSI_F, in: view)
    check(view.selection == view.bounds, "F after the hand-off selects the whole screen (\(String(describing: view.selection)))")
    key("\r", kVK_Return, in: view)
    check(coordinator.state == .countdown(3), "Enter after the hand-off starts the countdown (\(coordinator.state))")
    coordinator.resetForTesting()

    guard let dragged = handOff() else { return }
    let a = NSPoint(x: dragged.bounds.midX - 150, y: dragged.bounds.midY - 100), b = NSPoint(x: dragged.bounds.midX + 150, y: dragged.bounds.midY + 100)
    send(.leftMouseDown, a, in: dragged)
    send(.leftMouseDragged, NSPoint(x: a.x + 40, y: a.y + 30), in: dragged)
    send(.leftMouseDragged, b, in: dragged)
    send(.leftMouseUp, b, in: dragged)
    check(dragged.selection?.size == NSSize(width: 300, height: 200), "a drag after the hand-off selects an area (\(String(describing: dragged.selection)))")
    check(dragged.setupBar.descendant("rec.setup.start", as: NSButton.self) != nil, "the setup bar has Start Recording")
    dragged.setupBar.descendant("rec.setup.start", as: NSButton.self)?.performClick(nil)
    check(coordinator.state == .countdown(3), "Start Recording on a dragged area after the hand-off starts the countdown (\(coordinator.state))")
    coordinator.resetForTesting()

    // A click on a window, as a trackpad gives it: the pointer moves a few points between press and release.
    let windowFrame = NSRect(x: 200, y: 150, width: 640, height: 400)
    let detected = DetectedWindow(windowID: 77, ownerName: "Notes", title: "Notes", frame: windowFrame)
    var picker: RecordingSelectionView!
    for (move, name) in [(NSPoint.zero, "a still click"), (NSPoint(x: 6, y: 4), "a click that moves 7 points")] {
        coordinator.resetForTesting()
        coordinator.presentSelection(on: screen, windows: [detected])
        guard let opened = coordinator.overlayView else { return check(false, "the recording overlay opens with a window list") }
        picker = opened
        let press = NSPoint(x: 400, y: 300)
        send(.leftMouseDown, press, in: picker)
        if move != .zero { send(.leftMouseDragged, NSPoint(x: press.x + move.x, y: press.y + move.y), in: picker) }
        send(.leftMouseUp, NSPoint(x: press.x + move.x, y: press.y + move.y), in: picker)
        check(picker.selection == windowFrame && picker.target?.windowID == 77, "\(name) on a window selects that window (\(String(describing: picker.selection)))")
    }
    key("\r", kVK_Return, in: picker)
    check(coordinator.state == .countdown(3), "Enter on a clicked window starts the countdown (\(coordinator.state))")

    // The setup bar shows at once: Window / Area is chosen, and Start Recording waits for a selection.
    coordinator.resetForTesting()
    coordinator.presentSelection(on: screen, windows: [detected])
    guard let fresh = coordinator.overlayView else { return }
    let bar = fresh.setupBar
    func button(_ id: String) -> OverlayHUDButton? { bar.descendant(id, as: OverlayHUDButton.self) }
    check(!bar.isHidden && fresh.targetKind == .window && button("rec.setup.target.window")?.isOn == true
          && button("rec.setup.target.fullScreen")?.isOn == false && button("rec.setup.target.area")?.isOn == false
          && button("rec.setup.start")?.isEnabled == false && fresh.startBadge.isHidden
          && bar.frame.minY == fresh.bounds.minY + 24 && abs(bar.frame.midX - fresh.bounds.midX) <= 1 && bar.frame.width <= fresh.bounds.width - 16,
          "the recording overlay opens with its setup bar at the bottom, Window chosen and nothing to start yet (\(bar.frame))")
    check(!fresh.subviews.contains { $0 is OverlayHintBar }, "the recording overlay has no hint bar")
    send(.leftMouseDown, NSPoint(x: 400, y: 300), in: fresh)
    send(.leftMouseUp, NSPoint(x: 400, y: 300), in: fresh)
    check(fresh.selection == windowFrame && button("rec.setup.start")?.isEnabled == true && coordinator.state == .selecting,
          "a click selects a window and enables Start Recording, without starting")
    let badge = fresh.startBadge
    check(!badge.isHidden && windowFrame.contains(NSPoint(x: badge.button.frame.midX + badge.frame.minX, y: badge.button.frame.midY + badge.frame.minY))
          && abs(badge.frame.midX - windowFrame.midX) <= 1 && badge.detail == "Notes · " + Format.pixels(Int(640 * screen.backingScaleFactor), Int(400 * screen.backingScaleFactor)),
          "Start Recording shows in the middle of the selected window, with its app and size under it (\(badge.detail))")
    check(fresh.frameView.shape == .init(rect: windowFrame, radius: 12, handles: true), "the selected window gets a rounded ring with handles")
    button("rec.setup.target.fullScreen")?.performClick(nil)
    check(fresh.targetKind == .fullScreen && fresh.selection == fresh.bounds && fresh.target?.windowID == nil
          && button("rec.setup.target.fullScreen")?.isOn == true && button("rec.setup.target.window")?.isOn == false,
          "Full Screen selects the whole display")
    check(fresh.frameView.shape == .init(rect: fresh.bounds, radius: 0, handles: false) && abs(badge.frame.midX - fresh.bounds.midX) <= 1
          && badge.detail.hasPrefix(L("Display") + " · "), "the whole display gets a ring at its edge and Start Recording in its middle")
    send(.leftMouseDown, NSPoint(x: 400, y: 300), in: fresh)
    send(.leftMouseDragged, NSPoint(x: 406, y: 304), in: fresh)
    send(.leftMouseUp, NSPoint(x: 406, y: 304), in: fresh)
    check(fresh.targetKind == .fullScreen && fresh.selection == fresh.bounds, "a click, even a wobbly one, keeps Full Screen")
    button("rec.setup.target.area")?.performClick(nil)
    check(fresh.targetKind == .area && fresh.selection == nil && button("rec.setup.start")?.isEnabled == false,
          "Area from the whole display waits for a drag")
    button("rec.setup.target.window")?.performClick(nil)
    check(fresh.targetKind == .window && fresh.selection == nil && button("rec.setup.start")?.isEnabled == false && badge.isHidden,
          "Window clears the selection for a new pick")
    send(.leftMouseDown, NSPoint(x: 1, y: 1), in: fresh)
    send(.leftMouseUp, NSPoint(x: 1, y: 1), in: fresh)
    check(fresh.selection == nil && fresh.targetKind == .window, "a click on no window picks nothing")
    send(.leftMouseDown, NSPoint(x: 400, y: 300), in: fresh)
    send(.leftMouseUp, NSPoint(x: 400, y: 300), in: fresh)
    button("rec.setup.target.area")?.performClick(nil)
    check(fresh.targetKind == .area && fresh.selection == windowFrame && fresh.target?.windowID == nil
          && fresh.frameView.shape == .init(rect: windowFrame, radius: 0, handles: true),
          "Area keeps the picked window's frame, as an area to adjust")
    send(.leftMouseDown, NSPoint(x: 1, y: 1), in: fresh)
    send(.leftMouseUp, NSPoint(x: 1, y: 1), in: fresh)
    check(fresh.selection == windowFrame && fresh.targetKind == .area, "a click outside the area keeps it")
    button("rec.setup.target.window")?.performClick(nil)
    key("f", kVK_ANSI_F, in: fresh)
    check(fresh.targetKind == .fullScreen && fresh.selection == fresh.bounds, "F chooses Full Screen")
    send(.leftMouseDown, NSPoint(x: 100, y: 100), in: fresh)
    send(.leftMouseDragged, NSPoint(x: 200, y: 160), in: fresh)
    send(.leftMouseDragged, NSPoint(x: 420, y: 340), in: fresh)
    send(.leftMouseUp, NSPoint(x: 420, y: 340), in: fresh)
    check(fresh.targetKind == .area && fresh.selection == NSRect(x: 100, y: 100, width: 320, height: 240) && button("rec.setup.target.area")?.isOn == true,
          "dragging from Full Screen selects an area and switches to Area")
    button("rec.setup.target.window")?.performClick(nil)
    send(.leftMouseDown, NSPoint(x: 100, y: 100), in: fresh)
    send(.leftMouseDragged, NSPoint(x: 200, y: 160), in: fresh)
    check(fresh.targetKind == .area && fresh.startBadge.isHidden && fresh.frameView.shape?.handles == false && !fresh.frameView.isMorphing,
          "dragging from Window switches to Area; the ring follows the drag without animating, Start Recording out of the way")
    send(.leftMouseDragged, NSPoint(x: 420, y: 340), in: fresh)
    send(.leftMouseUp, NSPoint(x: 420, y: 340), in: fresh)
    check(!fresh.startBadge.isHidden && fresh.frameView.shape?.handles == true, "Start Recording returns when the drag ends")
    fresh.startBadge.button.performClick(nil)
    check(coordinator.state == .countdown(3) && coordinator.target?.rect.size == NSSize(width: 320, height: 240),
          "Start Recording on the selection starts like Record and Return")
    coordinator.resetForTesting()
    coordinator.presentSelection(on: screen, windows: [detected])
    guard let reopened = coordinator.overlayView else { return }
    key("\u{1b}", kVK_Escape, in: reopened)
    check(coordinator.state == .idle && coordinator.overlayView == nil, "Esc cancels the recording selection")
    coordinator.presentSelection(on: screen, windows: [detected])
    coordinator.overlayView?.modeBar.descendant("overlay.exit", as: OverlayHUDButton.self)?.performClick(nil)
    check(coordinator.state == .idle, "the mode bar's close button cancels the recording selection")
    coordinator.presentSelection(on: screen, windows: [detected])
    coordinator.overlayView?.setupBar.pressForTesting("rec.setup.cancel")
    check(coordinator.state == .idle, "the setup bar's × cancels the recording selection")

    // Full Screen follows the pointer to the display it is on.
    let left = NSRect(x: 0, y: 0, width: 1440, height: 900), right = NSRect(x: 1440, y: 0, width: 2560, height: 1440)
    check(RecordingCoordinator.fullScreenDisplay(pointer: NSPoint(x: 700, y: 400), screens: [left, right], current: left) == nil
          && RecordingCoordinator.fullScreenDisplay(pointer: NSPoint(x: 2000, y: 1000), screens: [left, right], current: left) == right
          && RecordingCoordinator.fullScreenDisplay(pointer: NSPoint(x: 100, y: 100), screens: [left, right], current: right) == left
          && RecordingCoordinator.fullScreenDisplay(pointer: NSPoint(x: -50, y: 100), screens: [left, right], current: left) == nil,
          "Full Screen moves to the display under the pointer, and stays when the pointer is off every display")
    coordinator.presentSelection(on: screen, windows: [])
    coordinator.overlayView?.choose(.fullScreen)
    coordinator.moveFullScreenSelection(to: screen)
    check(coordinator.overlayView?.targetKind == .fullScreen && coordinator.state == .selecting, "moving Full Screen to the display it's already on keeps it")
    coordinator.resetForTesting()

    // Record Screen in the mode bar, already on, records: the selection, or the whole screen without one.
    let recordButton = { (view: RecordingSelectionView) in view.modeBar.descendant("overlay.mode.recordScreen", as: OverlayHUDButton.self) }
    coordinator.presentSelection(on: screen, windows: [detected])
    guard let chosen = coordinator.overlayView else { return }
    send(.leftMouseDown, NSPoint(x: 400, y: 300), in: chosen)
    send(.leftMouseUp, NSPoint(x: 400, y: 300), in: chosen)
    check(recordButton(chosen) != nil, "the recording overlay's mode bar has Record Screen")
    recordButton(chosen)?.performClick(nil)
    check(coordinator.state == .countdown(3) && coordinator.target?.windowID == 77
          && coordinator.target?.rect == windowFrame.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY),
          "Record Screen in recording mode records the selected window after the countdown (\(coordinator.state))")
    coordinator.resetForTesting()
    coordinator.presentSelection(on: screen, windows: [detected])
    guard let empty = coordinator.overlayView else { return }
    recordButton(empty)?.performClick(nil)
    check(coordinator.state == .countdown(3) && coordinator.target?.rect == screen.frame && coordinator.target?.windowID == nil,
          "Record Screen in recording mode without a selection records the whole screen after the countdown (\(String(describing: coordinator.target?.rect)))")
}

// MARK: - Action and mode bar

private func checkActionAndModeBar() throws {
    let action = AppAction.recordScreen
    check(action.defaultShortcut == KeyCombo(kVK_ANSI_M, [.control, .option]) && action.defaultShortcut?.displayString == "⌃⌥M",
          "Record Screen defaults to ⌃⌥M")
    check(action.symbolName != AppAction.recordSteps.symbolName && !action.title.isEmpty, "Record Screen has its own name and symbol")
    check(AppAction.allCases.firstIndex(of: .recordScreen) == 8, "Record Screen keeps its position, so the other hot key IDs keep their numbers")

    let bar = OverlayModeBar()
    var asked = false
    bar.onRecordScreen = { asked = true }
    guard let button = bar.descendant("overlay.mode.recordScreen", as: OverlayHUDButton.self) else { check(false, "mode bar has Record Screen"); return }
    let screenshotWidth = bar.frame.width
    button.performClick(nil)
    check(asked && !button.isOn, "Record Screen in the screenshot mode bar asks for the recording overlay")
    bar.isRecordingScreen = true
    check(button.isOn && bar.descendant("overlay.delay", as: OverlayHUDButton.self)?.isHidden == true
          && bar.descendant("overlay.mode.area", as: OverlayHUDButton.self)?.isOn == false && bar.frame.width < screenshotWidth,
          "in recording mode, Record Screen is on and the screenshot-only options are hidden")
    try hudSnapshot(bar, name: "rec-mode-bar")
}

// MARK: - Keystrokes and levels

private func checkKeystrokesAndLevels() throws {
    let text = { (code: Int, flags: NSEvent.ModifierFlags, chars: String, scope: KeystrokeScope, secure: Bool) in
        KeystrokeFormatter.text(keyCode: code, modifiers: flags, characters: chars, scope: scope, secureInput: secure)
    }
    check(text(kVK_ANSI_4, [.command, .shift], "4", .combinations, false) == "⇧⌘4", "a shortcut shows in the standard modifier order")
    check(text(kVK_ANSI_C, [.control, .option], "c", .combinations, false) == "⌃⌥C", "Control-Option combinations are shown")
    check(text(kVK_ANSI_A, [], "a", .combinations, false) == nil && text(kVK_ANSI_A, [.shift], "A", .combinations, false) == nil,
          "plain typing (and Shift alone) isn't shown when only combinations are")
    check(text(kVK_ANSI_A, [], "a", .all, false) == "A" && text(kVK_Return, [], "\r", .all, false) == "↩", "all keys are shown when asked")
    check(text(kVK_ANSI_V, [.command], "v", .all, true) == nil, "nothing is shown while secure input (a password field) is on")
    check(KeystrokeFormatter.appending("B", to: "A", isPlainCharacter: true) == "AB"
          && KeystrokeFormatter.appending("⌘C", to: "AB", isPlainCharacter: false) == "⌘C"
          && KeystrokeFormatter.appending("D", to: "⌘C", isPlainCharacter: true) == "D", "typed letters run together; combinations stand alone")

    check(RecordingLevel.normalized(rms: 1) == 1 && RecordingLevel.normalized(rms: 0) == 0 && RecordingLevel.normalized(rms: .nan) == 0
          && abs(RecordingLevel.normalized(rms: 0.1) - 0.6) < 0.001 && RecordingLevel.normalized(rms: 0.001) == 0,
          "microphone levels map -50…0 dB to 0…1")
    let samples: [Float] = [0.5, -0.5, 0.5, -0.5]
    check(samples.withUnsafeBufferPointer { abs(RecordingLevel.rms($0) - 0.5) < 0.0001 }, "RMS of a square wave is its amplitude")
}

// MARK: - Setup bar

private func checkSetupBar() throws {
    let settings = TestEnv.settings
    settings.recordingOptions = RecordingOptions()
    let originalDevices = RecordingDevices.overrideForTesting
    let originalMotion = RecordingMotion.reduceMotionForTesting
    defer { RecordingDevices.overrideForTesting = originalDevices; RecordingMotion.reduceMotionForTesting = originalMotion }
    let cameras = [RecordingDevices.Device(id: "cam.builtin", name: "FaceTime HD Camera"), RecordingDevices.Device(id: "cam.desk", name: "Desk View Camera")]
    RecordingDevices.overrideForTesting = (microphones: originalDevices?.microphones ?? [], cameras: cameras)
    var options = RecordingOptions()
    options.microphoneID = "mic.builtin"
    var changed: RecordingOptions?
    var editorChosen: [Bool] = []
    let bar = RecordingSetupBar(options: options, keystrokesAllowed: true)
    bar.onChange = { changed = $0 }
    bar.onToggleEditor = { editorChosen.append($0) }
    let host = NSView(frame: NSRect(x: 0, y: 0, width: 1240, height: 420))
    host.wantsLayer = true
    host.layer?.backgroundColor = NSColor(hex: 0x2B2F2D).cgColor
    host.addSubview(bar)
    bar.setFrameOrigin(NSPoint(x: round((host.bounds.width - bar.frame.width) / 2), y: 24))
    func button(_ id: String) -> RecordingBarButton? { bar.descendant(id, as: RecordingBarButton.self) ?? bar.optionsPopover?.descendant(id, as: RecordingBarButton.self) }
    let order = ["cancel", "target.fullScreen", "target.window", "target.area", "camera", "microphone", "sound", "format.video", "format.gif", "options", "start"]
    let frames = order.compactMap { button("rec.setup." + $0)?.frame }
    check(frames.count == order.count && zip(frames, frames.dropFirst()).allSatisfy { $0.maxX <= $1.minX } && bar.frame.height == 72,
          "the bar has ×, Display, Window, Area, camera, microphone, system audio, MP4 and GIF, options and Record, left to right")
    check(["target.fullScreen", "target.window", "target.area"].allSatisfy { button("rec.setup." + $0)?.frame.size.height == 56 && (button("rec.setup." + $0)?.frame.width ?? 0) >= 68 }
          && button("rec.setup.target.window")?.isOn == true && button("rec.setup.start")?.isEnabled == false,
          "the targets are 68 × 56 tiles, Window chosen; Record waits for a selection")
    check(bar.microphoneTextForTesting == "MacBook Pro Microphone" && !bar.meter.isHidden && bar.cameraTextForTesting == L("No Camera")
          && button("rec.setup.camera")?.isOn == false && button("rec.setup.sound")?.isOn == true,
          "the bar names the microphone with its meter, no camera, and system audio on")
    for id in ["fps", "countdown", "clicks", "keys", "keysWarning", "allowKeys"] {
        check(bar.descendant("rec.setup." + id) == nil, "\(id) moved from the bar into its options")
    }

    // A wide bar stays the same width whatever is chosen.
    let width = bar.frame.width
    bar.pressForTesting("rec.setup.format.gif")
    check(changed?.format == .gif && button("rec.setup.sound")?.isEnabled == false && button("rec.setup.microphone")?.isEnabled == false && bar.meter.isHidden,
          "GIF is chosen, without sound or microphone")
    bar.pressForTesting("rec.setup.format.video")
    bar.pressForTesting("rec.setup.sound")
    check(changed?.recordsSystemAudio == false && button("rec.setup.sound")?.isOn == false, "system audio can be turned off")
    bar.pressForTesting("rec.setup.sound")

    // Camera.
    bar.openMenuForTesting(.camera)
    guard let cameraMenu = bar.openMenu else { return check(false, "the camera menu opens") }
    check(bar.openMenuKind == .camera && cameraMenu.rows.map(\.identifier) == ["rec.menu.camera.none", "rec.menu.camera.cam.builtin", "rec.menu.camera.cam.desk", "rec.menu.camera.settings"]
          && cameraMenu.rows[0].isChecked && cameraMenu.frame.minY >= bar.frame.maxY, "the camera menu, above the bar, lists No Camera and each camera")
    bar.pressForTesting("rec.menu.camera.cam.desk")
    check(changed?.showsCamera == true && changed?.cameraID == "cam.desk" && bar.cameraTextForTesting == "Desk View Camera" && button("rec.setup.camera")?.isOn == true
          && bar.openMenu == nil, "a camera is chosen from the pill")
    bar.openMenuForTesting(.camera)
    bar.pressForTesting("rec.menu.camera.none")
    check(changed?.showsCamera == false && bar.cameraTextForTesting == L("No Camera"), "the camera can be turned off")

    // Microphone, with its meter on a layer of its own.
    bar.openMenuForTesting(.microphone)
    guard let menu = bar.openMenu else { return check(false, "microphone menu opens") }
    check(menu.rows.count == 4 && menu.rows[1].isChecked && menu.rows[1].showsLevel && menu.rows.last?.isFooter == true,
          "the microphone menu lists No Microphone, each microphone (the chosen one with its level) and Recording Settings")
    menu.level = 0.7
    try hudSnapshot(host, name: "rec-setup-v3-mic-menu", size: host.frame.size, layers: true)
    bar.pressForTesting("rec.menu.mic.mic.usb")
    check(changed?.microphoneID == "mic.usb" && bar.microphoneTextForTesting == "USB Audio CODEC", "another microphone can be chosen")
    bar.openMenuForTesting(.microphone)
    bar.pressForTesting("rec.menu.mic.none")
    check(changed?.microphoneID == nil && bar.microphoneTextForTesting == L("No Microphone") && bar.meter.isHidden, "recording without a microphone")
    bar.pressForTesting("rec.menu.mic.mic.builtin")
    check(bar.frame.width == width, "the bar keeps its width as the format, camera and microphone change (\(Int(width)) pt)")

    let redrawsBefore = bar.meter.redrawsForTesting
    for level: Float in [0.1, 0.12, 0.15, 0.2, 0.22, 0.6, 0.62, 0.65] { bar.showLevel(level) }
    let redraws = bar.meter.redrawsForTesting - redrawsBefore
    check(bar.meter.litBars == 3 && redraws == 2 && !bar.needsLayout,
          "the meter redraws only itself, and only when a bar lights up or goes out (\(redraws) redraws)")
    check(RecordingSetupBar.meterInterval >= 1.0 / 15 - 0.0001, "the meter updates at 15 Hz at most")

    // Options: frame rate, countdown, clicks and keystrokes.
    bar.openMenuForTesting(.options)
    guard let popover = bar.optionsPopover else { return check(false, "the options popover opens") }
    let optionsFrame = host.convert(button("rec.setup.options")?.frame ?? .zero, from: bar)
    check(bar.openMenuKind == .options && popover.superview === host && popover.frame.minY == bar.frame.maxY + 8 && button("rec.setup.options")?.isOn == true
          && popover.frame.minX <= optionsFrame.midX && popover.frame.maxX >= optionsFrame.midX && popover.frame.width >= 248,
          "the options open above their button")
    check(button("rec.menu.fps.30")?.isOn == true && button("rec.menu.countdown.3")?.isOn == true && button("rec.setup.clicks")?.isOn == true
          && button("rec.setup.keys")?.isOn == true && popover.descendant("rec.setup.keysWarning")?.isHidden == true,
          "the options show 30 fps, a 3 second countdown, clicks and keystrokes")
    try hudSnapshot(host, name: "rec-setup-v3-options-en", size: host.frame.size, layers: true)
    bar.pressForTesting("rec.menu.fps.60")
    check(changed?.framesPerSecond == 60 && button("rec.menu.fps.60")?.isOn == true && bar.optionsPopover === popover, "60 fps is chosen, with the options still open")
    bar.pressForTesting("rec.menu.countdown.0")
    check(changed?.countdown == 0 && button("rec.menu.countdown.0")?.isOn == true, "the countdown can be turned off")
    bar.pressForTesting("rec.setup.clicks")
    check(changed?.showsClicks == false && button("rec.setup.clicks")?.isOn == false, "clicks can be turned off")
    bar.pressForTesting("rec.setup.clicks")
    check(button("rec.setup.editor")?.isOn == false && (button("rec.setup.editor")?.frame.maxY ?? .infinity) <= (button("rec.setup.keys")?.frame.minY ?? 0),
          "Open in Editor When Done is off, under the keystrokes")
    bar.pressForTesting("rec.setup.editor")
    check(editorChosen == [true] && bar.opensEditor && button("rec.setup.editor")?.isOn == true && changed?.showsClicks == true,
          "the recording can be set to open in the editor when done, from the options")
    bar.pressForTesting("rec.setup.editor")
    check(editorChosen == [true, false] && button("rec.setup.editor")?.isOn == false, "and back to the quick overlay")
    bar.pressForTesting("rec.setup.options")
    check(bar.optionsPopover == nil && popover.superview == nil && button("rec.setup.options")?.isOn == false, "the options button closes the options again")
    bar.removeFromSuperview()

    // Without Input Monitoring the options button has a badge and the options say why keystrokes are off.
    var allowAsked = false
    let blocked = RecordingSetupBar(options: RecordingOptions(), keystrokesAllowed: false)
    blocked.onAllowKeystrokes = { allowAsked = true }
    check(blocked.showsKeystrokeWarning && blocked.descendant("rec.setup.options", as: RecordingBarButton.self)?.badge == true && blocked.frame.size == bar.frame.size,
          "keystrokes without Input Monitoring badge the options button, without changing the bar")
    let blockedHost = NSView(frame: host.frame)
    blockedHost.wantsLayer = true
    blockedHost.layer?.backgroundColor = NSColor(hex: 0x2B2F2D).cgColor
    blockedHost.addSubview(blocked)
    blocked.setFrameOrigin(NSPoint(x: round((blockedHost.bounds.width - blocked.frame.width) / 2), y: 24))
    blocked.openMenuForTesting(.options)
    check(blocked.optionsPopover?.descendant("rec.setup.keysWarning", as: NSTextField.self)?.isHidden == false
          && blocked.optionsPopover?.descendant("rec.setup.keys", as: RecordingBarButton.self)?.isOn == false
          && blocked.optionsPopover?.descendant("rec.setup.keys", as: RecordingBarButton.self)?.badge == true,
          "the options say keystrokes need Input Monitoring")
    if let keysRow = blocked.optionsPopover?.descendant("rec.setup.keys", as: RecordingBarButton.self),
       let warning = blocked.optionsPopover?.descendant("rec.setup.keysWarning"),
       let editorRow = blocked.optionsPopover?.descendant("rec.setup.editor", as: RecordingBarButton.self) {
        check(warning.frame.maxY <= keysRow.frame.minY && editorRow.frame.maxY <= warning.frame.minY && editorRow.frame.minY >= 0,
              "the warning sits under the keystrokes row, above the editor's")
    } else { check(false, "the blocked options have the keystrokes row, its warning and the editor row") }
    try hudSnapshot(blockedHost, name: "rec-setup-v3-keys-warning", size: blockedHost.frame.size, layers: true)
    blocked.pressForTesting("rec.setup.allowKeys")
    check(allowAsked && blocked.optionsPopover == nil, "the warning offers to allow Input Monitoring")
    blocked.removeFromSuperview()

    // Motion: the bar rises in, the options grow from their button; Reduce Motion keeps only the fades.
    for reduce in [false, true] {
        RecordingMotion.reduceMotionForTesting = reduce
        let moving = RecordingSetupBar(options: options, keystrokesAllowed: true)
        let stage = NSView(frame: host.frame)
        stage.wantsLayer = true
        stage.addSubview(moving)
        moving.animateIn()
        let spring = moving.layer?.animation(forKey: "rec.appear.transform") as? CASpringAnimation
        if let spring { print("NOTE: setup bar spring \(spring.duration) s, settles in \(spring.settlingDuration) s") }
        check(moving.layer?.animation(forKey: "rec.appear.opacity") != nil && (spring != nil) == !reduce
              && (spring.map { $0.duration <= 0.25 && $0.settlingDuration < 0.4 } ?? true),
              reduce ? "with Reduce Motion the bar only fades in" : "the bar fades in and rises with a short spring")
        moving.openMenuForTesting(.options)
        let grows = moving.optionsPopover?.layer?.animation(forKey: "rec.appear.transform") != nil
        check(moving.optionsPopover?.layer?.animation(forKey: "rec.appear.opacity") != nil && grows == !reduce,
              reduce ? "with Reduce Motion the options only fade in" : "the options grow from their button")
        moving.tearDown()
    }
    RecordingMotion.reduceMotionForTesting = originalMotion

    for (language, suffix) in [("en", "en"), ("zh-Hans", "zh-hans"), ("zh-Hant", "zh-hant"), ("ja", "ja")] {
        try withLanguage(language) {
            var options = RecordingOptions()
            options.microphoneID = "mic.builtin"
            let begin = CFAbsoluteTimeGetCurrent()
            let bar = RecordingSetupBar(options: options, keystrokesAllowed: true)
            let built = (CFAbsoluteTimeGetCurrent() - begin) * 1000
            check(bar.frame.width <= 1100, "the setup bar fits a laptop screen (\(language), \(Int(bar.frame.width)) pt)")
            check(built < 50, "the setup bar is built well within 50 ms (\(language), \(String(format: "%.1f", built)) ms)")
            try hudSnapshot(bar, name: "rec-setup-v3-bar-" + suffix, layers: true)
            if language == "zh-Hans" {
                let stage = NSView(frame: host.frame)
                stage.wantsLayer = true
                stage.layer?.backgroundColor = NSColor(hex: 0x2B2F2D).cgColor
                stage.addSubview(bar)
                bar.setFrameOrigin(NSPoint(x: round((stage.bounds.width - bar.frame.width) / 2), y: 24))
                bar.openMenuForTesting(.options)
                let off = stage.descendant("rec.menu.countdown.0", as: RecordingBarButton.self)
                check(off?.text == "关" && off.map { RecordingBarButton.width($0.text, RecordingBarButton.segmentFont) + 22 <= $0.frame.width } == true,
                      "the countdown's Off segment reads 关 in Simplified Chinese and fits (\(off?.text ?? "none"))")
                try hudSnapshot(stage, name: "rec-setup-v3-options-zh-hans", size: stage.frame.size, layers: true)
                bar.tearDown()
            }
            if language == "en" { try hudSnapshot(RecordingSetupBar(options: options, keystrokesAllowed: true), name: "rec-setup-v3-bar-light", light: true, layers: true) }
                    }
    }

    // Record Screen opens its overlay, bar included, well within 50 ms.
    let coordinator = RecordingCoordinator.shared
    if let screen = NSScreen.screens.first {
        coordinator.resetForTesting()
        var times: [Double] = []
        for _ in 0..<4 {
            let begin = CFAbsoluteTimeGetCurrent()
            coordinator.presentSelection(on: screen, windows: [])
            coordinator.overlayView?.window?.displayIfNeeded()
            times.append((CFAbsoluteTimeGetCurrent() - begin) * 1000)
            check(coordinator.overlayView?.setupBar.window?.isVisible == true, "the setup bar is on screen as Record Screen opens")
            coordinator.resetForTesting()
        }
        let warm = times.dropFirst().sorted()[1]
        print("NOTE: recording overlay open \(times.map { String(format: "%.1f", $0) }.joined(separator: ", ")) ms")
        check(warm < 50, "the recording overlay and its setup bar show within 50 ms (\(String(format: "%.1f", warm)) ms)")
    }
}

/// Hover, press and selection motion live on layers: a hover sweep draws and lays out nothing.
private func checkSetupBarMotion() throws {
    let originalMotion = RecordingMotion.reduceMotionForTesting
    defer { RecordingMotion.reduceMotionForTesting = originalMotion }
    RecordingMotion.reduceMotionForTesting = false
    var options = RecordingOptions()
    options.microphoneID = "mic.builtin"
    func stage(_ bar: RecordingSetupBar) -> NSWindow {
        let size = NSSize(width: bar.frame.width + 48, height: bar.frame.height + 48)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(origin: .zero, size: size))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor(hex: 0x2B2F2D).cgColor
        host.addSubview(bar)
        bar.setFrameOrigin(NSPoint(x: 24, y: 24))
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return window
    }
    let bar = RecordingSetupBar(options: options, keystrokesAllowed: true)
    let window = stage(bar)
    defer { window.orderOut(nil) }
    let controls = bar.subviews.compactMap { $0 as? RecordingBarButton }
    check(controls.count == 11, "the bar has 11 controls (\(controls.count))")
    func event(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                               eventNumber: 0, trackingNumber: 0, userData: nil)!
    }

    // One tracking area per control, kept as it updates.
    for control in controls { control.updateTrackingAreas(); control.updateTrackingAreas() }
    // AppKit adds its own areas (tooltips); the hover ones are those the control owns.
    let hoverAreas = controls.map { control in control.trackingAreas.filter { ($0.owner as AnyObject?) === control && $0.options.contains(.mouseEnteredAndExited) } }
    check(hoverAreas.allSatisfy { $0.count == 1 && $0[0].options.contains([.activeAlways, .inVisibleRect]) },
          "each control has one hover tracking area, active always and following its visible rect (\(controls.map(\.trackingAreas.count)))")

    // A hover sweep across every control: fills fade on layers, nothing is drawn or laid out.
    let barDraws = bar.drawsForTesting, surfaceDraws = bar.surfaceDrawsForTesting, layouts = bar.layoutsForTesting
    let controlDraws = controls.map(\.drawsForTesting)
    var faded: [String] = []
    for control in controls {
        let before = control.layer?.backgroundColor
        control.mouseEntered(with: event(.mouseEntered))
        if control.layer?.animation(forKey: "rec.surface") != nil, control.layer?.backgroundColor != before { faded.append(control.identifier?.rawValue ?? "?") }
        control.mouseExited(with: event(.mouseExited))
    }
    window.contentView?.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    let redrawn = zip(controls, controlDraws).filter { $0.0.drawsForTesting != $0.1 }.map { $0.0.identifier?.rawValue ?? "?" }
    check(bar.drawsForTesting == barDraws && bar.surfaceDrawsForTesting == surfaceDraws && bar.layoutsForTesting == layouts && redrawn.isEmpty,
          "a hover sweep over the bar draws and lays out nothing (bar \(bar.drawsForTesting - barDraws), surface \(bar.surfaceDrawsForTesting - surfaceDraws), layout \(bar.layoutsForTesting - layouts), controls \(redrawn))")
    // Record is disabled until there's a selection, and a chosen tile or segment keeps the sliding highlight's fill.
    let expected = controls.filter { $0.isEnabled && !(($0.style == .tile || $0.style == .segment) && $0.isOn) }.map { $0.identifier?.rawValue ?? "?" }
    check(faded == expected && !faded.contains("rec.setup.start"), "every enabled control fades its hover fill on its layer (\(faded.count): \(faded))")
    let tile = bar.descendant("rec.setup.target.area", as: RecordingBarButton.self)!
    tile.mouseEntered(with: event(.mouseEntered))
    check(tile.iconLayer.transform.m42 == 1 && tile.iconLayer.animation(forKey: "rec.transform") != nil, "a tile's icon lifts a point on hover")
    tile.mouseExited(with: event(.mouseExited))
    check(CATransform3DIsIdentity(tile.iconLayer.transform), "the icon settles back when the pointer leaves")
    bar.canStart = true
    let record = bar.startButton!
    record.mouseEntered(with: event(.mouseEntered))
    check(record.layer?.shadowOpacity == 0.5 && record.layer?.shadowPath != nil && record.layer?.animation(forKey: "rec.glow") != nil,
          "Record brightens with a soft red glow on hover")
    record.mouseExited(with: event(.mouseExited))
    check(record.layer?.shadowOpacity == 0, "the glow fades when the pointer leaves")

    // Press: 0.96 quickly, then a spring back.
    record.showPressed(true)
    let pressed = record.layer?.transform
    check(pressed.map { abs($0.m11 - 0.96) < 0.001 && abs($0.m22 - 0.96) < 0.001 } == true && record.layer?.animation(forKey: "rec.press")?.duration == 0.09,
          "pressing scales a control to 0.96 in 90 ms")
    record.showPressed(false)
    check(record.layer.map { CATransform3DIsIdentity($0.transform) && $0.animation(forKey: "rec.press") is CASpringAnimation } == true,
          "releasing springs it back")

    // The selection slides: one highlight for the target tiles, one knob for MP4 / GIF.
    let area = bar.descendant("rec.setup.target.area", as: RecordingBarButton.self)!
    bar.target = .area
    check(bar.tileHighlight.layer.frame == area.frame && bar.tileHighlight.isSliding, "the target highlight slides to the chosen tile")
    let gif = bar.descendant("rec.setup.format.gif", as: RecordingBarButton.self)!
    bar.pressForTesting("rec.setup.format.gif")
    check(bar.formatKnob.layer.frame == gif.frame && bar.formatKnob.isSliding, "the MP4 / GIF knob slides to GIF")
    bar.pressForTesting("rec.setup.format.video")
    check(controls.filter { $0.style == .tile }.allSatisfy { $0.layer?.backgroundColor.map { NSColor(cgColor: $0)?.alphaComponent ?? 1 } == 0 },
          "the tiles have no fill of their own; the sliding highlight is the selection")

    // Shadows from paths, nothing rasterized.
    bar.openMenuForTesting(.options)
    var layers: [CALayer] = []
    func collect(_ layer: CALayer) { layers.append(layer); layer.sublayers?.forEach(collect) }
    if let root = window.contentView?.layer { collect(root) }
    check(!layers.contains { $0.shouldRasterize } && !layers.contains { $0.shadowOpacity > 0 && $0.shadowPath == nil },
          "no layer in the bar or its options is rasterized or has a shadow without a path")
    bar.closeMenu()

    // Snapshots of the hover and pressed states.
    bar.target = .window
    try layerSnapshot(window: window, name: "rec-setup-v3-rest")
    for (id, name) in [("rec.setup.target.area", "tile"), ("rec.setup.microphone", "pill"), ("rec.setup.sound", "sound"), ("rec.setup.format.gif", "segment"),
                       ("rec.setup.options", "options"), ("rec.setup.start", "record"), ("rec.setup.cancel", "cancel")] {
        guard let control = bar.descendant(id, as: RecordingBarButton.self) else { continue }
        control.mouseEntered(with: event(.mouseEntered))
        try layerSnapshot(window: window, name: "rec-setup-v3-hover-" + name)
        if name == "record" || name == "tile" {
            control.showPressed(true)
            try layerSnapshot(window: window, name: "rec-setup-v3-pressed-" + name)
            control.showPressed(false)
        }
        control.mouseExited(with: event(.mouseExited))
    }

    // Reduce Motion: no lift, no scale, no slide.
    RecordingMotion.reduceMotionForTesting = true
    tile.mouseEntered(with: event(.mouseEntered))
    check(CATransform3DIsIdentity(tile.iconLayer.transform), "with Reduce Motion the icon doesn't lift")
    tile.mouseExited(with: event(.mouseExited))
    record.showPressed(true)
    check(record.layer.map { CATransform3DIsIdentity($0.transform) } == true, "with Reduce Motion a press doesn't scale")
    record.showPressed(false)
    bar.target = .fullScreen
    check(bar.tileHighlight.layer.frame == bar.descendant("rec.setup.target.fullScreen")?.frame && !bar.tileHighlight.isSliding,
          "with Reduce Motion the highlight moves without sliding")
    bar.tearDown()
}

// MARK: - Finishing card

private func checkFinishingCard() throws {
    let originalMotion = RecordingMotion.reduceMotionForTesting
    defer { RecordingMotion.reduceMotionForTesting = originalMotion }
    func percent(_ value: Double) -> String { NumberFormatter.localizedString(from: NSNumber(value: value), number: .percent) }
    for reduce in [false, true] {
        RecordingMotion.reduceMotionForTesting = reduce
        let card = RecordingFinishingView()
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: card.frame.size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = card
        check(card.textForTesting == L("Saving recording…") && card.percentTextForTesting == nil && card.isSpinningForTesting == !reduce
              && card.isBreathingForTesting == reduce, reduce ? "with Reduce Motion the ring breathes instead of turning" : "while the file is written the ring turns")
        let saving = card.frame.size
        card.progress = 0.1
        let converting = card.frame.size
        check(card.textForTesting == L("Making GIF…") && card.percentTextForTesting == percent(0.1) && !card.isSpinningForTesting && !card.isBreathingForTesting
              && converting.width > saving.width && converting.height == saving.height, "a GIF's conversion shows its percentage, and the ring fills")
        for value in [0.37, 0.99, 1.0] { card.progress = value }
        check(card.frame.size == converting && card.percentTextForTesting == percent(1) && card.ringFillForTesting == 1,
              "the percentage counts up to 100 % without the card changing size")
        window.contentView = nil
    }
    RecordingMotion.reduceMotionForTesting = originalMotion
    try hudSnapshot(RecordingFinishingView(), name: "rec-finishing-save", layers: true)
    let gif = RecordingFinishingView()
    gif.progress = 0.42
    try hudSnapshot(gif, name: "rec-finishing-gif", layers: true)
    try withLanguage("ja") {
        let card = RecordingFinishingView()
        card.progress = 0.42
        try hudSnapshot(card, name: "rec-finishing-gif-ja", layers: true)
    }
}

// MARK: - Control pill

private func checkControlPill() throws {
    var options = RecordingOptions()
    options.microphoneID = "mic.builtin"
    for (language, suffix) in [("en", "en"), ("zh-Hans", "zh-hans"), ("ja", "ja")] {
        try withLanguage(language) {
            let pill = RecordingControlPill(options: options, stopShortcut: "⌃⌥M")
            pill.update(phase: .recording, elapsed: 84, level: 0.6)
            check(pill.timeTextForTesting == "01:24", "the pill shows the recorded time (\(language))")
            try hudSnapshot(pill, name: "rec-live-v2-pill-" + suffix, layers: true)
            pill.update(phase: .paused, elapsed: 84, level: 0)
            try hudSnapshot(pill, name: "rec-live-v2-pill-paused-" + suffix, layers: true)
        }
    }
    var actions: [String] = []
    let pill = RecordingControlPill(options: options, stopShortcut: "⌃⌥M")
    pill.onPause = { actions.append("pause") }; pill.onRestart = { actions.append("restart") }
    pill.onDiscard = { actions.append("discard") }; pill.onStop = { actions.append("stop") }
    for name in ["pause", "restart", "discard", "stop"] { pill.pressForTesting(name) }
    check(actions == ["pause", "restart", "discard", "stop"], "the pill's Pause, Restart, Discard and Stop buttons work")
    pill.showsNote = true
    check(pill.isNoteVisibleForTesting, "the pill explains what isn't recorded")
    check(pill.contentFrame.minY < pill.controlsFrame.minY && pill.contentFrame.contains(pill.controlsFrame), "the note sits under the controls")
    try hudSnapshot(pill, name: "rec-live-v2-pill-note", layers: true)
    pill.showsNote = false
    check(!pill.isNoteVisibleForTesting && pill.contentFrame == pill.controlsFrame, "off screen the note goes at once")
    pill.update(phase: .recording, elapsed: 3700, level: 0.2)
    check(pill.timeTextForTesting == "1:01:40", "hours show once a recording passes one")
    try hudSnapshot(pill, name: "rec-live-v2-pill-light", light: true, layers: true)

    var gif = RecordingOptions()
    gif.format = .gif
    let gifPill = RecordingControlPill(options: gif, stopShortcut: "⌃⌥M")
    gifPill.update(phase: .recording, elapsed: 12, level: 0)
    check(!gifPill.isNearGIFLimit && !gifPill.isNoteVisibleForTesting && gifPill.timeTextForTesting == "00:12 / 00:30", "a GIF shows its time against the limit")
    try hudSnapshot(gifPill, name: "rec-live-v2-pill-gif", layers: true)
    gifPill.update(phase: .recording, elapsed: 26, level: 0)
    check(gifPill.isNearGIFLimit && gifPill.isNoteVisibleForTesting, "near the GIF limit the pill warns that it stops by itself")
    try hudSnapshot(gifPill, name: "rec-live-v2-pill-gif-limit", layers: true)
    try withLanguage("ja") { try hudSnapshot(gifPill, name: "rec-live-v2-pill-gif-limit-ja", layers: true) }
    try checkLiveMotion()
    checkReduceTransparencySurfaces(options: options)
}

/// With Reduce Transparency the recording HUDs are opaque: the setup bar, its options popover and the live cards.
private func checkReduceTransparencySurfaces(options: RecordingOptions) {
    defer { Theme.reduceTransparencyForTesting = nil }
    func alpha(_ color: NSColor) -> CGFloat { color.usingColorSpace(.sRGB)?.alphaComponent ?? 0 }
    func cardAlpha() -> CGFloat {
        let card = RecordingHUDCard(radius: 18)
        card.setFrameSize(NSSize(width: 200, height: 48))
        guard let bitmap = card.surfaceSnapshotForTesting() else { return 0 }
        return bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.alphaComponent ?? 0
    }
    let bar = RecordingSetupBar(options: options, keystrokesAllowed: true)
    let popover = RecordingOptionsPopover()
    Theme.reduceTransparencyForTesting = false
    check(alpha(bar.surfaceFillForTesting) < 1 && alpha(popover.surfaceFillForTesting) < 1 && cardAlpha() < 0.99,
          "the recording HUDs let a little of the screen through by default")
    Theme.reduceTransparencyForTesting = true
    check(alpha(bar.surfaceFillForTesting) == 1 && alpha(popover.surfaceFillForTesting) == 1 && cardAlpha() == 1,
          "with Reduce Transparency the setup bar, its options and the live cards are opaque")
}

/// The countdown, the pill's ticks, hover and press, the keystroke display and the click rings: motion on layers,
/// and nothing laid out or redrawn that a tick doesn't change.
private func checkLiveMotion() throws {
    let originalMotion = RecordingMotion.reduceMotionForTesting
    defer { RecordingMotion.reduceMotionForTesting = originalMotion }
    RecordingMotion.reduceMotionForTesting = false
    func stage(_ view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: view.frame.size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = view
        window.orderFront(nil)
        window.displayIfNeeded()
        return window
    }

    // A key's context is left out of what shows: the countdown's own short "Off".
    for (language, off) in [("en", "Off"), ("zh-Hans", "关"), ("zh-Hant", "關"), ("ja", "オフ")] {
        withLanguage(language) { check(L("Off [countdown]") == off, "the countdown's Off reads \(off) (\(language))") }
    }

    // Countdown: the number scales and fades into the next while the ring drains; Reduce Motion only fades.
    for (language, suffix) in [("en", "en"), ("zh-Hans", "zh-hans"), ("ja", "ja")] {
        try withLanguage(language) { try hudSnapshot(RecordingCountdownView(seconds: 3), name: "rec-live-v2-countdown-" + suffix, layers: true) }
    }
    let countdown = RecordingCountdownView(seconds: 3)
    let countdownWindow = stage(countdown)
    countdown.animateIn()
    check(countdown.isRingDrainingForTesting, "the countdown's ring drains through the second")
    countdown.seconds = 2
    check(countdown.transitionsForTesting == 1 && countdown.leavingTextForTesting == "3" && countdown.numberScalesForTesting && countdown.numberFadesForTesting
          && countdown.isRingDrainingForTesting, "the next number scales and fades in as the last one leaves")
    countdown.seconds = 2
    check(countdown.transitionsForTesting == 1, "setting the same second again doesn't animate")
    RecordingMotion.reduceMotionForTesting = true
    countdown.seconds = 1
    check(countdown.transitionsForTesting == 2 && countdown.numberFadesForTesting && !countdown.numberScalesForTesting && !countdown.isRingDrainingForTesting,
          "with Reduce Motion the number only fades and the ring stays full")
    RecordingMotion.reduceMotionForTesting = false
    countdownWindow.orderOut(nil)

    // Pill: ten seconds of 10 Hz ticks change the time ten times and lay out, draw the card and the buttons never.
    var options = RecordingOptions()
    options.microphoneID = "mic.builtin"
    let pill = RecordingControlPill(options: options, stopShortcut: "⌃⌥M")
    pill.update(phase: .recording, elapsed: 0, level: 0)
    let window = stage(pill)
    defer { window.orderOut(nil) }
    check(pill.isDotPulsingForTesting, "the recording dot pulses while recording")
    let layouts = pill.layoutsForTesting, times = pill.timeUpdatesForTesting, cardDraws = pill.cardDrawsForTesting
    let buttonDraws = pill.buttonDrawsForTesting, meterDraws = pill.meterRedrawsForTesting, timeFrame = pill.timeFrameForTesting
    var lit: [Int] = []
    for tick in 1...100 {
        let level = Float((sin(Double(tick) / 3) + 1) / 2)
        lit.append(RecordingBarMeter.litBars(level))
        pill.update(phase: .recording, elapsed: Double(tick) / 10, level: level)
        window.displayIfNeeded()
    }
    let litChanges = zip(lit, [0] + lit.dropLast()).filter { $0 != $1 }.count
    check(pill.layoutsForTesting == layouts && pill.timeUpdatesForTesting - times == 10 && pill.cardDrawsForTesting == cardDraws
          && pill.buttonDrawsForTesting == buttonDraws && pill.timeFrameForTesting == timeFrame,
          "ten seconds of ticks set the time ten times and lay out or draw nothing else (layouts \(pill.layoutsForTesting - layouts), times \(pill.timeUpdatesForTesting - times), card \(pill.cardDrawsForTesting - cardDraws), buttons \(pill.buttonDrawsForTesting - buttonDraws))")
    check(pill.meterRedrawsForTesting - meterDraws == litChanges, "the meter redraws only when a bar lights or goes out (\(pill.meterRedrawsForTesting - meterDraws) of \(litChanges))")

    // Hover and press on the layers.
    let buttons = pill.buttonsForTesting
    func event(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                               eventNumber: 0, trackingNumber: 0, userData: nil)!
    }
    let hoverDraws = pill.buttonDrawsForTesting
    var hovered: [Bool] = []
    for button in buttons {
        button.mouseEntered(with: event(.mouseEntered))
        hovered.append(button.isHoverShownForTesting)
        button.mouseExited(with: event(.mouseExited))
        hovered.append(!button.isHoverShownForTesting)
    }
    window.displayIfNeeded()
    check(hovered.allSatisfy { $0 } && pill.buttonDrawsForTesting == hoverDraws, "hovering the pill's controls fades a layer and draws nothing")
    let stop = buttons[3]
    stop.mouseEntered(with: event(.mouseEntered))
    check(stop.layer?.shadowOpacity == 0.5 && stop.layer?.shadowPath != nil, "Stop glows red on hover, from a path")
    stop.mouseExited(with: event(.mouseExited))
    stop.animatePressForTesting(true)
    check(stop.isPressScaledForTesting, "a press scales the control down")
    stop.animatePressForTesting(false)

    // Pausing: the dot stops, Pause becomes Resume in the same room; Reduce Motion: no pulse.
    let pauseWidth = buttons[0].frame.width
    pill.update(phase: .paused, elapsed: 10, level: 0)
    check(!pill.isDotPulsingForTesting && buttons[0].frame.width == pauseWidth && buttons[0].text == L("Resume"), "paused, the dot holds still and Resume takes Pause's room")
    RecordingMotion.reduceMotionForTesting = true
    pill.update(phase: .recording, elapsed: 10, level: 0)
    check(!pill.isDotPulsingForTesting, "with Reduce Motion the dot doesn't pulse")
    RecordingMotion.reduceMotionForTesting = false
    let hourLayouts = pill.layoutsForTesting
    pill.update(phase: .recording, elapsed: 3600, level: 0)
    pill.update(phase: .recording, elapsed: 3601, level: 0)
    check(pill.layoutsForTesting == hourLayouts + 1, "the pill widens once, for hours")

    // The note fades before the pill shrinks.
    pill.showsNote = true
    pill.showsNote = false
    check(pill.isNoteVisibleForTesting, "on screen the note fades out before the pill gets smaller")
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.35))
    check(!pill.isNoteVisibleForTesting && pill.contentFrame == pill.controlsFrame, "then the pill shrinks to its controls")
    try layerSnapshot(window: window, name: "rec-live-v2-pill-hours")

    // Keystrokes: one window that never moves; the card follows the keys and fades out.
    if let screen = NSScreen.screens.first {
        let keys = RecordingKeystrokeHUD(area: screen.frame.insetBy(dx: 200, dy: 200))
        keys.show("⇧⌘4", isPlainCharacter: false)
        let frame = keys.window.frame, card = keys.cardFrameForTesting
        keys.show("⌘C", isPlainCharacter: false)
        keys.show("h", isPlainCharacter: true)
        keys.show("e", isPlainCharacter: true)
        check(keys.window.frame == frame && keys.text == "he" && keys.cardFrameForTesting.width != card.width && keys.isShowingForTesting,
              "the keystroke window stays put while its card follows the keys")
        keys.hideForTesting()
        check(!keys.isShowingForTesting && keys.window.contentView?.layer?.opacity == 0 && keys.window.contentView?.layer?.animation(forKey: "rec.fade") != nil,
              "the keystroke card fades out")
        keys.show("⌘V", isPlainCharacter: false)
        check(keys.isShowingForTesting && keys.window.contentView?.layer?.opacity == 1 && keys.window.isVisible, "a key pressed as it fades brings it straight back")
        try layerSnapshot(window: keys.window, name: "rec-live-v2-keys")
        keys.close()

        // Click rings: sharp at the display's scale; with Reduce Motion they fade where they are.
        let originalReduce = Motion.reduceForTesting
        defer { Motion.reduceForTesting = originalReduce }
        Motion.reduceForTesting = false
        let rings = RecordingClickRings(color: Theme.palette[1].color)
        let point = NSPoint(x: screen.frame.midX, y: screen.frame.midY)
        rings.show(at: point)
        let ring = rings.windowNumbers.first.flatMap { NSApp.window(withWindowNumber: $0) }?.contentView?.layer?.sublayers?.first
        let group = ring?.animation(forKey: "click") as? CAAnimationGroup
        check(ring?.contentsScale == screen.backingScaleFactor && group?.animations?.count == 2 && ring?.opacity == 0,
              "a click ring grows and fades, at the display's scale")
        Motion.reduceForTesting = true
        rings.show(at: point)
        let reduced = rings.windowNumbers.compactMap { NSApp.window(withWindowNumber: $0)?.contentView?.layer?.sublayers?.first }
            .compactMap { $0.animation(forKey: "click") as? CAAnimationGroup }
        check(reduced.contains { $0.animations?.count == 1 }, "with Reduce Motion a click ring fades without growing")
        rings.close()
    }
}

// MARK: - State machine

private func checkStateMachine() throws {
    guard let screen = NSScreen.screens.first else { print("NOTE: no screen; recording state checks skipped"); return }
    // The live click rings, keystroke display and camera bubble (a GIF's, `checkOverlaysAsData` and `checkCameraAsTrack`)
    // are checked here in an MP4's flow.
    let keptOverlays = RecordingOptions.keepsOverlaysAsData, keptCamera = RecordingOptions.keepsCameraAsTrack
    RecordingOptions.keepsOverlaysAsData = false
    RecordingOptions.keepsCameraAsTrack = false
    defer { RecordingOptions.keepsOverlaysAsData = keptOverlays; RecordingOptions.keepsCameraAsTrack = keptCamera }
    let settings = TestEnv.settings
    let library = FakeRecordingLibrary()
    RecordingServices.library = library
    var engines: [FakeRecordingEngine] = []
    RecordingServices.makeEngine = { let engine = FakeRecordingEngine(); engines.append(engine); return engine }
    let coordinator = RecordingCoordinator(settings: settings)
    var presented: [CaptureEntry] = []
    var editorWarmUps = 0
    let savedEditorWarmUp = RecordingServices.warmUpEditor
    RecordingServices.warmUpEditor = { editorWarmUps += 1 }
    defer { RecordingServices.warmUpEditor = savedEditorWarmUp }
    coordinator.presentRecording = { presented.append($0) }
    var opened: [UUID] = [], saved: [UUID] = [], copied: [UUID] = []
    coordinator.openRecording = { opened.append($0) }
    coordinator.saveRecording = { id, _ in saved.append(id) }
    coordinator.copyRecording = { id, _ in copied.append(id) }
    settings.recordingShowsQuickOverlay = true
    settings.recordingSavesToFolder = true
    settings.recordingCopiesToClipboard = false
    settings.recordingOpensEditor = false
    var discardAnswer = false
    var discardAsked = 0
    coordinator.confirmDiscard = { _ in discardAsked += 1; return discardAnswer }
    var announced: [String] = []
    coordinator.announce = { announced.append($0) }
    var restartAnswer = false
    var restartAsked = 0
    coordinator.confirmRestart = { _ in restartAsked += 1; return restartAnswer }
    defer { coordinator.resetForTesting() }

    var options = RecordingOptions()
    options.countdown = 3
    options.showsCamera = true
    options.showsClicks = true
    options.showsKeystrokes = true
    settings.recordingOptions = options
    settings.recordingLastSource = nil

    // Selection: a click picks a window, F the whole screen, a drag an area.
    let size = screen.frame.size
    let window = DetectedWindow(windowID: 4242, ownerName: "Safari", title: "Board", frame: NSRect(x: 200, y: 200, width: 640, height: 400))
    coordinator.presentSelection(on: screen, windows: [window])
    guard let view = coordinator.overlayView, let panel = view.window else { check(false, "the recording overlay opens"); return }
    check(coordinator.state == .selecting && view.modeBar.isRecordingScreen && !view.setupBar.isHidden && !view.setupBar.canStart,
          "the overlay opens in recording mode with its setup bar, without a selection yet")
    view.mouseDown(with: mouseEvent(.leftMouseDown, 300, 300, window: panel))
    view.mouseUp(with: mouseEvent(.leftMouseUp, 300, 300, window: panel))
    check(view.selection == window.frame && view.target?.windowID == 4242 && view.target?.title == "Board" && view.target?.sourceApp == "Safari",
          "a click selects the window under the pointer")
    check(!view.setupBar.isHidden && view.setupBar.canStart && view.setupBar.frame.minY == view.bounds.minY + 24, "the setup bar stays at the bottom of the screen")
    view.keyDown(with: keyEvent("f", code: UInt16(kVK_ANSI_F), window: panel))
    check(view.selection == view.bounds && view.target?.title == L("Full Screen") && view.target?.windowID == nil, "F selects the whole screen")
    view.mouseDown(with: mouseEvent(.leftMouseDown, 900, 300, window: panel))
    view.mouseUp(with: mouseEvent(.leftMouseUp, 900, 300, window: panel))
    view.mouseDown(with: mouseEvent(.leftMouseDown, 100, 100, window: panel))
    view.mouseDragged(with: mouseEvent(.leftMouseDragged, 300, 200, window: panel))
    view.mouseDragged(with: mouseEvent(.leftMouseDragged, 500, 400, window: panel))
    view.mouseUp(with: mouseEvent(.leftMouseUp, 500, 400, window: panel))
    let area = NSRect(x: 100, y: 100, width: 400, height: 300)
    check(view.selection == area && view.target?.rect == area.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
          && view.target?.title == L("Screen recording"), "dragging selects an area, in global coordinates")
    // Moving the selection by dragging inside it.
    view.mouseDown(with: mouseEvent(.leftMouseDown, 200, 200, window: panel))
    view.mouseDragged(with: mouseEvent(.leftMouseDragged, 260, 230, window: panel))
    view.mouseUp(with: mouseEvent(.leftMouseUp, 260, 230, window: panel))
    check(view.selection == area.offsetBy(dx: 60, dy: 30), "dragging inside the selection moves it")
    view.select(NSRect(x: 160, y: max(140, size.height / 2 - 300), width: min(1000, size.width - 320), height: 520))
    try layerSnapshot(window: panel, name: "rec-overlay-selection")

    // Setup bar choices are kept for next time.
    view.setupBar.pressForTesting("rec.setup.sound")
    check(settings.recordingOptions.recordsSystemAudio == false, "setup bar choices are saved as the next recording's defaults")
    view.setupBar.pressForTesting("rec.setup.sound")
    view.setupBar.openMenuForTesting(.options)
    view.setupBar.pressForTesting("rec.setup.editor")
    check(!view.setupBar.isHidden && settings.recordingOpensEditor, "Open in Editor When Done in the options is the after-recording setting")
    view.setupBar.pressForTesting("rec.setup.editor")
    view.setupBar.closeMenu()
    check(!settings.recordingOpensEditor, "and turns it off again")

    // Countdown, then recording.
    let chosen = view.selection ?? .zero
    view.keyDown(with: keyEvent("\r", code: UInt16(kVK_Return), window: panel))
    check(coordinator.state == .countdown(3) && coordinator.overlayView == nil && coordinator.countdownView?.seconds == 3,
          "Return closes the overlay and counts down")
    coordinator.advanceCountdown()
    check(coordinator.state == .countdown(2) && coordinator.countdownView?.seconds == 2 && engines.count == 1 && engines[0].calls.isEmpty,
          "the countdown counts down before anything is recorded")
    let countdownNumber = coordinator.countdownView?.window.map { CGWindowID($0.windowNumber) }
    let warmed = engines.first?.warmedUp
    check(warmed?.target.rect == chosen.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY) && warmed?.options.showsCamera == true
          && countdownNumber.map { warmed?.excluded.contains($0) == true } == true && warmed?.excluded.count == 3
          && coordinator.pillWindow?.isVisible == false, "the capture warms up during the countdown without the countdown and the hidden controls")
    if let countdown = coordinator.countdownView, let countdownWindow = countdown.window {
        countdown.keyDown(with: keyEvent(" ", code: UInt16(kVK_Space), window: countdownWindow))
    }
    guard let engine = engines.first, let started = engine.started else { check(false, "Space starts the recording now"); return }
    check(coordinator.state == .recording && ActivityMonitor.shared.current == .screenRecording(paused: false), "Space starts at once; the menu bar shows the recording")
    let excluded = Set(started.excluded)
    let frameNumber = coordinator.frameWindow.map { CGWindowID($0.windowNumber) }
    let pillNumber = coordinator.pillWindow.map { CGWindowID($0.windowNumber) }
    coordinator.clickRings?.show(at: NSPoint(x: started.target.rect.midX, y: started.target.rect.midY))
    let recorded = Set(coordinator.recordedWindows)
    check(frameNumber.map(excluded.contains) == true && pillNumber.map(excluded.contains) == true && excluded.count == 2,
          "the dashed frame and the controls are left out of the video")
    check(coordinator.camera != nil && coordinator.keystrokeHUD != nil && coordinator.clickRings?.shownCount == 1 && recorded.count >= 2
          && recorded.isDisjoint(with: excluded), "the camera, keystroke and click windows are recorded")
    check(started.target.rect == chosen.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY) && started.options.showsCamera,
          "the engine records the selected area with the chosen options")

    // Keystrokes reach the HUD only while recording.
    coordinator.handleKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0, windowNumber: 0, context: nil,
                                           characters: "4", charactersIgnoringModifiers: "4", isARepeat: false, keyCode: UInt16(kVK_ANSI_4))!)
    check(coordinator.keystrokeHUD?.text == "⇧⌘4" && engine.keys == ["⇧⌘4"], "a shortcut pressed while recording is shown, and noted for the editor")
    func press(_ characters: String, code: Int, _ flags: NSEvent.ModifierFlags = [], repeats: Bool = false) {
        coordinator.handleKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                               characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: UInt16(code))!)
    }
    check(engine.typed == 0, "a shortcut isn't typing")
    press("a", code: kVK_ANSI_A)
    press("a", code: kVK_ANSI_A, repeats: true)
    press("B", code: kVK_ANSI_B, .shift)
    check(engine.typed == 2 && engine.keys == ["⇧⌘4"] && coordinator.keystrokeHUD?.text == "⇧⌘4",
          "typing is noted as a time only, once for a held key, and not shown with shortcuts only")
    coordinator.isSecureInput = { true }
    press("a", code: kVK_ANSI_A)
    press("v", code: kVK_ANSI_V, .command)
    check(engine.typed == 2 && engine.keys == ["⇧⌘4"] && coordinator.keystrokeHUD?.text == "⇧⌘4",
          "nothing is noted or shown while a password is typed, not even a time")
    coordinator.isSecureInput = { false }

    // Pause and resume.
    engine.elapsed = 4
    coordinator.togglePause()
    check(engine.isPaused && coordinator.state == .paused && ActivityMonitor.shared.current == .screenRecording(paused: true)
          && coordinator.pill?.phase == .paused, "Pause pauses the engine, the pill and the menu bar")
    coordinator.handleKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: 0, context: nil,
                                           characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: UInt16(kVK_ANSI_C))!)
    check(coordinator.keystrokeHUD?.text == "⇧⌘4" && engine.keys == ["⇧⌘4"] && engine.typed == 2, "keys pressed while paused aren't shown or noted")
    coordinator.togglePause()
    check(!engine.isPaused && coordinator.state == .recording, "Resume continues")
    check(announced == [L("Recording started"), L("Recording paused"), L("Recording resumed")], "VoiceOver hears the recording start, pause and resume")

    // Add Marker flags the moment for the editor; not while paused.
    guard let markerButton = coordinator.pill?.buttonsForTesting.last else { check(false, "the controls have Add Marker"); return }
    check(markerButton.isEnabled && markerButton.toolTip?.hasPrefix(L("Add Marker")) == true && markerButton.identifier?.rawValue == "rec.pill.marker",
          "the controls have Add Marker while recording")
    coordinator.pill?.pressForTesting("marker")
    check(engine.markers == 1 && coordinator.markerCount == 1 && coordinator.pill?.isMarkerFlashingForTesting == true && announced.last == L("Marker added"),
          "Add Marker flags the moment, and the flag and VoiceOver say so")
    coordinator.togglePause()
    coordinator.addMarker()
    check(engine.markers == 1 && !markerButton.isEnabled, "no marker is added while paused")
    coordinator.togglePause()
    announced.removeAll()

    // The Record Screen shortcut with ⇧ pauses and resumes from any app while recording.
    let stopCombo = KeyCombo(kVK_ANSI_M, [.control, .option])
    check(RecordingHotKeys.pauseShortcut(stop: stopCombo, others: [stopCombo]) == KeyCombo(kVK_ANSI_M, [.control, .option, .shift])
          && RecordingHotKeys.pauseShortcut(stop: KeyCombo(kVK_ANSI_R, [.command, .shift]), others: []) == nil
          && RecordingHotKeys.pauseShortcut(stop: stopCombo, others: [KeyCombo(kVK_ANSI_M, [.control, .option, .shift])]) == nil
          && RecordingHotKeys.pauseShortcut(stop: nil, others: []) == nil,
          "the pause shortcut is the stop shortcut with ⇧, unless it has ⇧ already or another action uses it")
    let expectedPause = RecordingHotKeys.pauseShortcut(stop: settings.shortcut(for: .recordScreen), others: AppAction.allCases.compactMap { settings.shortcut(for: $0) })
    if let pauseCombo = coordinator.pauseShortcut {
        let pauseButton = coordinator.pill?.buttonsForTesting.first
        check(pauseCombo == expectedPause && coordinator.hotKeys.registered[pauseCombo] != nil
              && pauseButton?.toolTip == L("Pause Recording") + "  " + pauseCombo.displayString, "while recording, a shortcut pauses, named on Pause")
        coordinator.hotKeys.pressForTesting(pauseCombo)
        check(engine.isPaused && coordinator.state == .paused && pauseButton?.toolTip == L("Resume Recording") + "  " + pauseCombo.displayString,
              "the pause shortcut pauses")
        coordinator.hotKeys.pressForTesting(pauseCombo)
        check(!engine.isPaused && coordinator.state == .recording, "and resumes")
        coordinator.handleKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: pauseCombo.modifierFlags, timestamp: 0, windowNumber: 0, context: nil,
                                               characters: "m", charactersIgnoringModifiers: "m", isARepeat: false, keyCode: UInt16(pauseCombo.keyCode))!)
        check(coordinator.keystrokeHUD?.text == "⇧⌘4" && engine.keys == ["⇧⌘4"], "NeatShot's own recording shortcuts aren't shown or noted as keystrokes")
    } else {
        check(expectedPause == nil, "the pause shortcut is registered while recording")
    }

    // The shortcut stops; the file goes to history and the quick overlay.
    engine.elapsed = 6
    coordinator.toggle()
    check(coordinator.state == .finishing && engine.calls.last == "stop" && coordinator.frameWindow == nil && coordinator.pillWindow == nil
          && coordinator.camera == nil, "the shortcut stops the recording and its windows go")
    check(coordinator.finishingView == nil && coordinator.hotKeys.registered.isEmpty && coordinator.pauseShortcut == nil,
          "a save that is quick shows nothing more; the pause shortcut is free again")
    engine.finish(.user)
    check(coordinator.state == .idle && library.added.count == 1 && library.added[0].title == L("Screen recording") && presented.count == 1
          && ActivityMonitor.shared.current == .idle, "the recording is added to history and shown")
    check(saved.count == 1 && copied.isEmpty && opened.isEmpty, "by default a finished recording is also saved to the recordings folder")
    check(editorWarmUps == 1, "once it's handed out, the editor's drawing is readied, should it be opened next")
    check(announced.last == L("Recording saved"), "and that it was saved")
    check(settings.recordingLastSource == RecordingLastSource(kind: .area, rect: chosen.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)),
          "what was recorded is kept for next time")
    // Opened directly again (the shortcut, the menu bar, Home), the overlay chooses that area: Return records it.
    let originalScreenRecording = RecordingAccess.screenRecording
    RecordingAccess.screenRecording = { true }
    coordinator.begin(on: screen)
    RecordingAccess.screenRecording = originalScreenRecording
    check(coordinator.state == .selecting && coordinator.overlayView?.targetKind == .area && coordinator.overlayView?.selection == chosen
          && coordinator.overlayView?.setupBar.canStart == true, "opening Record Screen directly after an area recording chooses that area again")
    coordinator.cancelSelection()

    // Restart throws away and counts down again.
    func record() -> FakeRecordingEngine? {
        coordinator.presentSelection(on: screen, windows: [])
        coordinator.overlayView?.select(NSRect(x: 40, y: 40, width: 300, height: 200))
        coordinator.overlayView?.start()
        coordinator.startNow()
        return coordinator.state == .recording ? engines.last : nil
    }
    guard let second = record() else { check(false, "a second recording starts"); return }
    second.elapsed = 3
    coordinator.restart()
    check(second.calls.last == "discard" && coordinator.state == .countdown(3) && library.added.count == 1 && restartAsked == 0,
          "Restart discards and counts down again")
    coordinator.startNow()
    check(engines.count == 3 && coordinator.state == .recording, "after Restart a new recording starts")
    // With more to lose, Restart asks first.
    let longTake = engines[2]
    longTake.elapsed = 25
    coordinator.restart()
    check(restartAsked == 1 && coordinator.state == .recording && longTake.calls.last == "start", "Restart asks before throwing away a long recording, and keeps it on No")
    restartAnswer = true
    coordinator.restart()
    check(restartAsked == 2 && coordinator.state == .countdown(3) && longTake.calls.last == "discard", "and starts over on Yes")
    coordinator.startNow()

    // Discard: at once when short, after asking when long.
    engines.last?.elapsed = 5
    coordinator.discard()
    check(discardAsked == 0 && engines.last?.calls.last == "discard" && coordinator.state == .idle && library.added.count == 1,
          "a short recording is discarded without asking")
    guard let long = record() else { check(false, "a third recording starts"); return }
    long.elapsed = 25
    coordinator.discard()
    check(discardAsked == 1 && coordinator.state == .recording && long.calls.last == "start", "a long recording is kept when the user says no")
    discardAnswer = true
    coordinator.discard()
    check(discardAsked == 2 && coordinator.state == .idle && long.calls.last == "discard", "and discarded when the user agrees")

    // No pause shortcut, and none named on Pause, when the stop shortcut with ⇧ is no new combination, another
    // action uses it, or another app holds it. Pause in the controls still pauses.
    let savedShortcuts = AppAction.allCases.map { ($0, settings.shortcut(for: $0)) }
    let stopKeys = KeyCombo(kVK_ANSI_M, [.control, .option]), shiftedKeys = KeyCombo(kVK_ANSI_M, [.control, .option, .shift])
    func checkNoPauseShortcut(_ label: String) {
        guard let take = record() else { check(false, "a recording starts: " + label); return }
        let pauseButton = coordinator.pill?.buttonsForTesting.first
        check(coordinator.pauseShortcut == nil && coordinator.hotKeys.registered.isEmpty && pauseButton?.shortcut == nil && pauseButton?.toolTip == nil, label)
        coordinator.togglePause()
        check(take.isPaused && coordinator.state == .paused, label + ": Pause still pauses")
        take.elapsed = 1
        coordinator.discard()
    }
    settings.setShortcut(shiftedKeys, for: .recordScreen, notifies: false)
    checkNoPauseShortcut("a Record Screen shortcut that has ⇧ already gets no pause shortcut")
    settings.setShortcut(stopKeys, for: .recordScreen, notifies: false)
    settings.setShortcut(shiftedKeys, for: .captureWindow, notifies: false)
    checkNoPauseShortcut("a pause shortcut that another NeatShot action uses isn't registered")
    settings.setShortcut(nil, for: .captureWindow, notifies: false)
    RecordingHotKeys.refusedForTesting = [shiftedKeys]
    checkNoPauseShortcut("a pause shortcut that another app holds isn't named")
    RecordingHotKeys.refusedForTesting = []
    if let take = record() {
        check(coordinator.pauseShortcut == shiftedKeys && coordinator.pill?.buttonsForTesting.first?.toolTip == L("Pause Recording") + "  " + shiftedKeys.displayString,
              "with the combination free again, the stop shortcut with ⇧ pauses")
        take.elapsed = 1
        coordinator.discard()
    } else {
        check(false, "a recording starts with a free pause shortcut")
    }
    for (action, combo) in savedShortcuts { settings.setShortcut(combo, for: action, notifies: false) }
    // Quit (or the stop shortcut) while the question is asked: the recording is stopped and kept, and Quit isn't left waiting.
    guard let asked = record() else { check(false, "a recording starts for the discard-during-quit check"); return }
    asked.elapsed = 25
    var quitAnswer: Bool?
    coordinator.confirmDiscard = { _ in coordinator.prepareForQuit { quitAnswer = $0 }; return true }
    coordinator.discard()
    check(coordinator.state == .finishing && asked.calls.last == "stop", "a recording stopped while Discard was being confirmed isn't discarded")
    asked.finish(.user)
    check(quitAnswer == true && coordinator.state == .idle && library.added.count == 2, "Quit pressed while Discard was being confirmed gets the recording")
    library.removeLast()
    coordinator.confirmDiscard = { _ in discardAsked += 1; return discardAnswer }

    // Esc cancels the countdown, and the capture warmed up for it.
    coordinator.presentSelection(on: screen, windows: [])
    coordinator.overlayView?.select(NSRect(x: 40, y: 40, width: 300, height: 200))
    coordinator.overlayView?.start()
    let cancelled = engines.last
    if let countdown = coordinator.countdownView, let countdownWindow = countdown.window {
        countdown.keyDown(with: keyEvent("\u{1b}", code: UInt16(kVK_Escape), window: countdownWindow))
    }
    check(coordinator.state == .idle && coordinator.countdownView == nil && coordinator.frameWindow == nil && coordinator.pillWindow == nil
          && cancelled?.warmedUp != nil && cancelled?.calls == ["discard"], "Esc cancels the countdown and the capture warmed up for it")

    // A capture that can't warm up says so before counting down.
    RecordingServices.makeEngine = { let engine = FakeRecordingEngine(); engine.warmUpError = ScreenRecorderError.lowDiskSpace; engines.append(engine); return engine }
    coordinator.presentSelection(on: screen, windows: [])
    coordinator.overlayView?.select(NSRect(x: 40, y: 40, width: 300, height: 200))
    coordinator.overlayView?.start()
    check(coordinator.state == .idle && coordinator.countdownView == nil && coordinator.frameWindow == nil && coordinator.pillWindow == nil
          && NoticeCenter.shared.lastNoticeForTesting?.title == L("Recording couldn't start")
          && NoticeCenter.shared.lastNoticeForTesting?.message == ScreenRecorderError.lowDiskSpace.localizedDescription,
          "a full disk is reported before the countdown, not after it")
    NoticeCenter.shared.dismissAll()

    // A capture that breaks during the countdown (the display unplugged) ends it at once.
    RecordingServices.makeEngine = { let engine = FakeRecordingEngine(); engines.append(engine); return engine }
    coordinator.presentSelection(on: screen, windows: [])
    coordinator.overlayView?.select(NSRect(x: 40, y: 40, width: 300, height: 200))
    coordinator.overlayView?.start()
    if case .countdown = coordinator.state, let broken = engines.last {
        broken.onFinish?(.failure(ScreenRecorderError.displayUnavailable))
        check(coordinator.state == .idle && coordinator.countdownView == nil && coordinator.frameWindow == nil && coordinator.pillWindow == nil
              && NoticeCenter.shared.lastNoticeForTesting?.title == L("Recording couldn't start")
              && NoticeCenter.shared.lastNoticeForTesting?.message == ScreenRecorderError.displayUnavailable.localizedDescription,
              "a capture that breaks during the countdown ends it and says why")
    } else { check(false, "a recording counts down for the broken-capture check") }
    NoticeCenter.shared.dismissAll()

    // A capture that takes a moment: the controls say it is starting, and recording begins when it runs.
    RecordingServices.makeEngine = { let engine = FakeRecordingEngine(); engine.holdsStart = true; engines.append(engine); return engine }
    coordinator.presentSelection(on: screen, windows: [])
    coordinator.overlayView?.select(NSRect(x: 40, y: 40, width: 300, height: 200))
    coordinator.overlayView?.start()
    coordinator.startNow()
    let slow = engines.last
    check(coordinator.state == .starting && coordinator.pill?.phase == .starting && coordinator.pillWindow?.isVisible == true,
          "the controls show Starting until the capture runs")
    slow?.completeStart()
    check(coordinator.state == .recording && coordinator.pill?.phase == .recording, "recording begins as soon as the capture runs")
    coordinator.discard()
    RecordingServices.makeEngine = { let engine = FakeRecordingEngine(); engines.append(engine); return engine }

    // The overlay opens with the last recording's choice: Return records it again.
    settings.recordingLastSource = RecordingLastSource(kind: .fullScreen)
    coordinator.presentSelection(on: screen, windows: [])
    check(coordinator.overlayView?.targetKind == .fullScreen && coordinator.overlayView?.selection == coordinator.overlayView?.bounds
          && coordinator.overlayView?.setupBar.canStart == true, "after a full-screen recording the overlay opens with the display chosen")
    coordinator.cancelSelection()
    let lastArea = NSRect(x: 120, y: 90, width: 400, height: 260)
    settings.recordingLastSource = RecordingLastSource(kind: .area, rect: lastArea.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY))
    coordinator.presentSelection(on: screen, windows: [])
    check(coordinator.overlayView?.targetKind == .area && coordinator.overlayView?.selection == lastArea, "the last area is chosen again on its display")
    coordinator.cancelSelection()
    settings.recordingLastSource = RecordingLastSource(kind: .area, rect: NSRect(x: -90_000, y: 0, width: 400, height: 260))
    coordinator.presentSelection(on: screen, windows: [])
    check(coordinator.overlayView?.targetKind == .area && coordinator.overlayView?.selection == nil, "an area on another display leaves Area chosen, to drag")
    coordinator.cancelSelection()
    let notes = DetectedWindow(windowID: 5150, ownerName: "Notes", title: "List", frame: NSRect(x: 300, y: 200, width: 500, height: 300))
    settings.recordingLastSource = RecordingLastSource(kind: .window, windowID: 5150)
    coordinator.presentSelection(on: screen, windows: [notes])
    check(coordinator.overlayView?.target?.windowID == 5150 && coordinator.overlayView?.selection == notes.frame, "the last window is chosen again while it is on screen")
    coordinator.cancelSelection()
    coordinator.presentSelection(on: screen, windows: [])
    check(coordinator.overlayView?.targetKind == .window && coordinator.overlayView?.selection == nil, "a window that closed leaves Window chosen, to pick")
    coordinator.cancelSelection()
    // What is restored is a suggestion: a click on a window outside it picks the window, a drag makes an area.
    let board = DetectedWindow(windowID: 6160, ownerName: "Safari", title: "Board", frame: NSRect(x: 560, y: 120, width: 300, height: 200))
    func click(_ x: CGFloat, _ y: CGFloat, in view: RecordingSelectionView, _ panel: NSWindow) {
        view.mouseDown(with: mouseEvent(.leftMouseDown, x, y, window: panel))
        view.mouseUp(with: mouseEvent(.leftMouseUp, x, y, window: panel))
    }
    settings.recordingLastSource = RecordingLastSource(kind: .area, rect: lastArea.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY))
    coordinator.presentSelection(on: screen, windows: [board])
    if let view = coordinator.overlayView, let panel = view.window {
        click(200, 150, in: view, panel)
        check(view.targetKind == .area && view.selection == lastArea && view.isRestored, "a click inside the restored area keeps it")
        // The window a click would pick is outlined, so the rule shows.
        view.mouseMoved(with: mouseEvent(.mouseMoved, 700, 200, window: panel))
        check(view.frameView.hover == board.frame && view.frameView.shape?.rect == lastArea,
              "hovering a window outside the restored area outlines it, with the area still chosen")
        try layerSnapshot(window: panel, name: "rec-overlay-restored-hover")
        view.mouseMoved(with: mouseEvent(.mouseMoved, 200, 150, window: panel))
        check(view.frameView.hover == nil, "inside the restored area nothing is outlined: a press there moves it")
        view.mouseMoved(with: mouseEvent(.mouseMoved, 700, 200, window: panel))
        click(700, 200, in: view, panel)
        check(view.targetKind == .window && view.target?.windowID == 6160 && view.selection == board.frame && !view.isRestored && view.frameView.hover == nil,
              "a click on a window outside the restored area picks that window, and the outline goes")
    } else {
        check(false, "the overlay opens with the last area")
    }
    coordinator.cancelSelection()
    coordinator.presentSelection(on: screen, windows: [board])
    if let view = coordinator.overlayView, let panel = view.window {
        view.mouseDown(with: mouseEvent(.leftMouseDown, 40, 400, window: panel))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, 120, 480, window: panel))
        view.mouseDragged(with: mouseEvent(.leftMouseDragged, 200, 560, window: panel))
        view.mouseUp(with: mouseEvent(.leftMouseUp, 200, 560, window: panel))
        let drawn = NSRect(x: 40, y: 400, width: 160, height: 160)
        check(view.targetKind == .area && view.selection == drawn && !view.isRestored, "a drag outside the restored area makes a new area")
        view.mouseMoved(with: mouseEvent(.mouseMoved, 700, 200, window: panel))
        click(700, 200, in: view, panel)
        check(view.targetKind == .area && view.selection == drawn && view.frameView.hover == nil,
              "outside an area the user made, nothing is outlined and a click keeps the area")
    }
    coordinator.cancelSelection()
    settings.recordingLastSource = RecordingLastSource(kind: .fullScreen)
    coordinator.presentSelection(on: screen, windows: [board])
    if let view = coordinator.overlayView, let panel = view.window {
        click(60, 60, in: view, panel)
        check(view.targetKind == .fullScreen && view.selection == view.bounds, "a click on no window keeps the restored display")
        view.mouseMoved(with: mouseEvent(.mouseMoved, 700, 200, window: panel))
        check(view.frameView.hover == board.frame, "over the restored display, the window under the pointer is outlined")
        click(700, 200, in: view, panel)
        check(view.target?.windowID == 6160 && view.selection == board.frame, "a click on a window over the restored display picks that window")
        view.keyDown(with: keyEvent("f", code: UInt16(kVK_ANSI_F), window: panel))
        view.mouseMoved(with: mouseEvent(.mouseMoved, 700, 200, window: panel))
        click(700, 200, in: view, panel)
        check(view.targetKind == .fullScreen && view.selection == view.bounds && view.frameView.hover == nil,
              "over a display the user chose, nothing is outlined and a click changes nothing")
    }
    coordinator.cancelSelection()
    settings.recordingLastSource = nil

    // Esc in the overlay closes it.
    coordinator.presentSelection(on: screen, windows: [])
    if let view = coordinator.overlayView, let panel = view.window { view.keyDown(with: keyEvent("\u{1b}", code: UInt16(kVK_Escape), window: panel)) }
    check(coordinator.state == .idle && coordinator.overlayView == nil, "Esc closes the recording overlay")

    // Reasons the user didn't choose are explained; what was recorded is kept.
    guard let full = record() else { check(false, "a recording starts for the disk check"); return }
    full.elapsed = 761
    full.finish(.lowDiskSpace)
    check(library.added.count == 2 && NoticeCenter.shared.lastNoticeForTesting?.title == L("The disk is almost full, so recording stopped")
          && NoticeCenter.shared.lastNoticeForTesting?.message.contains("12:41") == true, "a full disk stops the recording, keeps it and says so")
    guard let unplugged = record() else { check(false, "a recording starts for the display check"); return }
    unplugged.finish(.displayDisconnected)
    check(library.added.count == 3 && NoticeCenter.shared.lastNoticeForTesting?.title == L("The display was disconnected, so recording stopped"),
          "a disconnected display stops the recording and keeps it")
    NoticeCenter.shared.dismissAll()

    // Saving that takes a moment shows a card where the controls were, until the recording is shown.
    coordinator.finishingCardDelay = 0
    guard let slowSave = record() else { check(false, "a recording starts for the finishing check"); return }
    let controls = coordinator.pillWindow.flatMap { panel in coordinator.pill.map { $0.controlsFrame.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY) } }
    coordinator.stop()
    let card = coordinator.finishingView
    check(card?.textForTesting == L("Saving recording…") && card?.window?.isVisible == true && card?.percentTextForTesting == nil
          && (card?.isSpinningForTesting == true || card?.isBreathingForTesting == true) && card?.window?.ignoresMouseEvents == true,
          "a slow save shows that the recording is being saved")
    if let controls, let card, let cardWindow = card.window {
        let onScreen = card.cardFrame.offsetBy(dx: cardWindow.frame.minX, dy: cardWindow.frame.minY)
        check(abs(onScreen.midX - controls.midX) <= 1 && abs(onScreen.midY - controls.midY) <= 1, "the card takes the controls' place")
    } else { check(false, "the controls and the finishing card are on screen") }
    var presentedBefore = presented.count
    slowSave.finish(.user)
    check(coordinator.finishingView == nil && coordinator.state == .idle && presented.count == presentedBefore + 1, "the card goes as the recording is shown")

    // Opening in the editor skips the quick overlay.
    settings.recordingOpensEditor = true
    presentedBefore = presented.count
    let openedBefore = opened.count
    if let edited = record() {
        coordinator.stop()
        edited.finish(.user)
        check(presented.count == presentedBefore && opened.count == openedBefore + 1, "a recording that opens in the editor doesn't also show the quick overlay")
    } else { check(false, "a recording starts for the editor check") }
    settings.recordingOpensEditor = false

    // GIF: converted before it reaches history.
    var gifOptions = settings.recordingOptions
    gifOptions.format = .gif
    settings.recordingOptions = gifOptions
    let gifURL = URL(fileURLWithPath: "/tmp/enshot-fake.gif")
    var gifConverted = 0
    var gifProgress: ((Double) -> Void)?, gifDone: ((Result<URL, Error>) -> Void)?
    coordinator.convertToGIF = { _, progress, done in gifConverted += 1; gifProgress = progress; gifDone = done }
    settings.recordingShowsQuickOverlay = false
    settings.recordingSavesToFolder = false
    settings.recordingCopiesToClipboard = true
    settings.recordingOpensEditor = true
    presentedBefore = presented.count
    let savedBefore = saved.count, openedBeforeGIF = opened.count
    guard let gif = record() else { check(false, "a GIF recording starts"); return }
    check(gif.started?.options.format == .gif, "the GIF format reaches the engine")
    gif.elapsed = 30
    gif.finish(.gifLimit)
    func percent(_ value: Double) -> String { NumberFormatter.localizedString(from: NSNumber(value: value), number: .percent) }
    let gifCard = coordinator.finishingView
    check(coordinator.state == .finishing && gifCard?.textForTesting == L("Making GIF…") && gifCard?.percentTextForTesting == percent(0),
          "a GIF stopped by its limit shows its conversion where the controls were")
    let gifCardSize = gifCard?.frame.size
    gifProgress?(0.42)
    check(gifCard?.percentTextForTesting == percent(0.42) && abs((gifCard?.ringFillForTesting ?? 0) - 0.42) < 0.001 && gifCard?.frame.size == gifCardSize
          && gifCard?.isSpinningForTesting == false, "the ring fills and the percentage counts, without the card changing size")
    gifDone?(.success(gifURL))
    check(library.added.last?.result.fileURL == gifURL && Toast.lastMessageForTesting == L("GIF stopped at 30 seconds") && coordinator.finishingView == nil,
          "a GIF is converted before history, and the limit stop is explained")
    check(gifConverted == 1 && presented.count == presentedBefore && saved.count == savedBefore
          && copied.count == 1 && opened.count == openedBeforeGIF + 1, "the after-recording settings decide: no quick overlay or save, copied and opened in the editor")
    settings.recordingShowsQuickOverlay = true
    settings.recordingCopiesToClipboard = false
    settings.recordingOpensEditor = false
    coordinator.convertToGIF = nil
    coordinator.finishingCardDelay = 0.3
    var videoOptions = settings.recordingOptions
    videoOptions.format = .video
    videoOptions.microphoneID = "mic.builtin"
    settings.recordingOptions = videoOptions

    // Without microphone permission: offer to record without it.
    RecordingAccess.authorization = { $0 == .audio ? .denied : .authorized }
    coordinator.presentSelection(on: screen, windows: [])
    coordinator.overlayView?.select(NSRect(x: 40, y: 40, width: 300, height: 200))
    coordinator.overlayView?.start()
    let notice = NoticeCenter.shared.lastNoticeForTesting
    check(notice?.title == L("Microphone permission needed") && coordinator.countdownView == nil && coordinator.state == .countdown(3),
          "without microphone permission the recording waits for an answer")
    notice?.actions.first(where: { !$0.isPrimary })?.handler()
    coordinator.startNow()
    check(coordinator.state == .recording && engines.last?.started?.options.microphoneID == nil && settings.recordingOptions.microphoneID == "mic.builtin",
          "Record Without Microphone records this one without it and keeps the setting")
    coordinator.stop()
    engines.last?.finish(.user)
    RecordingAccess.authorization = { _ in .authorized }
    NoticeCenter.shared.dismissAll()

    // A microphone unplugged while recording: the recording goes on and says so.
    if let unplugged = record() {
        check(unplugged.started?.options.microphoneID == "mic.builtin", "the microphone records")
        coordinator.microphoneDisconnected()
        check(coordinator.state == .recording && NoticeCenter.shared.lastNoticeForTesting?.title == L("The microphone was disconnected")
              && coordinator.options.microphoneID == nil && settings.recordingOptions.microphoneID == "mic.builtin",
              "an unplugged microphone is reported; recording goes on, and the setting stays for next time")
        coordinator.stop()
        unplugged.finish(.user)
    } else { check(false, "a recording with a microphone starts") }
    NoticeCenter.shared.dismissAll()

    // A guide recorded at the same time gets the menu bar back when the screen recording ends.
    let guideStarted = Date(timeIntervalSinceNow: -42)
    coordinator.otherActivity = { .recording(startedAt: guideStarted, steps: 3, paused: false) }
    ActivityMonitor.shared.current = .recording(startedAt: guideStarted, steps: 3, paused: false)
    if let both = record() {
        check(ActivityMonitor.shared.current == .screenRecording(paused: false), "the menu bar shows the screen recording while it runs")
        coordinator.stop()
        both.finish(.user)
        check(ActivityMonitor.shared.current == .recording(startedAt: guideStarted, steps: 3, paused: false),
              "the guide being recorded gets the menu bar back when the screen recording ends")
    } else { check(false, "a screen recording starts while a guide is recorded") }
    coordinator.otherActivity = { nil }
    ActivityMonitor.shared.current = .idle

    // A recorded window that moves takes the recording along; one that closes ends it, keeping what was recorded.
    let browser = DetectedWindow(windowID: 4343, ownerName: "Safari", title: "Docs", frame: NSRect(x: 200, y: 200, width: 640, height: 400))
    let browserFrame = browser.frame.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
    var windowState = RecordedWindowState.at(browserFrame)
    coordinator.locateWindow = { id in id == 4343 ? windowState : .closed }
    func pickBrowser() -> FakeRecordingEngine? {
        settings.recordingLastSource = nil
        coordinator.presentSelection(on: screen, windows: [browser])
        guard let view = coordinator.overlayView, let panel = view.window else { return nil }
        view.mouseDown(with: mouseEvent(.leftMouseDown, 300, 300, window: panel))
        view.mouseUp(with: mouseEvent(.leftMouseUp, 300, 300, window: panel))
        view.start()
        return engines.last
    }
    guard let followed = pickBrowser(), coordinator.target?.windowID == 4343, case .countdown = coordinator.state else {
        check(false, "a window recording counts down"); return
    }
    let countdownBefore = coordinator.countdownView?.window?.frame
    windowState = .at(browserFrame.offsetBy(dx: 60, dy: -40))
    coordinator.followWindow()
    let movedArea = browserFrame.offsetBy(dx: 60, dy: -40)
    check(followed.follows.last == movedArea && coordinator.target?.rect == movedArea
          && coordinator.frameWindow.map { $0.frame == movedArea.insetBy(dx: -3, dy: -3).intersection(screen.frame) } == true
          && coordinator.countdownView?.window?.frame.origin == countdownBefore.map { NSPoint(x: $0.minX + 60, y: $0.minY - 40) },
          "a window moved during the countdown takes the capture, the frame and the countdown along")
    coordinator.startNow()
    let pillBefore = coordinator.pillWindow?.frame
    windowState = .at(browserFrame.offsetBy(dx: 100, dy: -40))
    coordinator.followWindow()
    check(followed.follows.last == browserFrame.offsetBy(dx: 100, dy: -40) && coordinator.pillWindow?.frame.minX == pillBefore.map { $0.minX + 40 },
          "while recording the controls follow the window too")
    windowState = .at(browserFrame.offsetBy(dx: 100, dy: -40).insetBy(dx: -50, dy: -20))
    coordinator.followWindow()
    check(coordinator.target?.rect.size == browserFrame.size && coordinator.target?.rect.minX == browserFrame.minX + 50
          && coordinator.target?.rect.maxY == browserFrame.maxY - 20, "a resized window is followed by its top-left corner, at the size recording started with")
    windowState = .at(NSRect(x: screen.frame.maxX - 100, y: screen.frame.minY + 100, width: 640, height: 400))
    coordinator.followWindow()
    check(coordinator.target.map { screen.frame.contains($0.rect) && $0.rect.maxX == screen.frame.maxX } == true,
          "a window dragged past the display's edge is recorded at the edge")
    // At the bottom of the screen the controls move into the area, and the keystrokes stay above them; higher up the
    // controls go back under it, and the keystrokes to their place near its bottom.
    guard let keys = coordinator.keystrokeHUD else { check(false, "the keystrokes show while a window is recorded"); return }
    keys.show("⌘S", isPlainCharacter: false)
    func keysAndControls() -> (keys: NSRect, controls: NSRect, area: NSRect)? {
        guard let panel = coordinator.pillWindow, let pill = coordinator.pill, let area = coordinator.target?.rect else { return nil }
        return (keys.cardFrameForTesting.offsetBy(dx: keys.window.frame.minX, dy: keys.window.frame.minY),
                pill.controlsFrame.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY), area)
    }
    windowState = .at(NSRect(x: browserFrame.minX, y: screen.frame.minY, width: browserFrame.width, height: browserFrame.height))
    coordinator.followWindow()
    check(keysAndControls().map { $0.area.minY == screen.frame.minY && $0.controls.minY >= $0.area.minY && $0.keys.minY >= $0.controls.maxY + 12 } == true,
          "with the window at the bottom of the screen the controls move into it, and the keystrokes stay above them")
    windowState = .at(NSRect(x: browserFrame.minX, y: round(screen.frame.midY - 200), width: browserFrame.width, height: browserFrame.height))
    coordinator.followWindow()
    check(keysAndControls().map { $0.controls.maxY < $0.area.minY && $0.keys.minY == $0.area.minY + 40 } == true,
          "higher up the controls go back under the window, and the keystrokes near its bottom")
    let followsBefore = followed.follows.count
    windowState = .hidden
    coordinator.followWindow()
    check(coordinator.state == .recording && followed.follows.count == followsBefore, "a window minimized or on another Space keeps the recording where it was")
    windowState = .closed
    coordinator.followWindow()
    check(coordinator.state == .finishing && followed.stopReason == .windowClosed && coordinator.frameWindow == nil, "closing the recorded window ends the recording")
    let heardBefore = announced
    followed.finish(.windowClosed)
    check(coordinator.state == .idle && NoticeCenter.shared.lastNoticeForTesting?.title == L("The window was closed, so recording stopped"),
          "and what was recorded is kept, with a word on why it stopped")
    // The notice announces itself to VoiceOver; "Recording saved" on top would cut it off.
    check(announced == heardBefore, "VoiceOver hears why the recording stopped, from the notice alone")
    NoticeCenter.shared.dismissAll()
    windowState = .at(browserFrame)
    if pickBrowser() != nil, case .countdown = coordinator.state {
        let warm = engines.last
        windowState = .closed
        coordinator.followWindow()
        check(coordinator.state == .idle && warm?.calls == ["discard"] && Toast.lastMessageForTesting == L("The window was closed, so recording didn't start"),
              "a window closed during the countdown cancels it")
    } else { check(false, "a second window recording counts down") }
    coordinator.locateWindow = { _ in .closed }
    settings.recordingLastSource = nil

    // An engine that can't start leaves nothing behind.
    RecordingServices.makeEngine = { let engine = FakeRecordingEngine(); engine.startError = RecordingError.unavailable; engines.append(engine); return engine }
    coordinator.presentSelection(on: screen, windows: [])
    coordinator.overlayView?.select(NSRect(x: 40, y: 40, width: 300, height: 200))
    coordinator.overlayView?.start()
    coordinator.startNow()
    check(coordinator.state == .idle && coordinator.pillWindow == nil && coordinator.frameWindow == nil && ActivityMonitor.shared.current == .idle
          && NoticeCenter.shared.lastNoticeForTesting?.title == L("Recording couldn't start"), "a recording that can't start says so and cleans up")
    NoticeCenter.shared.dismissAll()
}
