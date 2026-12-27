import Cocoa

/// Ordinary Quit must finalize accepted recordings and exports rather than rely on crash recovery.
func runQuitChecks() throws {
    try runQuitDrainChecks()
    runQuitIdleWaiterChecks()
    runQuitCaptureHoldChecks()
    try runRecordingQuitChecks()
    try runStepQuitChecks()
    try runGuideQuitChecks()
    runVideoExportQuitChecks()
}

private func waitForQuit(_ timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    return condition()
}

private func runQuitDrainChecks() throws {
    var endRecording: ((Bool) -> Void)?, endSteps: ((Bool) -> Void)?, saveGuides: ((Bool) -> Void)?
    let preparation = AppQuitPreparation(finishRecording: { endRecording = $0 }, finishSteps: { endSteps = $0 },
                                         saveGuides: { saveGuides = $0 }, projectsSaved: { true })
    let finishExport = MediaWork.begin()
    var answer: Bool?
    preparation.prepare { answer = $0 }
    check(answer == nil && endRecording != nil && endSteps != nil && saveGuides == nil && AppQuitPreparation.isPreparing,
          "Quit asks both recorders to finish before saving editors")
    endRecording?(true)
    check(saveGuides == nil, "Quit keeps waiting while accepted steps are still being captured")
    endSteps?(true)
    check(saveGuides != nil && answer == nil, "guide editors are saved after both recorders have finished")
    saveGuides?(true)

    let releaseCapture = DispatchSemaphore(value: 0)
    var captureFinished = false
    var finishFollowUp: (() -> Void)?
    CaptureWork.run(pixels: 1, title: "Quit check", background: true, { releaseCapture.wait() }) { _ in
        captureFinished = true
        // A capture completion can start an export; the final drain must notice it as well.
        finishFollowUp = MediaWork.begin()
    }
    finishExport()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    check(answer == nil, "Quit waits for a capture that is still being written after the first export finished")
    releaseCapture.signal()
    check(waitForQuit { captureFinished } && answer == nil && finishFollowUp != nil,
          "Quit also waits for media work started by a capture completion")
    finishFollowUp?()
    check(waitForQuit { answer != nil } && answer == true && !AppQuitPreparation.isPreparing,
          "Quit proceeds only after recorders, editors, captures and follow-up exports have drained")

    let failed = AppQuitPreparation(finishRecording: { $0(true) }, finishSteps: { $0(true) },
                                    saveGuides: { $0(false) }, projectsSaved: { true })
    answer = nil
    failed.prepare { answer = $0 }
    check(answer == nil, "even an idle Quit answers asynchronously after applicationShouldTerminate returns")
    check(waitForQuit { answer != nil } && answer == false, "a guide save failure cancels Quit")
}

private final class QuitEngine: RecordingEngine {
    var elapsed: TimeInterval = 1.25
    var microphoneLevel: Float { 0 }
    var isPaused: Bool { false }
    var onFinish: ((Result<RecordingResult, Error>) -> Void)?
    var startCompletion: ((Error?) -> Void)?
    var stopCount = 0
    func start(target: RecordingTarget, options: RecordingOptions, excludedWindows: [CGWindowID], completion: @escaping (Error?) -> Void) {
        startCompletion = completion
    }
    func pause() {}
    func resume() {}
    func stop() { stopCount += 1 }
    func discard() {}
    func finish(_ url: URL) {
        onFinish?(.success(RecordingResult(fileURL: url, duration: elapsed, pixelSize: CGSize(width: 320, height: 200),
                                          hasMicrophone: false, hasSystemAudio: false, stopReason: .user)))
    }
}

/// CaptureWork invokes a snapshot of idle waiters in order. A waiter before Quit can make the queue busy again.
private func runQuitIdleWaiterChecks() {
    let releaseFirst = DispatchSemaphore(value: 0), releaseSecond = DispatchSemaphore(value: 0)
    var secondStarted = false, secondFinished = false
    CaptureWork.run(pixels: 1, title: "First quit save", background: true, { releaseFirst.wait() }) { _ in }
    CaptureWork.whenIdle {
        secondStarted = true
        CaptureWork.run(pixels: 1, title: "Follow-up quit save", background: true, { releaseSecond.wait() }) { _ in
            secondFinished = true
        }
    }
    let preparation = AppQuitPreparation(finishRecording: { $0(true) }, finishSteps: { $0(true) },
                                         saveGuides: { $0(true) }, projectsSaved: { true })
    var answer: Bool?
    preparation.prepare { answer = $0 }
    // Let the already-idle media queue hand Quit over to the still-busy capture queue before the first save ends.
    var mainTurnFinished = false
    DispatchQueue.main.async { mainTurnFinished = true }
    check(waitForQuit { mainTurnFinished } && answer == nil, "Quit registers behind an earlier capture idle waiter")
    releaseFirst.signal()
    check(waitForQuit { secondStarted } && CaptureWork.pendingCount > 0 && answer == nil && !secondFinished,
          "Quit rechecks capture work started by an earlier idle waiter instead of replying while that save is pending")
    releaseSecond.signal()
    check(waitForQuit { answer != nil } && answer == true && secondFinished && CaptureWork.pendingCount == 0,
          "Quit replies after the idle waiter's follow-up capture has finished")
}

