import AVFoundation
import Cocoa
import ScreenCaptureKit
import VideoToolbox

// Screen recording engine: a ScreenCaptureKit stream (plus an AVCaptureSession for the microphone) feeds an
// AVAssetWriter that writes a fragmented MP4 into Recordings-in-progress, so a crash leaves a recoverable file.
// The capture source and the clock are injectable, so the writer and the stop rules are tested with synthetic samples.

/// One captured sample, delivered on the recorder's sample queue. Times are host-clock times.
enum RecordingSample {
    case video(CVPixelBuffer, CMTime)
    case audio(CMSampleBuffer, RecordingAudioTrack, CMTime)
}

enum RecordingAudioTrack { case microphone, systemAudio }

/// What the capture source is asked to record. `sourceRect` is in display points with a top-left origin.
struct RecordingCaptureRequest {
    var displayID: CGDirectDisplayID
    var sourceRect: CGRect
    /// The picked window: only it (with its menus) is recorded in `sourceRect`, not what is in front of it.
    var windowID: CGWindowID? = nil
    /// 10-bit frames in BT.2100 PQ, for an HDR recording.
    var hdr = false
    var pixelSize: CGSize
    var options: RecordingOptions
    var excludedWindows: [CGWindowID]
    var recordsMicrophone: Bool
    var recordsSystemAudio: Bool
}

/// Where samples come from: ScreenCaptureKit in the app, synthetic buffers in tests.
protocol RecordingCaptureSource: AnyObject {
    /// The display's frame in global AppKit coordinates and its backing scale; nil when it isn't connected.
    func display(_ id: CGDirectDisplayID) -> (frame: CGRect, scale: CGFloat)?
    /// How many times a second the display refreshes at most (120 on ProMotion).
    func maximumFrameRate(_ id: CGDirectDisplayID) -> Int
    /// Whether the display shows HDR and it can be captured.
    func showsHDR(_ id: CGDirectDisplayID) -> Bool
    /// Whether the chosen microphone exists and may be used.
    func microphoneAvailable(_ options: RecordingOptions) -> Bool
    /// Starts delivering samples on `queue`. `failure` is called on `queue` when capture stops by itself.
    func start(_ request: RecordingCaptureRequest, queue: DispatchQueue, output: @escaping (RecordingSample) -> Void,
               failure: @escaping (Error) -> Void, completion: @escaping (Error?) -> Void)
    /// Records `sourceRect` (the size it started with) from now on: the recorded window moved.
    func move(to sourceRect: CGRect)
    func stop()
}

extension RecordingCaptureSource {
    func move(to sourceRect: CGRect) {}
    func maximumFrameRate(_ id: CGDirectDisplayID) -> Int { 60 }
    func showsHDR(_ id: CGDirectDisplayID) -> Bool { false }
}

enum ScreenRecorderError: LocalizedError, Equatable {
    case displayUnavailable
    case lowDiskSpace
    case noFrames
    case cancelled
    case writer(String)

    var errorDescription: String? {
        switch self {
        case .displayUnavailable: return L("The display to record is no longer connected.")
        case .lowDiskSpace: return L("There is not enough free disk space to record. Free at least 1 GB and try again.")
        case .noFrames: return L("Nothing was recorded.")
        case .cancelled: return L("The recording was cancelled.")
        case .writer(let message): return message
        }
    }
}

/// Size, crop and encoder settings of a recording.
enum RecordingGeometry {
    /// `rect` (global AppKit coordinates) as display points with a top-left origin, clipped to the display.
    static func sourceRect(of rect: CGRect, displayFrame: CGRect) -> CGRect {
        let clipped = rect.intersection(displayFrame)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return .zero }
        return CGRect(x: clipped.minX - displayFrame.minX, y: displayFrame.maxY - clipped.maxY, width: clipped.width, height: clipped.height)
    }

    /// `rect` moved as little as it takes to lie inside `displayFrame`, keeping its size: where a recorded window that moved
    /// is recorded, since the video's size can't change.
    static func fit(_ rect: CGRect, in displayFrame: CGRect) -> CGRect {
        var fitted = rect
        fitted.origin.x = max(displayFrame.minX, min(rect.minX, displayFrame.maxX - rect.width))
        fitted.origin.y = max(displayFrame.minY, min(rect.minY, displayFrame.maxY - rect.height))
        return fitted
    }

    /// The rate recorded at: 120 fps only on a display that shows it, for a video small enough for the encoder to
    /// keep up (`encodes`), and never for a GIF (which keeps at most 30 of them); 30 and 60 fps as chosen.
    static func frameRate(_ framesPerSecond: Int, format: RecordingFormat, displayMaximum: Int, pixelSize: CGSize) -> Int {
        guard framesPerSecond > 60 else { return framesPerSecond }
        return format == .video && displayMaximum >= framesPerSecond && encodes(pixelSize, at: framesPerSecond) ? framesPerSecond : 60
    }

    /// Pixels a second a recording may ask of the encoder: about 70% of what an M2's HEVC master encoder sustained at
    /// 3024 × 1964 (105–112 fps, `runMasterEncodingChecks`), so the Mac keeps up while it runs everything else. At 120 fps that is
    /// up to about 2560 × 1440: an area, a window or a 1x display, not a Retina display's full screen.
    static let encoderPixelBudget: Double = 445_000_000

    /// Whether video of `pixelSize` at `framesPerSecond` is within `encoderPixelBudget`.
    static func encodes(_ pixelSize: CGSize, at framesPerSecond: Int) -> Bool {
        Double(pixelSize.width * pixelSize.height) * Double(framesPerSecond) <= encoderPixelBudget
    }

    /// Pixel size of the video: points × scale, even numbers, within what the codec encodes.
    static func pixelSize(points: CGSize, scale: CGFloat, codec: VideoCodec) -> CGSize {
        var width = max(points.width * scale, 16), height = max(points.height * scale, 16)
        let (maxSide, maxPixels): (CGFloat, CGFloat) = codec == .h264 ? (4096, 4096 * 2304) : (8192, 8192 * 4320)
        let fit = min(1, maxSide / max(width, height), (maxPixels / (width * height)).squareRoot())
        width *= fit; height *= fit
        func even(_ value: CGFloat) -> CGFloat { CGFloat(max(16, Int(value.rounded(.down)) / 2 * 2)) }
        return CGSize(width: even(width), height: even(height))
    }

    /// Average video bit rate for the quality, frame size and rate; the same as the editor's export, so a re-export
    /// at the same settings comes out about the same size.
    static func bitRate(pixelSize: CGSize, framesPerSecond: Int, quality: VideoQuality, codec: VideoCodec) -> Int {
        VideoExport.bitRate(width: pixelSize.width, height: pixelSize.height, framesPerSecond: framesPerSecond, quality: quality, codec: codec)
    }

    /// Whether the recording is drawn again before it is handed out, because the pointer, the clicks, the keys or the
    /// camera are recorded beside it.
    static func isMaster(_ options: RecordingOptions) -> Bool {
        options.format == .video && (options.showsCursor && !options.drawsPointer || options.showsClicks && !options.drawsClicks
                                     || options.showsKeystrokes && !options.drawsKeystrokes || options.recordsCameraTrack)
    }

    /// How the recording is written. A master is HEVC with B-frames at `masterBitRate`: on scrolling text at 3024 × 1964
    /// that measured 3 to 4 dB sharper than H.264 at the export rate, in a file about 10% smaller, and it encodes faster
    /// (`runMasterEncodingChecks`). What is handed out as it is keeps the chosen codec at the export rate, HEVC with
    /// B-frames (without, it measured 7 dB worse), H.264 without (they didn't help it). With B-frames the writer keeps
    /// the frame rate (`RecordingWriter.keepsFrameRate`).
    /// HDR (`hdr`) is always HEVC with B-frames (the hardware encodes 10 bits only as HEVC), at the same bit rate.
    static func encoding(pixelSize: CGSize, options: RecordingOptions, hdr: Bool = false) -> RecordingWriter.Encoding {
        guard !isMaster(options) else {
            return .init(codec: .hevc, bitRate: masterBitRate(pixelSize: pixelSize, framesPerSecond: options.framesPerSecond, quality: options.quality),
                         reordersFrames: true, hdr: hdr)
        }
        let codec: VideoCodec = hdr ? .hevc : options.codec
        return .init(codec: codec, bitRate: bitRate(pixelSize: pixelSize, framesPerSecond: options.framesPerSecond, quality: options.quality, codec: codec),
                     reordersFrames: codec == .hevc, hdr: hdr)
    }

    /// What an HDR recording is: BT.2020 colors with the PQ curve (HDR10), as its frames are captured.
    static let hdrColorProperties: [String: String] = [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_SMPTE_ST_2084_PQ,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
    ]

    /// A master's bit rate, its own so a change to exports doesn't grow recordings: 1.6 times what an HEVC export had
    /// when it was measured. 3024 × 1964 at 30 fps: 4.3 Mbps Small, 8.6 Standard, 17.1 High; at 60 fps 6.0, 12.1, 24.2.
    static func masterBitRate(pixelSize: CGSize, framesPerSecond: Int, quality: VideoQuality) -> Int {
        let bitsPerPixel: Double
        switch quality {
        case .high: bitsPerPixel = 0.096
        case .standard: bitsPerPixel = 0.048
        case .small: bitsPerPixel = 0.024
        }
        // As exports: screen content changes little between frames, so the bit rate grows slower than the frame rate.
        let motion = sqrt(Double(max(1, framesPerSecond)) / 30) * 30
        return Int(min(80_000_000, max(640_000, Double(max(2, pixelSize.width) * max(2, pixelSize.height)) * motion * bitsPerPixel)))
    }
}

