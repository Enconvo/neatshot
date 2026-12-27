import Cocoa
import AVFoundation

/// Checks for recordings in history, the quick overlay and drag delivery.
func runRecordingLibraryChecks() throws {
    let previousLibrary = RecordingServices.library
    defer { RecordingServices.library = previousLibrary }
    try runRecordingStoreChecks()
    try runRecordingDeliveryChecks()
    try runRecordingEditedSaveChecks()
    try runRecordingClipboardOrderChecks()
    try runRecordingShareChecks()
    try runRecordingCameraDeliveryChecks()
    try runRecordingSharePreparingChecks()
    try runRecordingSharePillLookChecks()
    try runRecordingCameraPixelChecks()
    try runRecordingLibraryBatchDeliveryChecks()
    try runRecordingHistoryChecks()
    try runRecordingOverlayChecks()
}

private func runRecordingLibraryBatchDeliveryChecks() throws {
    let store = TestEnv.store("recordings-batch-edits")
    let entry = try addRecording(store, title: "Edited batch")
    let screenshot = try TestEnv.document(title: "Batch screenshot")
    try store.save(screenshot)
    let edit = VideoEdit(start: 0.5, end: 1.5, mutesMicrophone: true, mutesSystemAudio: true)
    try store.setVideoEdit(edit, for: entry.id)
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-batch-edits-" + UUID().uuidString)!)
    settings.recordingFilenameTemplate = "Clip {title}"
    settings.filenameTemplate = "Image {title}"
    let main = MainWindowController(store: store, settings: settings, hotKeys: HotKeyManager(settings: settings),
        tutorialsDirectory: TestEnv.temporary.appendingPathComponent("batch-edits-guides"))
    waitForHistory(main.index)
    defer { main.window?.close() }
    let previousExport = RecordingHooks.exportEdited
    defer { RecordingHooks.exportEdited = previousExport }
    var pendingExport: ((Result<URL, Error>) -> Void)?
    var requestedEdit: VideoEdit?
    RecordingHooks.exportEdited = { _, edit, completion in requestedEdit = edit; pendingExport = completion }
    let temporary = TestEnv.temporary.appendingPathComponent("batch-edited-export.mp4")
    let editedBytes = Data("only the trimmed and muted content".utf8)
    var copied = false
    main.library.copyAsFiles([entry.id, screenshot.id]) { copied = true }
    check(pendingExport != nil && requestedEdit == edit && !copied, "Copy as Files waits for each recording's saved edit")
    try editedBytes.write(to: temporary)
    pendingExport?(.success(temporary))
    check(waitUntil { copied }, "mixed screenshot and edited recording copies finish")
    let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
    check(urls.count == 2 && urls[0].lastPathComponent == "Clip Edited batch.mp4" && urls[1].lastPathComponent == "Image Batch screenshot.png"
          && (try? Data(contentsOf: urls[0])) == editedBytes,
          "mixed file copies deliver edited video bytes and the correct filename templates")

    // Each step below waits for its own export: no copy kept from the step before.
    func forget(_ id: UUID) { RecordingShareCache.remove(in: store.folder(id)) }
    copied = false; pendingExport = nil
    forget(entry.id)
    main.library.copyAsFiles([entry.id]) { copied = true }
    NSPasteboard.general.clearContents(); NSPasteboard.general.setString("copied while batch exports", forType: .string)
    try editedBytes.write(to: temporary)
    pendingExport?(.success(temporary))
    check(waitUntil { copied } && NSPasteboard.general.string(forType: .string) == "copied while batch exports"
          && !FileManager.default.fileExists(atPath: temporary.path), "a stale batch file copy preserves newer text and cleans its export")

    var exported: Result<[URL], Error>?
    forget(entry.id)
    let folder = TestEnv.temporary.appendingPathComponent("batch-edited-output")
    main.library.export([store.entry(entry.id)!, store.entry(screenshot.id)!], to: folder) { exported = $0 }
    try editedBytes.write(to: temporary)
    pendingExport?(.success(temporary))
    check(waitUntil { exported != nil }, "batch history export waits for the edited recordings")
    let files = try exported!.get()
    check(files.count == 2 && files[0].lastPathComponent == "Clip Edited batch.mp4" && (try? Data(contentsOf: files[0])) == editedBytes
          && files[1].pathExtension == "png", "batch history export applies recording edits and keeps screenshots as images")

    // A batch must not create one encoder per selected recording. Hold completions to measure actual overlap.
    let second = try addRecording(store, title: "Second edited batch")
    let third = try addRecording(store, title: "Third edited batch")
    try store.setVideoEdit(edit, for: second.id)
    try store.setVideoEdit(edit, for: third.id)
    var exports: [(Result<URL, Error>) -> Void] = []
    var requestedSources: [URL] = []
    RecordingHooks.exportEdited = { source, _, completion in
        requestedSources.append(source); exports.append(completion)
    }
    let selection = [store.entry(entry.id)!, store.entry(screenshot.id)!, store.entry(second.id)!, store.entry(third.id)!]
    forget(entry.id)
    let sequentialFolder = TestEnv.temporary.appendingPathComponent("batch-sequential-output")
    exported = nil
    main.library.export(selection, to: sequentialFolder) { exported = $0 }
    check(exports.count == 1 && exported == nil, "batch export starts only one edited-video encoder at a time")
    let recordings = [entry, second, third]
    for index in recordings.indices {
        check(waitUntil { exports.count == index + 1 } && requestedSources[index] == store.videoURL(for: recordings[index].id),
              "batch export prepares recording \(index + 1) in selection order after the previous encoder finishes")
        let file = TestEnv.temporary.appendingPathComponent("batch-sequential-\(index).mp4")
        try Data("edited video \(index)".utf8).write(to: file)
        exports[index](.success(file))
    }
    check(waitUntil { exported != nil }, "a sequential mixed batch finishes exporting")
    let sequentialFiles = try exported!.get()
    check(sequentialFiles.map(\.lastPathComponent) == ["Clip Edited batch.mp4", "Image Batch screenshot.png", "Clip Second edited batch.mp4", "Clip Third edited batch.mp4"]
          && (try? Data(contentsOf: sequentialFiles[2])) == Data("edited video 1".utf8),
          "bounded video preparation preserves mixed batch order, names and edited bytes")

    exports = []; requestedSources = []; exported = nil
    recordings.forEach { forget($0.id) }
    let failedFolder = TestEnv.temporary.appendingPathComponent("batch-sequential-failed-output")
    main.library.export(selection, to: failedFolder) { exported = $0 }
    let earlierTemporary = TestEnv.temporary.appendingPathComponent("batch-before-failure.mp4")
    try editedBytes.write(to: earlierTemporary)
    exports[0](.success(earlierTemporary))
    check(waitUntil { exports.count == 2 }, "a later recording can fail after an earlier one was prepared")
    exports[1](.failure(VideoExportError.cancelled))
    if case .failure? = exported {
        check(exports.count == 2 && !FileManager.default.fileExists(atPath: earlierTemporary.path)
              && !FileManager.default.fileExists(atPath: failedFolder.path),
              "a failed batch stops further encoders, cleans earlier exports and leaves the destination untouched")
    } else { check(false, "a preparation failure is returned by batch export") }
}

// MARK: - Fixtures

/// Spins the main run loop until `condition` holds (background work hands its results to the main thread).
private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() {
        if Date() > deadline { return false }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
    }
    return true
}

/// A short H.264 MP4: `seconds` long at `fps`, each frame a different color with a moving bar.
private func makeTestVideo(seconds: Double = 2, fps: Int = 10, width: Int = 320, height: Int = 180) throws -> URL {
    let url = TestEnv.temporary.appendingPathComponent("recording-" + UUID().uuidString + ".mp4")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                         AVVideoWidthKey: width, AVVideoHeightKey: height])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height])
    writer.add(input)
    check(writer.startWriting(), "the test video writer starts")
    writer.startSession(atSourceTime: .zero)
    let frames = Int(seconds * Double(fps))
    for index in 0..<frames {
        while !input.isReadyForMoreMediaData { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        guard let buffer else { throw CaptureError.imageUnavailable }
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let progress = CGFloat(index) / CGFloat(max(1, frames - 1))
        context.setFillColor(NSColor(calibratedHue: 0.35 + progress * 0.3, saturation: 0.35, brightness: 0.95, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(NSColor(hex: 0x171A19).cgColor)
        context.fill(CGRect(x: 16, y: height - 28, width: width / 3, height: 10))
        context.setFillColor(NSColor.white.cgColor)
        for column in 0..<3 { context.fill(CGRect(x: 16 + column * (width - 32) / 3, y: 20, width: (width - 48) / 3, height: height - 64)) }
        context.setFillColor(NSColor(hex: 0x07C160).cgColor)
        context.fill(CGRect(x: 24 + progress * CGFloat(width - 80), y: 60, width: 40, height: 24))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps)))
    }
    input.markAsFinished()
    var finished = false
    writer.finishWriting { finished = true }
    check(waitUntil { finished } && writer.status == .completed, "the test video is written")
    return url
}

private func result(_ url: URL, duration: TimeInterval = 2, size: CGSize = CGSize(width: 320, height: 180),
                    microphone: Bool = true, systemAudio: Bool = false) -> RecordingResult {
    RecordingResult(fileURL: url, duration: duration, pixelSize: size, hasMicrophone: microphone, hasSystemAudio: systemAudio, stopReason: .user)
}

/// Adds a recording and waits for its poster.
private func addRecording(_ store: CaptureStore, title: String, seconds: Double = 2) throws -> CaptureEntry {
    let entry = try store.addRecording(result(try makeTestVideo(seconds: seconds), duration: seconds), title: title, sourceApp: "Safari")
    check(waitUntil { store.entry(entry.id)?.framesPerSecond != nil && FileManager.default.fileExists(atPath: store.thumbnailURL(entry.id).path) },
          "the poster of “\(title)” is made in the background")
    return store.entry(entry.id) ?? entry
}

// MARK: - Store

