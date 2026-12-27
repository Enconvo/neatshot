import Cocoa
import AVFoundation
import CoreImage

/// Writes a phone's screen, its sound and optionally a Mac microphone to an MP4.
///
/// Orientation: the video keeps the size of the first frame. When the phone turns mid-recording, later frames
/// are scaled to fit that canvas and letterboxed in black, so the file never changes size and every player shows
/// it the same way. Turning back fills the canvas again.
///
/// Samples arrive on the source's queue (and the microphone's); everything that touches the writer holds `lock`.
final class PhoneRecorder: PhoneSampleHandler {
    enum Failure: LocalizedError {
        case noFrames
        case writer(String)
        var errorDescription: String? {
            switch self {
            case .noFrames: return L("The phone sent no picture while recording.")
            case .writer(let reason): return reason
            }
        }
    }

    let fileURL: URL
    private let keepsPhoneAudio: Bool
    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var phoneAudioInput: AVAssetWriterInput?
    private var micInput: AVAssetWriterInput?
    private(set) var canvas: CGSize = .zero
    private var sessionStart: CMTime?
    /// The last frame written, as the phone timed it and as written.
    private var lastVideoTime: CMTime = .invalid
    private var lastWrittenTime: CMTime = .invalid
    /// Time cut out by pauses; samples are written this much earlier.
    private var pauseOffset: CMTime = .zero
    private var paused = false
    /// Set on resume: the next video sample measures how long the pause was.
    private var resumePending = false
    private var pausedAtTime: CMTime = .invalid
    private var finished = false
    private var wroteAudio = false
    private var wroteMic = false
    /// Each audio track's last sample time as written: a sample from before a pause arriving after it would land
    /// earlier, and a writer input fails on samples out of order.
    private var phoneAudioEnd: CMTime = .invalid
    private var micEnd: CMTime = .invalid
    private lazy var ciContext = CIContext(options: [.cacheIntermediates: false])
    private var mic: PhoneMicrophone?
    private(set) var letterboxedFrames = 0
    // Wall clock for the timer: elapsed time without pauses.
    private var clockStart: CFTimeInterval?
    private var clockPausedAt: CFTimeInterval?
    private var clockPaused: CFTimeInterval = 0

    init(fileURL: URL, phoneAudio: Bool, microphoneID: String?) {
        self.fileURL = fileURL
        keepsPhoneAudio = phoneAudio
        if let microphoneID { mic = PhoneMicrophone(deviceID: microphoneID) }
    }