/// A window or full-screen capture still waiting for ScreenCaptureKit when Quit is pressed is waited for, with its document.
private func runQuitCaptureHoldChecks() {
    let release = CaptureWork.hold()
    let preparation = AppQuitPreparation(finishRecording: { $0(true) }, finishSteps: { $0(true) },
                                         saveGuides: { $0(true) }, projectsSaved: { true })
    var answer: Bool?
    preparation.prepare { answer = $0 }
    check(!waitForQuit(0.3) { answer != nil }, "Quit waits for a capture still waiting for its image")
    // The image arrives: its document is made in the background before the hold ends, as the overlay does.
    let releaseDocument = DispatchSemaphore(value: 0)
    var delivered = false
    CaptureWork.run(pixels: 1, title: "Held capture", { releaseDocument.wait() }) { _ in delivered = true }
    release()
    release()
    check(!waitForQuit(0.3) { answer != nil } && CaptureWork.pendingCount == 1, "Quit then waits for that capture's document; a second release does nothing")
    releaseDocument.signal()
    check(waitForQuit { answer != nil } && answer == true && delivered && CaptureWork.pendingCount == 0,
          "Quit replies once the held capture has been delivered")
}

private final class QuitLibrary: RecordingLibrary {
    var added: [RecordingResult] = []
    func addRecording(_ result: RecordingResult, title: String, sourceApp: String?) throws -> CaptureEntry {
        added.append(result)
        return CaptureEntry(id: UUID(), title: title, createdAt: Date(), updatedAt: Date(), pixelWidth: 320, pixelHeight: 200,
                            recognizedText: "", kind: .recording)
    }
    func videoURL(for id: UUID) -> URL? { nil }
    func videoEdit(for id: UUID) -> VideoEdit { VideoEdit() }
    func setVideoEdit(_ edit: VideoEdit, for id: UUID) throws {}
}

private func runRecordingQuitChecks() throws {
    guard let screen = NSScreen.screens.first else { check(false, "Quit recording check needs a display"); return }
    let oldEngine = RecordingServices.makeEngine, oldLibrary = RecordingServices.library
    let oldOptions = TestEnv.settings.recordingOptions
    defer { RecordingServices.makeEngine = oldEngine; RecordingServices.library = oldLibrary; TestEnv.settings.recordingOptions = oldOptions }
    let library = QuitLibrary()
    RecordingServices.library = library
    var options = RecordingOptions()
    options.countdown = 0; options.showsClicks = false; options.showsKeystrokes = false; options.recordsSystemAudio = false
    TestEnv.settings.recordingOptions = options
    let engine = QuitEngine()
    RecordingServices.makeEngine = { engine }
    let coordinator = RecordingCoordinator(settings: TestEnv.settings)
    defer { coordinator.resetForTesting() }
    var presented = false
    coordinator.presentRecording = { _ in presented = true }
    coordinator.presentSelection(on: screen, windows: [])
    coordinator.overlayView?.select(CGRect(x: 20, y: 20, width: 320, height: 200))
    coordinator.overlayView?.start()
    check(coordinator.state == .starting, "the fake engine delays starting a recording")
    var answer: Bool?
    coordinator.prepareForQuit { answer = $0 }
    check(answer == nil && engine.stopCount == 0, "Quit waits for an engine that is still starting")
    engine.startCompletion?(nil)
    check(answer == nil && engine.stopCount == 1 && coordinator.state == .finishing,
          "an engine that starts during Quit is stopped immediately")
    let file = TestEnv.temporary.appendingPathComponent("quit-recording.mp4")
    engine.finish(file)
    check(answer == true && library.added.count == 1 && library.added[0].duration == 1.25 && !presented,
          "Quit keeps the entire short recording in history and waits for import before answering")

    options.format = .gif
    TestEnv.settings.recordingOptions = options
    let gifEngine = QuitEngine()
    RecordingServices.makeEngine = { gifEngine }
    var convert: ((Result<URL, Error>) -> Void)?
    coordinator.convertToGIF = { _, _, done in convert = done }
    coordinator.presentSelection(on: screen, windows: [], format: .gif)
    coordinator.overlayView?.select(CGRect(x: 20, y: 20, width: 320, height: 200))
    coordinator.overlayView?.start()
    gifEngine.startCompletion?(nil)
    answer = nil
    coordinator.prepareForQuit { answer = $0 }
    gifEngine.finish(file)
    check(answer == nil && convert != nil && coordinator.state == .finishing, "Quit also waits for a stopped GIF recording's conversion")
    let gif = TestEnv.temporary.appendingPathComponent("quit-recording.gif")
    convert?(.success(gif))
    check(answer == true && library.added.last?.fileURL == gif, "the converted GIF reaches history before Quit proceeds")
}

