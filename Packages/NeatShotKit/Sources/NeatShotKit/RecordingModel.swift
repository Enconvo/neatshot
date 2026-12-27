import Cocoa
import CoreMedia

// Screen recording: the model and seams shared by the recording engine, the recording HUD, history and
// the video editor. Each part plugs its implementation into `RecordingServices`, so every part builds and
// is tested on its own, with fakes in place of the others.

enum RecordingFormat: String, Codable, CaseIterable { case video, gif }
enum VideoCodec: String, Codable, CaseIterable { case h264, hevc }
enum VideoQuality: String, Codable, CaseIterable { case high, standard, small }
enum KeystrokeScope: String, Codable, CaseIterable { case combinations, all }
enum CameraShape: String, Codable, CaseIterable {
    case circle, roundedRect

    /// The live bubble's corner radius, as a fraction of its side (it is square).
    var cornerFraction: Double { self == .circle ? 0.5 : 0.16 }
}
enum CameraSize: String, Codable, CaseIterable { case small, medium, large }

/// How to record. The last choices are kept as the defaults for the next recording (`AppSettings.recordingOptions`).
struct RecordingOptions: Codable, Equatable {
    var format: RecordingFormat = .video
    var framesPerSecond = 30
    var quality: VideoQuality = .standard
    var codec: VideoCodec = .h264
    /// `AVCaptureDevice.uniqueID` of the microphone; nil records no microphone.
    var microphoneID: String?
    var recordsSystemAudio = true
    /// Microphone and system sound as two audio tracks, so the editor can mute either.
    var separateAudioTracks = true
    /// The pointer shows in the result. Unless `pointerInPicture`, it is recorded beside the video (`RecordingEvents`)
    /// and drawn by the editor and whatever hands the recording out, so it can be restyled.
    var showsCursor = true
    /// Draws the pointer into the video file itself, as the system showed it. A GIF always has it drawn in.
    var pointerInPicture = false
    var showsClicks = true
    /// Hex color of the ring drawn at each click.
    var clickColor = Theme.annotationYellow.hexString
    var showsKeystrokes = true
    var keystrokeScope: KeystrokeScope = .combinations
    var showsCamera = false
    /// `AVCaptureDevice.uniqueID` of the camera; nil uses the default camera.
    var cameraID: String?
    var cameraShape: CameraShape = .circle
    var cameraSize: CameraSize = .medium
    /// Seconds counted down before recording starts.
    var countdown = 3
    var hidesDesktopIcons = true
    /// Records an MP4 in HDR (10-bit HEVC, BT.2100 PQ) on a display that shows HDR (`hdrAvailable`).
    var recordsHDR = false

    static let gifMaxDuration: TimeInterval = 30
    static let gifMaxPixelWidth = 1280
    /// Every rate a recording can have; `offeredFrameRates` are those the displays can show.
    static let frameRates = [30, 60, 120]
    static let countdowns = [0, 3, 5]

    /// Whether HDR can be recorded: macOS 15 or later on Apple silicon, with a display that shows HDR connected.
    static var hdrAvailable: () -> Bool = { NSScreen.screens.contains(where: ScreenCaptureSource.showsHDR) }
    /// Whether "Record in HDR" is offered in Settings and honored when recording. Off until the editor previews and
    /// exports 10-bit PQ recordings, so none is made that the editor would spoil.
    static var offersHDR = false

    /// The fastest refresh rate of the connected displays (120 on ProMotion). Checks replace it.
    static var displaysMaximumFrameRate: () -> Int = { NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60 }

    /// The rates to choose from: 120 fps only where a display refreshes that fast.
    static func offeredFrameRates(maximum: Int = displaysMaximumFrameRate()) -> [Int] {
        frameRates.filter { $0 <= 60 || $0 <= maximum }
    }

    /// The rate shown as chosen among `offered`: a chosen rate no display shows (120 fps with the ProMotion display
    /// gone) reads as the fastest one offered, which is also what is recorded (`RecordingGeometry.frameRate`).
    static func shownFrameRate(_ framesPerSecond: Int, offered: [Int]) -> Int {
        offered.contains(framesPerSecond) ? framesPerSecond : offered.filter { $0 <= framesPerSecond }.max() ?? offered.first ?? 30
    }

