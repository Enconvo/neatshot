import Cocoa
import UniformTypeIdentifiers

/// Large captures are rendered, encoded and written off the main thread, with the same files,
/// clipboard and history as the synchronous path, in the same order, and without races.
func runPipelineChecks() throws {
    let threshold = CaptureWork.backgroundPixelThreshold
    defer { CaptureWork.backgroundPixelThreshold = threshold }
    try runRenderThreadChecks()
    try runLargeDeliveryChecks()
    try runSameResultChecks()
    try runOrderAndErrorChecks()
    try runConcurrencyChecks()
    try runRaceChecks()
    try runAsyncClipboardChecks()
    try runRenameAndEditorSaveChecks()
    try runResumeChecks()
    try runSizeLimitChecks()
    try runStoreMaintenanceChecks()
    try runUntrustedProjectChecks()
    try runUntrustedGuideChecks()
    try runPastedImageChecks()
    check(waitUntil { CaptureWork.pendingCount == 0 }, "no capture work is left running after the pipeline checks")
    NoticeCenter.shared.dismissAll()
}

private func runAsyncClipboardChecks() throws {
    let store = TestEnv.store("async-clipboard")
    let document = try TestEnv.document(title: "Delayed copy")
    try store.save(document)
    let board = NSPasteboard.general
    for copyHistory in [false, true] {
        var finished = false
        var copyError: Error?
        withThreshold(0) {
            if copyHistory { CaptureActions.copy(document.id, store: store) { copyError = $0; finished = true } }
            else { CaptureActions.copy(document) { copyError = $0; finished = true } }
        }
        board.clearContents()
        board.setString("newer text", forType: .string)
        check(waitUntil { finished } && (copyError as NSError?)?.code == NSUserCancelledError
              && board.string(forType: .string) == "newer text",
              "an asynchronous \(copyHistory ? "history" : "document") copy preserves a newer clipboard value")
    }
    // Independent export queues may complete out of order; only the newest completed request can win.
    let older = ClipboardRequest(), newer = ClipboardRequest()
    try newer.perform { board.clearContents(); board.setString("newer file", forType: .string) }
    var rejected = false
    do { try older.perform { board.clearContents(); board.setString("old image", forType: .string) } }
    catch { rejected = (error as NSError).code == NSUserCancelledError }
    check(rejected && board.string(forType: .string) == "newer file", "an older copy cannot overtake a completed newer request")

    let blocker = TestEnv.temporary.appendingPathComponent("clipboard-fallback-blocked")
    try Data("not a directory".utf8).write(to: blocker)
    let broken = CaptureStore(directory: blocker.appendingPathComponent("history"), indexesText: false)
    let settings = pipelineSettings(copy: true, save: true)
    settings.saveFolder = blocker.appendingPathComponent("exports")
    let unsaved = try TestEnv.document(title: "Keep unsaved capture")
    var retained: CaptureDocument?, delivered = false
    withThreshold(0) { CaptureActions.deliver(unsaved, store: broken, settings: settings) { retained = $0; delivered = true } }
    board.clearContents(); board.setString("newer clipboard survives disk failure", forType: .string)
    check(waitUntil { delivered } && retained?.id == unsaved.id
          && board.string(forType: .string) == "newer clipboard survives disk failure",
          "a disk failure preserves both the new clipboard value and the undelivered capture")
    let editor = ProjectEditorController.showOpenEditor(unsaved.id)
    check(editor?.isDirty == true && editor?.canvas.document.basePNG == unsaved.basePNG,
          "an undelivered capture is retained in an editor that requires saving before close")
    editor?.save(to: store)
    check(waitUntil { editor?.isDirty == false }, "the retained capture can be saved after choosing a writable store")
    editor?.window?.close()
    NoticeCenter.shared.dismissAll()
}

// MARK: Helpers

/// Spins the main run loop (which delivers background results) until `condition` holds.
private func waitUntil(timeout: TimeInterval = 120, _ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() {
        if Date() > deadline { return false }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    return true
}

@discardableResult
private func withThreshold<T>(_ pixels: Double, _ body: () throws -> T) rethrows -> T {
    let previous = CaptureWork.backgroundPixelThreshold
    CaptureWork.backgroundPixelThreshold = pixels
    defer { CaptureWork.backgroundPixelThreshold = previous }
    return try body()
}

private func onBackgroundThread<T>(_ body: @escaping () -> T) -> T {
    var result: T?
    let finished = DispatchSemaphore(value: 0)
    Thread { result = body(); finished.signal() }.start()
    finished.wait()
    return result!
}

/// Settings of their own, so the checks neither depend on nor change the shared test settings.
private func pipelineSettings(copy: Bool = true, save: Bool = false, folder: String = "pipeline-exports", compressing: Bool = false) -> AppSettings {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-pipeline-" + UUID().uuidString)!)
    settings.showQuickOverlay = false
    // These checks compare the pipeline's exact bytes; ImageCompressionChecks covers the compression.
    settings.compressesImages = compressing
    settings.copyAfterCapture = copy
    settings.saveAfterCapture = save
    settings.saveFolder = TestEnv.temporary.appendingPathComponent(folder + "-" + UUID().uuidString, isDirectory: true)
    return settings
}

/// Every annotation tool, a crop and a gradient background: everything the renderer draws.
private func richDocument(title: String = "Rich") throws -> CaptureDocument {
    let items = [
        AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 20, y: 20), endPoint: NSPoint(x: 120, y: 90), filled: true),
        AnnotationItem(tool: .ellipse, color: .blue, size: .small, startPoint: NSPoint(x: 140, y: 30), endPoint: NSPoint(x: 220, y: 100)),
        AnnotationItem(tool: .arrow, color: .green, size: .large, startPoint: NSPoint(x: 30, y: 180), endPoint: NSPoint(x: 200, y: 120)),
        AnnotationItem(tool: .brush, color: .orange, size: .medium, points: [NSPoint(x: 10, y: 150), NSPoint(x: 60, y: 170), NSPoint(x: 110, y: 140)]),
        AnnotationItem(tool: .highlighter, color: NSColor(hex: 0xFFC300), size: .large, points: [NSPoint(x: 20, y: 110), NSPoint(x: 280, y: 110)]),
        AnnotationItem(tool: .mosaic, color: .red, size: .medium, points: [NSPoint(x: 200, y: 160), NSPoint(x: 280, y: 180)]),
        AnnotationItem(tool: .blur, color: .red, size: .medium, startPoint: NSPoint(x: 230, y: 20), endPoint: NSPoint(x: 290, y: 80)),
        AnnotationItem(tool: .spotlight, color: .red, size: .medium, startPoint: NSPoint(x: 10, y: 10), endPoint: NSPoint(x: 150, y: 150)),
        AnnotationItem(tool: .text, color: .red, size: .large, startPoint: NSPoint(x: 30, y: 40), text: "Hello 你好\nworld", textBackground: .white),
        AnnotationItem(tool: .text, color: .white, size: .small, startPoint: NSPoint(x: 150, y: 60), text: "Block", textBackground: .block),
        AnnotationItem(tool: .step, color: .red, size: .medium, startPoint: NSPoint(x: 250, y: 130), stepNumber: 3)
    ]
    var document = try TestEnv.document(title: title, annotations: items)
    document.crop = CGRect(x: 5, y: 5, width: 280, height: 185)
    document.beautify = BeautifyStyle(background: "#DCE8F7", gradientEnd: "#A7B8F8", ratio: .wide, padding: 24, cornerRadius: 10, shadow: 0.5)
    return document
}

