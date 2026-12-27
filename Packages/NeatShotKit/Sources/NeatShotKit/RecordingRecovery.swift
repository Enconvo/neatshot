import AVFoundation
import Cocoa

/// A recording left behind when NeatShot quit or crashed while recording, made playable again.
struct RecoveredRecording {
    var result: RecordingResult
    var title: String
    var sourceApp: String?
    var startedAt: Date
    var format: RecordingFormat
    /// The in-progress folder holding the file; removed by `RecordingRecovery.finished` or `discard`.
    var folder: URL
}

extension Notification.Name {
    /// Posted on main after launch when unfinished recordings were found; `object` is `[RecoveredRecording]`.
    static let recordingsRecovered = Notification.Name("ENShot.recordingsRecovered")
}

/// Recordings are written into Recordings-in-progress/<uuid>/ as fragmented MP4s. At launch, leftovers are made
/// playable and offered to the user; anything without a playable video is deleted.
enum RecordingRecovery {
    static let videoFileName = "recording.mp4"
    static let infoFileName = "recording.json"
    static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ENShot/Recordings-in-progress", isDirectory: true)

    /// Written when a recording starts, so a recovered file keeps its title and source.
    struct Info: Codable {
        var title: String
        var sourceApp: String?
        var startedAt: Date
        var format: RecordingFormat
        var hasMicrophone: Bool
        var hasSystemAudio: Bool
    }

    /// Recordings found at launch that the user hasn't decided about yet (main thread).
    private(set) static var pending: [RecoveredRecording] = []

    /// The launch call (main.swift): recovered recordings are added to history and announced by the recording HUD,
    /// whose Delete removes them again. A recording that can't be added stays pending for the next launch.
    static func run() {
        NotificationCenter.default.addObserver(forName: .recordingsRecovered, object: nil, queue: .main) { _ in
            for recording in takePending() {
                guard let entry = try? RecordingServices.library.addRecording(recording.result, title: recording.title,
                                                                              sourceApp: recording.sourceApp) else { continue }
                finished(recording.result.fileURL)
                RecordingCoordinator.shared.showRecovered(entryID: entry.id, duration: recording.result.duration) {
                    _ = CaptureActions.delete(entry.id)
                }
            }
        }
        recoverAtLaunch()
    }

    /// Called once at launch: scans in the background, then posts `.recordingsRecovered` when something was found.
    static func recoverAtLaunch(directory: URL = directory) {
        DispatchQueue.global(qos: .utility).async {
            let found = scan(directory: directory)
            guard !found.isEmpty else { return }
            DispatchQueue.main.async {
                pending += found
                NotificationCenter.default.post(name: .recordingsRecovered, object: found)
            }
        }
    }

    /// Takes the recordings found at launch, for a prompt shown after the notification was posted.
    static func takePending() -> [RecoveredRecording] {
        defer { pending = [] }
        return pending
    }

