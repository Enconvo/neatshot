import AVFoundation
import Cocoa
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

// Exports a recording as MP4 (trimmed and cut, resized, re-timed, with sound tracks muted, drawn with its look and
// zooms) or as an animated GIF. All work runs off the main thread; progress and completion are called on main.
// The source file is never changed.

/// The output size, by the shorter side of the picture. Never larger than the recording.
enum VideoResolution: String, CaseIterable {
    case original, hd1080, hd720, sd480

    var shortSide: Int? {
        switch self {
        case .original: nil
        case .hd1080: 1080
        case .hd720: 720
        case .sd480: 480
        }
    }
}

/// How an export is encoded. Which sound is kept, and the trim, come from the `VideoEdit`.
struct VideoExportSettings: Equatable {
    var format: RecordingFormat = .video
    var resolution: VideoResolution = .original
    var framesPerSecond = 30
    var quality: VideoQuality = .standard
    var codec: VideoCodec = .h264
    /// An HDR recording exported in HDR (HEVC, BT.2020 with the PQ curve) instead of brought into standard range.
    var keepsHDR = false

    static let frameRates = [120, 60, 30, 15]
    /// The rates offered for a recording made at `recorded` fps: 120 only for one made at 120.
    static func frameRates(recorded: Double) -> [Int] { recorded > 90 ? frameRates : frameRates.filter { $0 <= 60 } }
    /// The frame rate a video export starts at: 60 when the picture moves between the recording's frames (zooms, a drawn
    /// pointer and rings are worked out for each frame; a sped-up part has more recorded frames than it shows), else
    /// the recording's own.
    static func frameRate(recorded: Double, moves: Bool) -> Int { moves || recorded > 45 ? 60 : 30 }
    /// GIF frame delays are counted in hundredths of a second and many viewers slow down anything faster.
    static let gifMaxFramesPerSecond = 30

    var fileExtension: String { format == .gif ? "gif" : "mp4" }
}

/// The two sound tracks of a recording.
enum RecordingAudioRole: Equatable {
    case microphone, systemAudio

    /// Track names the recorder writes so the editor can tell the tracks apart (`AVAssetWriterInput.metadata`).
    var trackName: String { self == .microphone ? "NeatShot Microphone" : "NeatShot System Audio" }

    /// Metadata to give the recorder's audio `AVAssetWriterInput` of this role.
    var trackMetadata: [AVMetadataItem] {
        [AVMetadataIdentifier.quickTimeUserDataTrackName, .commonIdentifierTitle].map { identifier in
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = trackName as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            return item
        }
    }
}

enum VideoExportError: LocalizedError, Equatable {
    case cancelled
    case noVideo
    case wouldOverwriteSource
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: L("The export was cancelled.")
        case .noVideo: L("This file has no video to export.")
        case .wouldOverwriteSource: L("The export can't replace the original recording. Choose another name.")
        case .failed(let reason): reason
        }
    }
}

/// A running export. `cancel()` stops it; the completion then reports `VideoExportError.cancelled`
/// and nothing is left at the destination.
final class VideoExportTask: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handlers: [() -> Void] = []

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func cancel() {
        lock.lock()
        guard !cancelled else { lock.unlock(); return }
        cancelled = true
        let run = handlers; handlers = []
        lock.unlock()
        run.forEach { $0() }
    }

    /// Runs `body` on cancel (at once when already cancelled), e.g. to stop a pending frame request.
    fileprivate func onCancel(_ body: @escaping () -> Void) {
        lock.lock()
        if cancelled { lock.unlock(); body(); return }
        handlers.append(body)
        lock.unlock()
    }

    fileprivate func checkCancelled() throws { if isCancelled { throw VideoExportError.cancelled } }

    /// Once the work is over, lets go of the handlers and what they hold: the reader, and the pumps with the writer's
    /// inputs. The writer removes its scratch file (from moving an MP4's index to the front) only when it goes.
    fileprivate func ended() {
        lock.lock()
        handlers = []
        lock.unlock()
    }
}

/// What the editor needs to know about a recording file.
struct VideoFileInfo: Equatable {
    var duration: TimeInterval
    /// Display size in pixels (the preferred transform applied).
    var pixelSize: CGSize
    var framesPerSecond: Double
    var byteCount: Int
    /// One role per audio track, in track order.
    var audioRoles: [RecordingAudioRole]
    /// Recorded in HDR (PQ or HLG).
    var isHDR = false

    var hasMicrophone: Bool { audioRoles.contains(.microphone) }
    var hasSystemAudio: Bool { audioRoles.contains(.systemAudio) }
}

extension VideoEdit {
    /// The kept part, in seconds, within a recording of `duration` (at least one hundredth of a second long).
    func keptRange(duration: TimeInterval) -> ClosedRange<TimeInterval> {
        let total = max(0, duration.isFinite ? duration : 0)
        let lower = min(max(0, start.isFinite ? start : 0), max(0, total - 0.01))
        let upper = min(max((end ?? total).isFinite ? (end ?? total) : total, lower + 0.01), max(total, lower + 0.01))
        return lower...upper
    }

    /// The same edit with its trim inside `duration`; an end at the very end reads as nil. Cuts stay inside the
    /// recording, in order and apart, and so do the speed-ups.
    func clamped(duration: TimeInterval) -> VideoEdit {
        let range = keptRange(duration: duration)
        var edit = self
        edit.start = range.lowerBound
        edit.end = range.upperBound >= duration - 0.0005 ? nil : range.upperBound
        var cuts: [VideoCut] = []
        for var cut in self.cuts.filter({ $0.start.isFinite && $0.end.isFinite }).sorted(by: { $0.start < $1.start }) {
            cut.start = max(0, cut.start)
            cut.end = min(max(cut.end, cut.start), max(0, duration))
            guard cut.end - cut.start >= VideoCut.minimumLength - 0.0001 else { continue }
            if let last = cuts.last, cut.start <= last.end { cuts[cuts.count - 1].end = max(last.end, cut.end) } else { cuts.append(cut) }
        }
        edit.cuts = cuts
        edit.speeds = VideoSpeed.normalized(speeds, duration: duration)
        edit.pointerHides = VideoPointerHide.normalized(pointerHides, duration: duration)
        edit.masks = VideoMask.normalized(masks, duration: duration)
        edit.crop = VideoCrop.normalized(crop)
        return edit
    }