/// A long scrolling capture (2000×30000 px) with annotations and a background.
private func largeDocument() throws -> CaptureDocument {
    let width = 2000, height = 30_000
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.97, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for row in stride(from: 0, to: height, by: 120) {
        context.setFillColor(CGColor(red: CGFloat(row % 7) / 7, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 40, y: row + 30, width: width - 80 - row % 900, height: 36))
    }
    let annotations = [
        AnnotationItem(tool: .arrow, color: .red, size: .large, startPoint: NSPoint(x: 100, y: 14_000), endPoint: NSPoint(x: 600, y: 13_700)),
        AnnotationItem(tool: .text, color: .red, size: .large, startPoint: NSPoint(x: 80, y: 200), text: "Long capture", textBackground: .white)
    ]
    var document = try CaptureDocument(image: context.makeImage()!, logicalSize: NSSize(width: width / 2, height: height / 2),
                                       annotations: annotations, title: "Long capture", kind: .scrolling)
    document.beautify = BeautifyStyle(background: "#FFFFFF", ratio: .auto, padding: 32, cornerRadius: 8, shadow: 0.25)
    return document
}

// MARK: Rendering off the main thread

private func runRenderThreadChecks() throws {
    let rich = try richDocument()
    let onMain = try rich.renderedPNG()
    let elsewhere = onBackgroundThread { try? rich.renderedPNG() }
    check(elsewhere == onMain, "a background thread renders every tool, crop and background exactly like the main thread")

    let lock = NSLock()
    var outputs: [Data?] = []
    DispatchQueue.concurrentPerform(iterations: 3) { _ in
        let png = try? rich.renderedPNG()
        lock.withLock { outputs.append(png) }
    }
    check(outputs.count == 3 && outputs.allSatisfy { $0 == onMain }, "renders running on several threads at once don't share drawing state")

    let rendered = try rich.renderedCGImage()
    let thumbnail = CaptureStore.thumbnailPNG(from: rendered, maxSide: 480)
    let backgroundThumbnail = onBackgroundThread { CaptureStore.thumbnailPNG(from: rendered, maxSide: 480) }
    check(thumbnail != nil && backgroundThumbnail == thumbnail, "thumbnails are the same when made on a background thread")
    let exported = onBackgroundThread { try? ImageEncoder.data(from: ImageEncoder.exportImage(rich, fullResolution: false), format: .jpeg) }
    check(exported?.starts(with: [0xFF, 0xD8]) == true, "export encoding works on a background thread")
}

// MARK: A long capture leaves the main thread free

private func runLargeDeliveryChecks() throws {
    let large = try largeDocument()
    check(large.renderPixelCount > CaptureWork.backgroundPixelThreshold, "a 2000×30000 capture is handled in the background")
    let store = TestEnv.store("pipeline-large")
    let settings = pipelineSettings()
    NoticeCenter.shared.dismissAll()
    NSPasteboard.general.clearContents()

    var completed = false, outcome: CaptureDocument?
    let start = Date()
    let returned = CaptureActions.deliver(large, store: store, settings: settings) { outcome = $0; completed = true }
    let elapsed = Date().timeIntervalSince(start)
    check(returned?.id == large.id && !completed && elapsed < 0.2,
          "delivering a 2000×30000 capture returns to the main thread at once (\(String(format: "%.3f", elapsed)) s)")

    // A timer on the main thread keeps firing while the capture is rendered, encoded and written.
    var last = Date(), longestPause = 0.0, ticks = 0, sawNotice = false
    let timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
        longestPause = max(longestPause, Date().timeIntervalSince(last)); last = Date(); ticks += 1
    }
    let finished = waitUntil {
        if NoticeCenter.shared.lastNoticeForTesting?.style == .info && NoticeCenter.shared.visibleCountForTesting > 0 { sawNotice = true }
        return completed
    }
    timer.invalidate()
    let took = Date().timeIntervalSince(start)
    check(finished && outcome?.id == large.id, "the large delivery completes (\(String(format: "%.2f", took)) s)")
    check(ticks > 5 && longestPause < 0.3, "the main thread stays responsive meanwhile (longest pause \(String(format: "%.3f", longestPause)) s)")
    check(sawNotice || took < 0.4, "a saving notice is shown while a large capture takes a moment")
    check(NoticeCenter.shared.visibleCountForTesting == 0, "the saving notice goes away when the capture is done")

    let expected = try large.renderedPNG()
    check(try store.entries().map(\.id) == [large.id] && Data(contentsOf: store.imageURL(large.id)) == expected,
          "history gets the same PNG as the synchronous render")
    check(NSPasteboard.general.data(forType: .png) == expected, "the clipboard gets the same PNG as the synchronous render")
    let entry = store.entry(large.id)
    check(entry?.pixelWidth == Int(large.exportPixelSize.width) && entry?.pixelHeight == Int(large.exportPixelSize.height) && entry?.byteCount == expected.count,
          "history metadata describes the rendered image")
    #if DEBUG
    check(Toast.lastMessageForTesting == L("Copied"), "a large capture confirms the copy when it is on the clipboard")
    #endif

    // The same image made into a document off the main thread.
    var made: CaptureDocument?
    let image = try large.renderedCGImage()
    CaptureDocument.make(image: image, logicalSize: large.exportLogicalSize, title: "Made", kind: .scrolling) { made = try? $0.get() }
    check(made == nil && waitUntil { made != nil }, "a large document is PNG-encoded off the main thread")
    check(made?.basePixelSize == NSSize(width: image.width, height: image.height) && made?.title == "Made" && made?.kind == .scrolling,
          "a document made in the background keeps its pixels, title and kind")
}

// MARK: Identical results either way

private struct DeliveryResult {
    var history: Data?, thumbnail: Data?, clipboard: Data?, saved: Data?, savedName: String?
    var entry: CaptureEntry?, toast: String?, returned: UUID?
}

private func deliverRich(_ document: CaptureDocument, threshold: Double, name: String, compressing: Bool = false) throws -> DeliveryResult {
    let store = TestEnv.store(name)
    let settings = pipelineSettings(copy: true, save: true, folder: name, compressing: compressing)
    NSPasteboard.general.clearContents()
    var done = false
    let returned = withThreshold(threshold) { CaptureActions.deliver(document, store: store, settings: settings) { _ in done = true } }
    check(waitUntil { done }, "delivery \(name) completes")
    let saved = (try? FileManager.default.contentsOfDirectory(at: settings.saveFolder, includingPropertiesForKeys: nil))?.first
    var result = DeliveryResult(history: try? Data(contentsOf: store.imageURL(document.id)), thumbnail: try? Data(contentsOf: store.thumbnailURL(document.id)),
                                clipboard: NSPasteboard.general.data(forType: .png), saved: saved.flatMap { try? Data(contentsOf: $0) },
                                savedName: saved?.lastPathComponent, entry: store.entry(document.id), returned: returned?.id)
    #if DEBUG
    result.toast = Toast.lastMessageForTesting
    #endif
    return result
}

