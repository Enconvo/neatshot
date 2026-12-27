import AVFoundation

/// The camera beside the screen video, as `camera.mp4`, when it isn't drawn into it (`RecordingOptions.recordsCameraTrack`).
/// It shares the screen video's timeline: its session starts where the screen's first frame is, and pauses are cut out
/// the same way, so its time t is the video's time t. It starts empty when the camera came on after the first frame,
/// and has a gap where it was unplugged. At most 1280 × 720 in the camera's own aspect, as the camera sees it (not
/// mirrored), without sound. Used only on the recorder's sample queue.
final class RecordingCameraWriter {
    static let fileName = "camera.mp4"
    static let framesPerSecond = 30

    let url: URL
    /// Tests feed frames faster than real time: wait for the encoder instead of dropping.
    private let waitsForEncoder: Bool
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var lastTime: CMTime?
    private var isDone = false
    private(set) var frameCount = 0
    /// The picture's size in the file, once the first frame came.
    private(set) var pixelSize: CGSize?

    init(url: URL, waitsForEncoder: Bool = false) {
        self.url = url
        self.waitsForEncoder = waitsForEncoder
    }

    /// The size a camera picture of `source` pixels is written at: within 1280 × 720 (720 × 1280 upright), even.
    static func size(for source: CGSize) -> CGSize {
        let fit = min(1, 1280 / max(source.width, source.height), 720 / max(1, min(source.width, source.height)))
        func even(_ value: CGFloat) -> CGFloat { CGFloat(max(16, Int(value.rounded(.down)) / 2 * 2)) }
        return CGSize(width: even(source.width * fit), height: even(source.height * fit))
    }

    /// A camera picture at `hostTime`; dropped before the screen's first frame, during a pause, and when the encoder
    /// is busy.
    func append(_ pixelBuffer: CVPixelBuffer, at hostTime: CMTime, timeline: RecordingTimeline) {
        guard !isDone, hostTime.isValid, let start = timeline.start, !timeline.isPaused(hostTime) else { return }
        let time = timeline.fileTime(hostTime)
        guard time >= start, lastTime.map({ time > $0 }) ?? true else { return }
        if writer == nil {
            let source = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
            guard open(source: source, start: start) else { isDone = true; return }
        }
        guard let writer, writer.status == .writing, let input, let adaptor, ready(input) else { return }
        guard adaptor.append(pixelBuffer, withPresentationTime: time) else { isDone = true; return }
        lastTime = time
        frameCount += 1
    }

    private func open(source: CGSize, start: CMTime) -> Bool {
        guard source.width >= 2, source.height >= 2, let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return false }
        // Fragments every two seconds, like the screen's: a crash loses at most the last ones.
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        let size = Self.size(for: source), fps = Self.framesPerSecond
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                // About 2.8 Mbps at 720p: a face and a room, not text.
                AVVideoAverageBitRateKey: Int(size.width * size.height * CGFloat(fps) * 0.1),
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ] as [String: Any],
        ]
        if size != source { settings[AVVideoScalingModeKey] = AVVideoScalingModeResizeAspectFill }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.startWriting() else { return false }
        // The screen's start: the camera's time is the video's.
        writer.startSession(atSourceTime: start)
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        pixelSize = size
        return true
    }

    private func ready(_ input: AVAssetWriterInput) -> Bool {
        guard waitsForEncoder else { return input.isReadyForMoreMediaData }
        let deadline = Date(timeIntervalSinceNow: 2)
        while !input.isReadyForMoreMediaData && Date() < deadline && writer?.status == .writing { usleep(1000) }
        return input.isReadyForMoreMediaData
    }

    /// Ends the file at `end`, the file time where the screen video ends. Calls back with the file, or nil when no
    /// picture came or it couldn't be written (and then there is no file).
    func finish(at end: CMTime, completion: @escaping (URL?) -> Void) {
        isDone = true
        guard let writer, let input else { return completion(nil) }
        guard writer.status == .writing, frameCount > 0 else {
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: url)
            return completion(nil)
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: lastTime.map { CMTimeMaximum(end, $0) } ?? end)
        let url = self.url
        writer.finishWriting {
            guard writer.status == .completed else {
                try? FileManager.default.removeItem(at: url)
                return completion(nil)
            }
            completion(url)
        }
    }

    func cancel() {
        isDone = true
        if writer?.status == .writing { writer?.cancelWriting() }
    }
}