    /// Seconds of the exported video: the trimmed range without its cuts, the sped-up parts shorter.
    func keptDuration(of duration: TimeInterval) -> TimeInterval { VideoTimeMap(edit: self, duration: duration).duration }

    /// The cuts inside `range`, in order and merged where they touch.
    func cuts(within range: ClosedRange<TimeInterval>) -> [ClosedRange<TimeInterval>] {
        var result: [ClosedRange<TimeInterval>] = []
        for cut in cuts.filter({ $0.start.isFinite && $0.end.isFinite }).sorted(by: { $0.start < $1.start }) {
            let lower = max(range.lowerBound, cut.start), upper = min(range.upperBound, cut.end)
            guard upper > lower else { continue }
            if let last = result.last, lower <= last.upperBound { result[result.count - 1] = last.lowerBound...max(last.upperBound, upper) }
            else { result.append(lower...upper) }
        }
        return result
    }

    /// Whether the picture differs from the recording's: a look, zooms, a crop or masks, or a drawn pointer, click rings,
    /// keys, camera or captions.
    var changesPicture: Bool {
        !(look?.isPlain ?? true) || !(zooms ?? []).isEmpty || cursor?.shows == true || clicks != nil || keys != nil || bubble?.shows == true
            || !masks.isEmpty || VideoCrop.normalized(crop) != nil || captions?.drawsInExports == true
    }

    /// Whether the video depends on the recorded pointer, clicks, keys and camera (zooms that follow it, a drawn pointer,
    /// rings, click sounds, keys or the camera's bubble).
    var usesEvents: Bool {
        (zooms ?? []).contains { $0.focus == nil } || look?.framing == .followPointer || cursor?.shows == true || clicks != nil || clickSounds || keys != nil || bubble?.shows == true
    }

    /// The edit a recording starts with in history, so what hands it out unedited (Copy, Save, a drag, the GIF made as
    /// it stops) still shows what was recorded as data instead of into the picture: the pointer, when the capture left
    /// it out, unless `showsPointer` is false; and the click rings (in `clickColor`, when given) and keys chosen to show
    /// while recording (`events.shows`) that weren't drawn into it; and the camera recorded beside it, as its bubble
    /// showed. nil when there's nothing to draw. Zooms stay nil, so the editor still makes them on first open.
    static func asRecorded(_ events: RecordingEvents, showsPointer: Bool = true, clickColor: String? = nil) -> VideoEdit? {
        var edit = VideoEdit()
        if !events.inVideo.cursor, !events.cursor.isEmpty {
            edit.cursor = VideoCursorStyle(recorded: events)
            edit.cursor?.shows = showsPointer
        }
        if let clickColor, events.shows?.clicks == true, !events.inVideo.clicks, !events.clicks.isEmpty { edit.clicks = VideoClickStyle(color: clickColor) }
        if events.shows?.keys == true, !events.inVideo.keys, !events.keys.isEmpty { edit.keys = VideoKeysStyle() }
        if let camera = events.camera, !events.inVideo.camera {
            edit.bubble = VideoBubble(recorded: camera, area: CGSize(width: events.source.frame.width, height: events.source.frame.height))
        }
        return edit == VideoEdit() ? nil : edit
    }

    /// Nothing trimmed, cut, sped up, muted or drawn differently.
    var isIdentity: Bool {
        start <= 0 && end == nil && !mutesMicrophone && !mutesSystemAudio && cuts.isEmpty && speeds.isEmpty && !changesPicture && !clickSounds && !changesSound
    }

    func mutes(_ role: RecordingAudioRole) -> Bool { role == .microphone ? mutesMicrophone : mutesSystemAudio }
}

enum VideoExport {
    /// Includes completion callbacks and follow-up media writes, so ordinary Quit cannot interrupt an export.
    static func whenIdle(_ completion: @escaping () -> Void) { MediaWork.whenIdle(completion) }

    // MARK: Inspecting