    /// Recovers every leftover folder except those of running recordings; deletes the unplayable ones. Blocking.
    static func scan(directory: URL = directory) -> [RecoveredRecording] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return folders.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { folder in
                guard !ScreenRecorder.isActive(folder) else { return nil }
                guard let recovered = recover(folder: folder) else {
                    try? FileManager.default.removeItem(at: folder)
                    return nil
                }
                return recovered
            }
            .sorted { $0.startedAt < $1.startedAt }
    }

    /// Makes the folder's video playable: an unfinished fragmented file is rewritten into a regular MP4.
    /// nil when there is no video with a duration. Blocking.
    static func recover(folder: URL) -> RecoveredRecording? {
        let url = folder.appendingPathComponent(videoFileName)
        guard FileManager.default.fileExists(atPath: url.path), var media = inspect(url) else { return nil }
        let info = (try? Data(contentsOf: folder.appendingPathComponent(infoFileName))).flatMap { try? JSONDecoder().decode(Info.self, from: $0) }
        // Rewriting gives the file a complete index; when that fails the fragmented file still plays.
        let rewritten = folder.appendingPathComponent("recovered.mp4")
        try? FileManager.default.removeItem(at: rewritten)
        if passthroughCopy(url, to: rewritten), let check = inspect(rewritten), check.duration > 0 {
            _ = try? FileManager.default.replaceItemAt(url, withItemAt: rewritten)
            media = check
        }
        try? FileManager.default.removeItem(at: rewritten)
        // Audio tracks are written microphone first, then system sound.
        let plannedMicrophone = info?.hasMicrophone ?? false, plannedSystem = info?.hasSystemAudio ?? false
        let hasMicrophone = plannedMicrophone && media.audioTracks >= 1
        let hasSystemAudio = plannedSystem && media.audioTracks >= (plannedMicrophone ? 2 : 1)
        // Written as the recording ended; a recording cut short by a crash has what was saved of them every two seconds.
        let events = folder.appendingPathComponent(RecordingEvents.fileName)
        if !FileManager.default.fileExists(atPath: events.path),
           let saved = RecordingEventJournal.events(at: folder.appendingPathComponent(RecordingEventJournal.fileName), duration: media.duration) {
            try? saved.write(to: events)
        }
        // The camera beside it plays as its fragments were written; it isn't rewritten, which could move it in time.
        let camera = folder.appendingPathComponent(RecordingCameraWriter.fileName)
        let cameraMedia = FileManager.default.fileExists(atPath: camera.path) ? inspect(camera) : nil
        if cameraMedia == nil { try? FileManager.default.removeItem(at: camera) }
        if let cameraMedia, var saved = RecordingEvents.load(from: events), saved.camera == nil, !saved.inVideo.camera {
            saved.camera = RecordingEvents.Camera(file: RecordingCameraWriter.fileName, size: .init(width: cameraMedia.pixelSize.width, height: cameraMedia.pixelSize.height),
                                                  mirrored: true, shape: nil, frame: nil)
            try? saved.write(to: events)
        }
        let eventsURL = FileManager.default.fileExists(atPath: events.path) ? events : nil
        let result = RecordingResult(fileURL: url, duration: media.duration, pixelSize: media.pixelSize, hasMicrophone: hasMicrophone,
                                     hasSystemAudio: hasSystemAudio, stopReason: .failed(L("NeatShot quit before the recording was finished.")),
                                     eventsURL: eventsURL,
                                     edit: RecordingResult.startingEdit(events: eventsURL.flatMap(RecordingEvents.load(from:))),
                                     cameraURL: cameraMedia == nil ? nil : camera)
        return RecoveredRecording(result: result, title: info?.title ?? L("Recovered Recording"), sourceApp: info?.sourceApp,
                                  startedAt: info?.startedAt ?? (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date(),
                                  format: info?.format ?? .video, folder: folder)
    }

    /// Removes the in-progress folder of a recording that is now in history (after `RecordingLibrary.addRecording`
    /// moved its file) or was converted into a GIF. Does nothing for files outside Recordings-in-progress.
    static func finished(_ fileURL: URL, directory: URL = directory) {
        let folder = fileURL.deletingLastPathComponent().standardizedFileURL
        guard folder.deletingLastPathComponent().path == directory.standardizedFileURL.path, !ScreenRecorder.isActive(folder) else { return }
        try? FileManager.default.removeItem(at: folder)
        pending.removeAll { $0.folder.standardizedFileURL == folder }
    }

    /// Deletes a recovered recording the user doesn't want.
    static func discard(_ recording: RecoveredRecording) {
        try? FileManager.default.removeItem(at: recording.folder)
        pending.removeAll { $0.folder.standardizedFileURL == recording.folder.standardizedFileURL }
    }

    struct Media {
        var duration: TimeInterval
        var pixelSize: CGSize
        var audioTracks: Int
    }

    /// Duration, frame size and audio tracks of a video file; nil without a video track or a duration. Blocking.
    static func inspect(_ url: URL) -> Media? {
        let box = Box<Media?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            defer { done.signal() }
            let asset = AVURLAsset(url: url)
            guard let video = try? await asset.loadTracks(withMediaType: .video).first,
                  let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0 else { return }
            let size = (try? await video.load(.naturalSize)) ?? .zero
            let audio = (try? await asset.loadTracks(withMediaType: .audio).count) ?? 0
            box.value = Media(duration: duration.seconds, pixelSize: size, audioTracks: audio)
        }
        done.wait()
        return box.value
    }

    private static func passthroughCopy(_ source: URL, to destination: URL) -> Bool {
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetPassthrough) else { return false }
        export.outputURL = destination
        export.outputFileType = .mp4
        let done = DispatchSemaphore(value: 0)
        export.exportAsynchronously { done.signal() }
        // A passthrough copy is quick; a stuck export must not hang launch recovery forever.
        if done.wait(timeout: .now() + 120) == .timedOut { export.cancelExport(); return false }
        return export.status == .completed
    }

    private final class Box<Value>: @unchecked Sendable {
        var value: Value
        init(_ value: Value) { self.value = value }
    }
}