private func runRecordingStoreChecks() throws {
    let store = TestEnv.store("recordings")
    RecordingServices.library = store
    check(RecordingServices.library === store, "the capture store plugs into RecordingServices.library")

    let source = try makeTestVideo()
    var changes = 0
    let observer = NotificationCenter.default.addObserver(forName: .captureStoreChanged, object: store, queue: .main) { _ in changes += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }
    let added = try store.addRecording(result(source), title: "  Board drag demo ", sourceApp: "Safari")
    check(changes == 1, "adding a recording updates history at once")
    check(!FileManager.default.fileExists(atPath: source.path), "the recorded file is moved into history, not copied")
    check(added.kind == .recording && added.isRecording && added.title == "Board drag demo" && added.mediaFile == CaptureStore.videoFileName,
          "a recording is a history entry of kind Recording with a trimmed title and its video")
    check(added.duration == 2 && added.pixelWidth == 320 && added.pixelHeight == 180 && added.hasMicrophone == true && added.hasSystemAudio == false,
          "the entry keeps the duration, size and sound tracks of the recording")
    check((added.byteCount ?? 0) > 0 && added.qrCount == 0 && !added.isGIF && added.mediaBadge == "MP4", "the entry knows its file size and format")
    guard let video = store.videoURL(for: added.id) else { check(false, "the recording's video is in history"); return }
    check(video.deletingLastPathComponent() == store.folder(added.id) && video.lastPathComponent == "video.mp4",
          "the video lives in the capture's folder")
    check(store.fileURL(added.id) == video, "a recording leaves NeatShot as its video")
    check(!store.unrecognizedIDs().contains(added.id), "recordings are never sent to text recognition")
    check(waitUntil { store.entry(added.id)?.framesPerSecond != nil && changes >= 2 }, "the frame rate is read from the file in the background")
    let prepared = store.entry(added.id)
    check(abs((prepared?.framesPerSecond ?? 0) - 10) < 0.5 && changes >= 2, "the frame rate is stored and history is told")
    check(store.thumbnail(added.id).map { $0.size.width > 0 } == true, "a poster thumbnail is made from the video")
    check((try store.entries()).first?.id == added.id, "the recording is listed in history")

    // Missing file: nothing is added.
    let before = try store.entries().count
    do {
        _ = try store.addRecording(result(TestEnv.temporary.appendingPathComponent("missing.mp4")), title: "Missing", sourceApp: nil)
        check(false, "adding a missing file fails")
    } catch {
        check(try store.entries().count == before, "a recording whose file is missing isn't added")
    }

    // Edits.
    check(store.videoEdit(for: added.id) == VideoEdit(), "a new recording has no edit")
    let edit = VideoEdit(start: 0.5, end: 1.5, mutesMicrophone: true, mutesSystemAudio: false)
    try store.setVideoEdit(edit, for: added.id)
    check(store.videoEdit(for: added.id) == edit && store.entry(added.id)?.videoEdit == edit, "the video edit is stored with the recording")
    try store.setVideoEdit(VideoEdit(), for: added.id)
    check(store.entry(added.id)?.videoEdit == nil, "an edit that changes nothing is stored as none")
    do { try store.setVideoEdit(edit, for: UUID()); check(false, "an edit for an unknown recording fails") }
    catch { check(true, "an edit for an unknown recording fails") }

    // Rename and search.
    try store.rename(added.id, to: "Kanban drag and copy")
    check(store.entry(added.id)?.title == "Kanban drag and copy" && store.videoURL(for: added.id) != nil,
          "renaming a recording changes its title and keeps its video")
    check(try store.entries(matching: "kanban").map(\.id) == [added.id] && (try store.entries(matching: "board")).isEmpty,
          "recordings are found by title")

    // Damaged metadata is rebuilt from the video.
    try FileManager.default.removeItem(at: store.folder(added.id).appendingPathComponent("metadata.json"))
    let rebuilt = try store.entries().first { $0.id == added.id }
    check(rebuilt?.isRecording == true && rebuilt?.mediaFile == CaptureStore.videoFileName, "a recording whose metadata is damaged stays in history")
    check(waitUntil { (store.entry(added.id)?.duration ?? 0) > 1.5 && store.entry(added.id)?.pixelWidth == 320 },
          "the rebuilt recording reads its duration and size from the video")

    // A GIF recording.
    let gif = TestEnv.temporary.appendingPathComponent("short.gif")
    try writeTestGIF(to: gif, frames: 6, delay: 0.1)
    let gifEntry = try store.addRecording(result(gif, duration: 0.6, size: CGSize(width: 120, height: 80), microphone: false), title: "Hover", sourceApp: nil)
    check(gifEntry.isGIF && gifEntry.mediaBadge == "GIF" && store.videoURL(for: gifEntry.id)?.lastPathComponent == "recording.gif",
          "a GIF recording keeps its format")
    check(waitUntil { store.entry(gifEntry.id)?.framesPerSecond != nil } && FileManager.default.fileExists(atPath: store.thumbnailURL(gifEntry.id).path),
          "a GIF recording gets a poster and its frame rate")

    // Retention and delete.
    check(store.applyRetention(days: 30) == 0 && store.entry(added.id) != nil, "retention keeps recent recordings")
    check(try store.applyRetention(days: 1, now: Date().addingTimeInterval(3 * 86_400)) == 2 && (try store.entries()).isEmpty,
          "retention deletes old recordings like screenshots")
    let doomed = try store.addRecording(result(try makeTestVideo(seconds: 1)), title: "Doomed", sourceApp: nil)
    try store.delete(doomed.id)
    check(!FileManager.default.fileExists(atPath: store.folder(doomed.id).path) && store.videoURL(for: doomed.id) == nil,
          "deleting a recording removes its video")
    _ = waitUntil(1) { false }
    check(!FileManager.default.fileExists(atPath: store.folder(doomed.id).path), "a poster finishing after a delete doesn't bring the folder back")
}

private func writeTestGIF(to url: URL, frames: Int, delay: Double) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "com.compuserve.gif" as CFString, frames, nil) else { throw CaptureError.imageUnavailable }
    for index in 0..<frames {
        let image = testImage(width: 120 + index, height: 80)
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
    }
    check(CGImageDestinationFinalize(destination), "the test GIF is written")
}

// MARK: - Delivery

private func runRecordingDeliveryChecks() throws {
    let store = TestEnv.store("recordings-delivery")
    let settings = TestEnv.settings
    let folder = TestEnv.temporary.appendingPathComponent("Recordings Folder", isDirectory: true)
    settings.recordingFolder = folder
    let entry = try addRecording(store, title: "Settings demo")

    let dragged = QuickDrag.deliverableURL(for: entry.id, store: store, settings: settings)
    check(dragged.pathExtension == "mp4" && dragged.lastPathComponent != "video.mp4" && FileManager.default.fileExists(atPath: dragged.path),
          "dragging a recording delivers its video named with the file name template")
    check((try? Data(contentsOf: dragged)) == (try? Data(contentsOf: store.videoURL(for: entry.id)!)), "the dragged video is the recording")
    let previousTemplate = settings.recordingFilenameTemplate
    settings.recordingFilenameTemplate = "Clip {title}"
    check(QuickDrag.deliverableURL(for: entry.id, store: store, settings: settings).lastPathComponent == "Clip Settings demo.mp4",
          "recordings are named with the recording file name template")
    settings.recordingFilenameTemplate = previousTemplate

    let pasteboard = NSPasteboard.general
    var copyError: Error?
    var copied = false
    CaptureActions.copy(entry.id, store: store) { error in copyError = error; copied = true }
    let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]
    check(copied && copyError == nil && urls?.count == 1 && urls?.first?.pathExtension == "mp4",
          "Copy puts the recording's file on the clipboard, not an image")
    check(pasteboard.data(forType: .png) == nil, "copying a recording doesn't put a PNG on the clipboard")

    var saved: Result<URL, Error>?
    RecordingActions.saveToFolder(entry.id, store: store, settings: settings) { saved = $0 }
    check(waitUntil { saved != nil }, "Save finishes")
    let first = try saved!.get()
    check(first.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL && first.pathExtension == "mp4",
          "Save writes the video into the recordings folder")
    saved = nil
    RecordingActions.saveToFolder(entry.id, store: store, settings: settings) { saved = $0 }
    check(waitUntil { saved != nil }, "a second Save finishes")
    let second = try saved!.get()
    check(second != first && FileManager.default.fileExists(atPath: first.path) && FileManager.default.fileExists(atPath: second.path),
          "saving again never replaces the first file")

    // Batch export from history copies the videos.
    let exported = try LibraryViewController.exportImages([(url: store.fileURL(entry.id), entry: entry)], to: folder.appendingPathComponent("Export"),
                                                          format: .png, template: "{title}")
    check(exported.first?.lastPathComponent == "Settings demo.mp4", "exporting a recording from history writes its video")

    // Copy as GIF and the editor are hooks until the video editor plugs in.
    let previousGIF = RecordingHooks.exportGIF, previousEditor = RecordingHooks.openEditor
    defer { RecordingHooks.exportGIF = previousGIF; RecordingHooks.openEditor = previousEditor }
    var openedID: UUID?
    RecordingHooks.openEditor = { openedID = $0 }
    CaptureActions.open(entry.id, store: store)
    check(openedID == entry.id, "opening a recording from history opens the video editor")
    let gifFile = TestEnv.temporary.appendingPathComponent("converted.gif")
    try writeTestGIF(to: gifFile, frames: 2, delay: 0.1)
    var exportedEdit: VideoEdit?
    RecordingHooks.exportGIF = { _, edit, completion in exportedEdit = edit; completion(.success(gifFile)) }
    try store.setVideoEdit(VideoEdit(start: 0.5), for: entry.id)
    RecordingActions.makeGIF(entry.id, save: false, store: store, settings: settings)
    let gifURLs = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]
    check(exportedEdit == VideoEdit(start: 0.5) && gifURLs?.first?.pathExtension == "gif" && gifURLs?.first?.lastPathComponent != "converted.gif",
          "Copy as GIF converts with the recording's edit and copies a named GIF")
}

// MARK: - History