    /// Reads duration, size, frame rate and sound tracks of a recording. Calls back on main.
    static func info(of url: URL, completion: @escaping (Result<VideoFileInfo, Error>) -> Void) {
        Task.detached(priority: .userInitiated) {
            let result: Result<VideoFileInfo, Error>
            do { result = .success(try await info(of: url)) } catch { result = .failure(error) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func info(of url: URL) async throws -> VideoFileInfo {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw VideoExportError.noVideo }
        let (naturalSize, transform, rate, formats) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let size = naturalSize.applying(transform)
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return VideoFileInfo(duration: duration.seconds.isFinite ? duration.seconds : 0,
                             pixelSize: CGSize(width: abs(size.width).rounded(), height: abs(size.height).rounded()),
                             framesPerSecond: rate > 0 ? Double(rate) : 30, byteCount: bytes,
                             audioRoles: await audioRoles(of: audio), isHDR: VideoHDR.isHDR(formats.first))
    }

    /// Which track is the microphone and which the system sound: by the names the recorder gives them;
    /// untagged tracks count as microphone, then system sound, in track order.
    static func audioRoles(of tracks: [AVAssetTrack]) async -> [RecordingAudioRole] {
        var roles: [RecordingAudioRole?] = []
        for track in tracks {
            var role: RecordingAudioRole?
            let items = ((try? await track.load(.metadata)) ?? []) + ((try? await track.load(.commonMetadata)) ?? [])
            for item in items {
                guard let name = try? await item.load(.stringValue) else { continue }
                if name == RecordingAudioRole.microphone.trackName { role = .microphone; break }
                if name == RecordingAudioRole.systemAudio.trackName { role = .systemAudio; break }
            }
            roles.append(role)
        }
        var untagged: [RecordingAudioRole] = [.microphone, .systemAudio].filter { !roles.contains($0) }
        return roles.map { role in
            if let role { return role }
            return untagged.isEmpty ? .systemAudio : untagged.removeFirst()
        }
    }

    // MARK: Sizes

    /// The encoded size: the shorter side scaled down to the resolution, GIFs at most
    /// `RecordingOptions.gifMaxPixelWidth` wide, both sides even. Never larger than `source`.
    static func outputSize(source: CGSize, resolution: VideoResolution, format: RecordingFormat = .video, codec: VideoCodec = .h264) -> CGSize {
        guard source.width >= 2, source.height >= 2, source.width.isFinite, source.height.isFinite else { return CGSize(width: 2, height: 2) }
        var scale: CGFloat = 1
        if let side = resolution.shortSide { scale = min(1, CGFloat(side) / min(source.width, source.height)) }
        if format == .gif {
            scale = min(scale, CGFloat(RecordingOptions.gifMaxPixelWidth) / source.width)
        } else {
            // What the encoder takes, as the recorder's limits: H.264 up to 4096 a side and 4096 × 2304 pixels, HEVC twice that.
            let (maxSide, maxPixels): (CGFloat, CGFloat) = codec == .h264 ? (4096, 4096 * 2304) : (8192, 8192 * 4320)
            let width = source.width * scale, height = source.height * scale
            scale *= min(1, maxSide / max(width, height), (maxPixels / (width * height)).squareRoot())
        }
        func even(_ value: CGFloat) -> CGFloat { max(2, (value / 2).rounded(.down) * 2) }
        return CGSize(width: even(source.width * scale), height: even(source.height * scale))
    }

    /// The encoded size of a recording of `source` pixels shown with `look`: its canvas, scaled as `outputSize` does.
    static func outputSize(source: CGSize, look: VideoLook?, resolution: VideoResolution, format: RecordingFormat = .video,
                           codec: VideoCodec = .h264) -> CGSize {
        outputSize(source: VideoSceneLayout.canvasSize(source: source, look: look ?? VideoLook()), resolution: resolution, format: format, codec: codec)
    }

    /// The resolutions worth offering for a recording: the original and every smaller one.
    static func resolutions(for source: CGSize) -> [VideoResolution] {
        VideoResolution.allCases.filter { resolution in
            guard let side = resolution.shortSide else { return true }
            return CGFloat(side) < min(source.width, source.height)
        }
    }

    /// Average video bit rate. Shared with the recorder so a re-export at the same settings stays the same size. High
    /// meets YouTube's recommended upload rates from 1080p to 4K at 30 and 60 fps (12 Mbps at 1080p60, 53 at 4K60).
    static func bitRate(width: CGFloat, height: CGFloat, framesPerSecond: Int, quality: VideoQuality, codec: VideoCodec) -> Int {
        let bitsPerPixel: Double
        switch quality {
        case .high: bitsPerPixel = 0.16
        case .standard: bitsPerPixel = 0.05
        case .small: bitsPerPixel = 0.025
        }
        // Screen content changes little between frames: the bit rate grows slower than the frame rate.
        let motion = sqrt(Double(max(1, framesPerSecond)) / 30) * 30
        let rate = Double(max(2, width) * max(2, height)) * motion * bitsPerPixel * (codec == .hevc ? 0.6 : 1)
        return Int(min(80_000_000, max(400_000, rate)))
    }

    static let audioBitRate = 128_000

    /// An estimate of the exported file's size in bytes.
    static func estimatedByteCount(info: VideoFileInfo, edit: VideoEdit, settings: VideoExportSettings) -> Int {
        let size = outputSize(source: edit.shownSize(of: info.pixelSize), look: edit.look, resolution: settings.resolution, format: settings.format,
                              codec: settings.codec)
        if settings.format == .gif {
            let seconds = min(edit.keptDuration(of: info.duration), RecordingOptions.gifMaxDuration)
            let fps = Double(min(settings.framesPerSecond, VideoExportSettings.gifMaxFramesPerSecond))
            // LZW of screen content: roughly a fifth of a byte per pixel and frame.
            return Int(Double(size.width * size.height) * seconds * fps * 0.2)
        }
        let seconds = edit.keptDuration(of: info.duration)
        let video = bitRate(width: size.width, height: size.height, framesPerSecond: settings.framesPerSecond, quality: settings.quality, codec: settings.codec)
        let keepsSound = info.audioRoles.contains { !edit.mutes($0) }
        return Int(Double(video + (keepsSound ? audioBitRate : 0)) * seconds / 8)
    }

    /// A new file in NeatShot's export folder in the temporary directory, for Copy and drags.
    static func temporaryURL(name: String = "NeatShot Recording", extension ext: String) -> URL {
        _ = sweptExports
        let folder = exportsFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(FileNaming.name(template: "{title}", title: name)).appendingPathExtension(ext)
    }

    private static let exportsFolder = FileManager.default.temporaryDirectory.appendingPathComponent("ENShot-Exports", isDirectory: true)

    /// Once a launch, before the first export into it: files shared earlier stay a day for the app that took them,
    /// and the folders a share emptied go.
    private static let sweptExports: Void = {
        let manager = FileManager.default, now = Date()
        for folder in (try? manager.contentsOfDirectory(at: exportsFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let age = now.timeIntervalSince((try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now)
            let empty = ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? ["?"]).isEmpty
            if age > 24 * 3600 || (empty && age > 600) { try? manager.removeItem(at: folder) }
        }
    }()

    // MARK: Exporting

    /// Exports `source` with `edit` and `settings` to `destination`: MP4 or GIF by `settings.format`. `events` are the
    /// recording's pointer and clicks; when nil and the edit needs them, they're read from beside `source`. `progress`
    /// rises from 0 to 1, and is 1 once every frame is written: what's left is finishing the file (for an MP4, moving
    /// its index to the front, a copy of the file), then `completion`.
    @discardableResult
    static func export(from source: URL, edit: VideoEdit = VideoEdit(), events: RecordingEvents? = nil, settings: VideoExportSettings = VideoExportSettings(),
                       to destination: URL, progress: ((Double) -> Void)? = nil, completion: @escaping (Result<URL, Error>) -> Void) -> VideoExportTask {
        settings.format == .gif
            ? gif(from: source, edit: edit, events: events, framesPerSecond: settings.framesPerSecond, resolution: settings.resolution, to: destination,
                  progress: progress, completion: completion)
            : mp4(from: source, edit: edit, events: events, settings: settings, to: destination, progress: progress, completion: completion)
    }

    /// An MP4 of the kept parts of `source` drawn with the edit's look and zooms, resized, at `settings.framesPerSecond`,
    /// with the sound tracks that `edit` does not mute mixed into one AAC track. An existing file at `destination` is
    /// replaced only on success.
    @discardableResult
    static func mp4(from source: URL, edit: VideoEdit = VideoEdit(), events: RecordingEvents? = nil, settings: VideoExportSettings = VideoExportSettings(),
                    to destination: URL, progress: ((Double) -> Void)? = nil, completion: @escaping (Result<URL, Error>) -> Void) -> VideoExportTask {
        run(source: source, destination: destination, progress: progress, completion: completion) { task, partial, report in
            try await writeMP4(source: source, edit: edit, events: events, settings: settings, to: partial, task: task, progress: report)
        }
    }

    /// A looping GIF of the kept parts of `source` (at most `RecordingOptions.gifMaxDuration` seconds,
    /// `RecordingOptions.gifMaxPixelWidth` pixels wide and 30 frames per second), drawn like the MP4.
    @discardableResult
    static func gif(from source: URL, edit: VideoEdit = VideoEdit(), events: RecordingEvents? = nil, framesPerSecond: Int = 15, resolution: VideoResolution = .original,
                    to destination: URL, progress: ((Double) -> Void)? = nil, completion: @escaping (Result<URL, Error>) -> Void) -> VideoExportTask {
        run(source: source, destination: destination, progress: progress, completion: completion) { task, partial, report in
            try await writeGIF(source: source, edit: edit, events: events, framesPerSecond: framesPerSecond, resolution: resolution, to: partial,
                               task: task, progress: report)
        }
    }

    /// What draws the frames of `source`: the edit's look and zooms over the recording of `size` pixels, in `range`,
    /// and the captions kept beside it when the edit burns them in.
    private static func renderer(source: URL, edit: VideoEdit, events: RecordingEvents?, size: CGSize, duration: TimeInterval,
                                 range: VideoColorRange = .standard) -> VideoSceneRenderer {
        let events = events ?? (edit.usesEvents ? RecordingEvents.load(from: source.deletingLastPathComponent().appendingPathComponent(RecordingEvents.fileName)) : nil)
        let captions = edit.captions?.drawsInExports == true ? RecordingCaptions.beside(source) : nil
        return VideoSceneRenderer(edit: edit, sourceSize: size, duration: duration, events: events, range: range, captions: captions)
    }

    /// Writes into a hidden file next to `destination` and moves it into place when done, so a failed or
    /// cancelled export leaves neither a broken file nor a damaged earlier one.
    private static func run(source: URL, destination: URL, progress: ((Double) -> Void)?, completion: @escaping (Result<URL, Error>) -> Void,
                            work: @escaping (VideoExportTask, URL, @escaping (Double) -> Void) async throws -> Void) -> VideoExportTask {
        let task = VideoExportTask()
        let throttle = ProgressThrottle(progress)
        let finished = MediaWork.begin()
        Task.detached(priority: .userInitiated) {
            let partial = destination.deletingLastPathComponent()
                .appendingPathComponent(".\(UUID().uuidString).partial").appendingPathExtension(destination.pathExtension)
            let result: Result<URL, Error>
            do {
                if source.standardizedFileURL.resolvingSymlinksInPath() == destination.standardizedFileURL.resolvingSymlinksInPath() {
                    throw VideoExportError.wouldOverwriteSource
                }
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                // A smaller size or a short GIF can take far less room than the recording, so only a quarter of it is
                // asked for: a disk without even that says so before the export starts, not part way through.
                let sourceSize = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                try DiskSpace.ensureRoom(for: Int64(sourceSize / 4), at: destination.deletingLastPathComponent())
                do {
                    defer { task.ended() }
                    try await work(task, partial, throttle.report)
                }
                try task.checkCancelled()
                if FileManager.default.fileExists(atPath: destination.path) {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: partial)
                } else {
                    try FileManager.default.moveItem(at: partial, to: destination)
                }
                result = .success(destination)
            } catch {
                try? FileManager.default.removeItem(at: partial)
                result = .failure(task.isCancelled ? VideoExportError.cancelled : error)
            }
            DispatchQueue.main.async {
                defer { finished() }
                if case .success = result { throttle.finish() }
                completion(result)
            }
        }
        return task
    }

    private static func writeMP4(source: URL, edit: VideoEdit, events: RecordingEvents?, settings: VideoExportSettings, to url: URL,
                                 task: VideoExportTask, progress: @escaping (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw VideoExportError.noVideo }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let roles = await audioRoles(of: audioTracks)
        let (naturalSize, transform, formats) = try await videoTrack.load(.naturalSize, .preferredTransform, .formatDescriptions)
        let range = VideoColorRange(source: VideoHDR.isHDR(formats.first), keepsHDR: settings.keepsHDR)
        // HDR is HEVC Main 10.
        var settings = settings
        if range == .hdr { settings.codec = .hevc }
        let timeMap = VideoTimeMap(edit: edit, duration: duration)
        try task.checkCancelled()
        let voice = try await voiceTrack(source: source, edit: edit, roles: roles, task: task)
        var sound = zip(audioTracks, roles).map { (track: $0.0, role: $0.1) }
        if let denoised = voice.denoised, let index = sound.firstIndex(where: { $0.role == .microphone }) { sound[index].track = denoised.track }

        let events = events ?? (edit.usesEvents ? RecordingEvents.load(from: source.deletingLastPathComponent().appendingPathComponent(RecordingEvents.fileName)) : nil)
        let clicks = edit.clickSounds ? events?.clicks.map(\.t) ?? [] : []
        let clickSound = clicks.isEmpty ? nil : await VideoClickSound.track()
        let camera = edit.bubble?.shows == true ? await cameraTrack(beside: source, events: events) : nil
        let edited = try VideoEditComposition(videoTrack: videoTrack, audioTracks: sound, timeMap: timeMap, keeps: { !edit.mutes($0) },
                                              clicks: clickSound.map { ($0, clicks) }, camera: camera.map { ($0.track, $0.range) })
        let composition = edited.composition
        let compositionVideo = edited.video
        let compositionAudio = edited.audio.map(\.track) + [edited.clickTrack].compactMap { $0 }

        let displayed = naturalSize.applying(transform)
        let sourceSize = CGSize(width: abs(displayed.width), height: abs(displayed.height))
        let scene = renderer(source: source, edit: edit, events: events, size: sourceSize, duration: duration, range: range)
        let size = outputSize(source: scene.shownSize, look: scene.look, resolution: settings.resolution, codec: settings.codec)
        let fps = max(1, min(120, settings.framesPerSecond))
        let videoComposition: AVMutableVideoComposition
        if scene.isPlain {
            videoComposition = AVMutableVideoComposition()
            videoComposition.renderSize = size
            videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: compositionVideo)
            layer.setTransform(transform.concatenating(CGAffineTransform(scaleX: size.width / max(1, sourceSize.width), y: size.height / max(1, sourceSize.height))), at: .zero)
            instruction.layerInstructions = [layer]
            videoComposition.instructions = [instruction]
        } else {
            videoComposition = edited.videoComposition(scene: VideoSceneSource(renderer: scene, timeMap: timeMap, orientation: transform), renderSize: size, framesPerSecond: fps)
        }

        let reader = try AVAssetReader(asset: composition)
        let frames = range == .hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        let videoOutput = AVAssetReaderVideoCompositionOutput(videoTracks: [compositionVideo] + [edited.camera].compactMap { $0 },
                                                             videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: frames])
        videoOutput.videoComposition = videoComposition
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)
        var audioOutput: AVAssetReaderAudioMixOutput?
        if !compositionAudio.isEmpty {
            let output = AVAssetReaderAudioMixOutput(audioTracks: compositionAudio, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
            ])
            output.alwaysCopiesSampleData = false
            // The muted tracks are left out already.
            output.audioMix = edited.audioMix { edit.volume(of: $0, voice: voice.loudness) }
            reader.add(output)
            audioOutput = output
        }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        // The index goes before the media, so a browser opening a share link starts playing without fetching the end
        // of the file first. Moving it costs one copy of the file as the writing finishes.
        writer.shouldOptimizeForNetworkUse = true
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate(width: size.width, height: size.height, framesPerSecond: fps, quality: settings.quality, codec: settings.codec),
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: fps * 2
        ]
        if settings.codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        if range == .hdr { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
        var output: [String: Any] = [
            AVVideoCodecKey: settings.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: compression
        ]
        switch range {
        case .standard: break
        case .toneMapped: output[AVVideoColorPropertiesKey] = VideoHDR.standardColorProperties
        case .hdr: output[AVVideoColorPropertiesKey] = RecordingGeometry.hdrColorProperties
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: output)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw VideoExportError.failed(L("This video can't be encoded with these settings.")) }
        writer.add(videoInput)
        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: audioBitRate
            ])
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) { writer.add(input); audioInput = input }
        }

        guard writer.startWriting() else { throw writer.error ?? VideoExportError.failed(L("The video couldn't be written.")) }
        guard reader.startReading() else { writer.cancelWriting(); throw reader.error ?? VideoExportError.failed(L("The recording couldn't be read.")) }
        writer.startSession(atSourceTime: .zero)
        task.onCancel { reader.cancelReading() }

        let total = max(0.01, composition.duration.seconds)
        let pumps = SamplePumpGroup()
        task.onCancel { pumps.stopAll() }
        async let videoDone: Void = pump(videoOutput, into: videoInput, label: "video", task: task, group: pumps) { sample in
            progress(min(1, CMSampleBufferGetPresentationTimeStamp(sample).seconds / total))
        }
        if let audioOutput, let audioInput {
            async let audioDone: Void = pump(audioOutput, into: audioInput, label: "audio", task: task, group: pumps) { _ in }
            _ = await (videoDone, audioDone)
        } else {
            await videoDone
        }

        if task.isCancelled || reader.status == .failed || writer.status == .failed {
            let error = task.isCancelled ? VideoExportError.cancelled : (reader.error ?? writer.error ?? VideoExportError.failed(L("The video couldn't be written.")))
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
        // Every frame is written; moving the index to the front takes a moment for a long one.
        progress(1)
        writer.endSession(atSourceTime: composition.duration)
        await writer.finishWriting()
        // The copy without noise and the camera were read until now.
        withExtendedLifetime((voice, camera?.asset)) {}
        guard writer.status == .completed else { throw writer.error ?? VideoExportError.failed(L("The video couldn't be written.")) }
    }

    /// The microphone as `edit` plays it: its copy without noise when the edit reduces noise (made now if it isn't
    /// yet), and the loudness Even Out Voice works from. Without those, the microphone as recorded.
    private static func voiceTrack(source: URL, edit: VideoEdit, roles: [RecordingAudioRole], task: VideoExportTask) async throws
        -> (denoised: (asset: AVURLAsset, track: AVAssetTrack)?, loudness: VideoLoudness?) {
        guard roles.contains(.microphone), !edit.mutesMicrophone, edit.reducesNoise || edit.evensOutVoice else { return (nil, nil) }
        var denoised: (asset: AVURLAsset, track: AVAssetTrack)?
        if edit.reducesNoise, (try? await VideoVoice.denoisedCopy(source: source)) != nil {
            denoised = try await VideoVoice.microphone(of: source, denoised: true)
        }
        try task.checkCancelled()
        let loudness = edit.evensOutVoice ? try? await VideoVoice.loudness(source: source, denoised: denoised != nil) : nil
        try task.checkCancelled()
        return (denoised, loudness ?? nil)
    }

    /// The camera recorded beside `source` that `events` name, with the part of the video's timeline it covers; nil
    /// when it wasn't recorded on its own, or its file is gone.
    static func cameraTrack(beside source: URL, events: RecordingEvents?) async -> (asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange)? {
        guard let camera = events?.camera, events?.inVideo.camera == false else { return nil }
        let url = source.deletingLastPathComponent().appendingPathComponent(URL(fileURLWithPath: camera.file).lastPathComponent)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let segments = try? await track.load(.segments) else { return nil }
        // A camera that came on after the video started begins empty.
        let filmed = segments.filter { !$0.isEmpty }.map(\.timeMapping.target)
        guard let first = filmed.first, let last = filmed.last, last.end > first.start else { return nil }
        return (asset, track, CMTimeRange(start: first.start, end: last.end))
    }

    /// Feeds `output` into `input` until the reader runs dry, the writer refuses a sample or the task is cancelled.
    private static func pump(_ output: AVAssetReaderOutput, into input: AVAssetWriterInput, label: String, task: VideoExportTask,
                             group: SamplePumpGroup, onSample: @escaping (CMSampleBuffer) -> Void) async {
        let pump = SamplePump(output: output, input: input, queue: DispatchQueue(label: "ENShot.VideoExport.\(label)"), task: task, group: group,
                              onSample: onSample)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            pump.start { continuation.resume() }
        }
        // The input holds the pump only weakly.
        withExtendedLifetime(pump) {}
    }

    /// The frame at `moment` (the recording's own time) as an export at `resolution` draws it, in standard range: the
    /// edit's look, zooms, camera and burned-in captions, from the recording at full size. The editor's Copy Frame.
    static func frame(source: URL, edit: VideoEdit, events: RecordingEvents?, at moment: TimeInterval, resolution: VideoResolution,
                      codec: VideoCodec, framesPerSecond: Int) async throws -> CGImage {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw VideoExportError.noVideo }
        let (naturalSize, transform, formats, rate) = try await videoTrack.load(.naturalSize, .preferredTransform, .formatDescriptions, .nominalFrameRate)
        let displayed = naturalSize.applying(transform)
        let sourceSize = CGSize(width: abs(displayed.width), height: abs(displayed.height))
        let events = events ?? (edit.usesEvents ? RecordingEvents.load(from: source.deletingLastPathComponent().appendingPathComponent(RecordingEvents.fileName)) : nil)
        let hdr = VideoHDR.isHDR(formats.first)
        let scene = renderer(source: source, edit: edit, events: events, size: sourceSize, duration: duration, range: VideoColorRange(source: hdr))
        let size = outputSize(source: scene.shownSize, look: scene.look, resolution: resolution, codec: codec)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        if hdr { VideoHDR.keepsRange(generator) }
        if scene.isPlain { generator.maximumSize = size }
        // The frame the paused editor shows: the nearest, within half a frame. At the very end, the last one.
        let frameLength = 1 / Double(max(1, rate))
        let moment = max(0, min(moment, duration - frameLength))
        generator.requestedTimeToleranceBefore = CMTime(seconds: frameLength / 2, preferredTimescale: 6000)
        generator.requestedTimeToleranceAfter = CMTime(seconds: frameLength / 2, preferredTimescale: 6000)
        let frame = try await generator.image(at: CMTime(seconds: moment, preferredTimescale: 6000)).image
        if scene.isPlain { return frame }
        var filmed: CGImage?
        if scene.bubble != nil, let camera = await cameraTrack(beside: source, events: events) {
            filmed = await VideoBubbleFrames(asset: camera.asset, range: camera.range).frame(at: moment)
        }
        let drawn = scene.image(for: CIImage(cgImage: frame), camera: filmed.map { CIImage(cgImage: $0) }, at: moment, canvas: size,
                                shutter: 1 / Double(max(1, framesPerSecond)))
        guard let image = VideoSceneCompositor.render(drawn, size: size) else { throw CaptureError.imageUnavailable }
        return image
    }

    private static func writeGIF(source: URL, edit: VideoEdit, events: RecordingEvents?, framesPerSecond: Int, resolution: VideoResolution, to url: URL,
                                 task: VideoExportTask, progress: @escaping (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw VideoExportError.noVideo }
        let (naturalSize, transform, formats) = try await videoTrack.load(.naturalSize, .preferredTransform, .formatDescriptions)
        let displayed = naturalSize.applying(transform)
        let sourceSize = CGSize(width: abs(displayed.width), height: abs(displayed.height))
        let events = events ?? (edit.usesEvents ? RecordingEvents.load(from: source.deletingLastPathComponent().appendingPathComponent(RecordingEvents.fileName)) : nil)
        // A GIF is always standard range.
        let hdr = VideoHDR.isHDR(formats.first)
        let scene = renderer(source: source, edit: edit, events: events, size: sourceSize, duration: duration, range: VideoColorRange(source: hdr))
        let size = outputSize(source: scene.shownSize, look: scene.look, resolution: resolution, format: .gif)
        let timeMap = VideoTimeMap(edit: edit, duration: duration)
        let length = min(timeMap.duration, RecordingOptions.gifMaxDuration)
        let fps = max(1, min(VideoExportSettings.gifMaxFramesPerSecond, framesPerSecond))
        let count = max(1, Int((length * Double(fps)).rounded(.up)))

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        if hdr { VideoHDR.keepsRange(generator) }
        if scene.isPlain {
            generator.maximumSize = size
        } else {
            // Enough of the recording for the video's place on the canvas at the closest zoom, of the part kept.
            let content = scene.layout(for: size).content.size
            let closest = CGFloat(scene.camera.zooms.map(\.scale).max() ?? 1)
            let factor = min(1, max(content.width / max(1, scene.shownSize.width), content.height / max(1, scene.shownSize.height)) * closest)
            generator.maximumSize = CGSize(width: (sourceSize.width * factor).rounded(.up), height: (sourceSize.height * factor).rounded(.up))
        }
        let tolerance = CMTime(seconds: 0.5 / Double(fps), preferredTimescale: 6000)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        task.onCancel { generator.cancelAllCGImageGeneration() }
        let camera = scene.bubble == nil ? nil : await cameraTrack(beside: source, events: events)
        let cameraFrames = camera.map { VideoBubbleFrames(asset: $0.asset, range: $0.range, tolerance: tolerance) }
        if let cameraFrames { task.onCancel { cameraFrames.cancel() } }

        // Frames are encoded one by one (a single image destination keeps every frame until it is finalized), a few at
        // a time while the next ones are read; they are appended in order, so the file is the same as encoding in turn.
        let gif = GIFAssembler()
        let lanes = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        try await withThrowingTaskGroup(of: (index: Int, frame: GIFAssembler.Frame).self) { group in
            var encoded: [Int: GIFAssembler.Frame] = [:]
            var appended = 0
            func collect(_ result: (index: Int, frame: GIFAssembler.Frame)) throws {
                encoded[result.index] = result.frame
                while let frame = encoded.removeValue(forKey: appended) {
                    // Delays are whole hundredths; rounding the running time keeps the total length right.
                    let delay = Int((Double(appended + 1) * 100 / Double(fps)).rounded()) - Int((Double(appended) * 100 / Double(fps)).rounded())
                    try gif.append(frame, delayCentiseconds: delay)
                    appended += 1
                    progress(Double(appended) / Double(count) * 0.95)
                }
            }
            var running = 0
            for index in 0..<count {
                try task.checkCancelled()
                let moment = timeMap.sourceTime(at: min(Double(index) / Double(fps), max(0, timeMap.duration - 0.001)))
                let frame = try await generator.image(at: CMTime(seconds: moment, preferredTimescale: 6000)).image
                let image: CGImage
                if scene.isPlain { image = frame } else {
                    let filmed = await cameraFrames?.frame(at: moment)
                    let drawn = scene.image(for: CIImage(cgImage: frame), camera: filmed.map { CIImage(cgImage: $0) }, at: moment, canvas: size, shutter: 1 / Double(fps))
                    guard let rendered = VideoSceneCompositor.render(drawn, size: size) else { throw VideoExportError.failed(L("The GIF couldn't be written.")) }
                    image = rendered
                }
                if running >= lanes, let result = try await group.next() {
                    running -= 1
                    try collect(result)
                }
                group.addTask { (index, try autoreleasepool { try GIFAssembler.encode(image) }) }
                running += 1
            }
            while let result = try await group.next() { try collect(result) }
        }
        try task.checkCancelled()
        progress(1)
        try gif.finish().write(to: url, options: .atomic)
    }
}