/// The latest microphone level, written on the sample queue and read on main.
final class RecordingLevelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var level: Float = 0
    var value: Float {
        get { lock.lock(); defer { lock.unlock() }; return level }
        set { lock.lock(); level = newValue; lock.unlock() }
    }

    /// RMS of linear PCM samples as 0…1 (-50 dB … 0 dB); nil for other formats.
    static func level(of sample: CMSampleBuffer) -> Float? {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              description.mFormatID == kAudioFormatLinearPCM else { return nil }
        let isFloat = description.mFormatFlags & kAudioFormatFlagIsFloat != 0
        guard (isFloat && description.mBitsPerChannel == 32) || (!isFloat && description.mBitsPerChannel == 16) else { return nil }
        var size = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: &size, bufferListOut: nil, bufferListSize: 0,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil)
        guard size > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: size,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &block) == noErr else { return nil }
        var sum: Double = 0, count = 0
        for buffer in UnsafeMutableAudioBufferListPointer(list) {
            guard let data = buffer.mData else { continue }
            if isFloat {
                let samples = data.assumingMemoryBound(to: Float.self)
                let n = Int(buffer.mDataByteSize) / 4
                for i in 0..<n { sum += Double(samples[i] * samples[i]) }
                count += n
            } else {
                let samples = data.assumingMemoryBound(to: Int16.self)
                let n = Int(buffer.mDataByteSize) / 2
                for i in 0..<n { let v = Double(samples[i]) / 32768; sum += v * v }
                count += n
            }
        }
        guard count > 0 else { return 0 }
        let rms = (sum / Double(count)).squareRoot()
        guard rms > 0 else { return 0 }
        return Float(min(max((20 * log10(rms) + 50) / 50, 0), 1))
    }
}

/// How host time maps to the file: pauses are cut out, and the video starts at its first frame.
struct RecordingTimeline: Equatable {
    struct Pause: Equatable { var start: CMTime; var end: CMTime? }
    /// File time of the first frame; nil until it arrives.
    var start: CMTime?
    /// Host-time pauses; samples inside one are dropped and later samples are moved back by its length.
    private(set) var pauses: [Pause] = []

    init(start: CMTime? = nil, pauses: [Pause] = []) { self.start = start; self.pauses = pauses }

    mutating func pause(at time: CMTime) {
        guard pauses.last.map({ $0.end != nil }) ?? true else { return }
        pauses.append(Pause(start: time, end: nil))
    }

    mutating func resume(at time: CMTime) {
        guard let last = pauses.last, last.end == nil else { return }
        pauses[pauses.count - 1].end = CMTimeMaximum(time, last.start)
    }

    func isPaused(_ time: CMTime) -> Bool {
        pauses.contains { time >= $0.start && ($0.end.map { time < $0 } ?? true) }
    }

    /// Where the pause still open began.
    var openPauseStart: CMTime? { pauses.last.flatMap { $0.end == nil ? $0.start : nil } }

    /// The file time of a host time: earlier pauses removed.
    func fileTime(_ time: CMTime) -> CMTime {
        pauses.reduce(time) { result, pause in
            guard let end = pause.end, end <= time else { return result }
            return result - (end - pause.start)
        }
    }

    /// Seconds into the video of a host time. A time inside a pause is where the video goes on after it, one before
    /// the first frame is 0; nil before any frame arrived.
    func videoTime(_ time: CMTime) -> TimeInterval? {
        guard let start else { return nil }
        let pause = pauses.first { time >= $0.start && ($0.end.map { time < $0 } ?? true) }
        return max(0, (fileTime(pause?.start ?? time) - start).seconds)
    }
}

/// Writes samples into an MP4. Used only on the recorder's sample queue.
final class RecordingWriter {
    struct Summary {
        var duration: TimeInterval
        var frameCount: Int
        var hasMicrophone: Bool
        var hasSystemAudio: Bool
        var timeline: RecordingTimeline
    }

    let url: URL
    let pixelSize: CGSize
    let level = RecordingLevelMeter()
    /// Called on the sample queue when the file can't be written any more (a full disk, an encoder error).
    var onFailure: ((Error) -> Void)?

    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let microphoneInput: AVAssetWriterInput?
    private let systemInput: AVAssetWriterInput?
    private let frameDuration: CMTime
    /// Tests feed samples faster than real time: wait for the encoder instead of dropping.
    private let waitsForEncoder: Bool
    private var lastVideoTime: CMTime?
    private var lastPixelBuffer: CVPixelBuffer?
    /// A writer that reorders frames gets them at a steady rate: while the screen doesn't change, the last frame is
    /// repeated each frame. With frames far apart (ScreenCaptureKit sends one only when something changed), a B-frame is
    /// decoded after the next frame's time, a timestamp ffmpeg and browsers reject.
    let keepsFrameRate: Bool
    private(set) var timeline = RecordingTimeline()
    /// Until `begin(at:)` (the capture runs during the countdown) nothing is written; the latest frame is kept, so the
    /// video starts with the screen as it was when recording began, even if nothing moves after.
    private var holding: Bool
    private var heldFrame: CVPixelBuffer?
    /// Its first frame ends the start's timing (`RecordingLatency`); a warm-up's doesn't.
    private var timesStart = true
    private var microphoneSamples = 0
    private var systemSamples = 0
    private var isDone = false
    private(set) var frameCount = 0
    /// Of those, the ones repeated because the screen sent none (`keepsFrameRate`).
    private(set) var repeatedFrames = 0

    /// How the video is encoded (`RecordingGeometry.encoding`).
    struct Encoding: Equatable {
        var codec: VideoCodec
        var bitRate: Int
        var reordersFrames: Bool
        /// 10-bit HEVC (Main 10) tagged BT.2100 PQ, from 10-bit frames in that color space.
        var hdr = false
    }