private func runRecordingEditedSaveChecks() throws {
    let store = TestEnv.store("recordings-edited-save")
    let settings = TestEnv.settings
    let previousFolder = settings.recordingFolder
    let previousExport = RecordingHooks.exportEdited
    defer { settings.recordingFolder = previousFolder; RecordingHooks.exportEdited = previousExport }
    let folder = TestEnv.temporary.appendingPathComponent("Edited Recordings", isDirectory: true)
    settings.recordingFolder = folder
    let entry = try addRecording(store, title: "Trimmed demo")
    let source = store.videoURL(for: entry.id)!
    let original = try Data(contentsOf: source)
    let edit = VideoEdit(start: 0.4, end: 1.4, mutesMicrophone: true, mutesSystemAudio: true)
    try store.setVideoEdit(edit, for: entry.id)

    var pendingExport: ((Result<URL, Error>) -> Void)?
    var exportedSource: URL?, exportedEdit: VideoEdit?
    RecordingHooks.exportEdited = { url, edit, completion in
        exportedSource = url; exportedEdit = edit; pendingExport = completion
    }
    var saved: Result<URL, Error>?
    RecordingActions.saveToFolder(entry.id, store: store, settings: settings) { saved = $0 }
    check(saved == nil && exportedSource == source && exportedEdit == edit && pendingExport != nil,
          "saving an edited recording waits for its saved trim and both mute settings to be exported")
    let exported = TestEnv.temporary.appendingPathComponent("edited-save-export.mp4")
    let editedBytes = Data("edited recording, with private content removed".utf8)
    try editedBytes.write(to: exported)
    pendingExport?(.success(exported)); pendingExport = nil
    check(waitUntil { saved != nil }, "the edited recording finishes saving")
    let savedURL = try saved!.get()
    check(try Data(contentsOf: savedURL) == editedBytes, "Save to Folder delivers the edited file instead of the original")
    check(try !FileManager.default.fileExists(atPath: exported.path) && Data(contentsOf: source) == original,
          "saving removes the export's temporary file and keeps the source recording unchanged")
    // The export is kept: the next hand-off of the same edit doesn't export again.
    var reused: Result<URL, Error>?
    exportedEdit = nil
    RecordingActions.save(entry.id, to: folder.appendingPathComponent("Reused.mp4"), store: store) { reused = $0 }
    check(waitUntil { reused != nil } && exportedEdit == nil && (try? reused?.get()).flatMap { try? Data(contentsOf: $0) } == editedBytes,
          "a second hand-off of the same edit uses the copy kept from the first")
    RecordingShareCache.remove(in: store.folder(entry.id))

    // Save As shares the same preparation and replaces a previous file only after the export succeeds.
    let destination = folder.appendingPathComponent("Chosen name.mp4")
    let earlier = Data("earlier export".utf8)
    try earlier.write(to: destination)
    saved = nil; exportedEdit = nil
    RecordingActions.save(entry.id, to: destination, store: store) { saved = $0 }
    check(try saved == nil && exportedEdit == edit && Data(contentsOf: destination) == earlier,
          "Save As prepares the edit before touching a previous destination")
    try editedBytes.write(to: exported)
    pendingExport?(.success(exported)); pendingExport = nil
    check(waitUntil { saved != nil }, "Save As finishes after the edited file is ready")
    check(try saved!.get() == destination && Data(contentsOf: destination) == editedBytes,
          "Save As replaces the destination with the edited recording")

    saved = nil
    RecordingShareCache.remove(in: store.folder(entry.id))
    RecordingActions.save(entry.id, to: destination, store: store) { saved = $0 }
    pendingExport?(.failure(VideoExportError.cancelled)); pendingExport = nil
    if case .failure(let error)? = saved {
        check(try error as? VideoExportError == .cancelled && Data(contentsOf: destination) == editedBytes,
              "a failed edited export reports the error and preserves the previous destination")
    } else { check(false, "a failed edited export is not saved as the unedited source") }

    saved = nil
    RecordingActions.save(entry.id, to: source, store: store) { saved = $0 }
    if case .failure(let error)? = saved {
        check(try error as? VideoExportError == .wouldOverwriteSource && pendingExport == nil && Data(contentsOf: source) == original,
              "Save As refuses to replace the original recording in history")
    } else { check(false, "Save As refuses the source recording as its destination") }

    RecordingHooks.exportEdited = nil
    saved = nil
    RecordingActions.saveToFolder(entry.id, store: store, settings: settings) { saved = $0 }
    if case .failure(let error)? = saved {
        check(error as? RecordingError == .unavailable, "an unavailable edited exporter fails instead of saving private original content")
    } else { check(false, "an edited save never silently falls back to the original recording") }

    // A GIF is already a delivered recording, so saving it must keep the animation and format intact.
    let gif = TestEnv.temporary.appendingPathComponent("saved-animation.gif")
    try writeTestGIF(to: gif, frames: 3, delay: 0.1)
    let gifBytes = try Data(contentsOf: gif)
    let animation = try store.addRecording(result(gif, duration: 0.3, microphone: false), title: "Animation", sourceApp: nil)
    saved = nil
    RecordingActions.saveToFolder(animation.id, store: store, settings: settings) { saved = $0 }
    check(waitUntil { saved != nil }, "saving a GIF needs no MP4 exporter")
    let savedGIF = try saved!.get()
    check(try savedGIF.pathExtension == "gif" && Data(contentsOf: savedGIF) == gifBytes,
          "saving a GIF preserves every frame without converting it to an MP4")

    // Exercise the real exporter as well: it must write only the kept second, leaving the two-second source alone.
    RecordingHooks.exportEdited = previousExport
    RecordingShareCache.remove(in: store.folder(entry.id))
    saved = nil
    RecordingActions.saveToFolder(entry.id, store: store, settings: settings) { saved = $0 }
    check(waitUntil(30) { saved != nil }, "saving with the real edited exporter finishes")
    let actual = try saved!.get()
    let media = RecordingRecovery.inspect(actual)
    check(try media.map { abs($0.duration - 1) < 0.1 } == true && Data(contentsOf: source) == original,
          "the saved MP4 contains the kept second while the original still contains the whole recording")
}