    init() {}

    /// Missing or unknown values (an older or newer version, `defaults write`) read as the defaults.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = RecordingOptions()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? values.decodeIfPresent(T.self, forKey: key)) ?? nil ?? fallback }
        format = value(.format, fallback.format)
        framesPerSecond = value(.framesPerSecond, fallback.framesPerSecond)
        quality = value(.quality, fallback.quality)
        codec = value(.codec, fallback.codec)
        microphoneID = value(.microphoneID, fallback.microphoneID)
        recordsSystemAudio = value(.recordsSystemAudio, fallback.recordsSystemAudio)
        separateAudioTracks = value(.separateAudioTracks, fallback.separateAudioTracks)
        showsCursor = value(.showsCursor, fallback.showsCursor)
        pointerInPicture = value(.pointerInPicture, fallback.pointerInPicture)
        showsClicks = value(.showsClicks, fallback.showsClicks)
        clickColor = value(.clickColor, fallback.clickColor)
        showsKeystrokes = value(.showsKeystrokes, fallback.showsKeystrokes)
        keystrokeScope = value(.keystrokeScope, fallback.keystrokeScope)
        showsCamera = value(.showsCamera, fallback.showsCamera)
        cameraID = value(.cameraID, fallback.cameraID)
        cameraShape = value(.cameraShape, fallback.cameraShape)
        cameraSize = value(.cameraSize, fallback.cameraSize)
        countdown = value(.countdown, fallback.countdown)
        hidesDesktopIcons = value(.hidesDesktopIcons, fallback.hidesDesktopIcons)
        recordsHDR = value(.recordsHDR, fallback.recordsHDR)
        self = validated()
    }

    /// Whether the capture draws the pointer into the file.
    var drawsPointer: Bool { showsCursor && (format == .gif || pointerInPicture) }

    /// Whether an MP4's click rings and keystrokes are kept beside the video (`RecordingEvents`) for the editor and
    /// hand-offs to draw, like the pointer, instead of being shown live and recorded with the screen. A GIF always has
    /// them drawn in.
    static var keepsOverlaysAsData = true
    /// Whether click rings are shown live, and so recorded into the file.
    var drawsClicks: Bool { showsClicks && (format == .gif || !Self.keepsOverlaysAsData) }
    /// Whether the keystroke display is shown live, and so recorded into the file.
    var drawsKeystrokes: Bool { showsKeystrokes && (format == .gif || !Self.keepsOverlaysAsData) }

    /// Whether an MP4's camera is recorded beside it (`RecordingCameraWriter`) for the editor and hand-offs to draw,
    /// its live bubble left out of the screen video. A GIF always has the bubble drawn in.
    static var keepsCameraAsTrack = true
    var recordsCameraTrack: Bool { showsCamera && format == .video && Self.keepsCameraAsTrack }

    /// Out-of-range values replaced by the defaults.
    func validated() -> RecordingOptions {
        var options = self
        let fallback = RecordingOptions()
        if !Self.frameRates.contains(options.framesPerSecond) { options.framesPerSecond = fallback.framesPerSecond }
        if !Self.countdowns.contains(options.countdown) { options.countdown = fallback.countdown }
        if NSColor(hexString: options.clickColor) == nil { options.clickColor = fallback.clickColor }
        // A color of the first palette stays the chip it was.
        options.clickColor = Theme.currentPaletteHex(options.clickColor)
        if options.microphoneID?.isEmpty == true { options.microphoneID = nil }
        if options.cameraID?.isEmpty == true { options.cameraID = nil }
        return options
    }
}

/// What to record: `rect` is in global AppKit screen coordinates (points, origin bottom-left) and lies on `displayID`.
struct RecordingTarget: Equatable {
    var displayID: CGDirectDisplayID
    var rect: CGRect
    /// The window, when the user picked one.
    var windowID: CGWindowID?
    var title: String
    var sourceApp: String?
}