/// Set once, from any thread.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    /// True for the call that set it.
    func set() -> Bool { lock.lock(); defer { lock.unlock() }; if value { return false }; value = true; return true }
}

/// Forwards progress to main at most about 20 times a second, never going backwards; 1, the file being finished, always.
private final class ProgressThrottle: @unchecked Sendable {
    private let handler: ((Double) -> Void)?
    private let lock = NSLock()
    private var last: Double = -1
    private var lastTime: TimeInterval = 0

    init(_ handler: ((Double) -> Void)?) { self.handler = handler }

    var report: (Double) -> Void {
        { [self] value in
            guard let handler else { return }
            lock.lock()
            let now = ProcessInfo.processInfo.systemUptime
            guard value > last, value >= 1 || now - lastTime >= 0.05 else { lock.unlock(); return }
            last = value; lastTime = now
            lock.unlock()
            DispatchQueue.main.async { handler(value) }
        }
    }

    /// Called on main after success.
    func finish() { handler?(1) }
}

/// Moves samples from a reader output to a writer input on the writer's schedule. The reader and writer
/// objects are only touched on the pump's queue (and by thread-safe cancellation), hence unchecked.
private final class SamplePump: @unchecked Sendable {
    private let output: AVAssetReaderOutput
    private let input: AVAssetWriterInput
    private let task: VideoExportTask
    private weak var group: SamplePumpGroup?
    private let onSample: (CMSampleBuffer) -> Void
    private let done = OnceFlag()
    private let queue: DispatchQueue
    /// Set before the pump joins its group, read only on `queue`.
    private var finished: (@Sendable () -> Void)?