    init(url: URL, pixelSize: CGSize, options: RecordingOptions, microphone: Bool, systemAudio: Bool, waitsForEncoder: Bool = false,
         holdsFrames: Bool = false, encoding: Encoding? = nil) throws {
        let encoding = encoding ?? RecordingGeometry.encoding(pixelSize: pixelSize, options: options)
        self.url = url
        self.pixelSize = pixelSize
        self.waitsForEncoder = waitsForEncoder
        holding = holdsFrames
        keepsFrameRate = encoding.reordersFrames
        frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(options.framesPerSecond, 1)))
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        self.writer = writer
        // Fragments are written every two seconds: a crash loses at most the last ones.
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        writer.shouldOptimizeForNetworkUse = false

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: encoding.bitRate,
            AVVideoExpectedSourceFrameRateKey: options.framesPerSecond,
            AVVideoMaxKeyFrameIntervalKey: options.framesPerSecond * 2,
            AVVideoAllowFrameReorderingKey: encoding.reordersFrames,
        ]
        if encoding.codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        if encoding.hdr { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
        var video: [String: Any] = [
            AVVideoCodecKey: encoding.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: Int(pixelSize.width),
            AVVideoHeightKey: Int(pixelSize.height),
            AVVideoCompressionPropertiesKey: compression,
        ]
        if encoding.hdr { video[AVVideoColorPropertiesKey] = RecordingGeometry.hdrColorProperties }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: video)
        videoInput.expectsMediaDataInRealTime = true
        self.videoInput = videoInput
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(videoInput) else { throw ScreenRecorderError.writer(L("The video can't be encoded.")) }
        writer.add(videoInput)

        // Each audio track is named for the editor (VideoExport.audioRoles); untagged, microphone comes first.
        func audioInput(_ role: RecordingAudioRole, channels: Int) -> AVAssetWriterInput? {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels == 1 ? 96_000 : 160_000,
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            input.metadata = role.trackMetadata
            guard writer.canAdd(input) else { return nil }
            writer.add(input)
            return input
        }
        microphoneInput = microphone ? audioInput(.microphone, channels: 1) : nil
        systemInput = systemAudio ? audioInput(.systemAudio, channels: 2) : nil
        guard writer.startWriting() else {
            throw ScreenRecorderError.writer(writer.error?.localizedDescription ?? L("The video can't be encoded."))
        }
    }

    // MARK: Pause

    func pause(at time: CMTime) { timeline.pause(at: time) }
    func resume(at time: CMTime) { timeline.resume(at: time) }

    func begin(at time: CMTime) {
        guard holding else { return }
        holding = false
        guard !isDone, writer.status == .writing, let frame = heldFrame else { return }
        heldFrame = nil
        appendVideo(frame, at: time)
    }

    // MARK: Samples

    func append(_ sample: RecordingSample) {
        guard !isDone, writer.status == .writing else { return }
        if holding {
            if case .video(let frame, _) = sample { heldFrame = frame }
            return
        }
        switch sample {
        case let .video(pixelBuffer, time): appendVideo(pixelBuffer, at: time)
        case let .audio(buffer, track, time): appendAudio(buffer, track: track, at: time)
        }
    }

    private func appendVideo(_ pixelBuffer: CVPixelBuffer, at hostTime: CMTime) {
        guard hostTime.isValid, !timeline.isPaused(hostTime) else { return }
        let time = timeline.fileTime(hostTime)
        if timeline.start == nil {
            writer.startSession(atSourceTime: time)
            timeline.start = time
        }
        if let last = lastVideoTime, time <= last { return }
        // The frames the screen didn't send since the last one, so this one comes about a frame after it.
        if keepsFrameRate { repeatLastFrame(through: time - CMTimeMultiplyByRatio(frameDuration, multiplier: 1, divisor: 2)) }
        lastPixelBuffer = pixelBuffer
        guard ready(videoInput) else { return }
        guard adaptor.append(pixelBuffer, withPresentationTime: time) else { return fail() }
        lastVideoTime = time
        frameCount += 1
        if frameCount == 1, timesStart { RecordingLatency.end(.start, "frame") }
    }

    /// Repeats the last frame each frame up to `hostTime`, while nothing on the screen changes (`keepsFrameRate`).
    /// It runs behind the clock, so a frame the screen sends a little late isn't passed.
    func repeatLastFrame(upTo hostTime: CMTime) {
        guard keepsFrameRate, !holding, !isDone, writer.status == .writing, hostTime.isValid, !timeline.isPaused(hostTime) else { return }
        repeatLastFrame(through: timeline.fileTime(hostTime))
    }

    private func repeatLastFrame(through time: CMTime) {
        guard let last = lastVideoTime, let pixelBuffer = lastPixelBuffer else { return }
        var next = last + frameDuration
        while next <= time, ready(videoInput) {
            guard adaptor.append(pixelBuffer, withPresentationTime: next) else { return fail() }
            lastVideoTime = next
            frameCount += 1
            repeatedFrames += 1
            next = next + frameDuration
        }
    }

    private func appendAudio(_ buffer: CMSampleBuffer, track: RecordingAudioTrack, at hostTime: CMTime) {
        if track == .microphone, let value = RecordingLevelMeter.level(of: buffer) { level.value = value }
        guard let input = track == .microphone ? microphoneInput : systemInput,
              let start = timeline.start, hostTime.isValid, !timeline.isPaused(hostTime) else { return }
        let time = timeline.fileTime(hostTime)
        guard time >= start, let retimed = Self.retimed(buffer, by: time - CMSampleBufferGetPresentationTimeStamp(buffer)),
              ready(input) else { return }
        guard input.append(retimed) else { return fail() }
        if track == .microphone { microphoneSamples += 1 } else { systemSamples += 1 }
    }

    private func ready(_ input: AVAssetWriterInput) -> Bool {
        guard waitsForEncoder else { return input.isReadyForMoreMediaData }
        let deadline = Date(timeIntervalSinceNow: 2)
        while !input.isReadyForMoreMediaData && Date() < deadline && writer.status == .writing { usleep(1000) }
        return input.isReadyForMoreMediaData
    }

    private func fail() {
        guard !isDone else { return }
        isDone = true
        onFailure?(writer.error ?? ScreenRecorderError.writer(L("The video can't be encoded.")))
    }

    static func retimed(_ buffer: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        guard offset != .zero else { return buffer }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return nil }
        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count) == noErr else { return nil }
        for i in timings.indices {
            timings[i].presentationTimeStamp = timings[i].presentationTimeStamp + offset
            timings[i].decodeTimeStamp = .invalid
        }
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: buffer, sampleTimingEntryCount: count,
                                              sampleTimingArray: &timings, sampleBufferOut: &copy)
        return copy
    }

    // MARK: Finish

    /// Time recorded up to `hostTime`, pauses excluded.
    func duration(at hostTime: CMTime) -> TimeInterval {
        guard let start = timeline.start else { return 0 }
        let end = timeline.fileTime(timeline.openPauseStart ?? hostTime)
        return max(0, (end - start).seconds)
    }

    /// Ends the file at `hostTime` (or where an open pause began). When the screen didn't change at the end,
    /// the last frame is repeated so the video lasts until then.
    func finish(at hostTime: CMTime, completion: @escaping (Result<Summary, Error>) -> Void) {
        guard !isDone else { return completion(.failure(writer.error ?? ScreenRecorderError.cancelled)) }
        isDone = true
        guard writer.status == .writing else { return completion(.failure(writer.error ?? ScreenRecorderError.noFrames)) }
        guard let start = timeline.start, var last = lastVideoTime, let pixelBuffer = lastPixelBuffer else {
            heldFrame = nil
            writer.cancelWriting()
            return completion(.failure(ScreenRecorderError.noFrames))
        }
        var end = timeline.fileTime(timeline.openPauseStart ?? hostTime)
        if end <= last { end = last + frameDuration }
        let repeated = end - frameDuration
        if keepsFrameRate {
            repeatLastFrame(through: repeated)
            last = lastVideoTime ?? last
        }
        if repeated > last, ready(videoInput), adaptor.append(pixelBuffer, withPresentationTime: repeated) { frameCount += 1 }
        lastPixelBuffer = nil
        heldFrame = nil
        videoInput.markAsFinished()
        microphoneInput?.markAsFinished()
        systemInput?.markAsFinished()
        writer.endSession(atSourceTime: end)
        let summary = Summary(duration: (end - start).seconds, frameCount: frameCount,
                              hasMicrophone: microphoneSamples > 0, hasSystemAudio: systemSamples > 0, timeline: timeline)
        let writer = self.writer
        RecordingLatency.mark(.stop, "flush")
        writer.finishWriting {
            if writer.status == .completed { completion(.success(summary)) }
            else { completion(.failure(writer.error ?? ScreenRecorderError.writer(L("The video can't be encoded.")))) }
        }
    }

    func cancel() {
        isDone = true
        lastPixelBuffer = nil
        heldFrame = nil
        if writer.status == .writing { writer.cancelWriting() }
    }

    // MARK: Warm-up

    private static let warmLock = NSLock()
    private static var warmedCodecs: Set<VideoCodec> = []
    /// Whether a recording is going (the screen's, or a phone's): a warm-up stays away from its encoder, which is
    /// loaded anyway.
    static var isRecordingNow: () -> Bool = { ScreenRecorder.isRecordingNow || PhoneCaptureWindowController.isRecordingNow }
    #if DEBUG
    static var warmedCodecsForTesting: Set<VideoCodec> { warmLock.withLock { warmedCodecs } }
    static func resetWarmUpForTesting() { warmLock.withLock { warmedCodecs = [] } }
    #endif

    /// Loads the encoder `options` record with, once a launch, off the main thread: a small writer is made in the
    /// temporary folder, takes a frame and is deleted. The first writer of a launch took 340 ms in the app (790 ms in
    /// the test run), the next ones 8 ms, so the recording overlay does this while an area is chosen and Start doesn't
    /// wait for it. Not while a recording is going. `completion` is called once it's done, on a background queue, or at
    /// once when there was nothing to do. Main thread.
    static func warmUp(_ options: RecordingOptions, completion: (() -> Void)? = nil) {
        guard !isRecordingNow() else { completion?(); return }
        let size = CGSize(width: 320, height: 192)
        let encoding = RecordingGeometry.encoding(pixelSize: size, options: options)
        let first = warmLock.withLock { warmedCodecs.insert(encoding.codec).inserted }
        guard first else { completion?(); return }
        DispatchQueue.global(qos: .userInitiated).async {
            defer { completion?() }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("NeatShot-warm-up-\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: url) }
            guard let writer = try? RecordingWriter(url: url, pixelSize: size, options: options, microphone: false,
                                                    systemAudio: options.recordsSystemAudio, encoding: encoding) else { return }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
            writer.timesStart = false
            if let buffer { writer.append(.video(buffer, CMClockGetTime(CMClockGetHostTimeClock()))) }
            writer.cancel()
        }
    }
}