/// What the last recording from the selection overlay recorded, chosen again when it next opens: the whole display,
/// the same window while it is still on screen, or the same area on the same display.
struct RecordingLastSource: Codable, Equatable {
    enum Kind: String, Codable { case fullScreen, window, area }
    var kind: Kind
    /// The area in global AppKit coordinates.
    var rect: CGRect?
    var windowID: CGWindowID?
}

/// Where a recorded window is now (`RecordingCoordinator.locateWindow`).
enum RecordedWindowState: Equatable {
    /// On screen, with this frame in global AppKit coordinates.
    case at(CGRect)
    /// Minimized, hidden or on another Space: recording goes on where it was.
    case hidden
    case closed

    static func locate(_ id: CGWindowID) -> RecordedWindowState {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let info = list.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id }) else { return .closed }
        guard (info[kCGWindowIsOnscreen as String] as? Bool) == true, let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return .hidden }
        return .at(ScreenGeometry.flipped(frame, primaryHeight: ScreenGeometry.primaryHeight))
    }
}

/// Why a recording ended. Anything but `.user` is explained to the user; what was recorded is always kept.
enum RecordingStopReason: Equatable {
    case user
    case gifLimit
    case lowDiskSpace
    case displayDisconnected
    /// The recorded window was closed.
    case windowClosed
    case failed(String)
}

/// A finished recording file (`.mp4`, or `.gif` once converted), not yet in history.
struct RecordingResult {
    var fileURL: URL
    var duration: TimeInterval
    var pixelSize: CGSize
    var hasMicrophone: Bool
    var hasSystemAudio: Bool
    var stopReason: RecordingStopReason
    /// The pointer, clicks and keys while recording (`RecordingEvents`), beside the file; nil without.
    var eventsURL: URL? = nil
    /// The edit the recording starts with in history (`startingEdit`).
    var edit: VideoEdit? = nil
    /// The camera beside the file (`RecordingCameraWriter`); nil when it wasn't recorded on its own.
    var cameraURL: URL? = nil

    /// What hands a recording out unedited draws of what was recorded as data (`VideoEdit.asRecorded`): the pointer,
    /// click rings in the color they were recorded with, keys. A pointer the user turned off (`RecordingEvents.shows`)
    /// stays off, in the editor too. nil when there is nothing to draw.
    static func startingEdit(events: RecordingEvents?) -> VideoEdit? {
        events.flatMap { VideoEdit.asRecorded($0, showsPointer: $0.shows?.cursor ?? true, clickColor: $0.clickColor ?? RecordingOptions().clickColor) }
    }

    /// A phone recording with Device frame on in Phone settings starts in `device`'s frame, on `look` (the default look),
    /// so Copy, Save, drag and links hand it out framed before the editor has opened it. The editor's first open gives
    /// it the same look (`VideoEditorWindowController`), and its Device frame switch takes the frame off.
    static func startingEdit(framing device: RecordingEvents.Device, look: VideoLook?) -> VideoEdit {
        var framed = look ?? VideoLook()
        framed.device = device
        var edit = VideoEdit()
        edit.look = framed
        return edit
    }
}

enum RecordingError: Error, Equatable {
    /// The part that does this is not plugged into `RecordingServices`.
    case unavailable
}