private func runSameResultChecks() throws {
    let document = try richDocument(title: "Same result")
    let synchronous = try deliverRich(document, threshold: .infinity, name: "pipeline-sync")
    let background = try deliverRich(document, threshold: 0, name: "pipeline-background")
    let expected = try document.renderedPNG()
    check(synchronous.history == expected && background.history == expected, "both paths write the rendered PNG to history")
    check(background.clipboard == synchronous.clipboard && background.clipboard == expected, "both paths copy the same PNG")
    check(background.thumbnail != nil && background.thumbnail == synchronous.thumbnail, "both paths write the same thumbnail")
    check(background.saved != nil && background.saved == synchronous.saved && background.savedName == synchronous.savedName,
          "both paths write the same file to the save folder")
    let a = synchronous.entry, b = background.entry
    check(a != nil && a?.title == b?.title && a?.pixelWidth == b?.pixelWidth && a?.pixelHeight == b?.pixelHeight && a?.byteCount == b?.byteCount
          && a?.annotationCount == b?.annotationCount && a?.kind == b?.kind, "both paths write the same history metadata")
    check(synchronous.toast == background.toast && synchronous.returned != nil && background.returned != nil, "both paths confirm the same way")

    // With automatic compression on, the main-thread path compresses its saved file just after; both end up the same.
    let compressedSync = try deliverRich(document, threshold: .infinity, name: "pipeline-sync-compressed", compressing: true)
    let compressedBackground = try deliverRich(document, threshold: 0, name: "pipeline-background-compressed", compressing: true)
    func savedFile(_ name: String) -> Data? {
        let folder = (try? FileManager.default.contentsOfDirectory(at: TestEnv.temporary, includingPropertiesForKeys: nil))?
            .first { $0.lastPathComponent.hasPrefix(name + "-") }
        return folder.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil).first }.flatMap { try? Data(contentsOf: $0) }
    }
    check(compressedBackground.saved.map { $0.count < expected.count } == true
          && waitUntil(timeout: 10) { savedFile("pipeline-sync-compressed") == compressedBackground.saved }
          && compressedSync.savedName == compressedBackground.savedName,
          "with compression on, both paths end with the same smaller file in the save folder")
}

// MARK: Order of the steps and failures

private func runOrderAndErrorChecks() throws {
    let document = try richDocument(title: "Ordered")
    let expected = try document.renderedPNG()
    let store = TestEnv.store("pipeline-order")
    let settings = pipelineSettings(copy: true, save: true)
    NSPasteboard.general.clearContents()
    let clipboardAtStart = NSPasteboard.general.changeCount
    var events: [String] = []
    let observers = [
        NotificationCenter.default.addObserver(forName: .captureStoreChanged, object: store, queue: nil) { _ in
            events.append("history, clipboard changed: \(NSPasteboard.general.changeCount != clipboardAtStart)")
        },
        NotificationCenter.default.addObserver(forName: .captureCompleted, object: nil, queue: nil) { note in
            if note.object as? UUID == document.id { events.append("completed") }
        }
    ]
    var done = false
    withThreshold(0) { CaptureActions.deliver(document, store: store, settings: settings) { _ in events.append("done"); done = true } }
    check(events.isEmpty, "background delivery announces nothing before its work is done")
    check(waitUntil { done }, "ordered delivery completes")
    observers.forEach(NotificationCenter.default.removeObserver)
    check(events == ["history, clipboard changed: false", "completed", "done"] && NSPasteboard.general.changeCount != clipboardAtStart,
          "history is announced first, then the clipboard is filled, then the caller hears back")
    check((try? FileManager.default.contentsOfDirectory(atPath: settings.saveFolder.path))?.count == 1, "the save folder step runs in the background too")

    // History can't be written: the capture still reaches the clipboard and the failure is shown.
    let blocker = TestEnv.temporary.appendingPathComponent("pipeline-not-a-folder")
    try Data("x".utf8).write(to: blocker)
    let broken = CaptureStore(directory: blocker.appendingPathComponent("history"), indexesText: false)
    NoticeCenter.shared.dismissAll()
    NSPasteboard.general.clearContents()
    var rescued: CaptureDocument?, rescueDone = false
    withThreshold(0) { CaptureActions.deliver(document, store: broken, settings: pipelineSettings()) { rescued = $0; rescueDone = true } }
    let rescueFinished = waitUntil { rescueDone }
    check(rescueFinished && rescued != nil && NSPasteboard.general.data(forType: .png) == expected && NoticeCenter.shared.lastNoticeForTesting?.style == .error,
          "in the background, a capture that can't reach history is still copied and the failure shown")

    // An unwritable save folder doesn't cancel history and the clipboard.
    let failingSave = pipelineSettings(copy: true, save: true)
    failingSave.saveFolder = blocker.appendingPathComponent("exports", isDirectory: true)
    let partlyStore = TestEnv.store("pipeline-partly")
    NoticeCenter.shared.dismissAll()
    NSPasteboard.general.clearContents()
    var partly: CaptureDocument?, partlyDone = false
    withThreshold(0) { CaptureActions.deliver(document, store: partlyStore, settings: failingSave) { partly = $0; partlyDone = true } }
    let partlyFinished = waitUntil { partlyDone }
    let partlyEntries = try partlyStore.entries().count
    check(partlyFinished && partly != nil && partlyEntries == 1 && NSPasteboard.general.data(forType: .png) == expected
          && NoticeCenter.shared.lastNoticeForTesting?.style == .error, "in the background, a failing save folder is reported without cancelling history and copy")

    // History and the requested save both fail: the capture is kept on the clipboard.
    NoticeCenter.shared.dismissAll()
    NSPasteboard.general.clearContents()
    var fallback: CaptureDocument?, fallbackDone = false
    withThreshold(0) { CaptureActions.deliver(document, store: broken, settings: failingSave, then: .save) { fallback = $0; fallbackDone = true } }
    let fallbackFinished = waitUntil { fallbackDone }
    check(fallbackFinished && fallback != nil && NSPasteboard.general.data(forType: .png) == expected,
          "when history and saving both fail in the background, the capture falls back to the clipboard")
    #if DEBUG
    check(Toast.lastMessageForTesting == L("Copied"), "the clipboard fallback is confirmed")
    #endif
    NoticeCenter.shared.dismissAll()

    // Small captures stay synchronous: everything has happened when deliver returns.
    let smallStore = TestEnv.store("pipeline-small")
    var smallDone = false
    let small = CaptureActions.deliver(try TestEnv.document(title: "Small"), store: smallStore, settings: pipelineSettings()) { _ in smallDone = true }
    let smallEntries = try smallStore.entries().count
    check(small != nil && smallDone && smallEntries == 1, "a small capture is delivered before deliver returns")
}

// MARK: Saves of the same capture