private func runRecordingClipboardOrderChecks() throws {
    let store = TestEnv.store("recordings-clipboard-order")
    let entry = try addRecording(store, title: "Clipboard ordering")
    try store.setVideoEdit(VideoEdit(start: 0.5), for: entry.id)
    let previousExport = RecordingHooks.exportEdited, previousGIF = RecordingHooks.exportGIF
    defer { RecordingHooks.exportEdited = previousExport; RecordingHooks.exportGIF = previousGIF }
    var exports: [(Result<URL, Error>) -> Void] = []
    RecordingHooks.exportEdited = { _, _, completion in exports.append(completion) }
    let oldFile = TestEnv.temporary.appendingPathComponent("older-copy.mp4")
    let newFile = TestEnv.temporary.appendingPathComponent("newer-copy.mp4")
    try Data("older export".utf8).write(to: oldFile)
    let newerBytes = Data("newer export".utf8)
    try newerBytes.write(to: newFile)
    var olderDone = false, newerDone = false
    var olderError: Error?, newerError: Error?
    RecordingActions.copy(entry.id, store: store) { olderError = $0; olderDone = true }
    // Edited again before the first export is done.
    try store.setVideoEdit(VideoEdit(start: 0.6), for: entry.id)
    RecordingActions.copy(entry.id, store: store) { newerError = $0; newerDone = true }
    check(exports.count == 2 && !olderDone && !newerDone, "both recording copies wait for their exports")
    exports[1](.success(newFile))
    let board = NSPasteboard.general
    let newerURL = (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first
    exports[0](.success(oldFile))
    check(olderDone && newerDone && newerError == nil && (olderError as? CocoaError)?.code == .userCancelled,
          "an edited recording export completing out of order does not overwrite a newer copy")
    check(newerURL.flatMap { try? Data(contentsOf: $0) } == newerBytes
          && (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first == newerURL,
          "the stale export leaves both the newer clipboard URL and its delivered file intact")
    check(!FileManager.default.fileExists(atPath: oldFile.path), "a stale recording copy removes its unused temporary export")

    exports = []
    RecordingActions.copy(entry.id, store: store) { olderError = $0 }
    board.clearContents(); board.setString("Copied in another app", forType: .string)
    try Data("late export".utf8).write(to: oldFile)
    exports[0](.success(oldFile))
    check(board.string(forType: .string) == "Copied in another app" && (olderError as? CocoaError)?.code == .userCancelled,
          "a recording copy that finishes after an external copy preserves the external clipboard")

    var gifCompletion: ((Result<URL, Error>) -> Void)?
    RecordingHooks.exportGIF = { _, _, completion in gifCompletion = completion }
    RecordingActions.makeGIF(entry.id, save: false, store: store)
    board.clearContents(); board.setString("Copied while GIF was encoding", forType: .string)
    let gif = TestEnv.temporary.appendingPathComponent("late-copy.gif")
    try writeTestGIF(to: gif, frames: 2, delay: 0.1)
    gifCompletion?(.success(gif))
    check(board.string(forType: .string) == "Copied while GIF was encoding" && !FileManager.default.fileExists(atPath: gif.path),
          "a late Copy as GIF preserves a newer external copy and removes the unused GIF")
}

/// A recording whose pointer was recorded beside the video is handed out with it drawn in: exported once and kept,
/// at most a few kept, and the recording as captured when only the pointer can't be drawn.
private func runRecordingShareChecks() throws {
    let store = TestEnv.store("recordings-share")
    let previousExport = RecordingHooks.exportEdited, previousDelay = RecordingShareCache.noticeDelay, previousLimit = RecordingShareCache.limit
    defer { RecordingHooks.exportEdited = previousExport; RecordingShareCache.noticeDelay = previousDelay; RecordingShareCache.limit = previousLimit }
    typealias Prepared = Result<(url: URL, temporary: Bool), Error>
    func url(_ prepared: Prepared?) -> URL? { (try? prepared?.get())?.url }
    func temporary(_ prepared: Prepared?) -> Bool { (try? prepared?.get())?.temporary ?? true }

    // What a recording starts with in history.
    let source = RecordingEvents.Source(kind: .display, frame: .init(x: 0, y: 0, width: 320, height: 180), scale: 1,
                                        videoSize: .init(width: 320, height: 180), displayID: 1, windowID: nil, app: nil)
    var events = RecordingEvents(duration: 1, framesPerSecond: 30, source: source, inVideo: .init(cursor: false, clicks: true, keys: true, camera: false),
                                 shows: .init(cursor: true, clicks: true, keys: true, camera: false))
    events.cursor = [.init(t: 0, x: 10, y: 10)]
    guard let drawn = RecordingResult.startingEdit(events: events) else { return check(false, "a recording starts with an edit") }
    check(drawn == VideoEdit.asRecorded(events) && drawn.cursor?.shows == true && !drawn.isIdentity && drawn.zooms == nil && drawn.onlyDrawsRecordedData,
          "a pointer recorded beside the video is drawn by whatever hands the recording out, and the editor still makes zooms")
    var hidden = events
    hidden.shows?.cursor = false
    let off = RecordingResult.startingEdit(events: hidden)
    check(off?.cursor?.shows == false && off?.isIdentity == true, "a pointer the user turned off stays off, and the recording is handed out as it is")
    var burned = events, older = events
    burned.inVideo.cursor = true
    older.shows = nil
    check(RecordingResult.startingEdit(events: burned) == nil && RecordingResult.startingEdit(events: nil) == nil
          && RecordingResult.startingEdit(events: older) == drawn,
          "a pointer drawn into the video, or a recording without events, needs no edit; one from before version 2 shows its pointer")
    // Clicks and keys kept beside an MP4 are drawn too, the rings in the color they were recorded with.
    var overlays = events
    overlays.inVideo = .init(cursor: false, clicks: false, keys: false, camera: false)
    overlays.clicks = [.init(t: 0.2, x: 20, y: 20, button: .left, end: 0.3, count: 1)]
    overlays.keys = [.init(t: 0.4, text: "⌘S")]
    overlays.clickColor = "#3A8DFF"
    let withOverlays = RecordingResult.startingEdit(events: overlays)
    check(withOverlays?.clicks?.color == "#3A8DFF" && withOverlays?.keys != nil && withOverlays?.cursor?.shows == true
          && withOverlays?.onlyDrawsRecordedData == true, "click rings and keys kept beside the video are drawn when it's handed out")
    var pointerOnly = overlays
    pointerOnly.shows = .init(cursor: false, clicks: false, keys: false, camera: false)
    pointerOnly.clickColor = nil
    check(RecordingResult.startingEdit(events: pointerOnly).map { $0.clicks == nil && $0.keys == nil && $0.isIdentity } == true,
          "clicks and keys the user turned off aren't drawn")

    var recorded = result(try makeTestVideo(seconds: 1), duration: 1)
    recorded.edit = drawn
    let entry = try store.addRecording(recorded, title: "Pointer", sourceApp: nil)
    check(store.entry(entry.id)?.videoEdit == drawn, "history keeps the edit a recording starts with")
    let gif = TestEnv.temporary.appendingPathComponent("share-animation.gif")
    try writeTestGIF(to: gif, frames: 2, delay: 0.1)
    var animation = result(gif, duration: 0.2, microphone: false)
    animation.edit = drawn
    check(try store.addRecording(animation, title: "Animation", sourceApp: nil).videoEdit == nil, "a GIF has the pointer drawn in and no edit")
    guard let original = store.videoURL(for: entry.id) else { return check(false, "the recording's file is in history") }

    // Two hand-offs at once share one export, and a notice shows while it takes; the next one uses the kept copy.
    var exports: [(edit: VideoEdit, done: (Result<URL, Error>) -> Void)] = []
    RecordingHooks.exportEdited = { _, edit, done in exports.append((edit, done)) }
    RecordingShareCache.noticeDelay = 0
    var first: Prepared?, second: Prepared?
    RecordingActions.prepareFile(for: entry.id, store: store) { first = $0 }
    RecordingActions.prepareFile(for: entry.id, store: store) { second = $0 }
    check(exports.count == 1 && exports.first?.edit == drawn && first == nil && second == nil, "two hand-offs of one recording wait for one export")
    check(waitUntil { RecordingShareCache.pillForTesting?.isVisibleForTesting == true } && RecordingShareCache.isExporting
          && RecordingShareCache.pillForTesting?.titleForTesting == L("Preparing the video…"),
          "a hand-off that waits for an export says so")
    let exported = TestEnv.temporary.appendingPathComponent("share-export.mp4")
    let drawnBytes = Data("the recording with its pointer drawn in".utf8)
    try drawnBytes.write(to: exported)
    exports[0].done(.success(exported))
    let kept = store.folder(entry.id).appendingPathComponent(RecordingShareCache.fileName)
    check(url(first) == kept && url(second) == kept && !temporary(first) && !temporary(second) && (try? Data(contentsOf: kept)) == drawnBytes
          && !FileManager.default.fileExists(atPath: exported.path) && !RecordingShareCache.isExporting,
          "both get the copy kept beside the recording, which callers don't own")
    var third: Prepared?
    RecordingActions.prepareFile(for: entry.id, store: store) { third = $0 }
    check(url(third) == kept && exports.count == 1, "the next hand-off uses the kept copy at once")

    var copied: Error?? = nil
    RecordingActions.copy(entry.id, store: store) { copied = .some($0) }
    let pasted = (NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL])?.first
    if case .some(.none) = copied {
        check(pasted.flatMap { try? Data(contentsOf: $0) } == drawnBytes && pasted != kept && FileManager.default.fileExists(atPath: kept.path),
              "Copy puts the recording with its pointer on the clipboard, as a named copy of the kept one")
    } else { check(false, "Copy of a recording with a kept copy finishes at once") }

    // Editing it makes the kept copy go.
    var trimmed = drawn
    trimmed.start = 0.2
    try store.setVideoEdit(trimmed, for: entry.id)
    check(!FileManager.default.fileExists(atPath: kept.path), "a changed edit removes the kept copy")

    // When only the pointer can't be drawn, the recording goes out as captured and a notice says so; a trim never does.
    try store.setVideoEdit(drawn, for: entry.id)
    var fallback: Prepared?
    RecordingActions.prepareFile(for: entry.id, store: store) { fallback = $0 }
    exports.last?.done(.failure(VideoExportError.failed("The test export failed.")))
    check(url(fallback) == original && !temporary(fallback) && NoticeCenter.shared.lastNoticeForTesting?.key == "recording.share.failed"
          && NoticeCenter.shared.lastNoticeForTesting?.style == .warning,
          "a pointer that can't be drawn in leaves the recording as captured, and says so")
    try store.setVideoEdit(trimmed, for: entry.id)
    var failed: Prepared?
    RecordingActions.prepareFile(for: entry.id, store: store) { failed = $0 }
    exports.last?.done(.failure(VideoExportError.cancelled))
    if case .failure? = failed { check(true, "a trim that can't be exported fails rather than handing out the original") }
    else { check(false, "a trim that can't be exported fails rather than handing out the original") }
    RecordingHooks.exportEdited = nil
    try store.setVideoEdit(drawn, for: entry.id)
    var unavailable: Prepared?
    RecordingActions.prepareFile(for: entry.id, store: store) { unavailable = $0 }
    check(url(unavailable) == original, "without the exporter a recording whose pointer can't be drawn goes out as captured")

    // At most `limit` kept copies, the ones used last, and none older than `maxAge`.
    let cache = TestEnv.temporary.appendingPathComponent("share-purge", isDirectory: true)
    let now = Date()
    let ages: [TimeInterval] = [60, 3_600, 7_200, 8 * 86_400]
    var copies: [URL] = []
    for (index, age) in ages.enumerated() {
        let folder = cache.appendingPathComponent("recording-\(index)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(RecordingShareCache.fileName)
        try Data("kept \(index)".utf8).write(to: file)
        try Data("{}".utf8).write(to: folder.appendingPathComponent(RecordingShareCache.editFileName))
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: file.path)
        copies.append(file)
    }
    var purged = false
    RecordingShareCache.purge(in: cache, now: now) { purged = true }
    check(waitUntil { purged } && copies.map { FileManager.default.fileExists(atPath: $0.path) } == [true, true, true, false],
          "a kept copy unused for more than a week goes")
    RecordingShareCache.limit = 2
    purged = false
    RecordingShareCache.purge(in: cache, now: now) { purged = true }
    check(waitUntil { purged } && copies.map { FileManager.default.fileExists(atPath: $0.path) } == [true, true, false, false]
          && !FileManager.default.fileExists(atPath: copies[2].deletingLastPathComponent().appendingPathComponent(RecordingShareCache.editFileName).path),
          "only the copies used last are kept")
}

/// With the camera recorded beside an MP4 (`RecordingOptions.keepsCameraAsTrack`), whatever hands a recording out
/// without the editor draws its bubble in: Copy (also at stop), Save to Folder (also at stop), Save As, a drag, a share
/// and a GIF. An export that fails never hands out the screen without its camera. A recording from before has no camera
/// beside it and goes out as it was captured.
private func runRecordingCameraDeliveryChecks() throws {
    let store = TestEnv.store("recordings-camera-delivery")
    let settings = TestEnv.settings
    let previousFolder = settings.recordingFolder, previousExport = RecordingHooks.exportEdited, previousGIF = RecordingHooks.exportGIF
    defer { settings.recordingFolder = previousFolder; RecordingHooks.exportEdited = previousExport; RecordingHooks.exportGIF = previousGIF }
    let folder = TestEnv.temporary.appendingPathComponent("Camera Recordings", isDirectory: true)
    settings.recordingFolder = folder
    typealias Prepared = Result<(url: URL, temporary: Bool), Error>
    func bytes(_ url: URL?) -> Data? { url.flatMap { try? Data(contentsOf: $0) } }

    let source = RecordingEvents.Source(kind: .display, frame: .init(x: 0, y: 0, width: 320, height: 180), scale: 1,
                                        videoSize: .init(width: 320, height: 180), displayID: 1, windowID: nil, app: nil)
    var events = RecordingEvents(duration: 1, framesPerSecond: 30, source: source, inVideo: .init(cursor: false, clicks: false, keys: false, camera: false),
                                 shows: .init(cursor: false, clicks: false, keys: false, camera: true))
    events.camera = .init(file: RecordingCameraWriter.fileName, size: .init(width: 1280, height: 720), mirrored: true, shape: .circle,
                          frame: .init(x: 200, y: 40, width: 100, height: 100), cornerRadius: 0.5)
    guard let edit = RecordingResult.startingEdit(events: events) else { return check(false, "a recording with its camera beside it starts with an edit") }
    check(edit.bubble?.shows == true && edit.changesPicture && !edit.isIdentity && !edit.onlyDrawsRecordedData,
          "a camera recorded beside the video is drawn by whatever hands the recording out, and is never left out")

    var recorded = result(try makeTestVideo(seconds: 1), duration: 1)
    recorded.edit = edit
    recorded.cameraURL = try makeTestVideo(seconds: 1, width: 160, height: 90)
    let entry = try store.addRecording(recorded, title: "Camera", sourceApp: nil)
    check(store.cameraURL(entry.id) != nil && store.entry(entry.id)?.videoEdit == edit, "history keeps the camera and the edit that draws it")

    var edits: [VideoEdit] = []
    var pending: [(Result<URL, Error>) -> Void] = []
    RecordingHooks.exportEdited = { _, edit, done in edits.append(edit); pending.append(done) }
    let drawn = Data("the screen with the camera's bubble drawn in".utf8)
    func finishExport() throws {
        let exported = TestEnv.temporary.appendingPathComponent("camera-export-\(UUID().uuidString).mp4")
        try drawn.write(to: exported)
        pending.removeFirst()(.success(exported))
    }

    var copied: Error?? = nil
    RecordingActions.copy(entry.id, store: store, settings: settings) { copied = .some($0) }
    check(edits.count == 1 && edits.first?.bubble?.shows == true && copied == nil, "Copy waits for the camera to be drawn in")
    try finishExport()
    check(waitUntil { copied != nil } && bytes((NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL])?.first) == drawn,
          "Copy puts the recording with its camera on the clipboard")
    var saved: Result<URL, Error>?
    RecordingActions.saveToFolder(entry.id, store: store, settings: settings) { saved = $0 }
    check(waitUntil { saved != nil } && bytes(try? saved?.get()) == drawn, "Save to Folder saves the recording with its camera")
    var chosen: Result<URL, Error>?
    RecordingActions.save(entry.id, to: folder.appendingPathComponent("Chosen.mp4"), store: store) { chosen = $0 }
    check(waitUntil { chosen != nil } && bytes(try? chosen?.get()) == drawn, "Save As saves the recording with its camera")
    check(!(QuickDrag.pasteboardWriter(for: entry.id, store: store, settings: settings) is NSURL),
          "a drag promises the recording with its camera, not the file as captured")
    var shared: [URL]?
    Sharing.files(for: [entry.id], store: store, settings: settings) { shared = $0 }
    check(waitUntil { shared != nil } && shared?.count == 1 && bytes(shared?.first) == drawn && edits.count == 1,
          "a share (a link, AirDrop, Mail) gets the recording with its camera, from the one export")

    var gifEdit: VideoEdit?
    let gif = TestEnv.temporary.appendingPathComponent("camera-\(UUID().uuidString).gif")
    try writeTestGIF(to: gif, frames: 2, delay: 0.1)
    RecordingHooks.exportGIF = { _, edit, done in gifEdit = edit; done(.success(gif)) }
    RecordingActions.makeGIF(entry.id, save: true, store: store, settings: settings)
    check(gifEdit?.bubble?.shows == true, "a GIF made from history draws the camera in")

    // A camera that can't be drawn in fails the hand-off rather than giving out the screen alone.
    try store.setVideoEdit(VideoEdit(start: 0.1), for: entry.id)
    try store.setVideoEdit(edit, for: entry.id)
    var failed: Prepared?
    RecordingActions.prepareFile(for: entry.id, store: store) { failed = $0 }
    pending.first?(.failure(VideoExportError.failed("The test export failed.")))
    var failedAsExpected = false
    if case .failure? = failed { failedAsExpected = true }
    RecordingHooks.exportEdited = nil
    var unavailable: Prepared?
    RecordingActions.prepareFile(for: entry.id, store: store) { unavailable = $0 }
    var unavailableAsExpected = false
    if case .failure? = unavailable { unavailableAsExpected = true }
    check(failedAsExpected && unavailableAsExpected,
          "a camera that can't be drawn in fails the hand-off, with or without the exporter, rather than giving out the screen alone")

    // From before the camera was recorded beside the video: drawn into it, or no camera at all.
    var older = events
    older.camera = nil
    older.inVideo.camera = true
    let before = try store.addRecording(result(try makeTestVideo(seconds: 1), duration: 1), title: "Before", sourceApp: nil)
    var asIs: Prepared?
    RecordingActions.prepareFile(for: before.id, store: store) { asIs = $0 }
    check(RecordingResult.startingEdit(events: older) == nil && store.cameraURL(before.id) == nil
          && (try? asIs?.get())?.url == store.videoURL(for: before.id),
          "a recording from before has no camera beside it and goes out as it was captured")
}