/// Records the screen into a file. Called, and calls back, on the main thread.
protocol RecordingEngine: AnyObject {
    /// Time recorded so far, pauses excluded.
    var elapsed: TimeInterval { get }
    /// Current microphone level, 0…1; 0 without a microphone.
    var microphoneLevel: Float { get }
    var isPaused: Bool { get }
    /// Called once when the recording ends for any reason: `stop()`, the GIF limit, a full disk, a display going away
    /// or a failure, also of a capture warmed up for a countdown. Not called after `discard()`.
    var onFinish: ((Result<RecordingResult, Error>) -> Void)? { get set }
    /// `excludedWindows` are NeatShot's own windows that must not appear in the video (HUD, frame). The click,
    /// keystroke and camera windows are meant to be recorded and are not in it. After `warmUp`, records what was warmed up.
    func start(target: RecordingTarget, options: RecordingOptions, excludedWindows: [CGWindowID], completion: @escaping (Error?) -> Void)
    /// Starts capturing while the countdown runs, so `start` then begins recording at once, with the screen as it was
    /// at that moment. An error here (a full disk, a display gone) means nothing can be recorded.
    func warmUp(target: RecordingTarget, options: RecordingOptions, excludedWindows: [CGWindowID]) -> Error?
    func pause()
    func resume()
    func stop()
    /// Ends the recording like `stop()`, for a reason the user didn't choose.
    func stop(because reason: RecordingStopReason)
    /// Stops and deletes what was recorded.
    func discard()
    /// The recorded window moved: records `area` (global AppKit coordinates, the size recording started with) from now on.
    func follow(_ area: CGRect)
    /// Notes a key the keystroke display showed, for the editor (`RecordingEvents.keys`).
    func logKey(_ text: String)
    /// Notes a press of a key that isn't a shortcut, without which (`RecordingEvents.typing`).
    func logTyping()
    /// Flags this moment for the editor (`RecordingEvents.markers`); only while recording, not paused.
    func logMarker()
    /// Takes the camera's pictures, from any thread, with their host time, while the camera is recorded beside the
    /// video (`RecordingOptions.recordsCameraTrack`); nil when it isn't. Read once recording started.
    var cameraFrames: ((CVPixelBuffer, CMTime) -> Void)? { get }
    /// The camera's live bubble is at `frame` (global AppKit coordinates), for where the editor first puts it.
    func placeCamera(_ frame: CGRect)
}

extension RecordingEngine {
    func warmUp(target: RecordingTarget, options: RecordingOptions, excludedWindows: [CGWindowID]) -> Error? { nil }
    func stop(because reason: RecordingStopReason) { stop() }
    func follow(_ area: CGRect) {}
    func logKey(_ text: String) {}
    func logTyping() {}
    func logMarker() {}
    var cameraFrames: ((CVPixelBuffer, CMTime) -> Void)? { nil }
    func placeCamera(_ frame: CGRect) {}
}

/// How a recording is trimmed and which sound it keeps. The recorded file is never changed.
struct VideoEdit: Codable, Equatable {
    var start: TimeInterval = 0
    /// nil runs to the end.
    var end: TimeInterval?
    var mutesMicrophone = false
    var mutesSystemAudio = false
    // Added with the zoom editor; missing in older histories (see `VideoScene.swift`).
    /// Parts cut out between the start and the end.
    var cuts: [VideoCut] = []
    /// nil until the editor first opens the recording, which then makes them from the recorded clicks.
    var zooms: [VideoZoom]?
    /// Background, padding, corners, shadow and the canvas's shape; nil is none.
    var look: VideoLook?
    /// The pointer drawn over a recording made without one; nil draws none.
    var cursor: VideoCursorStyle?
    /// Rings drawn at the clicks of a recording made without them; nil draws none.
    var clicks: VideoClickStyle?
    /// Parts played faster, their sound muted.
    var speeds: [VideoSpeed] = []
    /// How zooms without their own motion move in and out.
    var zoomMotion = VideoZoomMotion.focused
    /// Plays NeatShot's click sound at each recorded click.
    var clickSounds = false
    /// Parts where the drawn pointer is hidden.
    var pointerHides: [VideoPointerHide] = []
    /// How much of each frame's time moving zooms and the drawn pointer blur over, as a camera's shutter: 0 is none,
    /// 0.5 a film camera's.
    var motionBlur = 0.5
    /// The recorded keys drawn over a recording made without them in its picture; nil draws none.
    var keys: VideoKeysStyle?
    /// Key cards left out, by the time of their first key (`VideoKeyCard.start`).
    var hiddenKeys: [TimeInterval] = []
    /// How loud the microphone and the system sound play, 0 to 2 (`VideoVoice.volumes`); 1 is as recorded.
    var microphoneVolume = 1.0
    var systemVolume = 1.0
    /// Brings the microphone to `VideoVoice.target` (`VideoVoice.gain`). Turned on when the editor first opens a
    /// recording with a microphone.
    var evensOutVoice = false
    /// Plays the microphone with the noise around the voice taken out (`VideoVoice.denoisedCopy`).
    var reducesNoise = false
    /// The camera recorded beside the video, drawn as a bubble; nil draws none.
    var bubble: VideoBubble?
    /// Parts of the recording blurred, pixelated or picked out for a while (`VideoMask`).
    var masks: [VideoMask] = []
    /// The part of the recording kept, in fractions with the origin top left (`VideoCrop`); nil keeps all of it.
    var crop: CGRect?
    /// Whether and how the captions kept beside the recording (`RecordingCaptions`) show, and what exports do with
    /// them; nil until captions are first made.
    var captions: VideoCaptionOptions?