private func runConcurrencyChecks() throws {
    let store = TestEnv.store("pipeline-races")
    let first = try TestEnv.document(title: "First")
    var second = first
    second.title = "Second"
    second.annotations = []
    let secondPNG = try second.renderedPNG()

    // Two background saves of one capture finish in the order they were asked for.
    var order: [String] = []
    withThreshold(0) {
        store.save(first) { error in order.append(error == nil ? "first" : "first failed") }
        store.save(second) { error in order.append(error == nil ? "second" : "second failed") }
    }
    let inOrder = waitUntil { order.count == 2 }
    let reloaded = try store.load(first.id)
    check(inOrder && order == ["first", "second"] && store.entry(first.id)?.title == "Second" && reloaded.annotations.isEmpty,
          "background saves of one capture land in order; the newer one wins")

    // A synchronous save made while an older background save is still running is not overwritten by it.
    var slowDone = false
    withThreshold(0) { store.save(first) { _ in slowDone = true } }
    try store.save(second)
    let slowFinished = waitUntil { slowDone }
    let kept = try store.load(first.id)
    check(slowFinished && store.entry(first.id)?.title == "Second" && kept.title == "Second" && (try? Data(contentsOf: store.imageURL(first.id))) == secondPNG,
          "an older background save never replaces a newer save of the same capture")

    // Deleting a capture while a save of it is still running keeps it deleted.
    var deletedDone = false
    withThreshold(0) { store.save(first) { _ in deletedDone = true } }
    try store.delete(first.id)
    let deleteFinished = waitUntil { deletedDone }
    check(deleteFinished && store.entry(first.id) == nil && !FileManager.default.fileExists(atPath: store.folder(first.id).path),
          "a capture deleted while it was being saved stays deleted")

    // Two deliveries of one capture: the clipboard, history and completions follow the order they were made in.
    let settings = pipelineSettings()
    var completions: [String] = []
    withThreshold(0) {
        CaptureActions.deliver(first, store: store, settings: settings) { _ in completions.append("first") }
        CaptureActions.deliver(second, store: store, settings: settings) { _ in completions.append("second") }
    }
    let bothDelivered = waitUntil { completions.count == 2 }
    check(bothDelivered && completions == ["first", "second"] && store.entry(first.id)?.title == "Second"
          && NSPasteboard.general.data(forType: .png) == secondPNG, "two deliveries of one capture don't race")

    // A small capture delivered while a large one is still saving waits its turn, so the clipboard ends with the newer capture.
    let queueStore = TestEnv.store("pipeline-queue")
    var largeDone = false, smallDone = false
    withThreshold(0) { CaptureActions.deliver(try! richDocument(title: "Older large"), store: queueStore, settings: settings) { _ in largeDone = true } }
    let newer = try TestEnv.document(title: "Newer small")
    let newerPNG = try newer.renderedPNG()
    let returned = CaptureActions.deliver(newer, store: queueStore, settings: settings) { _ in smallDone = true }
    check(returned?.id == newer.id && !smallDone, "a small capture queues behind a large one that is still saving")
    var idle = false
    CaptureWork.whenIdle { idle = largeDone && smallDone }
    let queueFinished = waitUntil { largeDone && smallDone }
    check(queueFinished && NSPasteboard.general.data(forType: .png) == newerPNG, "the newer small capture isn't overtaken on the clipboard by the older large one")
    check(idle, "waiting for idle (before quitting) ends only after queued captures are written")

    // Two saves into the folder at once never pick the same name.
    let folder = TestEnv.temporary.appendingPathComponent("pipeline-unique", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let lock = NSLock()
    var written: [URL] = []
    DispatchQueue.concurrentPerform(iterations: 8) { index in
        let url = try? FileNaming.writeUnique(Data(repeating: UInt8(index), count: 200_000), in: folder, base: "Shot", extension: "png")
        lock.withLock { if let url { written.append(url) } }
    }
    let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    check(written.count == 8 && Set(written.map(\.lastPathComponent)).count == 8 && files.count == 8 && !files.contains { $0.hasPrefix(".") }
          && written.allSatisfy { (try? Data(contentsOf: $0))?.count == 200_000 }, "simultaneous saves into a folder never overwrite each other")
}

// MARK: Deletes, recognition and the clipboard meeting a save that is still running

/// Large printed words on white, for checks that wait for text recognition.
private func textDocument(_ text: String, title: String) throws -> CaptureDocument {
    let context = CGContext(data: nil, width: 1400, height: 320, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: 2, y: 2)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: 700, height: 160).fill()
    (text as NSString).draw(at: NSPoint(x: 24, y: 60), withAttributes: [.font: NSFont.systemFont(ofSize: 38, weight: .bold), .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    return try CaptureDocument(image: context.makeImage()!, logicalSize: NSSize(width: 700, height: 160), annotations: [], title: title)
}

private func runRaceChecks() throws {
    // Deleting a new capture whose first save is still running: the save must not bring it back afterwards.
    let store = TestEnv.store("pipeline-delete-first")
    let fresh = try TestEnv.document(title: "Deleted before saved")
    var freshDone = false
    withThreshold(0) { store.save(fresh) { _ in freshDone = true } }
    try? store.delete(fresh.id)
    let freshFinished = waitUntil { freshDone }
    check(freshFinished && store.entry(fresh.id) == nil && !FileManager.default.fileExists(atPath: store.folder(fresh.id).path),
          "a new capture deleted before its first save finished stays deleted")

    // An unchanged save keeps recognized text only once it was read; otherwise it asks for recognition again.
    let plain = try TestEnv.document(title: "Unread")
    try store.save(plain)
    let unread = try store.write(plain, ticket: store.reserveTicket())
    try store.updateRecognizedText("invoice 9", qrCount: 0, for: plain.id)
    let read = try store.write(plain, ticket: store.reserveTicket())
    check(unread.needsRecognition && !read.needsRecognition && store.entry(plain.id)?.recognizedText == "invoice 9",
          "saving unchanged pixels reads their text again only while it hasn't been read")

    // Text read from an image that was replaced meanwhile is dropped under the store's lock, without a change notice.
    var announced = false
    let token = NotificationCenter.default.addObserver(forName: .captureStoreChanged, object: store, queue: nil) { _ in announced = true }
    let stale = try store.updateRecognizedText("stale", qrCount: 3, for: plain.id, when: { false })
    NotificationCenter.default.removeObserver(token)
    check(!stale && !announced && store.entry(plain.id)?.recognizedText == "invoice 9" && store.entry(plain.id)?.qrCount == 0,
          "recognized text for a replaced image doesn't overwrite the newer metadata")

    // A save that changes only the title, made while the first reading still runs, doesn't lose the capture's text.
    let indexed = TestEnv.store("pipeline-resave-ocr", indexesText: true)
    var words = try textDocument("PIPELINE RESAVE 4821", title: "Before rename")
    try indexed.save(words)
    words.title = "After rename"
    try indexed.save(words)
    let found = waitUntil(timeout: 30) { (try? indexed.entries(matching: "RESAVE").count) == 1 }
    check(found && indexed.entry(words.id)?.title == "After rename" && indexed.entry(words.id)?.qrCount == 0,
          "a capture renamed while its text was being read is still found by its text")

    // Something copied while a large capture saves is newer: the capture doesn't replace it on the clipboard.
    let clipStore = TestEnv.store("pipeline-clipboard")
    let settings = pipelineSettings()
    let first = try TestEnv.document(title: "Saved while copying")
    NSPasteboard.general.clearContents()
    #if DEBUG
    Toast.lastMessageForTesting = nil
    #endif
    var firstDone = false, firstResult: CaptureDocument?
    withThreshold(0) { CaptureActions.deliver(first, store: clipStore, settings: settings) { firstResult = $0; firstDone = true } }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString("copied meanwhile", forType: .string)
    let firstFinished = waitUntil { firstDone }
    check(firstFinished && firstResult != nil && clipStore.entry(first.id) != nil && NSPasteboard.general.string(forType: .string) == "copied meanwhile"
          && NSPasteboard.general.data(forType: .png) == nil, "a capture that finishes saving after something else was copied keeps that newer copy")
    #if DEBUG
    check(Toast.lastMessageForTesting != L("Copied"), "a capture that wasn't copied doesn't confirm a copy")
    #endif
    // A capture asked for after that copy is copied as usual, also when it waits behind another one.
    let older = try TestEnv.document(title: "Older")
    let newer = try TestEnv.document(title: "Newer", annotations: [])
    let newerPNG = try newer.renderedPNG()
    var queued = 0
    withThreshold(0) {
        CaptureActions.deliver(older, store: clipStore, settings: settings) { _ in queued += 1 }
        CaptureActions.deliver(newer, store: clipStore, settings: settings) { _ in queued += 1 }
    }
    check(waitUntil { queued == 2 } && NSPasteboard.general.data(forType: .png) == newerPNG,
          "captures queued one after another still each reach the clipboard in order")
    // A capture asked for before its document was made (the overlay's Done) keeps the request it was asked with.
    let askedEarly = ClipboardRequest()
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString("copied before the document", forType: .string)
    var earlyDone = false
    CaptureActions.deliver(try TestEnv.document(title: "Asked early"), store: clipStore, settings: settings, clipboard: askedEarly) { _ in earlyDone = true }
    check(waitUntil { earlyDone } && NSPasteboard.general.string(forType: .string) == "copied before the document" && NSPasteboard.general.data(forType: .png) == nil,
          "a capture asked for before something else was copied doesn't replace it once delivered")
}

// MARK: Renames and editor saves written in the background

private func runRenameAndEditorSaveChecks() throws {
    // A save asked for before a rename keeps its image and annotations but takes the rename's title.
    let store = TestEnv.store("pipeline-rename-tickets")
    let original = try TestEnv.document(title: "Original")
    try store.save(original)
    var edited = original
    edited.title = "Edited before the rename"
    edited.annotations = []
    var editedDone = false
    withThreshold(0) { store.save(edited) { _ in editedDone = true } }
    try store.rename(original.id, to: "Renamed in history")
    let editedFinished = waitUntil { editedDone }
    let merged = try store.load(original.id)
    check(editedFinished && store.entry(original.id)?.title == "Renamed in history" && merged.title == "Renamed in history" && merged.annotations.isEmpty,
          "an older save still being written doesn't undo a rename, and the rename doesn't drop its changes")
    var later = merged
    later.title = "Saved after the rename"
    try store.save(later)
    check(store.entry(original.id)?.title == "Saved after the rename" && (try? store.load(original.id).title) == "Saved after the rename",
          "a save asked for after a rename keeps its own title")

    // The editor's save of a large capture: unsaved until written, and changes made meanwhile stay unsaved.
    let base = try TestEnv.document(title: "Editor")
    try store.save(base)
    let editor = ProjectEditorController(document: base)
    editor.canvas.updateTitle("Edited")
    var saved: Bool?
    withThreshold(0) { editor.save(to: store) { saved = $0 } }
    check(saved == nil && editor.isDirty, "a large capture's editor save is written in the background and counts as unsaved until then")
    editor.canvas.updateTitle("Edited again")
    let firstWritten = waitUntil { saved != nil }
    check(firstWritten && saved == true && editor.isDirty && store.entry(base.id)?.title == "Edited",
          "changes made while a save was being written stay unsaved")
    saved = nil
    withThreshold(0) { editor.save(to: store) { saved = $0 } }
    check(waitUntil { saved != nil } && saved == true && !editor.isDirty && store.entry(base.id)?.title == "Edited again",
          "the editor's changes count as saved once they are written")

    // Closing while those very changes are being written waits for them, then closes without asking.
    editor.showWindow(nil)
    editor.canvas.updateTitle("Closing")
    saved = nil
    withThreshold(0) { editor.save(to: store) { saved = $0 } }
    let closedAtOnce = editor.windowShouldClose(editor.window!)
    check(!closedAtOnce && editor.window?.isVisible == true && editor.window?.attachedSheet == nil,
          "closing an editor whose changes are being written waits for them instead of asking")
    check(waitUntil { saved != nil } && editor.window?.isVisible == false && !editor.isDirty && store.entry(base.id)?.title == "Closing",
          "the editor closes once its changes are written")

    // A rename in history made while the editor saves wins, and the editor shows it.
    let racing = ProjectEditorController(document: try store.load(base.id))
    racing.canvas.updateTitle("Editor title")
    saved = nil
    withThreshold(0) { racing.save(to: store) { saved = $0 } }
    try store.rename(base.id, to: "Library title")
    check(waitUntil { saved != nil } && store.entry(base.id)?.title == "Library title" && racing.canvas.document.title == "Library title"
          && !racing.isDirty, "a rename in history made while an editor saves isn't reverted, and the editor adopts it")
    racing.window?.close()
}

// MARK: Reading text that was never read, and the size of the largest captures

private func runResumeChecks() throws {
    // Captures saved without their text read, as when NeatShot quit while reading.
    let directory = TestEnv.temporary.appendingPathComponent("pipeline-resume", isDirectory: true)
    let quiet = CaptureStore(directory: directory, indexesText: false)
    let unread = try textDocument("RESUMED READING 5307", title: "Unread")
    try quiet.save(unread)
    let read = try textDocument("ALREADY READ 1", title: "Read")
    try quiet.save(read)
    try quiet.updateRecognizedText("kept text", qrCount: 0, for: read.id)
    let changed = try textDocument("CHANGED MEANWHILE 2", title: "Changed")
    try quiet.save(changed)
    check(Set(quiet.unrecognizedIDs()) == [unread.id, changed.id] && quiet.unrecognizedIDs().first == changed.id,
          "captures whose text was never read are found, newest first")

    let indexing = CaptureStore(directory: directory, indexesText: true)
    var resumed = false
    CaptureRecognition.resumePendingIndexing(store: indexing, pause: 0) { resumed = true }
    // Read some other way while the resumed reading is under way: that text is kept.
    try indexing.updateRecognizedText("read meanwhile", qrCount: 0, for: changed.id)
    let finished = waitUntil(timeout: 60) { resumed }
    check(finished && (try? indexing.entries(matching: "RESUMED").count) == 1 && indexing.entry(unread.id)?.qrCount == 0,
          "text that was never read is read after launch")
    check(indexing.entry(read.id)?.recognizedText == "kept text" && indexing.entry(changed.id)?.recognizedText == "read meanwhile",
          "captures already read, or read meanwhile, aren't read again")
    var skipped = false
    CaptureRecognition.resumePendingIndexing(store: quiet, pause: 0) { skipped = true }
    check(skipped, "a store that doesn't read text has nothing to resume")
}

private func runSizeLimitChecks() throws {
    // The largest scrolling capture in the worst case for PNG (noise): 4 bytes a pixel, a filter byte a row,
    // deflate's stored blocks (5 bytes per 65,535) and chunk framing.
    let pixels = ScrollStitcher.pixelLimit, rows = 60_000.0
    let worstPNG = pixels * 4 + rows + (pixels * 4 + rows) / 65_535 * 5 + 1_000_000
    let png = Double(CaptureDocument.maxPNGBytes), project = Double(CaptureDocument.maxProjectBytes)
    check(CaptureDocument.maxPixels >= pixels && png >= worstPNG && png <= pixels * 4.1,
          "projects hold the PNG of the largest scrolling capture, even all noise, and no more")
    check(project >= (png * 4 / 3).rounded(.up) + 100_000_000 && project < 1_000_000_000,
          "project files hold that PNG in base64 plus the most annotations a project may have, and stay bounded")

    // 44 megapixels of noise: beyond the earlier 128 MB image and 180 MB project limits.
    try autoreleasepool {
        let width = 4_000, height = 11_000
        var noise = Data(count: width * height * 4)
        noise.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                            provider: CGDataProvider(data: noise as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let document = try CaptureDocument(image: image, logicalSize: NSSize(width: width / 2, height: height / 2), annotations: [],
                                           title: "Photos", kind: .scrolling)
        let file = TestEnv.temporary.appendingPathComponent("pipeline-photos.enshot")
        defer { try? FileManager.default.removeItem(at: file) }
        try document.write(to: file)
        let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let reopened = try CaptureDocument.read(from: file)
        check(document.basePNG.count > 128 * 1024 * 1024 && bytes > 180 * 1024 * 1024 && reopened.basePNG == document.basePNG,
              "a photo-heavy scrolling capture beyond the old size limits is saved and opens again")
    }
}

// MARK: History upkeep without re-rendering

private func runStoreMaintenanceChecks() throws {
    let store = TestEnv.store("pipeline-rename")
    let document = try richDocument(title: "Before")
    try store.save(document)
    try store.updateRecognizedText("invoice 7", qrCount: 1, for: document.id)
    let imageURL = store.imageURL(document.id)
    let stamp = try imageURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    let bytes = try Data(contentsOf: imageURL)
    var changed = false
    let token = NotificationCenter.default.addObserver(forName: .captureStoreChanged, object: store, queue: nil) { _ in changed = true }
    try store.rename(document.id, to: "  After  ")
    NotificationCenter.default.removeObserver(token)
    let renamed = try store.load(document.id)
    check(store.entry(document.id)?.title == "After" && renamed.title == "After" && changed, "renaming changes the title in the project and in history")
    let stampAfter = try imageURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    check(stampAfter == stamp && (try? Data(contentsOf: imageURL)) == bytes && store.entry(document.id)?.recognizedText == "invoice 7",
          "renaming doesn't render or encode the image again and keeps its text")

    // Copying from history uses the history PNG.
    NSPasteboard.general.clearContents()
    var copyError: Error?, copied = false
    CaptureActions.copy(document.id, store: store) { copyError = $0; copied = true }
    check(waitUntil { copied } && copyError == nil && NSPasteboard.general.data(forType: .png) == bytes, "copying a history capture puts its PNG on the clipboard")
    var missingError: Error?, missingDone = false
    CaptureActions.copy(UUID(), store: store) { missingError = $0; missingDone = true }
    check(waitUntil { missingDone } && missingError != nil, "copying a capture that is gone reports an error")

    // Saving to the folder in the background keeps both files.
    let settings = pipelineSettings()
    let png = try ImageEncoder.data(from: document.renderedCGImage(), format: .png)
    var urls: [URL] = []
    withThreshold(0) {
        CaptureActions.saveToFolder(document, settings: settings) { if let url = try? $0.get() { urls.append(url) } }
        CaptureActions.saveToFolder(document, settings: settings) { if let url = try? $0.get() { urls.append(url) } }
    }
    let savedBoth = waitUntil { urls.count == 2 }
    check(savedBoth && urls[0] != urls[1] && urls[1].deletingPathExtension().lastPathComponent.hasSuffix(" 2")
          && urls.allSatisfy { (try? Data(contentsOf: $0)) == png }, "background saves to the folder add a number instead of overwriting")
}

// MARK: Files from outside the app

/// A small deterministic generator, so a failing mutation can be reproduced.
private struct FuzzRandom {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
    }
    mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(max(bound, 1))) }
}