/// While a hand-off waits for its export, a pill shows how far it is and Cancel stops it: nothing goes out (not even
/// the recording as captured, for a pointer that would fall back to it), no error is shown, an export that ends later is
/// dropped, and the next hand-off exports again. The real exporter reports to the pill and stops on Cancel.
private func runRecordingSharePreparingChecks() throws {
    let store = TestEnv.store("recordings-share-preparing")
    let settings = TestEnv.settings
    let previousExport = RecordingHooks.exportEdited, previousDelay = RecordingShareCache.noticeDelay, previousFolder = settings.recordingFolder
    defer { RecordingHooks.exportEdited = previousExport; RecordingShareCache.noticeDelay = previousDelay; settings.recordingFolder = previousFolder }
    let folder = TestEnv.temporary.appendingPathComponent("Preparing Recordings", isDirectory: true)
    settings.recordingFolder = folder
    RecordingShareCache.noticeDelay = 0
    typealias Prepared = Result<(url: URL, temporary: Bool), Error>
    func isCancelled(_ error: Error?) -> Bool { error as? VideoExportError == .cancelled }
    func cancelled(_ prepared: Prepared?) -> Bool { if case .failure(let error)? = prepared { return isCancelled(error) }; return false }

    let source = RecordingEvents.Source(kind: .display, frame: .init(x: 0, y: 0, width: 320, height: 180), scale: 1,
                                        videoSize: .init(width: 320, height: 180), displayID: 1, windowID: nil, app: nil)
    var events = RecordingEvents(duration: 1, framesPerSecond: 30, source: source, inVideo: .init(cursor: false, clicks: true, keys: true, camera: false),
                                 shows: .init(cursor: true, clicks: true, keys: true, camera: false))
    events.cursor = [.init(t: 0, x: 10, y: 10)]
    guard let pointer = RecordingResult.startingEdit(events: events), pointer.onlyDrawsRecordedData else {
        return check(false, "a recording starts with its pointer drawn in")
    }
    var recorded = result(try makeTestVideo(seconds: 1), duration: 1)
    recorded.edit = pointer
    let first = try store.addRecording(recorded, title: "Preparing", sourceApp: nil)
    let second = try addRecording(store, title: "Preparing trimmed", seconds: 1)
    try store.setVideoEdit(VideoEdit(start: 0.2), for: second.id)
    let kept = store.folder(first.id).appendingPathComponent(RecordingShareCache.fileName)

    var jobs: [RecordingShareCache.Job] = []
    var stopped = 0
    var exports: [(Result<URL, Error>) -> Void] = []
    RecordingHooks.exportEdited = { _, _, completion in
        if let job = RecordingShareCache.starting {
            jobs.append(job)
            job.onCancel { stopped += 1 }
        }
        exports.append(completion)
    }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString("before the cancelled copy", forType: .string)
    var copies = 0, saves = 0, prepares = 0
    var copied: Error?, saved: Result<URL, Error>?, trimmed: Prepared?
    RecordingActions.copy(first.id, store: store, settings: settings) { copies += 1; copied = $0 }
    RecordingActions.saveToFolder(first.id, store: store, settings: settings) { saves += 1; saved = $0 }
    RecordingActions.prepareFile(for: second.id, store: store) { prepares += 1; trimmed = $0 }
    check(jobs.count == 2 && exports.count == 2 && RecordingShareCache.starting == nil,
          "each export is told which hand-off it reports to, only while it starts, and two hand-offs of one recording share one")
    guard jobs.count == 2 else { return }
    jobs[0].report(0.5)
    jobs[1].report(0.2)
    check(waitUntil { RecordingShareCache.pillForTesting?.isVisibleForTesting == true }, "a pill shows while recordings are prepared to hand out")
    let pill = RecordingShareCache.pillForTesting
    check(pill?.titleForTesting == L("Preparing %d videos…", 2)
          && pill?.percentForTesting == NumberFormatter.localizedString(from: NSNumber(value: (0.5 + 0.2) / 2), number: .percent),
          "the pill says how many recordings are prepared, and how far they are")
    if let frame = pill?.frameForTesting, let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) {
        check(abs(frame.midX - screen.visibleFrame.midX) <= 1 && frame.minY >= screen.visibleFrame.minY + 72 - 1,
              "the pill is near the bottom of the screen, where the toast then appears")
    } else { check(false, "the pill is on a screen") }

    let recorder = RecordingCoordinator(settings: settings)
    check(pill?.window.map { recorder.excludedWindows.contains(CGWindowID($0.windowNumber)) && $0.sharingType == .none } == true,
          "a recording started while the pill shows leaves it out")

    let noticeBefore = NoticeCenter.shared.lastNoticeForTesting?.message
    pill?.cancelForTesting()
    check(stopped == 2 && pill?.isVisibleForTesting == false && !RecordingShareCache.isExporting,
          "Cancel stops every export being prepared, and the pill goes")
    check(waitUntil { copies == 1 && saves == 1 && prepares == 1 } && isCancelled(copied) && cancelled(trimmed)
          && { if case .failure(let error)? = saved { return isCancelled(error) }; return false }(),
          "every hand-off waiting for a cancelled export hears that it was cancelled")
    check(NSPasteboard.general.string(forType: .string) == "before the cancelled copy" && !FileManager.default.fileExists(atPath: folder.path),
          "a cancelled hand-off copies and saves nothing, not even the recording as captured")
    CaptureUI.show(VideoExportError.cancelled)
    check(NoticeCenter.shared.lastNoticeForTesting?.message == noticeBefore, "a cancelled export shows no error")

    let late = TestEnv.temporary.appendingPathComponent("preparing-late.mp4")
    try Data("finished after Cancel".utf8).write(to: late)
    exports[0](.success(late))
    exports[1](.failure(VideoExportError.cancelled))
    check(waitUntil(1) { copies > 1 || saves > 1 || prepares > 1 } == false && !FileManager.default.fileExists(atPath: late.path)
          && !FileManager.default.fileExists(atPath: kept.path),
          "an export that ends after Cancel is dropped: not kept, and nobody hears of it twice")

    var again: Prepared?
    RecordingActions.prepareFile(for: first.id, store: store) { again = $0 }
    check(exports.count == 3 && again == nil, "the next hand-off after Cancel exports again")
    let exported = TestEnv.temporary.appendingPathComponent("preparing-again.mp4")
    try Data("the recording with its pointer".utf8).write(to: exported)
    exports[2](.success(exported))
    var reused: Prepared?
    RecordingActions.prepareFile(for: first.id, store: store) { reused = $0 }
    check((try? again?.get())?.url == kept && (try? reused?.get())?.url == kept && exports.count == 3,
          "a second hand-off uses the first one's export at once")

    // The real exporter: how far it is reaches the pill, and Cancel stops it.
    guard let real = previousExport else { return check(false, "the real exporter is plugged in") }
    var realJob: RecordingShareCache.Job?, realResult: Result<URL, Error>?
    RecordingHooks.exportEdited = { source, edit, completion in
        realJob = RecordingShareCache.starting
        real(source, edit) { result in realResult = result; completion(result) }
    }
    RecordingShareCache.remove(in: store.folder(first.id))
    var finished: Prepared?
    RecordingActions.prepareFile(for: first.id, store: store) { finished = $0 }
    check(waitUntil(60) { finished != nil } && realJob != nil && realJob?.fraction == 1 && (try? finished?.get())?.url == kept,
          "the real exporter reports how far it is to the pill, up to done")
    RecordingShareCache.remove(in: store.folder(first.id))
    realJob = nil; realResult = nil
    var stoppedReal: Prepared?
    RecordingActions.prepareFile(for: first.id, store: store) { stoppedReal = $0 }
    RecordingShareCache.cancelAll()
    var realCancelled = false
    if waitUntil(60, { realResult != nil }), case .failure(let error)? = realResult { realCancelled = isCancelled(error) }
    check(cancelled(stoppedReal) && realCancelled && !FileManager.default.fileExists(atPath: kept.path),
          "Cancel stops the real exporter, and nothing is kept")

    // An export made without keeping it (Copy Without Sound) shows in the pill, and Cancel stops it too.
    var calls = 0, muted: Result<URL, Error>?
    var withoutSound = pointer
    withoutSound.mutesMicrophone = true
    guard let recording = store.videoURL(for: first.id) else { return check(false, "the recording's file is in history") }
    real(recording, withoutSound) { calls += 1; muted = $0 }
    check(RecordingShareCache.isExporting && waitUntil { RecordingShareCache.pillForTesting?.isVisibleForTesting == true },
          "an export of a recording made without keeping it shows in the pill")
    RecordingShareCache.pillForTesting?.cancelForTesting()
    var mutedCancelled = false
    if case .failure(let error)? = muted { mutedCancelled = isCancelled(error) }
    check(mutedCancelled && calls == 1 && !RecordingShareCache.isExporting && waitUntil(2) { calls > 1 } == false,
          "and Cancel stops it, once")
}