    static func temporaryURL() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NeatShot Phone", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
    }

    /// Starts the microphone, if one was chosen; the phone's samples start the file.
    func start() {
        clockStart = CACurrentMediaTime()
        mic?.onSample = { [weak self] sample in self?.append(mic: sample) }
        mic?.start()
    }

    var isPaused: Bool { lock.withLock { paused } }

    /// Seconds recorded, pauses excluded (main thread).
    var elapsed: TimeInterval {
        guard let clockStart else { return 0 }
        let now = clockPausedAt ?? CACurrentMediaTime()
        return max(0, now - clockStart - clockPaused)
    }

    func pause() {
        lock.withLock {
            guard !paused else { return }
            paused = true
            pausedAtTime = lastVideoTime
        }
        clockPausedAt = CACurrentMediaTime()
    }

    func resume() {
        lock.withLock {
            guard paused else { return }
            paused = false
            resumePending = true
        }
        if let clockPausedAt { clockPaused += CACurrentMediaTime() - clockPausedAt }
        clockPausedAt = nil
    }

    // MARK: Samples

    func phoneVideo(_ sample: CMSampleBuffer) {
        guard let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        lock.lock(); defer { lock.unlock() }
        guard !finished, !paused else { return }
        if resumePending {
            resumePending = false
            if pausedAtTime.isValid, time > pausedAtTime {
                // The pause leaves one frame's gap rather than none, so the frame before it keeps its duration.
                pauseOffset = pauseOffset + (time - pausedAtTime) - CMTime(value: 1, timescale: 60)
            }
        }
        if writer == nil { setUpWriter(size: CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels)), at: time) }
        guard let writer, writer.status == .writing, let videoInput, let adaptor, videoInput.isReadyForMoreMediaData else { return }
        let outTime = time - pauseOffset
        guard !lastWrittenTime.isValid || outTime > lastWrittenTime else { return }
        let size = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
        let buffer: CVPixelBuffer
        if size == canvas {
            buffer = pixels
        } else if let fitted = letterbox(pixels, size: size, pool: adaptor.pixelBufferPool) {
            buffer = fitted
            letterboxedFrames += 1
        } else { return }
        if adaptor.append(buffer, withPresentationTime: outTime) { lastVideoTime = time; lastWrittenTime = outTime }
    }

    func phoneAudio(_ sample: CMSampleBuffer) {
        guard keepsPhoneAudio else { return }
        lock.lock(); defer { lock.unlock() }
        guard !finished, !paused, !resumePending, let input = phoneAudioInput, input.isReadyForMoreMediaData,
              let retimed = retime(sample, after: phoneAudioEnd) else { return }
        if input.append(retimed) { wroteAudio = true; phoneAudioEnd = CMSampleBufferGetPresentationTimeStamp(retimed) }
    }

    private func append(mic sample: CMSampleBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !finished, !paused, !resumePending, let input = micInput, input.isReadyForMoreMediaData,
              let retimed = retime(sample, after: micEnd) else { return }
        if input.append(retimed) { wroteMic = true; micEnd = CMSampleBufferGetPresentationTimeStamp(retimed) }
    }

    /// Audio moved earlier by the pauses; samples from before the first frame, or not after the last one written
    /// (`end`), are dropped.
    private func retime(_ sample: CMSampleBuffer, after end: CMTime) -> CMSampleBuffer? {
        guard let sessionStart, writer?.status == .writing else { return nil }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        guard time >= sessionStart + pauseOffset else { return nil }
        guard !end.isValid || time - pauseOffset > end else { return nil }
        guard pauseOffset != .zero else { return sample }
        var timing = CMSampleTimingInfo(duration: CMSampleBufferGetDuration(sample), presentationTimeStamp: time - pauseOffset, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy)
        return copy
    }

    private func setUpWriter(size: CGSize, at time: CMTime) {
        // H.264 wants even sizes.
        canvas = CGSize(width: CGFloat(Int(size.width) & ~1), height: CGFloat(Int(size.height) & ~1))
        try? FileManager.default.removeItem(at: fileURL)
        guard canvas.width > 0, canvas.height > 0, let writer = try? AVAssetWriter(outputURL: fileURL, fileType: .mp4) else { return }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: canvas.width,
            AVVideoHeightKey: canvas.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(canvas.width * canvas.height * 4),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: 60,
            ],
        ])
        video.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: canvas.width,
            kCVPixelBufferHeightKey as String: canvas.height,
        ])
        if writer.canAdd(video) { writer.add(video) }
        let audioSettings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000]
        if keepsPhoneAudio {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            audio.expectsMediaDataInRealTime = true
            if writer.canAdd(audio) { writer.add(audio); phoneAudioInput = audio }
        }
        if mic != nil {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            audio.expectsMediaDataInRealTime = true
            if writer.canAdd(audio) { writer.add(audio); micInput = audio }
        }
        guard writer.startWriting() else { return }
        writer.startSession(atSourceTime: time)
        sessionStart = time
        self.writer = writer
        videoInput = video
        self.adaptor = adaptor
    }

    /// A frame of another shape (the phone turned) scaled to fit the canvas, centered on black.
    private func letterbox(_ pixels: CVPixelBuffer, size: CGSize, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else { return nil }
        let scale = min(canvas.width / size.width, canvas.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        let offset = CGPoint(x: (canvas.width - fitted.width) / 2, y: (canvas.height - fitted.height) / 2)
        let image = CIImage(cvPixelBuffer: pixels)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: offset.x, y: offset.y)))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: canvas)))
        ciContext.render(image, to: out)
        return out
    }

    // MARK: Finishing

    /// Ends the file. `reason` is recorded with it (the phone unplugged mid-recording is `.displayDisconnected`).
    func finish(reason: RecordingStopReason = .user, completion: @escaping (Result<RecordingResult, Error>) -> Void) {
        mic?.stop()
        lock.lock()
        finished = true
        let writer = self.writer
        let canvas = self.canvas
        let hasAudio = wroteAudio, hasMic = wroteMic
        let start = sessionStart, end = lastWrittenTime
        lock.unlock()
        guard let writer, writer.status == .writing, let start, end.isValid else {
            writer?.cancelWriting()
            try? FileManager.default.removeItem(at: fileURL)
            DispatchQueue.main.async { completion(.failure(Failure.noFrames)) }
            return
        }
        videoInput?.markAsFinished()
        phoneAudioInput?.markAsFinished()
        micInput?.markAsFinished()
        // The file ends a frame after the last picture.
        writer.endSession(atSourceTime: end + CMTime(value: 1, timescale: 60))
        writer.finishWriting { [fileURL] in
            DispatchQueue.main.async {
                guard writer.status == .completed else {
                    try? FileManager.default.removeItem(at: fileURL)
                    completion(.failure(writer.error ?? Failure.writer(L("The recording couldn't be saved."))))
                    return
                }
                let written = CMTimeGetSeconds(end - start) + 1.0 / 60
                completion(.success(RecordingResult(fileURL: fileURL, duration: written, pixelSize: canvas,
                                                    hasMicrophone: hasMic, hasSystemAudio: hasAudio, stopReason: reason)))
            }
        }
    }

    /// Throws away what was written.
    func discard() {
        mic?.stop()
        lock.withLock { finished = true; writer?.cancelWriting() }
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// A Mac microphone for phone recordings.
final class PhoneMicrophone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    var onSample: ((CMSampleBuffer) -> Void)?
    private let deviceID: String
    private var session: AVCaptureSession?
    private let queue = DispatchQueue(label: "com.lionheart.enshort.phone-mic", qos: .userInitiated)

    init(deviceID: String) { self.deviceID = deviceID }

    func start() {
        guard Permissions.microphone, let device = AVCaptureDevice(uniqueID: deviceID) ?? AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        let session = AVCaptureSession()
        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddInput(input), session.canAddOutput(output) else { return }
        session.addInput(input)
        session.addOutput(output)
        self.session = session
        queue.async { session.startRunning() }
    }

    func stop() {
        guard let session else { return }
        self.session = nil
        queue.async { session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        onSample?(sampleBuffer)
    }
}