/// Records the screen through ScreenCaptureKit into an MP4 (`RecordingServices.makeEngine`).
final class ScreenRecorder: RecordingEngine {
    /// Recording stops when the disk has less than this left.
    static let minimumFreeSpace: Int64 = 1_000_000_000
    /// In-progress folders of running recordings; recovery leaves them alone.
    static private(set) var activeDirectories: Set<URL> = []
    private static let lock = NSLock()
    static func isActive(_ directory: URL) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return activeDirectories.contains(directory.standardizedFileURL)
    }
    /// Whether a recording is starting, warmed up for a countdown, going or being finished.
    static var isRecordingNow: Bool {
        lock.lock(); defer { lock.unlock() }
        return !activeDirectories.isEmpty
    }
    private static func setActive(_ directory: URL, _ active: Bool) {
        lock.lock(); defer { lock.unlock() }
        if active { activeDirectories.insert(directory.standardizedFileURL) } else { activeDirectories.remove(directory.standardizedFileURL) }
    }

    /// `ready`: capturing after `warmUp`, waiting for `start` to begin recording.
    private enum State { case idle, starting, ready, recording, finishing, done }

    var onFinish: ((Result<RecordingResult, Error>) -> Void)?
    private(set) var isPaused = false
    /// Free bytes on the volume of a URL; replaced in tests.
    var freeSpace: (URL) -> Int64? = ScreenRecorder.availableCapacity

    private let source: RecordingCaptureSource
    private let input: RecordingInputSource
    private let clock: () -> CMTime
    private let directory: URL
    private let waitsForEncoder: Bool
    /// Whether the last frame is repeated on a timer while the screen doesn't change (`RecordingWriter.keepsFrameRate`).
    /// Off in tests, whose clock isn't the host's.
    private let repeatsFrames: Bool
    private let queue = DispatchQueue(label: "ENShot.ScreenRecorder.samples", qos: .userInitiated)
    private var state = State.idle
    private var writer: RecordingWriter?
    private var folder: URL?
    private var target: RecordingTarget?
    private var options = RecordingOptions()
    private var startTime: CMTime?
    private var pausedAt: CMTime?
    private var pausedTotal = CMTime.zero
    private var finalElapsed: TimeInterval?
    private var timer: Timer?
    private var frameTimer: DispatchSourceTimer?
    private var ticks = 0
    private var screenObserver: NSObjectProtocol?
    /// Why the capture or the writer failed before the start was reported; the start completion gives it.
    private var startFailure: Error?
    /// Whether recording begins as soon as the capture runs: false between `warmUp` and `start`.
    private var beginsWhenRunning = true
    private var startCompletion: ((Error?) -> Void)?
    /// The pointer, clicks and keys, written beside the video for the editor.
    private var events: RecordingEventLog?
    private var eventSource: RecordingEvents.Source?
    /// `events.partial`, so a crash keeps the events too.
    private var journal: RecordingEventJournal?
    /// What is recorded now, in global AppKit coordinates: where recording started until a recorded window moves.
    private var area: CGRect?
    /// The camera, when it is recorded beside the video.
    private var cameraWriter: RecordingCameraWriter?
    /// Where the camera's live bubble is, in the area's top-left points.
    private var cameraFrame: RecordingEvents.Rect?

    init(source: RecordingCaptureSource = ScreenCaptureSource(), input: RecordingInputSource = SystemRecordingInput(),
         clock: @escaping () -> CMTime = { CMClockGetTime(CMClockGetHostTimeClock()) },
         directory: URL = RecordingRecovery.directory, waitsForEncoder: Bool = false, repeatsFrames: Bool = false) {
        self.source = source
        self.input = input
        self.clock = clock
        self.directory = directory
        self.waitsForEncoder = waitsForEncoder
        self.repeatsFrames = repeatsFrames
    }

    deinit {
        timer?.invalidate()
        frameTimer?.cancel()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    var elapsed: TimeInterval {
        if let finalElapsed { return finalElapsed }
        guard let startTime else { return 0 }
        let now = pausedAt ?? clock()
        return max(0, (now - startTime - pausedTotal).seconds)
    }

    var microphoneLevel: Float {
        guard state == .recording, !isPaused, let writer else { return 0 }
        return writer.level.value
    }

    /// The in-progress folder of this recording (tests, recovery).
    var recordingFolder: URL? { folder }

    #if DEBUG
    /// Capturing after `warmUp`, waiting for `start`.
    var isWarmForTesting: Bool { state == .ready }
    /// Frames the writer repeated because the screen didn't send one (`RecordingWriter.keepsFrameRate`), once finished.
    var repeatedFramesForTesting: Int { writer?.repeatedFrames ?? 0 }
    #endif

    func warmUp(target: RecordingTarget, options: RecordingOptions, excludedWindows: [CGWindowID]) -> Error? {
        guard state == .idle else { return ScreenRecorderError.cancelled }
        beginsWhenRunning = false
        return open(target: target, options: options, excludedWindows: excludedWindows)
    }

    func start(target: RecordingTarget, options: RecordingOptions, excludedWindows: [CGWindowID], completion: @escaping (Error?) -> Void) {
        switch state {
        case .idle:
            startCompletion = completion
            if let error = open(target: target, options: options, excludedWindows: excludedWindows) { report(error) }
        case .starting where !beginsWhenRunning:
            // Warmed up, and the capture is still starting: recording begins as soon as it runs.
            beginsWhenRunning = true
            startCompletion = completion
        case .ready:
            begin()
            completion(nil)
        case .done where startFailure != nil:
            completion(startFailure)
        default:
            completion(ScreenRecorderError.cancelled)
        }
    }

    private func report(_ error: Error?) {
        let completion = startCompletion
        startCompletion = nil
        completion?(error)
    }

    /// Checks what can be checked at once, creates the folder and the writer, and starts the capture. An error means
    /// nothing was started.
    private func open(target: RecordingTarget, options: RecordingOptions, excludedWindows: [CGWindowID]) -> Error? {
        var options = options.validated()
        guard let display = source.display(target.displayID) else { return ScreenRecorderError.displayUnavailable }
        let sourceRect = RecordingGeometry.sourceRect(of: target.rect, displayFrame: display.frame)
        guard sourceRect.width >= 1, sourceRect.height >= 1 else { return ScreenRecorderError.displayUnavailable }
        if let free = freeSpace(directory), free < Self.minimumFreeSpace { return ScreenRecorderError.lowDiskSpace }

        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = folder.appendingPathComponent(RecordingRecovery.videoFileName)
        let pixelSize = RecordingGeometry.pixelSize(points: sourceRect.size, scale: display.scale, codec: options.codec)
        options.framesPerSecond = RecordingGeometry.frameRate(options.framesPerSecond, format: options.format,
                                                              displayMaximum: source.maximumFrameRate(target.displayID), pixelSize: pixelSize)
        // HDR only where the display shows it, and never as a GIF.
        options.recordsHDR = RecordingOptions.offersHDR && options.recordsHDR && options.format == .video && source.showsHDR(target.displayID)
        let microphone = options.microphoneID != nil && source.microphoneAvailable(options)
        let writer: RecordingWriter
        // Marked running before it exists, so launch recovery scanning meanwhile can't delete it as an empty leftover.
        Self.setActive(folder, true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let info = RecordingRecovery.Info(title: target.title, sourceApp: target.sourceApp, startedAt: Date(), format: options.format,
                                              hasMicrophone: microphone, hasSystemAudio: options.recordsSystemAudio)
            try JSONEncoder().encode(info).write(to: folder.appendingPathComponent(RecordingRecovery.infoFileName), options: .atomic)
            writer = try RecordingWriter(url: url, pixelSize: pixelSize, options: options, microphone: microphone,
                                         systemAudio: options.recordsSystemAudio, waitsForEncoder: waitsForEncoder, holdsFrames: !beginsWhenRunning,
                                         encoding: RecordingGeometry.encoding(pixelSize: pixelSize, options: options, hdr: options.recordsHDR))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            Self.setActive(folder, false)
            return error
        }
        RecordingLatency.mark(.start, "writer")
        writer.onFailure = { [weak self] error in DispatchQueue.main.async { self?.writerFailed(error) } }
        self.writer = writer
        cameraWriter = options.recordsCameraTrack
            ? RecordingCameraWriter(url: folder.appendingPathComponent(RecordingCameraWriter.fileName), waitsForEncoder: waitsForEncoder) : nil
        self.folder = folder
        self.target = target
        self.options = options
        state = .starting
        let area = target.rect.intersection(display.frame)
        self.area = area
        startEvents(area: area, display: display, pixelSize: pixelSize)

        let request = RecordingCaptureRequest(displayID: target.displayID, sourceRect: sourceRect, windowID: target.windowID, hdr: options.recordsHDR,
                                              pixelSize: pixelSize, options: options, excludedWindows: excludedWindows, recordsMicrophone: microphone,
                                              recordsSystemAudio: options.recordsSystemAudio)
        source.start(request, queue: queue, output: { [weak writer] sample in writer?.append(sample) },
                     failure: { [weak self] error in DispatchQueue.main.async { self?.captureFailed(error) } },
                     completion: { [weak self] error in DispatchQueue.main.async { self?.started(error) } })
        return nil
    }

    private func started(_ error: Error?) {
        guard state == .starting else {
            // Discarded, or failed, while starting.
            source.stop()
            return report(error ?? startFailure ?? ScreenRecorderError.cancelled)
        }
        if let error {
            state = .done
            startFailure = error
            source.stop()
            input.stop()
            cleanUp(deleting: true)
            reportWarmFailure(error)
            return report(error)
        }
        state = .ready
        if beginsWhenRunning { RecordingLatency.mark(.start, "capture") } else { RecordingLatency.mark(.start, "warm") }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                                                queue: .main) { [weak self] _ in self?.checkDisplay() }
        guard beginsWhenRunning else { return }
        begin()
        report(nil)
    }

    /// Recording begins now: the time starts, and the writer takes frames from here, the screen as it is first.
    private func begin() {
        state = .recording
        let now = clock()
        startTime = now
        queue.async { [writer] in writer?.begin(at: now) }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if repeatsFrames, let writer, writer.keepsFrameRate {
            // Every two frames, a tenth of a second behind: a frame the screen sends late still gets in.
            let frameTimer = DispatchSource.makeTimerSource(queue: queue)
            let period = 2 / Double(max(options.framesPerSecond, 1)), clock = self.clock
            frameTimer.schedule(deadline: .now() + period, repeating: period, leeway: .milliseconds(5))
            frameTimer.setEventHandler { [weak writer] in writer?.repeatLastFrame(upTo: clock() - CMTime(value: 1, timescale: 10)) }
            frameTimer.resume()
            self.frameTimer = frameTimer
        }
    }

    func pause() {
        guard state == .recording, !isPaused else { return }
        let now = clock()
        isPaused = true
        pausedAt = now
        queue.async { [writer] in writer?.pause(at: now) }
    }

    func resume() {
        guard state == .recording, isPaused, let pausedAt else { return }
        let now = clock()
        pausedTotal = pausedTotal + CMTimeMaximum(now - pausedAt, .zero)
        self.pausedAt = nil
        isPaused = false
        queue.async { [writer] in writer?.resume(at: now) }
    }

    func stop() { finish(.user) }
    func stop(because reason: RecordingStopReason) { finish(reason) }

    func follow(_ rect: CGRect) {
        guard state == .starting || state == .ready || state == .recording, let area, let target,
              let display = source.display(target.displayID) else { return }
        let moved = RecordingGeometry.fit(CGRect(origin: rect.origin, size: area.size), in: display.frame)
        guard moved != area else { return }
        self.area = moved
        source.move(to: RecordingGeometry.sourceRect(of: moved, displayFrame: display.frame))
        // The pointer stays in the video's coordinates.
        events?.move(to: moved)
    }

    func discard() {
        guard state == .starting || state == .ready || state == .recording else { return }
        state = .done
        source.stop()
        input.stop()
        queue.async { [writer, cameraWriter] in writer?.cancel(); cameraWriter?.cancel() }
        cleanUp(deleting: true)
    }

    // MARK: Camera

    var cameraFrames: ((CVPixelBuffer, CMTime) -> Void)? {
        guard let cameraWriter, let writer else { return nil }
        return { [queue] pixels, time in queue.async { cameraWriter.append(pixels, at: time, timeline: writer.timeline) } }
    }

    func placeCamera(_ frame: CGRect) {
        guard let area else { return }
        cameraFrame = frame.intersects(area)
            ? RecordingEvents.Rect(x: frame.minX - area.minX, y: area.maxY - frame.maxY, width: frame.width, height: frame.height) : nil
    }

    // MARK: Events for the editor

    /// The pointer is followed from the start, so the video's first frame knows where it is.
    private func startEvents(area: CGRect, display: (frame: CGRect, scale: CGFloat), pixelSize: CGSize) {
        guard let target else { return }
        let log = RecordingEventLog(area: area)
        events = log
        let kind: RecordingEvents.SourceKind = target.windowID != nil ? .window : area == display.frame ? .display : .area
        // Global coordinates from the main display's top-left corner, as Quartz counts them.
        let top = NSScreen.screens.first?.frame.maxY ?? display.frame.maxY
        eventSource = RecordingEvents.Source(kind: kind, frame: .init(x: area.minX, y: top - area.maxY, width: area.width, height: area.height),
                                             scale: display.scale, videoSize: .init(width: pixelSize.width, height: pixelSize.height),
                                             displayID: target.displayID, windowID: target.windowID, app: target.sourceApp,
                                             cursorScale: Self.pointerSize())
        if let folder, let eventSource {
            journal = RecordingEventJournal(folder: folder, header: .init(framesPerSecond: options.framesPerSecond, source: eventSource,
                                                                          inVideo: Self.inVideo(options), shows: Self.shows(options),
                                                                          clickColor: options.clickColor))
        }
        let clock = self.clock
        input.start { [weak log] event in log?.record(event, at: clock()) }
    }

    /// Accessibility › Display › Pointer size: 1 by default, up to 4.
    static func pointerSize() -> Double {
        let size = CFPreferencesCopyAppValue("mouseDriverCursorSize" as CFString, "com.apple.universalaccess" as CFString) as? Double
        return size.map { min(max($0, 1), 4) } ?? 1
    }

    func logKey(_ text: String) {
        guard state == .recording, !isPaused else { return }
        events?.key(text, at: clock())
    }

    func logTyping() {
        guard state == .recording, !isPaused else { return }
        events?.typed(at: clock())
    }

    func logMarker() {
        guard state == .recording, !isPaused else { return }
        events?.mark(at: clock())
    }

    /// What is drawn into the video itself.
    private static func inVideo(_ options: RecordingOptions) -> RecordingEvents.InVideo {
        RecordingEvents.InVideo(cursor: options.drawsPointer, clicks: options.drawsClicks, keys: options.drawsKeystrokes,
                                camera: options.showsCamera && !options.recordsCameraTrack)
    }

    /// What the user chose to show.
    private static func shows(_ options: RecordingOptions) -> RecordingEvents.InVideo {
        RecordingEvents.InVideo(cursor: options.showsCursor, clicks: options.showsClicks, keys: options.showsKeystrokes, camera: options.showsCamera)
    }

    /// Adds what was logged since the last time to `events.partial`, with the writer's timeline.
    private func saveEvents() {
        guard let events, let journal else { return }
        var chunk = events.journalChunk()
        queue.async { [writer] in
            guard let writer else { return }
            chunk.timeline = .init(writer.timeline)
            journal.append(chunk)
        }
    }

    /// Writes `events.json` into the recording's folder; nil when there is nothing to write or it can't be written.
    private static func writeEvents(_ log: RecordingEventLog?, source: RecordingEvents.Source?, options: RecordingOptions,
                                    timeline: RecordingTimeline, duration: TimeInterval, camera: RecordingEvents.Camera?,
                                    folder: URL) -> (url: URL, events: RecordingEvents)? {
        guard let log, let source, timeline.start != nil else { return nil }
        var events = log.events(timeline: timeline, duration: duration, framesPerSecond: options.framesPerSecond, source: source,
                                inVideo: inVideo(options), shows: shows(options))
        events.camera = camera
        events.clickColor = options.clickColor
        let url = folder.appendingPathComponent(RecordingEvents.fileName)
        return (try? events.write(to: url)) == nil ? nil : (url, events)
    }

    /// Runs ten times a second while recording: the GIF limit, then free disk space and saving the events every two seconds.
    func tick() {
        guard state == .recording else { return }
        if options.format == .gif, elapsed >= RecordingOptions.gifMaxDuration { return finish(.gifLimit) }
        ticks += 1
        if ticks % 20 == 1, let folder, let free = freeSpace(folder), free < Self.minimumFreeSpace { return finish(.lowDiskSpace) }
        if ticks % 20 == 0 { saveEvents() }
    }

    private func checkDisplay() {
        guard state == .ready || state == .recording, let target, source.display(target.displayID) == nil else { return }
        if state == .ready { return failStart(ScreenRecorderError.displayUnavailable) }
        finish(.displayDisconnected)
    }

    private func captureFailed(_ error: Error) {
        guard state == .starting || state == .ready || state == .recording else { return }
        if state != .recording { return failStart(error) }
        if let target, source.display(target.displayID) == nil { return finish(.displayDisconnected) }
        finish(.failed(error.localizedDescription))
    }

    private func writerFailed(_ error: Error) {
        guard state == .starting || state == .ready || state == .recording else { return }
        if state != .recording { return failStart(error) }
        if let folder, let free = freeSpace(folder), free < Self.minimumFreeSpace { return finish(.lowDiskSpace) }
        finish(.failed(error.localizedDescription))
    }

    /// A recording that fails before it was reported as started is a failed start: nothing was shown as recording,
    /// so its first frames and its folder go now (not at the next launch's recovery), and `started` reports the error.
    private func failStart(_ error: Error) {
        state = .done
        startFailure = error
        source.stop()
        input.stop()
        queue.async { [writer, cameraWriter] in writer?.cancel(); cameraWriter?.cancel() }
        cleanUp(deleting: true)
        reportWarmFailure(error)
    }

    /// A capture warmed up for a countdown that fails before `start` says so at once, through `onFinish`, so the
    /// countdown doesn't run on for nothing. `start` still reports it.
    private func reportWarmFailure(_ error: Error) {
        guard !beginsWhenRunning, startCompletion == nil else { return }
        onFinish?(.failure(error))
    }

    /// Ends the recording, keeping what was recorded, and reports it through `onFinish`.
    private func finish(_ reason: RecordingStopReason) {
        guard state == .recording || state == .starting, let writer, let folder else { return }
        state = .finishing
        let end = pausedAt ?? clock()
        finalElapsed = elapsed
        timer?.invalidate()
        timer = nil
        frameTimer?.cancel()
        frameTimer = nil
        source.stop()
        input.stop()
        // Should NeatShot quit while the file is finished.
        saveEvents()
        let pixelSize = writer.pixelSize
        let url = writer.url
        let events = self.events, eventSource = self.eventSource, options = self.options, journal = self.journal
        let cameraWriter = self.cameraWriter, cameraFrame = self.cameraFrame
        queue.async { [weak self, queue] in
            // Behind the frames still queued.
            RecordingLatency.mark(.stop, "queue")
            let timeline = writer.timeline
            // The camera ends where the screen does.
            let finishing = DispatchGroup()
            var cameraURL: URL?
            if let cameraWriter {
                finishing.enter()
                cameraWriter.finish(at: timeline.fileTime(timeline.openPauseStart ?? end)) { cameraURL = $0; finishing.leave() }
            }
            writer.finish(at: end) { result in finishing.notify(queue: queue) {
                let camera = cameraURL.flatMap { url in cameraWriter?.pixelSize.map { size in
                    RecordingEvents.Camera(file: url.lastPathComponent, size: .init(width: size.width, height: size.height), mirrored: true,
                                           shape: options.cameraShape, frame: cameraFrame, cornerRadius: options.cameraShape.cornerFraction)
                } }
                // A file whose writer failed (a full disk) still has its fragments: make those playable.
                let salvaged: Result<RecordingResult, Error>
                RecordingLatency.mark(.stop, "file")
                switch result {
                case .success(let summary):
                    let written = Self.writeEvents(events, source: eventSource, options: options, timeline: summary.timeline,
                                                   duration: summary.duration, camera: camera, folder: folder)
                    RecordingLatency.mark(.stop, "events")
                    journal?.close(deleting: written != nil)
                    salvaged = .success(RecordingResult(fileURL: url, duration: summary.duration, pixelSize: pixelSize,
                                                        hasMicrophone: summary.hasMicrophone, hasSystemAudio: summary.hasSystemAudio,
                                                        stopReason: reason, eventsURL: written?.url,
                                                        edit: RecordingResult.startingEdit(events: written?.events), cameraURL: cameraURL))
                case .failure(let error):
                    if var result = RecordingRecovery.recover(folder: folder)?.result {
                        result.stopReason = reason == .user ? .failed(error.localizedDescription) : reason
                        if let written = Self.writeEvents(events, source: eventSource, options: options, timeline: timeline,
                                                          duration: result.duration, camera: camera, folder: folder) {
                            result.eventsURL = written.url
                            result.edit = RecordingResult.startingEdit(events: written.events)
                        }
                        journal?.close(deleting: result.eventsURL != nil)
                        salvaged = .success(result)
                    } else {
                        salvaged = .failure(error)
                    }
                }
                DispatchQueue.main.async { self?.finished(salvaged) }
            } }
        }
    }

    private func finished(_ result: Result<RecordingResult, Error>) {
        state = .done
        if case .failure = result { cleanUp(deleting: true) } else { cleanUp(deleting: false) }
        onFinish?(result)
    }

    private func cleanUp(deleting: Bool) {
        timer?.invalidate()
        timer = nil
        frameTimer?.cancel()
        frameTimer = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        journal?.close(deleting: false)
        journal = nil
        guard let folder else { return }
        Self.setActive(folder, false)
        if deleting {
            // After the writer has let go of the file.
            queue.async { try? FileManager.default.removeItem(at: folder) }
        }
    }

    static func availableCapacity(_ url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path) && probe.pathComponents.count > 1 { probe.deleteLastPathComponent() }
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }
}