/// Each way a recording leaves NeatShot without the editor, with the real exporters: the camera recorded beside the
/// video is in the delivered file's pixels, which are the recording's size and, for a video, its frame rate. Copy,
/// Save to Folder, Save As, a drag's file promise, a share link's file, a GIF, and Copy and Save to Folder at stop.
private func runRecordingCameraPixelChecks() throws {
    let store = TestEnv.store("recordings-camera-pixels")
    let settings = TestEnv.settings
    let previousFolder = settings.recordingFolder, previousLibrary = RecordingServices.library
    let previousCopies = settings.recordingCopiesToClipboard, previousSaves = settings.recordingSavesToFolder
    defer {
        settings.recordingFolder = previousFolder; RecordingServices.library = previousLibrary
        settings.recordingCopiesToClipboard = previousCopies; settings.recordingSavesToFolder = previousSaves
    }
    let folder = TestEnv.temporary.appendingPathComponent("Camera Pixel Recordings", isDirectory: true)
    settings.recordingFolder = folder
    guard RecordingHooks.exportEdited != nil, RecordingHooks.exportGIF != nil else { return check(false, "the real exporters are plugged in") }

    // A gray screen recorded at 120 fps, and a magenta camera beside it in a circle on the right.
    let size = CGSize(width: 320, height: 180)
    let gray = CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1), magenta = CGColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
    let source = RecordingEvents.Source(kind: .display, frame: .init(x: 0, y: 0, width: 320, height: 180), scale: 1,
                                        videoSize: .init(width: 320, height: 180), displayID: 1, windowID: nil, app: nil)
    var events = RecordingEvents(duration: 1, framesPerSecond: 120, source: source, inVideo: .init(cursor: false, clicks: false, keys: false, camera: false),
                                 shows: .init(cursor: false, clicks: false, keys: false, camera: true))
    events.camera = .init(file: RecordingCameraWriter.fileName, size: .init(width: 160, height: 90), mirrored: true, shape: .circle,
                          frame: .init(x: 200, y: 40, width: 100, height: 100), cornerRadius: 0.5)
    let eventsFile = TestEnv.temporary.appendingPathComponent("camera-pixels-\(UUID().uuidString).json")
    try events.write(to: eventsFile)
    var recorded = result(try makeSolidVideo(gray, seconds: 1, fps: 120, size: size), duration: 1, microphone: false)
    recorded.edit = RecordingResult.startingEdit(events: events)
    recorded.eventsURL = eventsFile
    recorded.cameraURL = try makeSolidVideo(magenta, seconds: 1, fps: 30, size: CGSize(width: 160, height: 90))
    let entry = try store.addRecording(recorded, title: "Camera pixels", sourceApp: nil)
    RecordingServices.library = store
    guard let original = store.videoURL(for: entry.id), store.cameraURL(entry.id) != nil, store.entry(entry.id)?.videoEdit?.bubble?.shows == true else {
        return check(false, "history keeps the recording, its camera and the edit that draws it")
    }
    let inBubble = CGPoint(x: 250, y: 90), outside = CGPoint(x: 60, y: 90)
    func isMagenta(_ c: [Double]?) -> Bool { c.map { $0[0] > 0.75 && $0[1] < 0.3 && $0[2] > 0.75 } ?? false }
    func isGray(_ c: [Double]?) -> Bool { c.map { $0.allSatisfy { abs($0 - 0.5) < 0.12 } } ?? false }
    let raw = videoFrame(original, at: 0.5)
    check(isGray(color(raw, at: inBubble)) && isGray(color(raw, at: outside)), "the recording as captured has no camera in it")

    /// The file has the camera where its bubble is and the screen elsewhere, at the recording's size and frame rate.
    func checkDelivered(_ url: URL?, _ how: String) {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return check(false, "\(how) delivers a file") }
        let frame = videoFrame(url, at: 0.5)
        check(url != original && isMagenta(color(frame, at: inBubble)) && isGray(color(frame, at: outside)),
              "\(how) delivers the recording with the camera's pixels drawn in")
        let video = videoTrack(url)
        check(video?.size == size && (video?.framesPerSecond ?? 0) > 100, "\(how) delivers the recording's size, at its 120 fps")
    }
    func fresh() { RecordingShareCache.remove(in: store.folder(entry.id)) }
    func newFiles(in folder: URL, extension ext: String, besides earlier: Set<URL>) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == ext && !earlier.contains($0) }
    }
    func pasted() -> URL? { (NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL])?.first }

    fresh()
    var copied: Error?? = nil
    NSPasteboard.general.clearContents()
    RecordingActions.copy(entry.id, store: store, settings: settings) { copied = .some($0) }
    check(waitUntil(60) { copied != nil } && { if case .some(.none) = copied { return true }; return false }(), "Copy finishes with the real exporter")
    checkDelivered(pasted(), "Copy")

    fresh()
    var saved: Result<URL, Error>?
    RecordingActions.saveToFolder(entry.id, store: store, settings: settings) { saved = $0 }
    check(waitUntil(60) { saved != nil }, "Save to Folder finishes with the real exporter")
    checkDelivered(try? saved?.get(), "Save to Folder (also the quick overlay's Save)")

    fresh()
    var chosen: Result<URL, Error>?
    RecordingActions.save(entry.id, to: TestEnv.temporary.appendingPathComponent("Camera Chosen.mp4"), store: store) { chosen = $0 }
    check(waitUntil(60) { chosen != nil }, "Save As finishes with the real exporter")
    checkDelivered(try? chosen?.get(), "Save As")

    fresh()
    if let promise = QuickDrag.pasteboardWriter(for: entry.id, store: store, settings: settings) as? NSFilePromiseProvider, let delegate = promise.delegate {
        let dropped = TestEnv.temporary.appendingPathComponent("camera-drop-\(UUID().uuidString).mp4")
        var written: Error?? = nil
        delegate.filePromiseProvider(promise, writePromiseTo: dropped) { error in DispatchQueue.main.async { written = .some(error) } }
        check(waitUntil(60) { written != nil } && { if case .some(.none) = written { return true }; return false }(),
              "a drag's file promise is written with the real exporter")
        checkDelivered(dropped, "a drag (the quick overlay's and History's)")
    } else { check(false, "a drag of a recording with its camera beside it promises its file") }

    fresh()
    var payload: Result<SharePayload, Error>?
    Sharing.prepare(.capture(entry.id), store: store, settings: settings) { payload = $0 }
    check(waitUntil(60) { payload != nil }, "a share link's file is prepared with the real exporter")
    checkDelivered((try? payload?.get())?.file.url, "a share link (and AirDrop, Mail)")

    // At stop, as Settings › Recording's after-recording actions.
    let coordinator = RecordingCoordinator(settings: settings)
    fresh()
    NSPasteboard.general.clearContents()
    coordinator.copyRecording(entry.id, settings)
    check(waitUntil(60) { pasted() != nil }, "Copy at stop finishes with the real exporter")
    checkDelivered(pasted(), "Copy at stop")
    fresh()
    let before = Set(newFiles(in: folder, extension: "mp4", besides: []))
    coordinator.saveRecording(entry.id, settings)
    check(waitUntil(60) { newFiles(in: folder, extension: "mp4", besides: before).count == 1 }, "Save to Folder at stop finishes with the real exporter")
    checkDelivered(newFiles(in: folder, extension: "mp4", besides: before).first, "Save to Folder at stop")

    // A GIF made from history draws the camera too, at the recording's size.
    RecordingActions.makeGIF(entry.id, save: true, store: store, settings: settings)
    check(waitUntil(60) { !newFiles(in: folder, extension: "gif", besides: []).isEmpty }, "a GIF made from history is saved with the real exporter")
    if let gif = newFiles(in: folder, extension: "gif", besides: []).first, let image = CGImageSourceCreateWithURL(gif as CFURL, nil),
       let frame = CGImageSourceCreateImageAtIndex(image, CGImageSourceGetCount(image) / 2, nil) {
        check(isMagenta(color(frame, at: inBubble)) && isGray(color(frame, at: outside)) && CGSize(width: frame.width, height: frame.height) == size,
              "a GIF made from history has the camera's pixels drawn in, at the recording's size")
    } else { check(false, "a GIF made from history can be read") }

    // How a hand-off is encoded: at the frame rate it was recorded at.
    for fps in [120, 60, 30] {
        let probe = TestEnv.temporary.appendingPathComponent("share-settings-\(fps)", isDirectory: true)
        try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: true)
        var probeEvents = events
        probeEvents.framesPerSecond = fps
        try probeEvents.write(to: probe.appendingPathComponent(RecordingEvents.fileName))
        let shared = RecordingHooks.shareSettings(for: probe.appendingPathComponent(CaptureStore.videoFileName))
        check(shared.framesPerSecond == fps && shared.resolution == .original, "a recording made at \(fps) fps is handed out at \(fps) fps, at its own size")
    }
}

/// A solid H.264 MP4 of `size`, `seconds` long at `fps`.
private func makeSolidVideo(_ color: CGColor, seconds: Double, fps: Int, size: CGSize) throws -> URL {
    let url = TestEnv.temporary.appendingPathComponent("solid-" + UUID().uuidString + ".mp4")
    let width = Int(size.width), height = Int(size.height)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                         AVVideoWidthKey: width, AVVideoHeightKey: height])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height])
    writer.add(input)
    check(writer.startWriting(), "the solid test video writer starts")
    writer.startSession(atSourceTime: .zero)
    for index in 0..<Int(seconds * Double(fps)) {
        while !input.isReadyForMoreMediaData { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        guard let buffer else { throw CaptureError.imageUnavailable }
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.setFillColor(color)
        context.fill(CGRect(origin: .zero, size: size))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps)))
    }
    input.markAsFinished()
    var finished = false
    writer.finishWriting { finished = true }
    check(waitUntil { finished } && writer.status == .completed, "the solid test video is written")
    return url
}