private func crc32(_ bytes: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in bytes {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = crc & 1 != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
    }
    return ~crc
}

/// A PNG whose header claims another size than its pixels (a decompression bomb, or a lie).
private func pngClaiming(width: UInt32, height: UInt32, from png: Data) -> Data {
    var data = Data(png)
    func put(_ value: UInt32, at offset: Int) { withUnsafeBytes(of: value.bigEndian) { data.replaceSubrange(offset..<offset + 4, with: $0) } }
    put(width, at: 16); put(height, at: 20)
    put(crc32(data.subdata(in: 12..<29)), at: 29)
    return data
}

/// Reads untrusted files with `read`: it must never crash, and must answer within two seconds.
private final class FuzzReader<T> {
    let file: URL
    let read: (URL) throws -> T
    private(set) var slowest: TimeInterval = 0
    private(set) var opened = 0, refused = 0
    init(file: URL, read: @escaping (URL) throws -> T) { self.file = file; self.read = read }

    @discardableResult
    func attempt(_ data: Data) -> T? {
        try? data.write(to: file)
        return attemptFile(file)
    }

    func attemptFile(_ url: URL) -> T? {
        let start = Date()
        let result = autoreleasepool { try? read(url) }
        slowest = max(slowest, Date().timeIntervalSince(start))
        if result == nil { refused += 1 } else { opened += 1 }
        return result
    }

