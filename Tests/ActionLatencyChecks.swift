import Cocoa

/// Input to a usable result for actions outside the main window: launch work, the quick overlay, pins,
/// text recognition and a finished recording reaching history.
func runActionLatencyChecks() throws {
    var timings: [String: Double] = [:]
    func time(_ name: String, _ body: () throws -> Void) rethrows {
        let start = CFAbsoluteTimeGetCurrent()
        try autoreleasepool(invoking: body)
        timings[name] = (CFAbsoluteTimeGetCurrent() - start) * 1000
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
    }
    func paint(_ window: NSWindow?) {
        guard let content = window?.contentView else { return }
        content.layoutSubtreeIfNeeded()
        if let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) { content.cacheDisplay(in: content.bounds, to: bitmap) }
    }
    func wait(_ seconds: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !condition() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002)) }
        return condition()
    }
    let settings = TestEnv.settings
    // The shortcut's timeline (the real path is timed in the installed app via the runtime E2E harness with
    // ENSHOT_RUNTIME_ONLY=latency). Steps count once, from the key event's own time; none outside a run.
    do {
        CaptureLatency.cancel()
        CaptureLatency.mark("outside")
        CaptureLatency.start(at: ProcessInfo.processInfo.systemUptime - 0.010)
        CaptureLatency.mark("step")
        CaptureLatency.mark("step")
        CaptureLatency.finish()
        CaptureLatency.mark("late")
        CaptureLatency.cancel()
        CaptureLatency.mark("closed")
        let run = CaptureLatency.lastRun
        check(run.map(\.name) == ["key", "step", "usable", "late"], "shortcut timing records each step once, within its run")
        check(run.first.map { $0.ms >= 10 && $0.ms < 60 } == true, "shortcut timing starts at the key event's time")
    }

    // What launch does ahead of the first capture shortcut, on the main thread 1.5 s after launch.
    time("capture prewarm after launch") { ScreenshotCoordinator.shared.prewarm() }
    // The first screenshot after that, then another: overlay, highlight, selection, toolbar, Done to the quick overlay.
    measureScreenshotFlow(settings: settings, into: &timings)

    // The overlay's canvas is built between the key press and the overlay showing; its toolbar is built ahead.
    do {
        let size = NSSize(width: 1920, height: 1080)
        func canvas() -> ScreenshotCanvasView {
            ScreenshotCanvasView(frame: NSRect(origin: .zero, size: size), screenImage: NSImage(size: size), screenCGImage: nil,
                                 detectedWindows: [], mode: .area, settings: settings)
        }
        _ = canvas()
        OverlayToolbarView.prepareNext()
        let prepared = CFAbsoluteTimeGetCurrent()
        let built = canvas()
        timings["overlay canvas with its toolbar built ahead"] = (CFAbsoluteTimeGetCurrent() - prepared) * 1000
        let unprepared = CFAbsoluteTimeGetCurrent()
        _ = canvas()
        timings["overlay canvas building its toolbar"] = (CFAbsoluteTimeGetCurrent() - unprepared) * 1000
        check(built.toolbar.isHidden && built.toolbar.superview === built, "a toolbar built ahead joins the next canvas")
        OverlayToolbarView.prepareNext()
        var label: String?, expected: String?
        withLanguage("ja") {
            label = OverlayToolbarView.takePrepared().accessibilityLabel()
            expected = L("Annotation Tools")
        }
        check(label == expected && expected != "Annotation Tools", "a toolbar built ahead in another language isn't used")
    }

    // The first capture in a fresh process (cold caches) against later ones: a 3.6 MP selection made into a
    // document, written to history and copied. Run alone (ENSHOT_TEST_ONLY=ActionLatency) for true cold numbers.
    do {
        let firstStore = TestEnv.store("action-latency-first")
        let screen = recognitionFixture()
        for pass in 0..<3 {
            var delivered = false
            let start = CFAbsoluteTimeGetCurrent()
            CaptureDocument.make(image: screen, logicalSize: NSSize(width: 1200, height: 760), title: "First \(pass)") { result in
                guard let document = try? result.get() else { delivered = true; return }
                CaptureActions.deliver(document, store: firstStore, settings: settings, then: .copy) { _ in delivered = true }
            }
            check(wait { delivered && CaptureWork.pendingCount == 0 }, "capture \(pass + 1) is delivered")
            timings[pass == 0 ? "capture first in process to clipboard" : "capture later \(pass) to clipboard"] = (CFAbsoluteTimeGetCurrent() - start) * 1000
        }
    }

    // Launch: the work applicationDidFinishLaunching does on the main thread before the menu bar is usable.
    let hotKeys = HotKeyManager(settings: settings)
    time("launch register shortcuts") { hotKeys.registerAll() }
    hotKeys.unregisterAll()
    // At launch and hourly this runs on a background queue.
    time("background stale drag copies scan") { QuickDrag.removeStaleCopies() }
    time("launch recording recovery scan start") { RecordingRecovery.recoverAtLaunch(directory: TestEnv.temporary.appendingPathComponent("no-recordings")) }

    // Home and Guides read the guide list once; a guide saved by NeatShot, or changed in Finder while NeatShot was in
    // the background, still shows on the next visit.
    do {
        let guides = TestEnv.temporary.appendingPathComponent("action-latency-guides", isDirectory: true)
        try FileManager.default.createDirectory(at: guides, withIntermediateDirectories: true)
        let main = MainWindowController(store: TestEnv.store("action-latency-main"), settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
        check(main.tutorialSummaries.isEmpty, "an empty guide folder lists no guides")
        var saved = TutorialDocument()
        saved.title = "Saved by NeatShot"
        try saved.save(in: guides)
        check(main.tutorialSummaries.map(\.title) == ["Saved by NeatShot"], "a guide NeatShot saves is listed at once")
        var external = TutorialDocument()
        external.title = "Copied in from Finder"
        let encoder = JSONEncoder()
        try encoder.encode(external).write(to: TutorialLibrary.url(external.id, in: guides))
        try encoder.encode(TutorialSummary(id: external.id, title: external.title, createdAt: Date(), updatedAt: Date().addingTimeInterval(60), stepCount: 0))
            .write(to: guides.appendingPathComponent(external.id.uuidString + ".summary.json"))
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        main.select(.tutorials)
        check(main.tutorials.summaries.map(\.title) == ["Copied in from Finder", "Saved by NeatShot"],
              "a guide added in Finder is listed once NeatShot is back in front")
        main.window?.close()
    }

    // At launch the capture devices are listed once in the background, as Settings lists them.
    var listed = false
    let listStart = CFAbsoluteTimeGetCurrent()
    RecordingDevices.loadForSettings { _ in listed = true }
    timings["launch device list request"] = (CFAbsoluteTimeGetCurrent() - listStart) * 1000
    check(wait { listed }, "the launch device listing finishes in the background")

    // Settings: a capture saved meanwhile (the history index changes) rebuilds only History & Storage, not every page.
    do {
        let preferences = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: TestEnv.store("action-latency-settings"))
        preferences.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        preferences.window?.orderFront(nil)
        time("settings first Video Recording") { preferences.select(.recording); paint(preferences.window) }
        preferences.select(.history); paint(preferences.window)
        let historyPage = preferences.window?.contentView?.descendant("settings.page.history")
        NotificationCenter.default.post(name: .captureIndexChanged, object: preferences.index)
        time("settings Video Recording after a capture") { preferences.select(.recording); paint(preferences.window) }
        preferences.select(.history); paint(preferences.window)
        check(preferences.window?.contentView?.descendant("settings.page.history") !== historyPage,
              "History & Storage is rebuilt after the history changes")
        preferences.close()
    }

    // A capture just under the background threshold (3.6 MP), as Done delivers it to the quick overlay.
    let store = TestEnv.store("action-latency")
    let pixels = testImage(width: 2400, height: 1520)
    var captures: [CaptureDocument] = []
    for index in 0..<3 {
        let document = try CaptureDocument(image: pixels, logicalSize: NSSize(width: 1200, height: 760), title: "Latency \(index)")
        try store.save(document)
        captures.append(document)
    }
    var quick: QuickCapturePanel!
    time("quick overlay creation") { quick = QuickCapturePanel(store: store, settings: settings) }
    time("quick overlay first present 3.6 MP") { quick.present(captures[0], copied: true); paint(quick.window) }
    time("quick overlay second present 3.6 MP") { quick.present(captures[1], copied: true); paint(quick.window) }
    time("quick overlay third present 3.6 MP") { quick.present(captures[2], copied: false); paint(quick.window) }
    check(quick.items.count == 3 && quick.items.allSatisfy { $0.image != nil }, "the quick overlay shows a preview for each capture")
    quick.closeAll()
    // A delivery hands over the preview scaled from its rendering, made in the background with the history write.
    let rendered = try captures[0].renderedCGImage()
    var prepared: CGImage?
    time("background quick preview scaled from rendering") { prepared = QuickDrag.previewCGImage(from: rendered) }
    let decoded = QuickDrag.previewCGImage(at: store.imageURL(captures[0].id))!
    check(prepared?.width == decoded.width && prepared?.height == decoded.height, "the prepared preview has the decoded preview's size")
    time("quick overlay present 3.6 MP with prepared preview") { quick.present(captures[0], copied: true, preview: prepared); paint(quick.window) }
    time("quick overlay present 3.6 MP with prepared preview again") { quick.present(captures[1], copied: true, preview: prepared); paint(quick.window) }
    check(quick.items.first?.image?.size == NSSize(width: decoded.width, height: decoded.height), "the quick overlay shows the prepared preview")
    quick.closeAll()

    // Pin from the overlay: the window with the rendered selection.
    let pinImage = try captures[0].renderedImage()
    var pin: PinWindowController!
    time("pin 3.6 MP window shown") {
        pin = PinManager.shared.pin(image: pinImage, screenRect: NSRect(x: -20000, y: -20000, width: 1200, height: 760), documentID: captures[0].id)
        paint(pin.window)
    }
    pin.closePin()

    // The editor: built and painted; Beautify and Info are built the first time their tab is shown.
    for pass in ["first", "again"] {
        var editor: ProjectEditorController!
        time("editor open 3.6 MP \(pass)") {
            editor = ProjectEditorController(document: captures[1])
            editor.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            editor.window?.orderFront(nil)
            paint(editor.window)
        }
        time("editor Beautify tab \(pass)") { editor.selectInspector(.beautify); paint(editor.window) }
        time("editor Info tab \(pass)") { editor.selectInspector(.info); paint(editor.window) }
        editor.window?.close()
    }

    // Scrolling capture: Done in scrolling mode to its panel and region mask.
    if let screen = NSScreen.screens.first {
        let scroll = ScrollCaptureController.shared
        time("scrolling capture start 3.6 MP") {
            scroll.start(screen: screen, region: NSRect(x: 0, y: 0, width: 1200, height: 760), first: pixels)
            paint(scroll.window)
        }
        check(scroll.window?.isVisible == true, "the scrolling capture panel opens")
        scroll.perform(NSSelectorFromString("cancel"))
    }

    // Text recognition: window shown, then the first recognized text. Text mode loads the models while the
    // selection is made (half a second here), so the first reading in a process doesn't wait for them.
    CaptureRecognition.prewarm()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
    // A freshly built test binary has no compiled Neural Engine models yet: its first prewarm takes about 25 s,
    // and the reading below would wait behind it. Measured is the reading with the models loaded.
    let prewarmWait = CFAbsoluteTimeGetCurrent()
    CaptureRecognition.waitForPrewarmForTesting()
    let compiling = CFAbsoluteTimeGetCurrent() - prewarmWait
    print(String(format: "TIMING: text models still loading after the selection's half second: %.0f ms more", compiling * 1000))
    // After such a compile the first reading still finished loading (one run: over 400 ms); an installed app is past that.
    if compiling > 1 { _ = try? CaptureRecognition.recognize(recognitionFixture()) }
    let textImage = recognitionFixture()
    var ocr: OCRWindowController!
    time("text window creation") { ocr = OCRWindowController(settings: settings) }
    ocr.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    let ocrStart = CFAbsoluteTimeGetCurrent()
    ocr.recognizeAndShow(image: NSImage(cgImage: textImage, size: NSSize(width: textImage.width / 2, height: textImage.height / 2)), title: "Latency")
    paint(ocr.window)
    timings["text window shown"] = (CFAbsoluteTimeGetCurrent() - ocrStart) * 1000
    check(wait { ocr.state == .done }, "text recognition finishes (\(ocr.state))")
    timings["text first result"] = (CFAbsoluteTimeGetCurrent() - ocrStart) * 1000
    check(ocr.result.blocks.contains { $0.text.contains("Invoice") }, "the recognized text is shown")
    ocr.close()

    // Record Screen: the selection overlay, then Start (no countdown) to the recording HUD, with an engine that starts at once.
    if let screen = NSScreen.screens.first {
        let previousEngine = RecordingServices.makeEngine, previousOptions = settings.recordingOptions
        let engine = LatencyRecordingEngine()
        RecordingServices.makeEngine = { engine }
        var options = RecordingOptions()
        options.countdown = 0
        options.microphoneID = nil
        options.showsCamera = false
        settings.recordingOptions = options
        let coordinator = RecordingCoordinator(settings: settings)
        coordinator.confirmDiscard = { _ in true }
        defer { coordinator.resetForTesting(); RecordingServices.makeEngine = previousEngine; settings.recordingOptions = previousOptions }
        var windows: [DetectedWindow] = []
        time("record screen window list") { windows = ScreenCaptureManager.shared.detectOnScreenWindows(for: screen) }
        time("record screen selection overlay shown") { coordinator.presentSelection(on: screen, windows: windows) }
        time("record screen selection overlay painted") { paint(coordinator.overlayView?.window) }
        coordinator.cancelSelection()
        time("record screen selection overlay shown again") { coordinator.presentSelection(on: screen, windows: windows) }
        time("record screen selection overlay drawn") { coordinator.overlayView?.window?.displayIfNeeded(); CATransaction.flush() }
        check(coordinator.state == .selecting, "the recording selection overlay opens")
        if let view = coordinator.overlayView, let panel = view.window {
            view.keyDown(with: keyEvent("f", code: 3, window: panel))
            time("record screen start to recording") { view.start() }
            check(coordinator.state == .recording, "Start without a countdown begins recording at once")
            coordinator.discard()
        }
        // With the countdown: Record to the countdown drawn, then Space to the controls drawn.
        var counted = options
        counted.countdown = 3
        settings.recordingOptions = counted
        coordinator.presentSelection(on: screen, windows: windows)
        if let view = coordinator.overlayView, let panel = view.window {
            view.keyDown(with: keyEvent("f", code: 3, window: panel))
            time("record screen Record to countdown drawn") {
                view.start()
                coordinator.countdownView?.window?.displayIfNeeded()
                CATransaction.flush()
            }
            check(coordinator.countdownView != nil, "Record with a countdown shows it")
            time("record screen countdown to controls drawn") {
                coordinator.startNow()
                coordinator.pill?.window?.displayIfNeeded()
                CATransaction.flush()
            }
            check(coordinator.state == .recording && coordinator.pill != nil, "Space during the countdown starts recording")
            coordinator.discard()
        }
    }

    // A finished recording reaching history and the quick overlay.
    let video = try makeTestVideo(name: "action-latency", seconds: 2, size: CGSize(width: 1920, height: 1080), audio: [])
    let staged = TestEnv.temporary.appendingPathComponent("action-latency-recording.mp4")
    try FileManager.default.copyItem(at: video, to: staged)
    var entry: CaptureEntry!
    try time("recording stop to history entry") {
        entry = try store.addRecording(RecordingResult(fileURL: staged, duration: 2, pixelSize: CGSize(width: 1920, height: 1080),
                                                       hasMicrophone: false, hasSystemAudio: false, stopReason: .user), title: "Latency", sourceApp: nil)
    }
    time("recording quick overlay shown") { quick.presentRecording(entry); paint(quick.window) }
    quick.closeAll()
    time("recording quick overlay shown again") { quick.presentRecording(entry); paint(quick.window) }
    let posterStart = CFAbsoluteTimeGetCurrent()
    check(wait { store.thumbnail(entry.id) != nil }, "the recording's poster is made")
    timings["recording poster ready"] = (CFAbsoluteTimeGetCurrent() - posterStart) * 1000
    quick.closeAll()

    // The video editor: window built, first frame shown, then the filmstrip.
    do {
        let previousLibrary = RecordingServices.library
        RecordingServices.library = store
        defer { RecordingServices.library = previousLibrary }
        let start = CFAbsoluteTimeGetCurrent()
        let editor = VideoEditorWindowController(entryID: entry.id, videoURL: store.mediaURL(entry.id, entry: entry) ?? video, edit: VideoEdit(), settings: settings)
        editor.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        editor.window?.orderFront(nil)
        paint(editor.window)
        timings["video editor window shown"] = (CFAbsoluteTimeGetCurrent() - start) * 1000
        check(wait { editor.hasPosterForTesting }, "the video editor shows the first frame")
        timings["video editor first frame"] = (CFAbsoluteTimeGetCurrent() - start) * 1000
        check(wait { editor.hasTimelineMediaForTesting }, "the video editor shows its filmstrip")
        timings["video editor filmstrip"] = (CFAbsoluteTimeGetCurrent() - start) * 1000
        editor.close()
        let againStart = CFAbsoluteTimeGetCurrent()
        let again = VideoEditorWindowController(entryID: entry.id, videoURL: store.mediaURL(entry.id, entry: entry) ?? video, edit: VideoEdit(), settings: settings)
        again.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        again.window?.orderFront(nil)
        paint(again.window)
        timings["video editor window shown again"] = (CFAbsoluteTimeGetCurrent() - againStart) * 1000
        check(wait { again.hasPosterForTesting }, "the reopened video editor shows the first frame")
        timings["video editor first frame again"] = (CFAbsoluteTimeGetCurrent() - againStart) * 1000
        again.close()
    }

    // Export: the call returns at once, then the file of a 2 s 1080p recording is written.
    for format in [RecordingFormat.video, .gif] {
        var exportSettings = VideoExportSettings()
        exportSettings.format = format
        let destination = TestEnv.temporary.appendingPathComponent("action-latency-export." + exportSettings.fileExtension)
        var finished: Result<URL, Error>?, firstProgress: Double?
        let start = CFAbsoluteTimeGetCurrent()
        let task = VideoExport.export(from: video, settings: exportSettings, to: destination, progress: { _ in
            if firstProgress == nil { firstProgress = (CFAbsoluteTimeGetCurrent() - start) * 1000 }
        }) { finished = $0 }
        let name = format == .gif ? "GIF" : "MP4"
        timings["export \(name) start"] = (CFAbsoluteTimeGetCurrent() - start) * 1000
        check(wait(30) { finished != nil } && (try? finished?.get()) != nil, "the \(name) export finishes")
        timings["export \(name) done"] = (CFAbsoluteTimeGetCurrent() - start) * 1000
        if let firstProgress { timings["export \(name) first progress"] = firstProgress }
        _ = task
        if format == .gif {
            // Frames are encoded in parallel and appended in order: the file is the same every time.
            let again = TestEnv.temporary.appendingPathComponent("action-latency-export-again.gif")
            var repeated: Result<URL, Error>?
            VideoExport.export(from: video, settings: exportSettings, to: again) { repeated = $0 }
            check(wait(30) { repeated != nil } && (try? Data(contentsOf: destination)) == (try? Data(contentsOf: again)),
                  "a GIF exported twice is byte for byte the same")
            let source = CGImageSourceCreateWithURL(destination as CFURL, nil)
            check(source.map(CGImageSourceGetCount) == 60, "the 2 s GIF has its 60 frames in order")
        }
    }

    try JSONSerialization.data(withJSONObject: ["host": ProcessInfo.processInfo.hostName, "timingsMS": timings], options: [.prettyPrinted, .sortedKeys])
        .write(to: TestEnv.output.appendingPathComponent("action-latency.json"), options: .atomic)
    for name in timings.keys.sorted() { print(String(format: "TIMING: %@ %.1f ms", name, timings[name]!)) }
    check(timings.filter { $0.key.hasPrefix("launch") }.allSatisfy { $0.value < 20 }, "launch work on the main thread stays below 20 ms")
    check(timings.filter { $0.key.contains("quick overlay") || $0.key.hasPrefix("pin") || $0.key.hasPrefix("recording stop") || $0.key.hasPrefix("record screen")
        || $0.key.hasPrefix("scrolling") }
        .allSatisfy { $0.value < 150 }, "the quick overlay, a pin and a finished recording appear within 150 ms")
    check(timings["export MP4 start"]! < 50 && timings["export GIF start"]! < 50 && timings["export MP4 done"]! < 10_000 && timings["export GIF done"]! < 15_000,
          "exports start without blocking and finish promptly")
    check(timings["editor open 3.6 MP again"]! < 150 && timings["editor Beautify tab again"]! < 100,
          "the editor opens and switches to Beautify promptly")
    check(timings["capture prewarm after launch"]! < 120, "the capture prewarm after launch is a short pause at most")
    check(timings["overlay canvas with its toolbar built ahead"]! < 10, "the overlay's canvas builds quickly with its toolbar built ahead")
    check(timings["settings Video Recording after a capture"]! < 50, "a capture saved meanwhile doesn't rebuild the Video Recording settings")
    check(timings["quick overlay present 3.6 MP with prepared preview again"]! < 30 && timings["record screen selection overlay shown"]! < 50,
          "a delivered capture's quick overlay doesn't decode it again, and Record Screen doesn't list devices cold")
    check(timings["text window shown"]! < 250 && timings["text first result"]! < 400, "the text window opens at once and reads a screen of text promptly (\(Int(timings["text window shown"]!)) / \(Int(timings["text first result"]!)) ms)")
    check(timings["video editor window shown"]! < 500 && timings["video editor first frame"]! < 1500 && timings["video editor filmstrip"]! < 3000,
          "the video editor opens, shows its first frame and its filmstrip promptly")
}

private final class LatencyRecordingEngine: RecordingEngine {
    var elapsed: TimeInterval = 0
    var microphoneLevel: Float = 0
    var isPaused = false
    var onFinish: ((Result<RecordingResult, Error>) -> Void)?
    func start(target: RecordingTarget, options: RecordingOptions, excludedWindows: [CGWindowID], completion: @escaping (Error?) -> Void) {
        completion(nil)
    }
    func pause() { isPaused = true }
    func resume() { isPaused = false }
    func stop() {}
    func discard() {}
}

/// A Retina-sized screen of invoice text for recognition.
private func recognitionFixture() -> CGImage {
    let width = 2400, height = 1520
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(NSColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black]
    for line in 0..<16 {
        ("Invoice \(1000 + line)  Product quantity \(line + 1)  Amount due \(line * 17).00" as NSString)
            .draw(at: NSPoint(x: 120, y: height - 140 - line * 82), withAttributes: attributes)
    }
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()!
}