/// The video's frame at `seconds`, exactly.
private func videoFrame(_ url: URL, at seconds: Double) -> CGImage? {
    final class Frame: @unchecked Sendable { var image: CGImage? }
    let frame = Frame()
    let done = DispatchSemaphore(value: 0)
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    generator.generateCGImageAsynchronously(for: CMTime(seconds: seconds, preferredTimescale: 600)) { image, _, _ in
        frame.image = image
        done.signal()
    }
    return done.wait(timeout: .now() + 20) == .success ? frame.image : nil
}

/// The size (the preferred transform applied) and frame rate of the video's picture.
private func videoTrack(_ url: URL) -> (size: CGSize, framesPerSecond: Float)? {
    var loaded: (size: CGSize, framesPerSecond: Float)??
    Task { @MainActor in
        guard let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let (natural, transform, rate) = try? await track.load(.naturalSize, .preferredTransform, .nominalFrameRate) else { loaded = .some(nil); return }
        let shown = natural.applying(transform)
        loaded = .some((CGSize(width: abs(shown.width), height: abs(shown.height)), rate))
    }
    return waitUntil(20) { loaded != nil } ? loaded ?? nil : nil
}

/// The sRGB color (0…1) of `image`'s pixel at `point`, counted from the top left.
private func color(_ image: CGImage?, at point: CGPoint) -> [Double]? {
    guard let image, let pixel = image.cropping(to: CGRect(x: Int(point.x), y: Int(point.y), width: 1, height: 1)),
          let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = context.data else { return nil }
    context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    return (0..<3).map { Double(bytes[$0]) / 255 }
}

private func runRecordingHistoryChecks() throws {
    func entry(_ title: String, kind: CaptureKind, duration: TimeInterval? = nil, bytes: Int, ago: TimeInterval) -> CaptureEntry {
        CaptureEntry(id: UUID(), title: title, createdAt: Date().addingTimeInterval(-ago), updatedAt: Date(), pixelWidth: 1792, pixelHeight: 1008,
                     recognizedText: "", kind: kind, annotationCount: 0, sourceApp: nil, qrCount: kind == .recording ? 0 : nil, byteCount: bytes,
                     frameCount: nil, duration: duration, mediaFile: kind == .recording ? CaptureStore.videoFileName : nil)
    }
    let checklist = entry("Launch checklist", kind: .recording, duration: 192, bytes: 42_700_000, ago: 86_400)
    let kanban = entry("Kanban drag", kind: .recording, duration: 96, bytes: 18_400_000, ago: 60)
    let settingsDemo = entry("Settings demo", kind: .recording, duration: 18, bytes: 3_100_000, ago: 240)
    let shot = entry("Settings page", kind: .area, bytes: 900_000, ago: 360)
    let all = [kanban, settingsDemo, shot, checklist]
    let filtered = LibraryViewController.filtered(all, filter: .recordings, range: .anyTime, pinned: [])
    check(filtered.map(\.id) == [kanban.id, settingsDemo.id, checklist.id], "the Recordings filter shows only recordings")
    check(!LibraryViewController.filtered(all, filter: .area, range: .anyTime, pinned: []).contains { $0.isRecording },
          "recordings aren't listed as area screenshots")
    check(LibraryViewController.counts(all, pinned: [])[.recordings] == 3 && LibraryViewController.Filter.types.contains(.recordings),
          "the sidebar counts recordings as their own type")
    check(LibraryViewController.sorted(all, by: .duration).map(\.id) == [checklist.id, kanban.id, settingsDemo.id, shot.id],
          "sorting by duration lists the longest recording first, screenshots last")
    check(LibraryViewController.sorted(all, by: .size).first?.id == checklist.id, "sorting by size works for recordings")
    check(LibraryViewController.badge(for: kanban)?.stringValue == "01:36", "a recording shows its duration as its badge")
    check(LibraryViewController.typeBadge(for: kanban) == "MP4" && LibraryViewController.durationBadge(for: kanban) == "01:36",
          "a recording's History thumbnail shows MP4 at the top and its duration at the bottom")
    var gif = kanban
    gif.mediaFile = CaptureStore.gifFileName
    check(LibraryViewController.badge(for: gif)?.stringValue == "GIF · 01:36", "a GIF recording says so in its badge")
    check(LibraryViewController.typeBadge(for: gif) == "GIF" && LibraryViewController.durationBadge(for: shot) == nil,
          "a GIF's History thumbnail says GIF; a screenshot shows no duration")
    let rows = LibraryInspector.recordingRows(checklist, pinned: false)
    check(rows.contains { $0.0 == L("Duration") && $0.1 == "03:12" } && rows.contains { $0.0 == L("Sound") } && !rows.contains { $0.0 == L("Annotations") },
          "the inspector shows a recording's duration and sound instead of annotations")

    // The history page with recordings, in both looks.
    let suite = "ENShotTests-recordings-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    let hotKeys = HotKeyManager(settings: settings)
    defer { hotKeys.unregisterAll() }
    let store = TestEnv.store("recordings-history")
    let long = try addRecording(store, title: "Launch checklist", seconds: 3)
    _ = try addRecording(store, title: "Kanban drag and copy", seconds: 2)
    try store.save(TestEnv.document(title: "Settings page"))
    let guides = TestEnv.temporary.appendingPathComponent("recordings-guides", isDirectory: true)
    let main = MainWindowController(store: store, settings: settings, hotKeys: hotKeys, tutorialsDirectory: guides)
    waitForHistory(main.index)
    let window = main.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    var editorWarmUps = 0
    let savedEditorWarmUp = RecordingServices.warmUpEditor
    RecordingServices.warmUpEditor = { editorWarmUps += 1 }
    defer { RecordingServices.warmUpEditor = savedEditorWarmUp }
    main.select(.library)
    let library = main.library
    library.setFilter(.area)
    window.contentView?.layoutSubtreeIfNeeded()
    // History opens on All, which shows the recordings: count only from when it shows screenshots alone.
    editorWarmUps = 0
    for mode in [LibraryViewController.ViewMode.grid, .list] { library.setViewMode(mode); window.contentView?.layoutSubtreeIfNeeded() }
    check(editorWarmUps == 0, "History showing only screenshots doesn't ready the video editor (\(editorWarmUps))")
    library.setFilter(.recordings)
    library.setSort(.duration)
    check(library.visibleEntries.map(\.title) == ["Launch checklist", "Kanban drag and copy"], "History filters recordings and sorts them by duration")
    // A recording on show may be opened next.
    for mode in [LibraryViewController.ViewMode.list, .grid] {
        editorWarmUps = 0
        library.setViewMode(mode)
        window.contentView?.layoutSubtreeIfNeeded()
        check(editorWarmUps > 0, "History showing recordings in the \(mode) readies the editor's drawing")
    }
    library.setSelection([long.id])
    for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
        window.appearance = NSAppearance(named: appearance)
        library.setViewMode(.grid)
        try snapshot(window: window, name: "rec-lib-history-grid-" + look)
        library.setViewMode(.list)
        try snapshot(window: window, name: "rec-lib-history-list-" + look)
    }
    let menu = library.contextMenu(for: [long.id])
    check(menu.items.contains { $0.title == L("Copy Video") } && !menu.items.contains { $0.title == L("Pin to Screen") },
          "a recording's context menu offers video actions, not screenshot ones")
    library.setSort(.newest)
    library.setFilter(.all)
    window.close()
}

// MARK: - Quick overlay

private func runRecordingOverlayChecks() throws {
    let store = TestEnv.store("recordings-overlay")
    let settings = TestEnv.settings
    let previousAutoHide = settings.overlayAutoHide
    defer { settings.overlayAutoHide = previousAutoHide }
    settings.overlayAutoHide = 0
    let shot = try TestEnv.document(title: "Settings page")
    try store.save(shot)
    let demo = try addRecording(store, title: "Settings demo", seconds: 1)
    let kanban = try addRecording(store, title: "Kanban drag and copy", seconds: 3)

    let previousShareClient = Sharing.client
    Sharing.client = ShareClient(server: URL(string: "https://share.neatshot.app")!, secrets: MemorySecrets())
    defer { Sharing.client = previousShareClient }
    let panel = QuickCapturePanel(store: store, settings: settings)
    defer { panel.hide() }
    panel.presentRecording(kanban)
    check(panel.itemIDsForTesting == [kanban.id] && panel.videoCardForTesting.isHidden == false, "a finished recording shows as a video card")
    let card = panel.videoCardForTesting
    for identifier in ["quick.video.copy", "quick.video.save", "quick.video.edit", "quick.video.gif", "quick.video.more", "quick.video.close",
                       "quick.video.link"] {
        check(card.descendant(identifier, as: NSView.self) != nil, "the video card has \(identifier)")
    }
    // Copy Link sits on the poster beside Close, and the poster shows the link's upload while it lasts.
    let link = card.descendant("quick.video.link", as: NSView.self), close = card.descendant("quick.video.close", as: NSView.self)
    check(link.map { $0.frame.maxX < (close?.frame.minX ?? 0) && $0.frame.midY == close?.frame.midY } == true
          && link?.toolTip?.hasSuffix("⌘L") == true, "Copy Link sits beside Close, with its hover key")
    let upload = card.descendant("share.upload.badge", as: NSView.self)
    check(upload?.isHidden == true, "no upload shows on the poster while nothing uploads")
    Sharing.setUploadProgressForTesting(0.4, for: kanban.id)
    card.layoutSubtreeIfNeeded()
    let poster = panel.videoCardForTesting.descendant("quick.video.link", as: NSView.self)?.frame ?? .zero
    check(upload?.isHidden == false && upload.map { $0.frame.maxX < poster.minX && $0.frame.minX > 44 } == true,
          "while its link uploads the poster shows how far, clear of the badge and buttons "
          + "(hidden \(upload?.isHidden == true), \(upload?.frame ?? .zero), link \(poster), card \(card.frame))")
    for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
        panel.window?.appearance = NSAppearance(named: appearance)
        try snapshot(panel, name: "rec-lib-quick-card-uploading-" + look)
    }
    Sharing.setUploadProgressForTesting(nil, for: kanban.id)
    check(upload?.isHidden == true, "and goes once it's done")
    check(panel.menu(for: kanban.id).items.map(\.title).contains(L("Copy Video")), "the video card's menu copies the video")
    check(panel.menu(for: kanban.id).items.first { $0.title == L("Copy as GIF") }?.isEnabled == RecordingActions.canMakeGIF,
          "Copy as GIF is available once GIF export is plugged in")

    // Scrubbing makes frames lazily and shows the one under the pointer.
    check(!panel.scrubFramesLoadedForTesting, "no frames are made before the pointer is over the poster")
    panel.scrubForTesting(0.8)
    check(waitUntil { panel.scrubFramesLoadedForTesting }, "moving over the poster makes scrubbing frames in the background")
    let late = panel.scrubImageForTesting
    panel.scrubForTesting(0.05)
    check(late != nil && panel.scrubImageForTesting != nil && panel.scrubImageForTesting !== late, "scrubbing shows the frame under the pointer")

    for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
        panel.window?.appearance = NSAppearance(named: appearance)
        panel.scrubForTesting(nil)
        try snapshot(panel, name: "rec-lib-quick-card-" + look)
        panel.scrubForTesting(0.4)
        try snapshot(panel, name: "rec-lib-quick-scrub-" + look)
    }
    panel.scrubForTesting(nil)

    // A stack of recordings and a screenshot.
    panel.present(shot, copied: false)
    panel.presentRecording(demo)
    panel.presentRecording(kanban)
    check(panel.itemIDsForTesting == [kanban.id, demo.id, shot.id], "recordings and screenshots share the stack")
    check(panel.headerTitleForTesting == L("%d recordings", 2) + " · " + L("1 screenshot"), "the header counts recordings and screenshots")
    check(QuickCapturePanel.headerTitle(recordings: 0, screenshots: 3) == L("%d screenshots", 3)
          && QuickCapturePanel.headerTitle(recordings: 2, screenshots: 0) == L("%d recordings", 2), "the header names what the stack holds")
    for language in ["en", "zh-Hans", "ja"] {
        try withLanguage(language) {
            for (look, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                panel.window?.appearance = NSAppearance(named: appearance)
                // A snapshot hides the panel, and a hidden panel starts a new stack.
                panel.present(shot, copied: false)
                panel.presentRecording(demo)
                panel.presentRecording(kanban)
                try snapshot(panel, name: "rec-lib-quick-stack-\(language)-\(look)")
                check(panel.headerTitleFitsForTesting, "rec-lib-quick-stack-\(language)-\(look): the header shows “\(panel.headerTitleForTesting)” in full")
            }
        }
    }
    // A screenshot brought forward shows the screenshot card again.
    panel.present(shot, copied: false)
    check(panel.videoCardForTesting.isHidden && panel.itemIDsForTesting.first == shot.id, "a screenshot on top shows the screenshot card")

    // Deleting the recording from history removes it from the stack.
    try store.delete(kanban.id)
    check(waitUntil { !panel.itemIDsForTesting.contains(kanban.id) }, "a deleted recording leaves the quick overlay")
}