    init(output: AVAssetReaderOutput, input: AVAssetWriterInput, queue: DispatchQueue, task: VideoExportTask, group: SamplePumpGroup,
         onSample: @escaping (CMSampleBuffer) -> Void) {
        self.output = output; self.input = input; self.queue = queue; self.task = task; self.group = group; self.onSample = onSample
    }

    /// Calls `finished` once, after marking the input finished.
    func start(finished: @escaping @Sendable () -> Void) {
        self.finished = finished
        group?.add(self)
        // Weakly, or the input and the pump would keep each other, and with them the writer, after the export.
        input.requestMediaDataWhenReady(on: queue) { [weak self] in
            guard let self, !done.isSet else { return }
            while input.isReadyForMoreMediaData {
                guard !task.isCancelled, let sample = output.copyNextSampleBuffer() else { finish(); return }
                onSample(sample)
                if !input.append(sample) {
                    finish()
                    // A writer that failed asks no input for more: the others are stopped, or they'd wait forever.
                    group?.stopAll()
                    return
                }
            }
        }
    }

    /// Finishes now, on the pump's queue, without waiting for the writer to ask for more.
    func stop() { queue.async { [self] in finish() } }

    private func finish() {
        guard done.set() else { return }
        input.markAsFinished()
        finished?()
    }
}