    private enum CodingKeys: String, CodingKey {
        case start, end, mutesMicrophone, mutesSystemAudio, cuts, zooms, look, cursor, clicks, speeds, zoomMotion, clickSounds, pointerHides, motionBlur,
             keys, hiddenKeys, microphoneVolume, systemVolume, evensOutVoice, reducesNoise, bubble, masks, crop, captions
    }
}

extension VideoEdit {
    /// Values a newer or damaged history can't give read as none, so the trim and mutes always survive.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        start = (try? values.decodeIfPresent(TimeInterval.self, forKey: .start)) ?? 0
        end = (try? values.decodeIfPresent(TimeInterval.self, forKey: .end)) ?? nil
        mutesMicrophone = (try? values.decodeIfPresent(Bool.self, forKey: .mutesMicrophone)) ?? false
        mutesSystemAudio = (try? values.decodeIfPresent(Bool.self, forKey: .mutesSystemAudio)) ?? false
        cuts = (try? values.decodeIfPresent([VideoCut].self, forKey: .cuts)) ?? []
        zooms = (try? values.decodeIfPresent([VideoZoom].self, forKey: .zooms)) ?? nil
        look = (try? values.decodeIfPresent(VideoLook.self, forKey: .look)) ?? nil
        cursor = (try? values.decodeIfPresent(VideoCursorStyle.self, forKey: .cursor)) ?? nil
        clicks = (try? values.decodeIfPresent(VideoClickStyle.self, forKey: .clicks)) ?? nil
        speeds = (try? values.decodeIfPresent([VideoSpeed].self, forKey: .speeds)) ?? []
        zoomMotion = (try? values.decodeIfPresent(VideoZoomMotion.self, forKey: .zoomMotion)) ?? .focused
        clickSounds = (try? values.decodeIfPresent(Bool.self, forKey: .clickSounds)) ?? false
        pointerHides = (try? values.decodeIfPresent([VideoPointerHide].self, forKey: .pointerHides)) ?? []
        motionBlur = (try? values.decodeIfPresent(Double.self, forKey: .motionBlur)) ?? 0.5
        keys = (try? values.decodeIfPresent(VideoKeysStyle.self, forKey: .keys)) ?? nil
        hiddenKeys = ((try? values.decodeIfPresent([TimeInterval].self, forKey: .hiddenKeys)) ?? []).filter(\.isFinite)
        func volume(_ key: CodingKeys) -> Double {
            let value = (try? values.decodeIfPresent(Double.self, forKey: key)) ?? 1
            return value.isFinite ? min(max(value, VideoVoice.volumes.lowerBound), VideoVoice.volumes.upperBound) : 1
        }
        microphoneVolume = volume(.microphoneVolume)
        systemVolume = volume(.systemVolume)
        evensOutVoice = (try? values.decodeIfPresent(Bool.self, forKey: .evensOutVoice)) ?? false
        reducesNoise = (try? values.decodeIfPresent(Bool.self, forKey: .reducesNoise)) ?? false
        bubble = (try? values.decodeIfPresent(VideoBubble.self, forKey: .bubble)) ?? nil
        masks = (try? values.decodeIfPresent([VideoMask].self, forKey: .masks)) ?? []
        crop = VideoCrop.normalized((try? values.decodeIfPresent(CGRect.self, forKey: .crop)) ?? nil)
        captions = (try? values.decodeIfPresent(VideoCaptionOptions.self, forKey: .captions)) ?? nil
    }
}