/// The preparing pill as it looks on screen, alone and with the toasts it meets, composed from the windows where they
/// are into build/tests/share-pill-*.png: in each language, for one video and two, and with a toast shown after it
/// and before it.
private func runRecordingSharePillLookChecks() throws {
    guard let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main else {
        return check(false, "a screen for the pill")
    }
    let visible = screen.visibleFrame
    let region = NSRect(x: (visible.midX - 330).rounded(), y: visible.minY, width: 660, height: 260)
    func settle() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
    /// The bottom HUDs on screen, back to front, drawn where they are over a plain backdrop.
    @discardableResult
    func compose(_ name: String) throws -> [(id: String, frame: NSRect)] {
        settle()
        let windows = NSApp.windows.filter { $0.isVisible && $0 is HUDPanel && $0.alphaValue > 0.01 && $0.frame.intersects(region) }
            .sorted { $0.orderedIndex > $1.orderedIndex }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(region.width * 2), pixelsHigh: Int(region.height * 2),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else { return [] }
        bitmap.size = region.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGradient(starting: NSColor(srgbRed: 0.83, green: 0.86, blue: 0.91, alpha: 1), ending: NSColor(srgbRed: 0.48, green: 0.55, blue: 0.68, alpha: 1))?
            .draw(in: NSRect(origin: .zero, size: region.size), angle: 90)
        NSColor(white: 1, alpha: 0.5).setStroke()
        NSBezierPath.strokeLine(from: NSPoint(x: region.width / 2, y: 0), to: NSPoint(x: region.width / 2, y: region.height))
        for window in windows {
            guard let content = window.contentView, let picture = renderedTestBitmap(of: content) else { continue }
            picture.draw(in: window.frame.offsetBy(dx: -region.minX, dy: -region.minY), from: .zero, operation: .sourceOver,
                         fraction: window.alphaValue, respectFlipped: true, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        try bitmap.representation(using: .png, properties: [:])?.write(to: TestEnv.output.appendingPathComponent(name + ".png"))
        return windows.map { ($0.contentView?.identifier?.rawValue ?? String(describing: type(of: $0.contentView!)), $0.frame) }
    }
    /// The pill's text fields whose text doesn't fit them.
    func clipped(_ window: NSWindow?) -> [String] {
        func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? [] + view.subviews.flatMap(fields) }
        guard let content = window?.contentView else { return ["no pill"] }
        content.layoutSubtreeIfNeeded()
        return fields(content).filter { !$0.isHidden && !$0.stringValue.isEmpty && ($0.cell?.cellSize.width ?? 0) > $0.frame.width + 0.5 }
            .map { "\($0.stringValue) \(Int(($0.cell?.cellSize.width ?? 0).rounded())) in \(Int($0.frame.width))" }
    }
    func describe(_ frames: [(id: String, frame: NSRect)]) -> String {
        frames.map { "\($0.id) \(Int($0.frame.minX - region.minX)),\(Int($0.frame.minY - region.minY)) \(Int($0.frame.width))×\(Int($0.frame.height))" }
            .joined(separator: "; ")
    }
    func overlaps(_ frames: [(id: String, frame: NSRect)]) -> [String] {
        frames.indices.flatMap { i in frames.indices.filter { $0 > i && frames[i].frame.intersects(frames[$0].frame) }.map { frames[i].id + " × " + frames[$0].id } }
    }
    Toast.hide()

    for language in ["en", "ja", "zh-Hans", "zh-Hant"] {
        try withLanguage(language) {
            for count in [1, 2] {
                let pill = RecordingSharePill(cancel: {})
                pill.show(fraction: 0.42, count: count)
                let frames = try compose("share-pill-\(language)-\(count)")
                let frame = pill.frameForTesting ?? .zero
                check(clipped(pill.window).isEmpty && abs(frame.midX - visible.midX) <= 1 && frame.minY == visible.minY + 72,
                      "the preparing pill fits what it says in \(language), for \(count) video(s), centered near the bottom (\(describe(frames)); "
                      + "clipped: \(clipped(pill.window)))")
                // Every frame drawn, the file being finished (its index moved to the front): it says so, the bar sweeping.
                pill.show(fraction: 1, count: count)
                try compose("share-pill-\(language)-\(count)-finishing")
                let finishing = pill.frameForTesting ?? .zero
                check(pill.percentForTesting == L("Finishing…") && pill.isSweepingForTesting && clipped(pill.window).isEmpty
                      && finishing.width <= 480 && abs(finishing.midX - frame.midX) <= 1,
                      "at 1 the preparing pill says it's finishing in \(language), for \(count) video(s), its bar sweeping, still centered "
                      + "(\(Int(finishing.width)) wide; clipped: \(clipped(pill.window)))")
                pill.show(fraction: 0.42, count: count)
                check(!pill.isSweepingForTesting && pill.percentForTesting == NumberFormatter.localizedString(from: NSNumber(value: 0.42), number: .percent),
                      "and below 1 it shows how far again")
                pill.hide()
            }
        }
    }

    let pill = RecordingSharePill(cancel: {})
    defer { pill.hide(); Toast.hide() }
    // From one video to two and back, it stays centered where it is.
    pill.show(fraction: 0.1, count: 1)
    let single = pill.frameForTesting ?? .zero
    pill.show(fraction: 0.3, count: 2)
    let double = pill.frameForTesting ?? .zero
    pill.show(fraction: 0.5, count: 1)
    check(abs(double.midX - single.midX) <= 1 && double.minY == single.minY && pill.frameForTesting == single && clipped(pill.window).isEmpty,
          "the pill keeps its place, centered, as the number of videos changes (\(single) / \(double))")

    // A toast after the pill (another copy finished) goes above it; the pill after a toast goes above that.
    Toast.show(L("Video Copied"), detail: "4.2 MB", symbol: "doc.on.doc")
    let after = try compose("share-pill-toast-after")
    let toastAfter = after.first { $0.id != "recording.share.progress" }?.frame, pillAfter = pill.frameForTesting
    check(overlaps(after).isEmpty && toastAfter.map { toast in pillAfter.map { toast.minY >= $0.maxY } ?? false } == true && pillAfter == single,
          "a toast shown while the pill is there goes just above it, and the pill stays (\(describe(after)))")
    pill.hide()
    Toast.hide()
    Toast.show(L("Video Copied"), detail: "4.2 MB", symbol: "doc.on.doc")
    pill.show(fraction: 0.2, count: 1)
    let before = try compose("share-pill-toast-before")
    check(overlaps(before).isEmpty && (pill.frameForTesting?.minY ?? 0) > visible.minY + 72 + 40,
          "the pill shown while a toast is there goes just above it (\(describe(before)))")
    pill.hide()
    Toast.hide()

    // A link's upload pill that comes where the pill is: the pill moves above it as it next updates, and a toast
    // then goes above both.
    pill.show(fraction: 0.3, count: 1)
    let upload = HUDPanel(size: NSSize(width: 360, height: 44), level: .statusBar)
    let uploadView = HUDView()
    uploadView.cornerRadius = 22
    uploadView.identifier = NSUserInterfaceItemIdentifier("share.progress")
    upload.contentView = uploadView
    upload.setFrame(NSRect(x: (visible.midX - 180).rounded(), y: visible.minY + 72, width: 360, height: 44), display: true)
    upload.orderFrontRegardless()
    defer { upload.orderOut(nil) }
    pill.show(fraction: 0.35, count: 1)
    Toast.show(L("Video Copied"), detail: "4.2 MB", symbol: "doc.on.doc")
    let stacked = try compose("share-pill-upload-toast")
    check(overlaps(stacked).isEmpty && (pill.frameForTesting?.minY ?? 0) >= upload.frame.maxY + 8,
          "the pill moves above a link's upload pill that came where it was, and a toast goes above both (\(describe(stacked)))")
    upload.orderOut(nil)
}