/// ScreenCaptureKit for the screen and system sound, AVCaptureSession for the microphone.
final class ScreenCaptureSource: NSObject, RecordingCaptureSource, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    // Capture configuration, device start/stop and delegate callbacks share one owner queue.
    // In particular, a queued microphone start can never run after its stop.
    private let lifecycleQueue = DispatchQueue(label: "ENShot.ScreenCaptureSource.lifecycle", qos: .userInitiated)
    private let loadContent: (@escaping (SCShareableContent?, Error?) -> Void) -> Void
    private var generation: UInt64 = 0
    private var sampleQueue: DispatchQueue?
    private var microphoneOutput: AVCaptureAudioDataOutput?
    private var stream: SCStream?
    private var microphone: AVCaptureSession?
    private var microphoneClock: CMClock?
    private var output: ((RecordingSample) -> Void)?
    private var failure: ((Error) -> Void)?
    private var stopped = true
    /// What the stream records, and the area in it: kept so a recorded window that moves can be followed.
    private var configuration: SCStreamConfiguration?
    private var sourceRect: CGRect = .zero
    /// How the picked window is recorded (`windowOnly`); nil when the display is.
    private(set) var windowOnlyPlan: (apps: Set<pid_t>, excepted: Set<CGWindowID>)?
    /// Why the last picked window was recorded as the display instead of on its own; nil when it was recorded alone.
    /// For a runtime check's report.
    private static let missLock = NSLock()
    private static var miss: String?
    static var lastWindowOnlyMiss: String? { missLock.withLock { miss } }
    /// How many more times the windows are listed when the picked one isn't among them with its app (one that just
    /// opened), and how long apart.
    static let listingRetries = 4
    static let listingRetryDelay: TimeInterval = 0.2

    init(loadContent: @escaping (@escaping (SCShareableContent?, Error?) -> Void) -> Void = {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false, completionHandler: $0)
    }) {
        self.loadContent = loadContent
        super.init()
    }

    func display(_ id: CGDirectDisplayID) -> (frame: CGRect, scale: CGFloat)? {
        screen(id).map { ($0.frame, $0.backingScaleFactor) }
    }

    func maximumFrameRate(_ id: CGDirectDisplayID) -> Int { screen(id)?.maximumFramesPerSecond ?? 60 }
    func showsHDR(_ id: CGDirectDisplayID) -> Bool { screen(id).map(Self.showsHDR) ?? false }

    /// ScreenCaptureKit captures HDR from macOS 15 on, on Apple silicon, from a display with headroom above SDR white.
    static func showsHDR(_ screen: NSScreen) -> Bool {
        #if arch(arm64)
        guard #available(macOS 15.0, *) else { return false }
        return screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1
        #else
        return false
        #endif
    }

    private func screen(_ id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
    }

    func microphoneAvailable(_ options: RecordingOptions) -> Bool {
        guard let id = options.microphoneID, AVCaptureDevice(uniqueID: id) != nil else { return false }
        return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// The windows to leave out: NeatShot's HUD and frame, and the desktop's icons and widgets when they are hidden.
    static func excludedWindows(_ windows: [SCWindow], ids: Set<CGWindowID>, hidesDesktopIcons: Bool) -> [SCWindow] {
        windows.filter { window in
            ids.contains(window.windowID)
                || hidesDesktopIcons && isDesktopItem(bundleID: window.owningApplication?.bundleIdentifier, layer: window.windowLayer, title: window.title)
        }
    }

    /// Finder's desktop icons, or a desktop widget: Notification Center draws widgets below the normal windows, and its
    /// notifications and panel above them.
    static func isDesktopItem(bundleID: String?, layer: Int, title: String?) -> Bool {
        switch bundleID {
        case "com.apple.finder": return layer == Int(CGWindowLevelForKey(.desktopIconWindow)) || (layer < 0 && (title ?? "").isEmpty)
        case "com.apple.notificationcenterui": return layer < 0
        default: return false
        }
    }

    /// A window as `windowOnly` sees it. `frame` is in global points with a top-left origin, as ScreenCaptureKit lists it.
    struct ListedWindow: Equatable {
        var id: CGWindowID
        /// Its app's process; 0 when it has none.
        var pid: pid_t
        var layer: Int
        var frame: CGRect
        var isFinder = false

        init(id: CGWindowID, pid: pid_t, layer: Int, frame: CGRect, isFinder: Bool = false) {
            self.id = id; self.pid = pid; self.layer = layer; self.frame = frame; self.isFinder = isFinder
        }

        init(_ window: SCWindow) {
            self.init(id: window.windowID, pid: window.owningApplication?.processID ?? 0, layer: window.windowLayer, frame: window.frame,
                      isFinder: window.owningApplication?.bundleIdentifier == "com.apple.finder")
        }
    }

    /// The window as the window server lists it (its app, level and frame), for when ScreenCaptureKit doesn't know its app.
    static func windowServerWindow(_ id: CGWindowID) -> ListedWindow? {
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              info[kCGWindowNumber as String] as? CGWindowID == id, let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { return nil }
        return ListedWindow(id: id, pid: pid, layer: info[kCGWindowLayer as String] as? Int ?? 0, frame: bounds)
    }

    /// Whether `windows` and `apps` (ScreenCaptureKit's) have the picked window and its app, so it can be recorded alone.
    static func lists(_ id: CGWindowID, in windows: [ListedWindow], apps: Set<pid_t>) -> Bool {
        windows.contains { $0.id == id && $0.pid != 0 && apps.contains($0.pid) }
    }

    /// What a picked window is recorded with: the apps whose windows are drawn, and those apps' windows left out.
    /// Drawn: the window's app, so its menus, popovers and sheets come along (a window alone has none); NeatShot, for
    /// the camera bubble; and the wallpaper's owner (WindowManager on macOS 27), behind the window's rounded corners.
    /// Left out: the app's other windows, unless they lie inside the window (a sheet, a panel), NeatShot's own windows
    /// and `excluded`, and everything else of the wallpaper's owner. Other apps' windows, notifications included, aren't
    /// drawn, even in front of it. `owner` is the window as the window server lists it, for when ScreenCaptureKit lists
    /// it without its app. Nil when the window or its app is gone: the display is recorded instead.
    static func windowOnly(_ windows: [ListedWindow], window id: CGWindowID, ownPID: pid_t, display: CGRect,
                           excluded: Set<CGWindowID>, owner: ListedWindow? = nil) -> (apps: Set<pid_t>, excepted: Set<CGWindowID>)? {
        let listed = windows.first { $0.id == id && $0.pid != 0 }
        guard let target = listed ?? owner.flatMap({ $0.id == id && $0.pid != 0 ? $0 : nil }) else { return nil }
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        let wallpaper = Set(windows.filter { $0.layer < iconLevel && !$0.isFinder && $0.pid != 0 && $0.frame.intersects(display) }.map(\.pid))
        let apps = wallpaper.union([target.pid, ownPID])
        var excepted = excluded
        for window in windows where window.id != id && apps.contains(window.pid) {
            if window.pid == target.pid {
                // A normal window beside it, or Finder's desktop icons when it's a Finder window.
                if window.layer == 0 && !target.frame.contains(window.frame) || window.layer < 0 { excepted.insert(window.id) }
            } else if window.pid == ownPID {
                if window.layer <= 0 { excepted.insert(window.id) }
            } else if window.layer >= iconLevel {
                excepted.insert(window.id)
            }
        }
        return (apps, excepted)
    }

    func start(_ request: RecordingCaptureRequest, queue: DispatchQueue, output: @escaping (RecordingSample) -> Void,
               failure: @escaping (Error) -> Void, completion: @escaping (Error?) -> Void) {
        lifecycleQueue.async {
            self.stopCapture()
            self.generation += 1
            let generation = self.generation
            self.output = output
            self.failure = failure
            self.sampleQueue = queue
            self.sourceRect = request.sourceRect
            self.stopped = false
            self.listContent(picking: request.windowID, generation: generation) { [weak self] content, error in
                RecordingLatency.mark(.start, "content")
                guard let self else { return completion(ScreenRecorderError.cancelled) }
                self.lifecycleQueue.async {
                    guard !self.stopped, self.generation == generation else { return completion(ScreenRecorderError.cancelled) }
                    guard let content else { return completion(error ?? ScreenRecorderError.displayUnavailable) }
                    guard let display = content.displays.first(where: { $0.displayID == request.displayID }) else {
                        return completion(ScreenRecorderError.displayUnavailable)
                    }
                    let filter: SCContentFilter
                    let listed = content.windows.map(ListedWindow.init), apps = Set(content.applications.map(\.processID))
                    let plan = request.windowID.flatMap { id -> (apps: Set<pid_t>, excepted: Set<CGWindowID>)? in
                        let listsIt = Self.lists(id, in: listed, apps: apps)
                        let owner = listsIt ? nil : Self.windowServerWindow(id)
                        // Its app must be among ScreenCaptureKit's to be drawn at all.
                        guard listsIt || owner.map({ apps.contains($0.pid) }) == true else {
                            Self.noteMiss(id, listed: listed, owner: owner)
                            return nil
                        }
                        let plan = Self.windowOnly(listed, window: id, ownPID: getpid(), display: display.frame,
                                                   excluded: Set(request.excludedWindows), owner: owner)
                        if plan == nil { Self.noteMiss(id, listed: listed, owner: owner) }
                        return plan
                    }
                    if plan != nil || request.windowID == nil { Self.missLock.withLock { Self.miss = nil } }
                    if let plan {
                        filter = SCContentFilter(display: display, including: content.applications.filter { plan.apps.contains($0.processID) },
                                                 exceptingWindows: content.windows.filter { plan.excepted.contains($0.windowID) })
                    } else {
                        let excluded = Self.excludedWindows(content.windows, ids: Set(request.excludedWindows), hidesDesktopIcons: request.options.hidesDesktopIcons)
                        filter = SCContentFilter(display: display, excludingWindows: excluded)
                    }
                    self.windowOnlyPlan = plan
                    let configuration = SCStreamConfiguration()
                    // Where the window is now, when it moved while the content was listed.
                    configuration.sourceRect = self.sourceRect
                    configuration.width = Int(request.pixelSize.width)
                    configuration.height = Int(request.pixelSize.height)
                    configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(request.options.framesPerSecond))
                    configuration.showsCursor = request.options.drawsPointer
                    configuration.queueDepth = 5
                    configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                    configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
                    if request.hdr, #available(macOS 15.0, *) {
                        // As the writer tags it (`RecordingGeometry.hdrColorProperties`), for any HDR display.
                        configuration.captureDynamicRange = .hdrCanonicalDisplay
                        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                        configuration.colorSpaceName = CGColorSpace.itur_2100_PQ
                        configuration.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_2020
                    }
                    configuration.capturesAudio = request.recordsSystemAudio
                    configuration.excludesCurrentProcessAudio = true
                    configuration.sampleRate = 48_000
                    configuration.channelCount = 2
                    let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
                    do {
                        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.lifecycleQueue)
                        if request.recordsSystemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.lifecycleQueue) }
                        if request.recordsMicrophone { try self.startMicrophone(request.options) }
                    } catch {
                        self.stopMicrophone()
                        return completion(error)
                    }
                    self.stream = stream
                    self.configuration = configuration
                    stream.startCapture { error in
                        RecordingLatency.mark(.start, "stream")
                        self.lifecycleQueue.async {
                            guard !self.stopped, self.generation == generation else {
                                stream.stopCapture { _ in }
                                return completion(ScreenRecorderError.cancelled)
                            }
                            if error != nil { self.stopCapture() }
                            completion(error)
                        }
                    }
                }
            }
        }
    }

    /// The windows and apps there are. With a picked window that isn't among them with its app yet, listed again a few
    /// times: ScreenCaptureKit can lag behind a window that just opened, and the window would be recorded as the display.
    private func listContent(picking id: CGWindowID?, generation: UInt64, attempt: Int = 0,
                             _ completion: @escaping (SCShareableContent?, Error?) -> Void) {
        loadContent { [weak self] content, error in
            guard let self, let id, let content, attempt < Self.listingRetries,
                  !Self.lists(id, in: content.windows.map(ListedWindow.init), apps: Set(content.applications.map(\.processID))),
                  Self.windowServerWindow(id) != nil else { return completion(content, error) }
            self.lifecycleQueue.asyncAfter(deadline: .now() + Self.listingRetryDelay) {
                guard !self.stopped, self.generation == generation else { return completion(content, error) }
                self.listContent(picking: id, generation: generation, attempt: attempt + 1, completion)
            }
        }
    }

    /// Says why the picked window is recorded as the display (`lastWindowOnlyMiss`).
    private static func noteMiss(_ id: CGWindowID, listed: [ListedWindow], owner: ListedWindow?) {
        let reason: String
        if let window = listed.first(where: { $0.id == id }) {
            reason = window.pid == 0 ? "ScreenCaptureKit lists window \(id) without its app" : "ScreenCaptureKit lists window \(id) but not its app"
        } else {
            reason = "ScreenCaptureKit doesn't list window \(id) among \(listed.count) windows"
        }
        let server = owner.map { "; the window server has it in process \($0.pid) at level \($0.layer)" } ?? "; nor does the window server"
        missLock.withLock { miss = reason + server }
    }

    private func startMicrophone(_ options: RecordingOptions) throws {
        guard let id = options.microphoneID, let device = AVCaptureDevice(uniqueID: id) else { return }
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        let audio = AVCaptureAudioDataOutput()
        // One float channel at 48 kHz: a known format for the level meter and the AAC encoder.
        audio.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                               AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
                               AVLinearPCMIsBigEndianKey: false]
        audio.setSampleBufferDelegate(self, queue: lifecycleQueue)
        guard session.canAddInput(input), session.canAddOutput(audio) else { return }
        session.addInput(input)
        session.addOutput(audio)
        microphone = session
        microphoneOutput = audio
        // Blocks only this device queue, never the main thread or the writer's sample queue.
        session.startRunning()
        microphoneClock = session.synchronizationClock
    }

    private func stopMicrophone() {
        guard let session = microphone else { return }
        microphone = nil
        microphoneOutput = nil
        microphoneClock = nil
        session.stopRunning()
    }

    func move(to sourceRect: CGRect) {
        lifecycleQueue.async {
            guard !self.stopped, sourceRect != self.sourceRect else { return }
            self.sourceRect = sourceRect
            // Before the stream exists, it starts with the new area.
            guard let stream = self.stream, let configuration = self.configuration else { return }
            configuration.sourceRect = sourceRect
            stream.updateConfiguration(configuration) { _ in }
        }
    }

    func stop() {
        lifecycleQueue.async {
            self.generation += 1
            self.stopCapture()
        }
    }

    private func stopCapture() {
        stopped = true
        stream?.stopCapture { _ in }
        stream = nil
        configuration = nil
        stopMicrophone()
        output = nil
        failure = nil
        sampleQueue = nil
    }

    private func emit(_ sample: RecordingSample) {
        guard let output, let sampleQueue else { return }
        sampleQueue.async { output(sample) }
    }

    #if DEBUG
    func drainLifecycleForTesting() { lifecycleQueue.sync {} }
    #endif

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !stopped, self.stream === stream, sampleBuffer.isValid else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        switch type {
        case .screen:
            // Idle frames (nothing changed) carry no image; the writer repeats the last frame, each frame with B-frames, else at the end.
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            emit(.video(pixelBuffer, time))
        case .audio:
            emit(.audio(sampleBuffer, .systemAudio, time))
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lifecycleQueue.async {
            guard !self.stopped, self.stream === stream, let failure = self.failure else { return }
            self.sampleQueue?.async { failure(error) }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !stopped, microphoneOutput === output else { return }
        var time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if let clock = microphoneClock { time = CMSyncConvertTime(time, from: clock, to: CMClockGetHostTimeClock()) }
        emit(.audio(sampleBuffer, .microphone, time))
    }
}