/// The pumps feeding one writer.
private final class SamplePumpGroup: @unchecked Sendable {
    private let lock = NSLock()
    private var pumps: [SamplePump] = []

    func add(_ pump: SamplePump) { lock.lock(); pumps.append(pump); lock.unlock() }

    func stopAll() {
        lock.lock()
        let all = pumps
        lock.unlock()
        all.forEach { $0.stop() }
    }
}

/// Builds an animated GIF a frame at a time. ImageIO encodes each frame as a GIF of its own (palette and LZW);
/// its image block is appended with its color table as the frame's local table, so only one frame is ever in memory.
private final class GIFAssembler {
    private var data = Data()
    private var started = false

    private struct Malformed: Error {}

    /// One frame encoded as a GIF of its own.
    struct Frame: Sendable {
        let gif: Data
        let width: Int, height: Int
    }

    /// Thread-safe: frames can be encoded in parallel and appended in order.
    static func encode(_ image: CGImage) throws -> Frame {
        let single = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(single as CFMutableData, UTType.gif.identifier as CFString, 1, nil) else {
            throw VideoExportError.failed(L("The GIF couldn't be written."))
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw VideoExportError.failed(L("The GIF couldn't be written.")) }
        return Frame(gif: single as Data, width: image.width, height: image.height)
    }