    /// Truncated copies and copies with a few bytes changed.
    func mutate(_ original: Data, seed: UInt64, flips: Int) -> [T] {
        var random = FuzzRandom(state: seed)
        var results: [T] = []
        let cuts = (0..<40).map { original.count * $0 / 40 } + [1, original.count - 1]
        for cut in cuts { if let value = attempt(original.prefix(cut)) { results.append(value) } }
        for _ in 0..<flips {
            var copy = original
            for _ in 0...random.below(8) { copy[random.below(copy.count)] = UInt8(truncatingIfNeeded: random.next()) }
            if let value = attempt(copy) { results.append(value) }
        }
        return results
    }
}

private func jsonObject(_ data: Data) throws -> [String: Any] { try JSONSerialization.jsonObject(with: data) as! [String: Any] }
private func jsonData(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

/// Project files opened from Finder, dropped or imported: damaged, truncated, crafted or not files at all.
private func runUntrustedProjectChecks() throws {
    let folder = TestEnv.temporary.appendingPathComponent("untrusted-projects", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let reader = FuzzReader(file: folder.appendingPathComponent("input.enshot"), read: CaptureDocument.read(from:))
    var base = try richDocument(title: "Fuzz")
    base.basePNG = pngData(testImage(width: 120, height: 80))
    base.logicalSize = NSSize(width: 60, height: 40)
    let original = try JSONEncoder().encode(base)
    check(reader.attempt(original) != nil, "the unmodified fuzzing project opens")

    // Every project that opens is safe to render.
    for document in reader.mutate(original, seed: 0x5EED, flips: 160) {
        _ = try? document.renderedCGImage()
        check((try? document.validate()) != nil, "a damaged project that opens is still valid")
    }
    check(reader.slowest < 2, "truncated and damaged projects are refused quickly (slowest \(String(format: "%.2f", reader.slowest)) s)")

    // Crafted values, one at a time.
    let json = try jsonObject(original)
    var refusedAll = true
    func refuses(_ change: (inout [String: Any]) -> Void) throws -> Bool {
        var copy = json
        change(&copy)
        return reader.attempt(try jsonData(copy)) == nil
    }
    for key in ["version", "id", "createdAt", "title", "basePNG", "logicalSize", "annotations"] {
        refusedAll = try refusedAll && refuses { $0.removeValue(forKey: key) }
    }
    check(refusedAll, "projects missing a required value are refused")
    // Every value replaced by one of another type: refused, or read as a valid project.
    for key in json.keys.sorted() {
        for value: Any in ["x", -1, 0, 1e308, [Any](), [String: Any](), NSNull(), true, [[1, 2], [3, 4]]] {
            var copy = json
            copy[key] = value
            if let document = reader.attempt(try jsonData(copy)) {
                check((try? document.validate()) != nil, "a project whose \(key) is \(String(describing: value).prefix(12)) opens only when valid")
            }
        }
    }
    let crafted: [(String, (inout [String: Any]) -> Void)] = [
        ("a newer version", { $0["version"] = 2 }),
        ("a negative size", { $0["logicalSize"] = [-60, 40] }),
        ("a zero size", { $0["logicalSize"] = [0, 0] }),
        ("a huge size", { $0["logicalSize"] = [1e308, 1e308] }),
        ("a size larger than its pixels", { $0["logicalSize"] = [240, 160] }),
        ("a tiny size over many pixels", { $0["logicalSize"] = [2, 2] }),
        ("a crop outside the image", { $0["crop"] = [[1_000, 1_000], [10, 10]] }),
        ("a huge crop", { $0["crop"] = [[-1e308, -1e308], [1e308, 1e308]] }),
        ("a far-off date", { $0["createdAt"] = 1e300 }),
        ("a negative frame count", { $0["frameCount"] = -1 }),
        ("a beautify padding out of range", { $0["beautify"] = ["padding": 1e308] }),
        ("a beautify alignment out of range", { $0["beautify"] = ["alignment": 99] }),
        ("a 20 MB title", { $0["title"] = String(repeating: "T", count: 20_000_000) }),
        ("a 2 MB app name", { $0["sourceApp"] = String(repeating: "A", count: 2_000_000) }),
        ("20,000 annotations", { json in
            let one = (json["annotations"] as! [[String: Any]])[0]
            json["annotations"] = Array(repeating: one, count: 20_000)
        }),
        ("an annotation with 200,000 points", { json in
            var one = (json["annotations"] as! [[String: Any]])[3]
            one["points"] = Array(repeating: [1, 1], count: 200_000)
            json["annotations"] = [one]
        }),
        ("an annotation far outside the image", { json in
            var one = (json["annotations"] as! [[String: Any]])[0]
            one["endPoint"] = [1e300, 1e300]
            json["annotations"] = [one]
        }),
        ("a huge step number", { json in
            var one = (json["annotations"] as! [[String: Any]])[10]
            one["stepNumber"] = 1e18
            json["annotations"] = [one]
        }),
        ("an unknown annotation tool", { json in
            var one = (json["annotations"] as! [[String: Any]])[0]
            one["tool"] = "laser"
            json["annotations"] = [one]
        })
    ]
    for (name, change) in crafted {
        let start = Date()
        let refused = try refuses(change)
        check(refused && Date().timeIntervalSince(start) < 2, "a project with \(name) is refused quickly")
    }

    // Only PNG reaches an image decoder, and only of a supported size.
    let small = pngData(testImage(width: 120, height: 80))
    let tiff = NSBitmapImageRep(cgImage: testImage(width: 120, height: 80)).representation(using: .tiff, properties: [:])!
    let jpeg = try ImageEncoder.data(from: testImage(width: 120, height: 80), format: .jpeg)
    let images: [(String, Data)] = [("a TIFF image", tiff), ("a JPEG image", jpeg), ("a PDF", Data("%PDF-1.4\n%%EOF".utf8)),
                                    ("a 1×1 PNG", pngData(testImage(width: 1, height: 1))),
                                    ("a PNG claiming 100,000 × 100,000 pixels", pngClaiming(width: 100_000, height: 100_000, from: small)),
                                    ("a PNG claiming 50,000 × 50,000 pixels", pngClaiming(width: 50_000, height: 50_000, from: small)),
                                    ("random bytes", Data((0..<4_096).map { UInt8(truncatingIfNeeded: $0 &* 7919) }))]
    for (name, image) in images {
        check(try refuses { $0["basePNG"] = image.base64EncodedString() }, "a project holding \(name) is refused")
    }

    // Values that are odd but harmless open, with safe defaults.
    var future = json
    future["kind"] = "hologram"
    future["beautify"] = ["ratio": "cinema", "padding": 12]
    let lenient = reader.attempt(try jsonData(future))
    check(lenient != nil && lenient?.kind == nil && lenient?.beautify?.ratio == .auto && lenient.map { (try? $0.renderedCGImage()) != nil } == true,
          "a capture kind or ratio from a newer version opens with defaults")
    var flipped = json
    flipped["crop"] = [[10, 10], [-8, -6]]
    let negativeCrop = reader.attempt(try jsonData(flipped))
    check(negativeCrop.map { $0.contentRect.width >= 2 && $0.contentRect.minX >= 0 && (try? $0.renderedCGImage()) != nil } == true,
          "a crop with a negative size is read as the same rectangle and renders")

    // Nesting and sheer size in parts the app doesn't even read.
    let text = String(decoding: original, as: UTF8.self)
    let nesting = String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000)
    let deep = Data(("{\"zz\":" + nesting + "," + text.dropFirst()).utf8)
    let wide = Data(("{\"zz\":[" + Array(repeating: "0", count: 1_000_000).joined(separator: ",") + "]," + text.dropFirst()).utf8)
    let start = Date()
    check(reader.attempt(Data(nesting.utf8)) == nil && reader.attempt(deep) == nil && Date().timeIntervalSince(start) < 2,
          "100,000 levels of nesting are refused without running out of stack")
    let wideStart = Date()
    _ = reader.attempt(wide)
    check(Date().timeIntervalSince(wideStart) < 2, "a million unknown values are skipped quickly")

    // Not a file one can read to the end.
    let fifo = folder.appendingPathComponent("pipe.enshot")
    check(mkfifo(fifo.path, 0o600) == 0, "a FIFO can be made for the check")
    let link = folder.appendingPathComponent("link.enshot")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fifo)
    let directory = folder.appendingPathComponent("folder.enshot", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let others = [fifo, link, directory, folder.appendingPathComponent("missing.enshot")]
    check(others.allSatisfy { reader.attemptFile($0) == nil }, "a FIFO, a link to one, a folder or a missing file isn't read as a project")
    check(reader.slowest < 2, "no untrusted project took longer than two seconds (slowest \(String(format: "%.2f", reader.slowest)) s)")

    // A plain image opened with NeatShot isn't taken for a project.
    let picture = folder.appendingPathComponent("picture.png")
    try small.write(to: picture)
    NoticeCenter.shared.dismissAll()
    check(CaptureActions.importProject(picture, store: TestEnv.store("untrusted-import")) == nil
          && NoticeCenter.shared.lastNoticeForTesting?.style == .error, "opening a plain image as a project reports an error")
    NoticeCenter.shared.dismissAll()
}

/// Step-by-step guides from elsewhere, and what their exports do with the text in them.
private func runUntrustedGuideChecks() throws {
    let folder = TestEnv.temporary.appendingPathComponent("untrusted-guides", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let reader = FuzzReader(file: folder.appendingPathComponent("input.enshotguide", isDirectory: false), read: TutorialDocument.read)
    var guide = TutorialDocument()
    guide.title = "\"><script>alert('title')</script>"
    let png = pngData(testImage(width: 64, height: 48))
    guide.steps = [
        TutorialStep(sequence: 0, title: "Click \" onload=\"alert(1)", note: "</p><img src=x onerror=alert(2)>\n[link](javascript:alert(3))",
                     imagePNG: png, logicalSize: NSSize(width: 32, height: 24), clickPoint: NSPoint(x: 10, y: 10), isRightClick: false,
                     appName: "<script>alert(4)</script>", windowTitle: "Window & <b>"),
        TutorialStep(sequence: 1, title: "# Heading\n- list", imagePNG: png, logicalSize: NSSize(width: 32, height: 24),
                     clickPoint: NSPoint(x: 5, y: 5), isRightClick: true)
    ]
    let original = try JSONEncoder().encode(guide)
    check(reader.attempt(original) != nil, "the unmodified fuzzing guide opens")
    _ = reader.mutate(original, seed: 0x6111DE, flips: 120)
    var json = try jsonObject(original)
    let step = (json["steps"] as! [[String: Any]])[0]
    json["steps"] = Array(repeating: step, count: 300)
    check(reader.attempt(try jsonData(json)) == nil, "a guide with more steps than a recording makes is refused")
    let nesting = String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000)
    check(reader.attempt(Data(nesting.utf8)) == nil, "a deeply nested guide file is refused without running out of stack")
    check(reader.slowest < 2, "truncated, damaged and crafted guides are refused quickly (slowest \(String(format: "%.2f", reader.slowest)) s)")

    // Exports escape the text: a title, note or app name can't add markup, scripts or links.
    let options = TutorialExportOptions()
    let html = try guide.html(options: options)
    check(!html.contains("<script>") && !html.contains("<img src=x") && !html.contains("\" onload=\"") && html.contains("&lt;script&gt;"),
          "HTML export escapes titles and notes")
    let export = folder.appendingPathComponent("Markdown", isDirectory: true)
    try guide.exportMarkdown(to: export, options: options)
    let readme = try String(contentsOf: export.appendingPathComponent("README.md"), encoding: .utf8)
    check(readme.range(of: #"(^|[^\\])<"#, options: .regularExpression) == nil && !readme.contains("[link](") && !readme.contains("\n# Heading"),
          "Markdown export escapes markup, links and headings in titles and notes")
}

/// Images pasted or copied from Finder for "Pin Clipboard": checked before they are decoded.
private func runPastedImageChecks() throws {
    let board = NSPasteboard(name: NSPasteboard.Name("ENShotTests-" + UUID().uuidString))
    defer { board.releaseGlobally() }
    func pasted(_ data: Data, as type: NSPasteboard.PasteboardType) -> (image: NSImage?, seconds: TimeInterval) {
        board.clearContents()
        board.setData(data, forType: type)
        let start = Date()
        let image = PastedImage.image(from: board)
        return (image, Date().timeIntervalSince(start))
    }
    func encoded(_ images: [CGImage], type: UTType, dpi: Double? = nil) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, images.count, nil)!
        let properties = dpi.map { [kCGImagePropertyDPIWidth: $0, kCGImagePropertyDPIHeight: $0] as CFDictionary }
        for image in images { CGImageDestinationAddImage(destination, image, properties) }
        CGImageDestinationFinalize(destination)
        return data as Data
    }
    func pdf(_ size: CGSize, pages: Int = 1) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    let plain = pasted(pngData(testImage(width: 120, height: 80)), as: .png)
    func pixelsWide(_ image: NSImage?) -> Int? { image?.representations.first?.pixelsWide }
    check(plain.image?.size == NSSize(width: 120, height: 80) && pixelsWide(plain.image) == 120, "a pasted PNG pins at its size")
    let retina = pasted(encoded([testImage(width: 120, height: 80)], type: .png, dpi: 144), as: .png)
    check(retina.image?.size == NSSize(width: 60, height: 40) && pixelsWide(retina.image) == 120, "a pasted Retina screenshot pins at its point size with all its pixels")
    let small = pngData(testImage(width: 120, height: 80))
    for (width, height) in [(100_000, 100_000), (20_000, 20_000), (60_001, 2)] as [(UInt32, UInt32)] {
        let bomb = pasted(pngClaiming(width: width, height: height, from: small), as: .png)
        check(bomb.image == nil && bomb.seconds < 2, "a pasted PNG claiming \(width)×\(height) pixels is refused before decoding")
    }
    let pages = pasted(encoded([testImage(width: 40, height: 30), testImage(width: 400, height: 300), testImage(width: 80, height: 60)], type: .tiff), as: .tiff)
    check(pixelsWide(pages.image) == 40 && pages.seconds < 2, "a multi-page TIFF pins its first page")
    let page = pasted(pdf(CGSize(width: 595, height: 842), pages: 3), as: .pdf)
    check(page.image?.size == NSSize(width: 595, height: 842) && pixelsWide(page.image) == 1_190, "a pasted PDF pins its first page at Retina sharpness")
    let poster = pasted(pdf(CGSize(width: 14_400, height: 14_400)), as: .pdf)
    let posterPixels = poster.image?.representations.first.map { Double($0.pixelsWide) * Double($0.pixelsHigh) } ?? .infinity
    check(posterPixels <= PastedImage.maxPDFPixels * 1.01 && poster.seconds < 2, "a huge PDF page is drawn with a bounded number of pixels")
    for (name, data, type) in [("random bytes", Data((0..<2_048).map { UInt8(truncatingIfNeeded: $0 &* 31) }), NSPasteboard.PasteboardType.png),
                               ("an empty TIFF", Data(), .tiff), ("a broken PDF", Data("%PDF-1.7 nonsense".utf8), .pdf)] {
        let result = pasted(data, as: type)
        check(result.image == nil && result.seconds < 2, "\(name) on the clipboard isn't pinned")
    }
    // ImageIO may show what a cut-off PNG holds; it must not crash or stall.
    check(pasted(small.prefix(small.count / 2), as: .png).seconds < 2 && pasted(small.prefix(60), as: .png).seconds < 2,
          "a truncated PNG on the clipboard is handled quickly")
    board.clearContents()
    board.setString("rm -rf ~; open -a Calculator", forType: .string)
    check(PastedImage.image(from: board) == nil, "text on the clipboard is never taken for an image, let alone run")

    // A file copied in Finder: only regular image files are read.
    let folder = TestEnv.temporary.appendingPathComponent("pasted-files", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("copied.png")
    try small.write(to: file)
    let fifo = folder.appendingPathComponent("pipe.png")
    check(mkfifo(fifo.path, 0o600) == 0, "a FIFO can be made for the clipboard check")
    board.clearContents()
    board.writeObjects([file as NSURL])
    check(PastedImage.image(from: board)?.size == NSSize(width: 120, height: 80), "an image file copied in Finder pins")
    board.clearContents()
    board.writeObjects([fifo as NSURL])
    let start = Date()
    check(PastedImage.image(from: board) == nil && Date().timeIntervalSince(start) < 2, "a FIFO copied in Finder is never opened")
}