private func runStepQuitChecks() throws {
    guard let screen = NSScreen.screens.first else { check(false, "Quit step check needs a display"); return }
    let point = NSPoint(x: screen.frame.midX, y: screen.frame.midY)
    let recorder = StepRecorder()
    var capture: ((CGImage?) -> Void)?
    recorder.captureScreen = { _, done in capture = done }
    let folder = TestEnv.temporary.appendingPathComponent("quit-steps", isDirectory: true)
    let releaseSave = DispatchSemaphore(value: 0)
    recorder.saveGuide = { guide in
        releaseSave.wait(); defer { releaseSave.signal() }
        try guide.save(in: folder)
    }
    recorder.recordClickForTesting(at: point)
    check(capture != nil && recorder.stateForDiagnostics.pending == 1, "a clicked step is waiting for its screenshot")
    var answer: Bool?
    recorder.prepareForQuit { answer = $0 }
    check(answer == nil, "Quit waits for a step whose screen capture has not arrived")
    capture?(testImage(width: 640, height: 400))
    check(waitForQuit { recorder.stateForDiagnostics.pending == 0 } && answer == nil,
          "Quit also waits for encoded steps to finish saving, without blocking main")
    releaseSave.signal()
    check(waitForQuit { answer != nil } && answer == true, "Quit proceeds after the final recorded guide is on disk")
    let guide = try TutorialLibrary.load(recorder.guide.id, in: folder)
    check(guide.steps.count == 1 && !guide.steps[0].imagePNG.isEmpty,
          "the accepted click that was pending at Quit is included in the saved guide")

    let failing = StepRecorder()
    failing.captureScreen = { _, done in capture = done }
    failing.saveGuide = { _ in throw CocoaError(.fileWriteOutOfSpace) }
    var preserved: TutorialDocument?
    failing.showUnsavedGuide = { preserved = $0 }
    failing.recordClickForTesting(at: point)
    answer = nil
    failing.prepareForQuit { answer = $0 }
    capture?(testImage(width: 640, height: 400))
    check(waitForQuit { answer != nil } && answer == false && preserved?.steps.count == 1,
          "a recorded guide that cannot be saved cancels Quit and keeps its steps available for editing")
    NoticeCenter.shared.dismissAll()
}

private func runGuideQuitChecks() throws {
    var guide = TutorialDocument()
    let png = pngData(testImage(width: 160, height: 100))
    guide.steps = [TutorialStep(sequence: 0, title: "Before", imagePNG: png, logicalSize: CGSize(width: 160, height: 100),
                               clickPoint: CGPoint(x: 30, y: 30), isRightClick: false)]
    let editor = TutorialEditorWindow(guide: guide)
    let blocked = TestEnv.temporary.appendingPathComponent("blocked-guide-directory")
    try Data("a file cannot hold guides".utf8).write(to: blocked)
    editor.saveDirectory = blocked
    let title = editor.window!.contentView!.descendant("tutorial.stepTitle", as: NSTextField.self)!
    title.stringValue = "Keep this edit"
    editor.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: title))
    var answer: Bool?
    editor.prepareForQuit { answer = $0 }
    check(waitForQuit { answer != nil } && answer == false && editor.guide.steps[0].title == "Keep this edit",
          "a tutorial editor save failure refuses Quit and preserves its current edit")
    let folder = TestEnv.temporary.appendingPathComponent("quit-guide-editor", isDirectory: true)
    editor.saveDirectory = folder
    answer = nil
    editor.prepareForQuit { answer = $0 }
    check(waitForQuit { answer != nil } && answer == true, "Quit can be retried once the guide's save location is available")
    check(try TutorialLibrary.load(guide.id, in: folder).steps[0].title == "Keep this edit",
          "retrying Quit persists the previously failed tutorial edit")
    editor.window?.close()
    NoticeCenter.shared.dismissAll()
}

private func runVideoExportQuitChecks() {
    var completed = false, idle = false
    var finishFollowUp: (() -> Void)?
    let missing = TestEnv.temporary.appendingPathComponent("quit-missing-source.mp4")
    VideoExport.mp4(from: missing, to: TestEnv.temporary.appendingPathComponent("quit-failed-export.mp4")) { _ in
        completed = true
        finishFollowUp = MediaWork.begin()
    }
    VideoExport.whenIdle { idle = true }
    check(MediaWork.hasPending && !completed && !idle, "a video export is registered as pending before it starts")
    check(waitForQuit { completed } && !idle && finishFollowUp != nil,
          "waiting for exports includes completion callbacks and the work they start, even on failure")
    finishFollowUp?()
    check(waitForQuit { idle } && !MediaWork.hasPending, "the export drain completes only after its follow-up work")
}