    func append(_ frame: Frame, delayCentiseconds: Int) throws {
        if !started { start(width: frame.width, height: frame.height) }
        do { try appendFrame(of: frame.gif, delay: delayCentiseconds) }
        catch { throw VideoExportError.failed(L("The GIF couldn't be written.")) }
    }

    func add(_ image: CGImage, delayCentiseconds: Int) throws {
        try append(Self.encode(image), delayCentiseconds: delayCentiseconds)
    }

    func finish() -> Data { data + [0x3B] }

    private func start(width: Int, height: Int) {
        started = true
        data.append(contentsOf: Array("GIF89a".utf8))
        data.append(contentsOf: [UInt8(width & 0xFF), UInt8(width >> 8 & 0xFF), UInt8(height & 0xFF), UInt8(height >> 8 & 0xFF), 0, 0, 0])
        // Loop forever.
        data.append(contentsOf: [0x21, 0xFF, 0x0B] + Array("NETSCAPE2.0".utf8) + [0x03, 0x01, 0x00, 0x00, 0x00])
    }

    private func appendFrame(of gif: Data, delay: Int) throws {
        let bytes = [UInt8](gif)
        func byte(_ index: Int) throws -> UInt8 { guard index < bytes.count else { throw Malformed() }; return bytes[index] }
        func skipSubBlocks(from index: Int) throws -> Int {
            var i = index
            while try byte(i) != 0 { i += Int(try byte(i)) + 1 }
            return i + 1
        }
        guard bytes.count > 13, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 else { throw Malformed() }
        let screen = bytes[10]
        var i = 13
        var globalTable: [UInt8]?
        if screen & 0x80 != 0 {
            let size = 3 << (Int(screen & 0x07) + 1)
            guard i + size <= bytes.count else { throw Malformed() }
            globalTable = Array(bytes[i..<i + size])
            i += size
        }
        while i < bytes.count {
            switch bytes[i] {
            case 0x21:
                i = try skipSubBlocks(from: i + 2)
            case 0x2C:
                guard i + 10 <= bytes.count else { throw Malformed() }
                var descriptor = Array(bytes[i..<i + 10])
                i += 10
                var table: [UInt8]
                if descriptor[9] & 0x80 != 0 {
                    let size = 3 << (Int(descriptor[9] & 0x07) + 1)
                    guard i + size <= bytes.count else { throw Malformed() }
                    table = Array(bytes[i..<i + size])
                    i += size
                } else if let globalTable {
                    table = globalTable
                    descriptor[9] = (descriptor[9] & 0x40) | 0x80 | (screen & 0x07)
                } else {
                    throw Malformed()
                }
                let pixels = i
                i = try skipSubBlocks(from: i + 1)
                let delay = UInt16(clamping: max(0, delay))
                // Graphic control: keep the frame (disposal 1), no transparency.
                data.append(contentsOf: [0x21, 0xF9, 0x04, 0x04, UInt8(delay & 0xFF), UInt8(delay >> 8), 0x00, 0x00])
                data.append(contentsOf: descriptor)
                data.append(contentsOf: table)
                data.append(contentsOf: bytes[pixels..<i])
                return
            default:
                throw Malformed()
            }
        }
        throw Malformed()
    }
}