/// Recordings in history.
protocol RecordingLibrary: AnyObject {
    /// Moves `result.fileURL` into history and returns its entry.
    func addRecording(_ result: RecordingResult, title: String, sourceApp: String?) throws -> CaptureEntry
    func videoURL(for id: UUID) -> URL?
    func videoEdit(for id: UUID) -> VideoEdit
    func setVideoEdit(_ edit: VideoEdit, for id: UUID) throws
    /// What the pointer, mouse and keys did while recording; nil for recordings made without it.
    func recordingEvents(for id: UUID) -> RecordingEvents?
}

extension RecordingLibrary {
    func recordingEvents(for id: UUID) -> RecordingEvents? { nil }
}

/// Where each part of screen recording plugs in. Tests replace these with fakes.
enum RecordingServices {
    static var makeEngine: () -> RecordingEngine = { ScreenRecorder(repeatsFrames: true) }
    /// Readies what recording with these options needs while they are chosen (`RecordingWriter.warmUp`).
    static var warmUp: (RecordingOptions) -> Void = { RecordingWriter.warmUp($0) }
    /// Readies the editor's drawing once a recording is handed out, should it be opened next (`EditorWarmUp`).
    static var warmUpEditor: () -> Void = { EditorWarmUp.run() }
    static var library: RecordingLibrary = CaptureStore.shared
    /// Where a finished recording is handed out from (Copy, Save to Folder at stop): the history it was added to.
    static var history: CaptureStore { library as? CaptureStore ?? .shared }
}

final class UnavailableRecordingEngine: RecordingEngine {
    var elapsed: TimeInterval { 0 }
    var microphoneLevel: Float { 0 }
    var isPaused: Bool { false }
    var onFinish: ((Result<RecordingResult, Error>) -> Void)?
    func start(target: RecordingTarget, options: RecordingOptions, excludedWindows: [CGWindowID], completion: @escaping (Error?) -> Void) {
        completion(RecordingError.unavailable)
    }
    func pause() {}
    func resume() {}
    func stop() {}
    func discard() {}
}

final class UnavailableRecordingLibrary: RecordingLibrary {
    func addRecording(_ result: RecordingResult, title: String, sourceApp: String?) throws -> CaptureEntry { throw RecordingError.unavailable }
    func videoURL(for id: UUID) -> URL? { nil }
    func videoEdit(for id: UUID) -> VideoEdit { VideoEdit() }
    func setVideoEdit(_ edit: VideoEdit, for id: UUID) throws { throw RecordingError.unavailable }
}

extension AppSettings {
    /// The choices of the last recording, used as the defaults of the next.
    var recordingOptions: RecordingOptions {
        get {
            guard let data = defaults.data(forKey: "ENShot.RecordingOptions"),
                  let options = try? JSONDecoder().decode(RecordingOptions.self, from: data) else { return RecordingOptions() }
            return options
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue.validated()), forKey: "ENShot.RecordingOptions")
            NotificationCenter.default.post(name: .settingsChanged, object: self)
        }
    }

    var recordingLastSource: RecordingLastSource? {
        get { defaults.data(forKey: "ENShot.RecordingLastSource").flatMap { try? JSONDecoder().decode(RecordingLastSource.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "ENShot.RecordingLastSource") }
    }

    /// Where recordings are saved when saving is on, or with Save.
    var recordingFolder: URL {
        get {
            if let path = (defaults.object(forKey: "ENShot.RecordingFolder") as? String).map({ ($0 as NSString).expandingTildeInPath }),
               path.hasPrefix("/"), !path.contains("\0") {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return AppSettings.defaultFolder(in: FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0])
        }
        set {
            defaults.set(newValue.path, forKey: "ENShot.RecordingFolder")
            NotificationCenter.default.post(name: .settingsChanged, object: self)
        }
    }
}
