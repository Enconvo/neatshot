import AVFoundation
import Cocoa
import ScreenCaptureKit

/// Checks for the recording engine (ScreenRecorder, recovery).
func runRecordingEngineChecks() throws {
    runWriterWarmUpChecks()
    try runRecordingGeometryChecks()
    try runRecordingWriterChecks()
    try runRecordingStopChecks()
    try runRecordingRecoveryChecks()
    runCaptureSourceCancellationChecks()
    try runRecordingRealTimeChecks()
    try runLongRecordingChecks()
    try runRecordingEventsChecks()
    try runCameraTrackChecks()
    try runMasterEncodingChecks()
    try runRecordingWarmUpChecks()
    try runRecordingFollowChecks()
    runWindowOnlyChecks()
    try runFrameRateChecks()
    try runHDRChecks()
    runRecordingLatencyChecks()
    check(RecordingServices.makeEngine() is ScreenRecorder, "the app records with ScreenRecorder")
}

/// The recording overlay loads the encoder while an area is chosen (`RecordingWriter.warmUp`): the first writer a launch
/// made took 790 ms here before, 8 ms after. It is done once a launch for each codec.
private func runWriterWarmUpChecks() {
    var options = RecordingOptions()
    options.format = .video
    var warmed = false
    RecordingLatency.begin(.start)
    let began = CFAbsoluteTimeGetCurrent()
    RecordingWriter.warmUp(options) { DispatchQueue.main.async { warmed = true } }
    _ = waitUntil(10) { warmed }
    let warmUp = (CFAbsoluteTimeGetCurrent() - began) * 1000
    var again = false
    RecordingWriter.warmUp(options) { again = true }
    check(warmed && again, "the encoder warms up once a launch: a second time there is nothing left to do")
    check(RecordingLatency.ms(.start, "frame") == nil, "a warm-up's frame isn't taken for a recording's first frame")
    RecordingLatency.cancel(.start)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("warm-up-" + UUID().uuidString)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let making = CFAbsoluteTimeGetCurrent()
    let writer = try? RecordingWriter(url: folder.appendingPathComponent("after.mp4"), pixelSize: CGSize(width: 1920, height: 1080),
                                      options: options, microphone: false, systemAudio: true)
    let made = (CFAbsoluteTimeGetCurrent() - making) * 1000
    writer?.cancel()
    check(writer != nil && made < 150, String(format: "a writer made after the warm-up doesn't load the encoder (%.1f ms; the warm-up took %.0f ms)", made, warmUp))
    let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path))?
        .filter { $0.hasPrefix("NeatShot-warm-up-") } ?? ["?"]
    check(leftovers.isEmpty, "the warm-up's file was in the temporary folder, and is deleted (\(leftovers))")

    // Not beside a recording, whose encoder is busy and loaded: a later overlay warms up instead.
    let savedRecording = RecordingWriter.isRecordingNow
    defer { RecordingWriter.isRecordingNow = savedRecording }
    RecordingWriter.resetWarmUpForTesting()
    RecordingWriter.isRecordingNow = { true }
    var skipped = false
    RecordingWriter.warmUp(options) { skipped = true }
    check(skipped && RecordingWriter.warmedCodecsForTesting.isEmpty, "while a recording is going, nothing warms up")
    RecordingWriter.isRecordingNow = { false }
    warmed = false
    RecordingWriter.warmUp(options) { DispatchQueue.main.async { warmed = true } }
    check(waitUntil(10) { warmed } && RecordingWriter.warmedCodecsForTesting.count == 1, "once it's over, it does")

    // The editor's drawing (`EditorWarmUp`): once a launch, not while recording.
    EditorWarmUp.resetForTesting()
    RecordingWriter.isRecordingNow = { true }
    var drawn = false
    EditorWarmUp.run { drawn = true }
    check(drawn && !EditorWarmUp.isDoneForTesting, "the editor's drawing isn't readied while a recording is going")
    RecordingWriter.isRecordingNow = { false }
    drawn = false
    let drawing = CFAbsoluteTimeGetCurrent()
    EditorWarmUp.run { DispatchQueue.main.async { drawn = true } }
    let returned = (CFAbsoluteTimeGetCurrent() - drawing) * 1000
    check(waitUntil(10) { drawn } && EditorWarmUp.isDoneForTesting && returned < 20,
          String(format: "otherwise it's readied in the background (returned in %.1f ms, drawn after %.0f ms)", returned, (CFAbsoluteTimeGetCurrent() - drawing) * 1000))
    var drawnAgain = false
    EditorWarmUp.run { drawnAgain = true }
    check(drawnAgain, "and once a launch")
}

/// The steps `RecordingLatency` times: each counts once, in order, only inside a run; the engine marks its own.
private func runRecordingLatencyChecks() {
    RecordingLatency.cancel(.start)
    RecordingLatency.mark(.start, "outside")
    RecordingLatency.begin(.start)
    RecordingLatency.mark(.start, "a")
    RecordingLatency.mark(.start, "a")
    RecordingLatency.mark(.stop, "elsewhere")
    RecordingLatency.end(.start, "b")
    RecordingLatency.mark(.start, "after")
    let run = RecordingLatency.lastRun(.start)
    check(run.map(\.name) == ["a", "b"] && run[0].ms <= run[1].ms && RecordingLatency.lastRun(.stop).allSatisfy { $0.name != "elsewhere" },
          "recording latency counts each step once, in order, only inside its run (\(run.map(\.name)))")
    RecordingLatency.begin(.stop)
    RecordingLatency.cancel(.stop)
    RecordingLatency.mark(.stop, "cancelled")
    check(RecordingLatency.lastRun(.stop).isEmpty, "a cancelled recording latency run takes no more steps")

    let source = FakeCaptureSource(), clock = FakeClock()
    let (recorder, _) = makeRecorder("latency", source: source, clock: clock)
    RecordingLatency.begin(.start)
    check(start(recorder) == nil, "a timed recording starts")
    check(RecordingLatency.ms(.start, "writer") != nil && RecordingLatency.ms(.start, "capture") != nil && RecordingLatency.ms(.start, "frame") == nil,
          "the engine times its writer and capture, and waits for the first frame (\(RecordingLatency.lastRun(.start).map(\.name)))")
    feed(source, clock: clock, seconds: 0.5)
    check(RecordingLatency.ms(.start, "frame") != nil, "the first frame in the file ends the start's timing")
    RecordingLatency.begin(.stop)
    let finished = finish(recorder)
    check((try? finished?.get()) != nil && RecordingLatency.lastRun(.stop).map(\.name) == ["queue", "flush", "file", "events"],
          "stopping times the frames queued before it, the encoder's flush, the file and its events (\(RecordingLatency.lastRun(.stop).map(\.name)))")
    RecordingLatency.cancel(.stop)

}

/// Delays shareable-content discovery without opening screen or microphone devices.
private func runCaptureSourceCancellationChecks() {
    var callbacks: [(SCShareableContent?, Error?) -> Void] = []
    let source = ScreenCaptureSource(loadContent: { callbacks.append($0) })
    let request = RecordingCaptureRequest(displayID: 1, sourceRect: CGRect(x: 0, y: 0, width: 320, height: 240),
        pixelSize: CGSize(width: 320, height: 240), options: RecordingOptions(), excludedWindows: [],
        recordsMicrophone: false, recordsSystemAudio: false)
    let samples = DispatchQueue(label: "ENShot.tests.cancelled-source")
    var errors: [ScreenRecorderError?] = []
    func start() {
        source.start(request, queue: samples, output: { _ in check(false, "a cancelled source emits no samples") },
                     failure: { _ in check(false, "a cancelled source reports no device failure") },
                     completion: { errors.append($0 as? ScreenRecorderError) })
        source.drainLifecycleForTesting()
    }
    start()
    source.stop()
    source.drainLifecycleForTesting()
    callbacks[0](nil, nil)
    source.drainLifecycleForTesting()
    check(errors.count == 1 && errors[0] == .cancelled, "stopping during discovery cancels the late start before creating capture devices")

    start()
    source.stop()
    start()
    callbacks[1](nil, nil)
    callbacks[2](nil, nil)
    source.drainLifecycleForTesting()
    check(errors.count == 3 && errors[1] == .cancelled && errors[2] == .displayUnavailable,
          "a callback from an older start cannot configure a restarted capture source")
    source.stop()
    source.drainLifecycleForTesting()
}

/// Delivers synthetic frames and sound instead of ScreenCaptureKit.
private final class FakeCaptureSource: RecordingCaptureSource {
    var displayFrame: CGRect? = CGRect(x: 0, y: 0, width: 1440, height: 900)
    var scale: CGFloat = 1
    var refreshRate = 60
    var hdrDisplay = false
    var startError: Error?
    /// Keeps the start completion until `completeStart()`, like ScreenCaptureKit starting the stream.
    var holdsStart = false
    private var pendingStart: ((Error?) -> Void)?
    private(set) var request: RecordingCaptureRequest?
    private(set) var moves: [CGRect] = []
    private(set) var stopped = false
    private var queue: DispatchQueue?
    private var output: ((RecordingSample) -> Void)?
    private var failure: ((Error) -> Void)?

    func display(_ id: CGDirectDisplayID) -> (frame: CGRect, scale: CGFloat)? { displayFrame.map { ($0, scale) } }
    func maximumFrameRate(_ id: CGDirectDisplayID) -> Int { refreshRate }
    func showsHDR(_ id: CGDirectDisplayID) -> Bool { hdrDisplay }
    func microphoneAvailable(_ options: RecordingOptions) -> Bool { true }
    func start(_ request: RecordingCaptureRequest, queue: DispatchQueue, output: @escaping (RecordingSample) -> Void,
               failure: @escaping (Error) -> Void, completion: @escaping (Error?) -> Void) {
        self.request = request
        self.queue = queue
        self.output = output
        self.failure = failure
        if holdsStart { pendingStart = completion } else { completion(startError) }
    }
    func completeStart() { let completion = pendingStart; pendingStart = nil; completion?(startError) }
    func move(to sourceRect: CGRect) { moves.append(sourceRect) }
    func stop() { stopped = true }

    func emit(_ sample: RecordingSample) { queue?.sync { output?(sample) } }
    func fail(_ error: Error) { queue?.sync { failure?(error) } }
}

/// Stands in for the pointer and the mouse: checks send what they did.
private final class FakeInput: RecordingInputSource {
    private var handler: ((RecordingInputEvent) -> Void)?
    private(set) var isRunning = false
    func start(_ handler: @escaping (RecordingInputEvent) -> Void) { self.handler = handler; isRunning = true }
    func stop() { handler = nil; isRunning = false }
    func send(_ event: RecordingInputEvent) { handler?(event) }
}

private final class FakeClock {
    var seconds: Double = 1000
    var time: CMTime { CMTime(seconds: seconds, preferredTimescale: 90_000) }
}

private func pixelBuffer(width: Int, height: Int, shade: UInt8) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
    let pixels = buffer!
    CVPixelBufferLockBaseAddress(pixels, [])
    memset(CVPixelBufferGetBaseAddress(pixels), Int32(shade), CVPixelBufferGetBytesPerRow(pixels) * height)
    CVPixelBufferUnlockBaseAddress(pixels, [])
    return pixels
}

/// A 10-bit 4:2:0 frame ('x420', as an HDR capture gives), mid-gray at `level` (0…1023).
private func tenBitBuffer(width: Int, height: Int, level: UInt16) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
    let pixels = buffer!
    CVPixelBufferLockBaseAddress(pixels, [])
    for (plane, value) in [(0, level), (1, UInt16(512))] {
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixels, plane) else { continue }
        let count = CVPixelBufferGetBytesPerRowOfPlane(pixels, plane) * CVPixelBufferGetHeightOfPlane(pixels, plane) / 2
        // Ten bits at the top of each 16-bit sample.
        base.assumingMemoryBound(to: UInt16.self).update(repeating: value << 6, count: count)
    }
    CVPixelBufferUnlockBaseAddress(pixels, [])
    return pixels
}

/// The video track's codec, its HEVC profile (2 is Main 10) and its color tags.
private func videoFormat(_ url: URL) -> (codec: FourCharCode, profile: UInt8?, primaries: String?, transfer: String?, matrix: String?)? {
    final class Found: @unchecked Sendable { var value: CMFormatDescription? }
    let found = Found()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        defer { done.signal() }
        found.value = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first?.load(.formatDescriptions).first
    }
    done.wait()
    guard let format = found.value else { return nil }
    func tag(_ key: CFString) -> String? { CMFormatDescriptionGetExtension(format, extensionKey: key) as? String }
    let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
    let profile = (atoms?["hvcC"] as? Data).flatMap { $0.count > 1 ? $0[$0.startIndex + 1] & 0x1F : nil }
    return (CMFormatDescriptionGetMediaSubType(format), profile, tag(kCMFormatDescriptionExtension_ColorPrimaries),
            tag(kCMFormatDescriptionExtension_TransferFunction), tag(kCMFormatDescriptionExtension_YCbCrMatrix))
}

/// 1024 frames of float PCM at 48 kHz starting at `time`: a sine of `amplitude` (0 = silence).
private func audioBuffer(at time: CMTime, channels: Int = 1, amplitude: Float = 0.5) -> CMSampleBuffer {
    let frames = 1024
    var description = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1,
        mBytesPerFrame: UInt32(4 * channels), mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                   extensions: nil, formatDescriptionOut: &format)
    var samples = [Float](repeating: 0, count: frames * channels)
    let start = Int(time.seconds * 48_000)
    for i in 0..<frames { for c in 0..<channels { samples[i * channels + c] = amplitude * sin(Float(start + i) * 2 * .pi * 440 / 48_000) } }
    let length = samples.count * 4
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: nil,
                                       offsetToData: 0, dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    samples.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: length) }
    var buffer: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: frames,
                                                         presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &buffer)
    return buffer!
}

/// Waits on the main run loop (where `onFinish` is called) until `condition` holds.
private func waitUntil(_ timeout: TimeInterval = 20, _ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    return condition()
}

private struct VideoFacts {
    var duration: Double
    var frames: Int
    var audioTracks: Int
    var size: CGSize
}

/// Reads a finished file: duration, the number of video frames, audio tracks.
private func facts(_ url: URL) -> VideoFacts? {
    guard let media = RecordingRecovery.inspect(url) else { return nil }
    let asset = AVURLAsset(url: url)
    final class Count: @unchecked Sendable { var value = 0 }
    let count = Count()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        defer { done.signal() }
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let reader = try? AVAssetReader(asset: asset) else { return }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        while let sample = output.copyNextSampleBuffer() { if CMSampleBufferGetNumSamples(sample) > 0 { count.value += 1 } }
    }
    done.wait()
    return VideoFacts(duration: media.duration, frames: count.value, audioTracks: media.audioTracks, size: media.pixelSize)
}

/// The video's samples in decoding order: when each is decoded and shown, in seconds.
private func sampleTimes(_ url: URL) -> [(dts: Double, pts: Double)] {
    final class Times: @unchecked Sendable { var value: [(dts: Double, pts: Double)] = [] }
    let times = Times()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        defer { done.signal() }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first, let reader = try? AVAssetReader(asset: asset) else { return }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample), dts = CMSampleBufferGetDecodeTimeStamp(sample)
            times.value.append((dts.isValid ? dts.seconds : pts.seconds, pts.seconds))
        }
    }
    done.wait()
    return times.value
}

/// Whether the samples are decoded in order and none later than two frames after it's shown, as AVAssetReader gives
/// the times: the file starts decoding that much early (two B-frames), so each is decoded before it shows. A B-frame's
/// decode time is the time of a frame up to two after it, so two frames are `within` seconds: 2 / fps when they're
/// evenly spaced, more where a frame came a little late. Frames far apart give a B-frame decoded seconds after its
/// time, which ffmpeg reports as "Invalid timestamps".
private func decodedInTime(_ samples: [(dts: Double, pts: Double)], within: Double = 2.0 / 30) -> Bool {
    !samples.isEmpty && samples.allSatisfy { $0.dts - $0.pts <= within + 1e-3 } && zip(samples, samples.dropFirst()).allSatisfy { $0.dts < $1.dts }
}

/// The most a sample is decoded after it's shown, for messages.
private func latestDecode(_ samples: [(dts: Double, pts: Double)]) -> String {
    String(format: "%.3f s", samples.map { $0.dts - $0.pts }.max() ?? 0)
}

/// The grey level in the middle of the frame shown at `seconds`.
private func shade(of url: URL, at seconds: Double) -> UInt8? {
    final class Shade: @unchecked Sendable { var value: UInt8? }
    let shade = Shade()
    let done = DispatchSemaphore(value: 0)
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    generator.generateCGImageAsynchronously(for: CMTime(seconds: seconds, preferredTimescale: 600)) { image, _, _ in
        defer { done.signal() }
        guard let image, let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2, width: CGFloat(image.width), height: CGFloat(image.height)))
        shade.value = context.data?.assumingMemoryBound(to: UInt8.self)[1]
    }
    done.wait()
    return shade.value
}

private func audioRoles(_ url: URL) -> [RecordingAudioRole] {
    final class Roles: @unchecked Sendable { var value: [RecordingAudioRole] = [] }
    let roles = Roles()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        defer { done.signal() }
        let tracks = (try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio)) ?? []
        roles.value = await VideoExport.audioRoles(of: tracks)
    }
    done.wait()
    return roles.value
}

private let testTarget = RecordingTarget(displayID: 1, rect: CGRect(x: 100, y: 500, width: 320, height: 240), windowID: nil, title: "Fixture", sourceApp: "Tests")

private func makeRecorder(_ name: String, source: FakeCaptureSource, clock: FakeClock, input: FakeInput = FakeInput(),
                          waitsForEncoder: Bool = true) -> (ScreenRecorder, URL) {
    let directory = TestEnv.temporary.appendingPathComponent("recordings-" + name, isDirectory: true)
    let recorder = ScreenRecorder(source: source, input: input, clock: { clock.time }, directory: directory, waitsForEncoder: waitsForEncoder)
    recorder.freeSpace = { _ in 50_000_000_000 }
    return (recorder, directory)
}

private func start(_ recorder: ScreenRecorder, options: RecordingOptions = RecordingOptions(), excluded: [CGWindowID] = []) -> Error? {
    var result: Error?? = nil
    recorder.start(target: testTarget, options: options, excludedWindows: excluded) { result = .some($0) }
    _ = waitUntil { result != nil }
    return result ?? ScreenRecorderError.cancelled
}

/// Feeds frames at `fps` (and, optionally, 1024-frame audio chunks) from the clock's time for `seconds`.
private func feed(_ source: FakeCaptureSource, clock: FakeClock, seconds: Double, fps: Double = 30, shade: UInt8 = 120,
                  microphone: Bool = false, system: Bool = false) {
    let end = clock.seconds + seconds
    var nextAudio = clock.seconds
    while clock.seconds < end - 1e-9 {
        source.emit(.video(pixelBuffer(width: 320, height: 240, shade: shade), clock.time))
        let frameEnd = clock.seconds + 1 / fps
        while (microphone || system) && nextAudio < frameEnd {
            let time = CMTime(seconds: nextAudio, preferredTimescale: 48_000)
            if microphone { source.emit(.audio(audioBuffer(at: time), .microphone, time)) }
            if system { source.emit(.audio(audioBuffer(at: time, channels: 2, amplitude: 0.2), .systemAudio, time)) }
            nextAudio += 1024.0 / 48_000
        }
        clock.seconds = frameEnd
    }
}

private func finish(_ recorder: ScreenRecorder, stop: Bool = true) -> Result<RecordingResult, Error>? {
    var outcome: Result<RecordingResult, Error>?
    recorder.onFinish = { outcome = $0 }
    if stop { recorder.stop() }
    _ = waitUntil { outcome != nil }
    return outcome
}

/// A retina full-screen recording in real time, as the app records: frames the encoder isn't ready for are dropped.
private func runRecordingRealTimeChecks() throws {
    let source = FakeCaptureSource(), clock = FakeClock()
    source.scale = 2
    let (recorder, _) = makeRecorder("realtime", source: source, clock: clock, waitsForEncoder: false)
    let target = RecordingTarget(displayID: 1, rect: CGRect(x: 0, y: 0, width: 1440, height: 900), windowID: nil, title: "Fixture", sourceApp: "Tests")
    var started: Error?? = nil
    var options = RecordingOptions()
    options.framesPerSecond = 60
    recorder.start(target: target, options: options, excludedWindows: []) { started = .some($0) }
    _ = waitUntil { started != nil }
    guard case .some(.none) = started, let size = source.request?.pixelSize else { return check(false, "a retina recording starts") }
    // Like ScreenCaptureKit's queue of five surfaces, reused in turn, each a different picture.
    let surfaces = (0..<5).map { pixelBuffer(width: Int(size.width), height: Int(size.height), shade: UInt8(40 + $0 * 40)) }
    let seconds = 4.0, fps = Double(options.framesPerSecond)
    let footprintBefore = resourceFootprint(), cpuBefore = resourceCPUTime(), began = Date()
    var fed = 0, peak = footprintBefore
    while Date().timeIntervalSince(began) < seconds {
        let due = began.addingTimeInterval(Double(fed) / fps)
        if due > Date() { Thread.sleep(until: due) }
        clock.seconds = 1000 + Date().timeIntervalSince(began)
        autoreleasepool { source.emit(.video(surfaces[fed % surfaces.count], clock.time)) }
        fed += 1
        if fed % 30 == 0 { peak = max(peak, resourceFootprint()) }
    }
    let wall = Date().timeIntervalSince(began), cpu = (resourceCPUTime() - cpuBefore) / wall
    guard case .success(let result)? = finish(recorder) else { return check(false, "the retina recording finishes") }
    let file = try facts(result.fileURL).unwrapped("finished retina recording")
    // A frame dropped while the encoder is busy is then repeated, to keep the frame rate: those aren't kept up with.
    let repeated = recorder.repeatedFramesForTesting, dropped = max(0, fed - (file.frames - repeated))
    print("MEASURE retina real-time recording \(Int(size.width))x\(Int(size.height)) at \(Int(fps)) fps: fed \(fed), written \(file.frames), repeated \(repeated), dropped \(dropped), CPU \(String(format: "%.1f", cpu * 100))% of a core, peak +\((peak - footprintBefore) >> 20) MB")
    check(file.size == size && dropped <= fed / 20, "a real-time retina recording keeps up with 60 fps (dropped \(dropped) of \(fed))")
    check(peak - footprintBefore < 200 << 20, "a retina recording doesn't queue frames in memory (+\((peak - footprintBefore) >> 20) MB)")
    try? FileManager.default.removeItem(at: result.fileURL)
}

/// Thirty minutes of a 1440×900 recording with microphone and system sound, fed as fast as the encoder takes it:
/// the writer's memory stays flat, the file grows as it goes, and the video editor opens it quickly.
private func runLongRecordingChecks() throws {
    let source = FakeCaptureSource(), clock = FakeClock()
    let (recorder, _) = makeRecorder("long", source: source, clock: clock)
    let target = RecordingTarget(displayID: 1, rect: CGRect(x: 0, y: 0, width: 1440, height: 900), windowID: nil, title: "Fixture", sourceApp: "Tests")
    var options = RecordingOptions()
    options.microphoneID = "fake-mic"
    var started: Error?? = nil
    recorder.start(target: target, options: options, excludedWindows: []) { started = .some($0) }
    _ = waitUntil { started != nil }
    guard case .some(.none) = started, let size = source.request?.pixelSize, let folder = recorder.recordingFolder else {
        return check(false, "a long recording starts")
    }
    let surfaces = (0..<5).map { pixelBuffer(width: Int(size.width), height: Int(size.height), shade: UInt8(40 + $0 * 40)) }
    let microphone = (0..<4).map { audioBuffer(at: CMTime(value: Int64($0 * 1024), timescale: 48_000)) }
    let system = (0..<4).map { audioBuffer(at: CMTime(value: Int64($0 * 1024), timescale: 48_000), channels: 2, amplitude: 0.2) }
    // Five pictures a second: ScreenCaptureKit sends a frame only when the screen changes.
    let minutes = 30.0, fps = 5.0, begin = clock.seconds
    let wallStart = Date(), cpuStart = resourceCPUTime()
    var frame = 0, nextAudio = begin, chunk = 0, nextReport = begin + 60
    var footprints: [Int] = [], sizes: [Int] = []
    while clock.seconds < begin + minutes * 60 {
        autoreleasepool {
            source.emit(.video(surfaces[frame % surfaces.count], clock.time))
            let frameEnd = clock.seconds + 1 / fps
            while nextAudio < frameEnd {
                let time = CMTime(seconds: nextAudio, preferredTimescale: 48_000)
                let shift = time - CMSampleBufferGetPresentationTimeStamp(microphone[chunk % 4])
                if let mic = RecordingWriter.retimed(microphone[chunk % 4], by: shift) { source.emit(.audio(mic, .microphone, time)) }
                if let sound = RecordingWriter.retimed(system[chunk % 4], by: time - CMSampleBufferGetPresentationTimeStamp(system[chunk % 4])) {
                    source.emit(.audio(sound, .systemAudio, time))
                }
                nextAudio += 1024.0 / 48_000; chunk += 1
            }
            clock.seconds = frameEnd
            frame += 1
        }
        if clock.seconds >= nextReport {
            nextReport += 60
            footprints.append(resourceFootprint())
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            sizes.append(files.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.reduce(0, +))
        }
    }
    let wall = Date().timeIntervalSince(wallStart), cpu = resourceCPUTime() - cpuStart
    guard case .success(let result)? = finish(recorder) else { return check(false, "the long recording finishes") }
    let file = try facts(result.fileURL).unwrapped("finished long recording")
    let fileBytes = (try? result.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    // Minute 2 on: the encoder's first allocations are behind it.
    let drift = (footprints.suffix(5).min() ?? 0) - (footprints.dropFirst(1).prefix(5).min() ?? 0)
    let growing = zip(sizes.dropFirst(), sizes).filter { $0 > $1 }.count
    print(String(format: "MEASURE 30 min 1440x900 recording: %d changed frames in %.0f s (%.1f s CPU), memory minute 2 %.1f MB, minute 30 %.1f MB, drift %.1f MB, file %.1f MB, grew in %d of %d minutes",
                 frame, wall, cpu, Double(footprints.dropFirst().first ?? 0) / 1_048_576, Double(footprints.last ?? 0) / 1_048_576,
                 Double(drift) / 1_048_576, Double(fileBytes) / 1_048_576, growing, max(0, sizes.count - 1)))
    check(abs(file.duration - minutes * 60) < 1 && file.audioTracks == 2, "a 30-minute recording keeps its length and both sound tracks")
    check(drift < 24 << 20, "a 30-minute recording's memory stays flat")
    check(growing >= sizes.count - 3, "a long recording is written to disk as it goes, not at the end")

    // The editor with that file: time to a usable timeline, and what it holds.
    let editorBaseline = resourceFootprint(), opened = Date()
    var editorMemory = 0, openSeconds = 0.0
    weak var released: VideoEditorWindowController?
    autoreleasepool {
        let editor = VideoEditorWindowController(entryID: UUID(), videoURL: result.fileURL, edit: VideoEdit(), settings: TestEnv.settings)
        released = editor
        _ = waitUntil(60) { editor.info != nil && editor.hasTimelineMediaForTesting }
        openSeconds = Date().timeIntervalSince(opened)
        editorMemory = resourceFootprint() - editorBaseline
        editor.close()
    }
    _ = waitUntil(3) { released == nil }
    print(String(format: "MEASURE video editor with the 30 min recording: timeline with filmstrip and both waveforms in %.2f s, +%.1f MB", openSeconds, Double(editorMemory) / 1_048_576))
    check(released == nil, "the editor of a long recording is released when closed")
    check(openSeconds < 10 && editorMemory < 150 << 20, "a 30-minute recording opens in the video editor quickly and without loading it into memory")
    try? FileManager.default.removeItem(at: result.fileURL)
}

private func runRecordingGeometryChecks() throws {
    let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
    check(RecordingGeometry.sourceRect(of: CGRect(x: 100, y: 500, width: 320, height: 240), displayFrame: display) == CGRect(x: 100, y: 160, width: 320, height: 240),
          "recording source rect is in display points with a top-left origin")
    let second = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
    check(RecordingGeometry.sourceRect(of: CGRect(x: 1400, y: 0, width: 200, height: 100), displayFrame: second) == CGRect(x: 0, y: 780, width: 160, height: 100),
          "a recording rect on a second display is local to it and clipped to it")
    let size = RecordingGeometry.pixelSize(points: CGSize(width: 333.3, height: 201.7), scale: 2, codec: .h264)
    check(Int(size.width) % 2 == 0 && Int(size.height) % 2 == 0 && size.width == 666 && size.height == 402, "recording pixel size is rect × scale in even numbers")
    let big = RecordingGeometry.pixelSize(points: CGSize(width: 2560, height: 1440), scale: 2, codec: .h264)
    check(big.width <= 4096 && big.width * big.height <= 4096 * 2304 && abs(big.width / big.height - 16.0 / 9) < 0.01,
          "a 5K recording is scaled to what H.264 encodes, keeping its aspect ratio")
    check(RecordingGeometry.pixelSize(points: CGSize(width: 2560, height: 1440), scale: 2, codec: .hevc).width == 5120, "HEVC records 5K at full size")
    let standard = RecordingGeometry.bitRate(pixelSize: CGSize(width: 2880, height: 1800), framesPerSecond: 30, quality: .standard, codec: .h264)
    check(RecordingGeometry.bitRate(pixelSize: CGSize(width: 2880, height: 1800), framesPerSecond: 30, quality: .high, codec: .h264) > standard
          && RecordingGeometry.bitRate(pixelSize: CGSize(width: 2880, height: 1800), framesPerSecond: 30, quality: .small, codec: .h264) < standard
          && RecordingGeometry.bitRate(pixelSize: CGSize(width: 2880, height: 1800), framesPerSecond: 60, quality: .standard, codec: .h264) > standard
          && RecordingGeometry.bitRate(pixelSize: CGSize(width: 2880, height: 1800), framesPerSecond: 30, quality: .standard, codec: .hevc) < standard,
          "video bit rate follows quality, frame rate and codec")
    // A recording drawn again before it's handed out is a master for the editor; one handed out as it is keeps the chosen codec.
    let retina = CGSize(width: 3024, height: 1964)
    var options = RecordingOptions()
    let master = RecordingGeometry.encoding(pixelSize: retina, options: options)
    check(RecordingGeometry.isMaster(options) && master.codec == .hevc && master.reordersFrames
          && master.bitRate == RecordingGeometry.masterBitRate(pixelSize: retina, framesPerSecond: 30, quality: .standard),
          "a recording with the pointer beside it is an HEVC master with B-frames at the master's bit rate ("
          + String(format: "%.1f Mbps", Double(master.bitRate) / 1e6) + ")")
    // The master's rates as measured and chosen (runMasterEncodingChecks), pinned: an export quality change can't grow recordings.
    let pinned: [(VideoQuality, Int, Double)] = [(.small, 30, 4.28), (.standard, 30, 8.55), (.high, 30, 17.10),
                                                 (.small, 60, 6.05), (.standard, 60, 12.09), (.high, 60, 24.19), (.standard, 120, 17.10)]
    let rates = pinned.map { Double(RecordingGeometry.masterBitRate(pixelSize: retina, framesPerSecond: $0.1, quality: $0.0)) / 1e6 }
    check(zip(pinned, rates).allSatisfy { abs($1 - $0.2) < 0.01 },
          "a master's bit rate at 3024 x 1964 stays as measured: " + rates.map { String(format: "%.2f", $0) }.joined(separator: ", ") + " Mbps")
    options.pointerInPicture = true
    check(RecordingGeometry.isMaster(options), "with the clicks and keys beside it, an MP4 with the pointer drawn in is still a master")
    options.showsClicks = false
    options.showsKeystrokes = false
    let handedOut = RecordingGeometry.encoding(pixelSize: retina, options: options)
    check(!RecordingGeometry.isMaster(options) && handedOut == .init(codec: .h264, bitRate: RecordingGeometry.bitRate(pixelSize: retina, framesPerSecond: 30,
                                                                                                             quality: .standard, codec: .h264), reordersFrames: false),
          "a recording with the pointer drawn in is handed out as it is: the chosen codec at an export's bit rate")
    options.codec = .hevc
    options.pointerInPicture = false
    options.format = .gif
    check(!RecordingGeometry.isMaster(options) && RecordingGeometry.encoding(pixelSize: retina, options: options).reordersFrames,
          "a GIF's video isn't a master; HEVC is written with B-frames")
    let loud = RecordingLevelMeter.level(of: audioBuffer(at: .zero, amplitude: 0.5)) ?? 0
    let quiet = RecordingLevelMeter.level(of: audioBuffer(at: .zero, amplitude: 0.01)) ?? 1
    let silent = RecordingLevelMeter.level(of: audioBuffer(at: .zero, amplitude: 0)) ?? 1
    check(loud > 0.8 && quiet < loud && quiet > 0 && silent == 0, "microphone level is the RMS in 0…1")
}

private func runRecordingWriterChecks() throws {
    // A plain recording: start, 2 s of frames, stop.
    let source = FakeCaptureSource(), clock = FakeClock()
    let (recorder, directory) = makeRecorder("plain", source: source, clock: clock)
    check(start(recorder, excluded: [42, 43]) == nil, "recorder starts with a capture source")
    check(source.request?.excludedWindows == [42, 43] && source.request?.sourceRect == CGRect(x: 100, y: 160, width: 320, height: 240)
          && source.request?.pixelSize == CGSize(width: 320, height: 240), "capture request carries the excluded windows, source rect and pixel size")
    let folder = try recorder.recordingFolder.unwrapped("recording folder")
    check(folder.deletingLastPathComponent().path == directory.path && FileManager.default.fileExists(atPath: folder.appendingPathComponent(RecordingRecovery.infoFileName).path),
          "recording is written into its own in-progress folder with its info")
    check(ScreenRecorder.isActive(folder), "a running recording's folder is marked active")
    feed(source, clock: clock, seconds: 2)
    check(abs(recorder.elapsed - 2) < 0.01, "elapsed follows the clock")
    guard case .success(let result)? = finish(recorder) else { return check(false, "recording finishes") }
    let file = try facts(result.fileURL).unwrapped("finished file")
    check(abs(result.duration - 2) < 0.05 && abs(file.duration - 2) < 0.1, "recording lasts as long as it was recorded (\(file.duration) s)")
    check(abs(file.frames - 60) <= 1, "every frame is written (\(file.frames))")
    check(file.size == CGSize(width: 320, height: 240) && result.pixelSize == file.size, "video has the pixel size")
    check(result.stopReason == .user && !result.hasMicrophone && !result.hasSystemAudio && file.audioTracks == 0, "a stopped recording without sound has no audio track")
    check(source.stopped && !ScreenRecorder.isActive(folder), "stop stops the capture and releases the folder")

    // The capture fails while it is still starting, after its first frames: a failed start, cleaned up at once.
    let early = FakeCaptureSource()
    early.holdsStart = true
    let (earlyRecorder, _) = makeRecorder("failed-start", source: early, clock: clock)
    var earlyStart: Error?? = nil, earlyFinish: Result<RecordingResult, Error>?
    earlyRecorder.onFinish = { earlyFinish = $0 }
    earlyRecorder.start(target: testTarget, options: RecordingOptions(), excludedWindows: []) { earlyStart = .some($0) }
    let earlyFolder = try earlyRecorder.recordingFolder.unwrapped("starting recording folder")
    feed(early, clock: clock, seconds: 0.5)
    early.fail(ScreenRecorderError.writer("Stream stopped"))
    _ = waitUntil(2) { !ScreenRecorder.isActive(earlyFolder) }
    early.completeStart()
    _ = waitUntil { earlyStart != nil && !FileManager.default.fileExists(atPath: earlyFolder.path) }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    check(earlyStart??.localizedDescription.contains("Stream stopped") == true && earlyFinish == nil && early.stopped
          && !FileManager.default.fileExists(atPath: earlyFolder.path) && !ScreenRecorder.isActive(earlyFolder),
          "a capture that fails while starting reports a failed start and removes its folder now, not at the next launch")

    // The folder is marked running before it's created (so launch recovery can't take it); a failed start unmarks it.
    let blocked = TestEnv.temporary.appendingPathComponent("recordings-blocked")
    try Data().write(to: blocked)
    let blockedRecorder = ScreenRecorder(source: FakeCaptureSource(), input: FakeInput(), clock: { clock.time }, directory: blocked)
    blockedRecorder.freeSpace = { _ in 50_000_000_000 }
    check(start(blockedRecorder) != nil && ScreenRecorder.activeDirectories.isEmpty,
          "a recording whose folder can't be created fails without leaving a folder marked running")

    // Pause: frames during the pause are dropped and the gap is removed.
    let pauseSource = FakeCaptureSource(), pauseClock = FakeClock()
    let (pausing, _) = makeRecorder("pause", source: pauseSource, clock: pauseClock)
    var options = RecordingOptions()
    options.microphoneID = "fake-mic"
    options.recordsSystemAudio = true
    check(start(pausing, options: options) == nil, "recorder with microphone and system sound starts")
    check(pauseSource.request?.recordsMicrophone == true && pauseSource.request?.recordsSystemAudio == true, "capture request asks for both sound sources")
    feed(pauseSource, clock: pauseClock, seconds: 1, shade: 40, microphone: true, system: true)
    check(pausing.microphoneLevel > 0.5, "microphone level reflects the microphone samples")
    pausing.pause()
    check(pausing.isPaused && pausing.microphoneLevel == 0, "paused recorder reports paused and no level")
    feed(pauseSource, clock: pauseClock, seconds: 1.5, shade: 250, microphone: true, system: true)
    check(abs(pausing.elapsed - 1) < 0.01, "elapsed excludes the pause")
    pausing.resume()
    feed(pauseSource, clock: pauseClock, seconds: 1, shade: 40, microphone: true, system: true)
    guard case .success(let paused)? = finish(pausing) else { return check(false, "paused recording finishes") }
    let pausedFile = try facts(paused.fileURL).unwrapped("paused file")
    check(abs(pausedFile.duration - 2) < 0.1 && abs(pausedFile.frames - 60) <= 1, "pause removes the gap (\(pausedFile.duration) s, \(pausedFile.frames) frames)")
    check(paused.hasMicrophone && paused.hasSystemAudio && pausedFile.audioTracks == 2, "microphone and system sound are two audio tracks")
    check(audioRoles(paused.fileURL) == [.microphone, .systemAudio], "the audio tracks are tagged microphone and system sound")

    // Idle screen: one frame, then nothing changes for 2 s.
    let idleSource = FakeCaptureSource(), idleClock = FakeClock()
    let (idle, _) = makeRecorder("idle", source: idleSource, clock: idleClock)
    check(start(idle) == nil, "idle recorder starts")
    feed(idleSource, clock: idleClock, seconds: 1.0 / 30)
    idleClock.seconds += 2
    guard case .success(let idleResult)? = finish(idle) else { return check(false, "idle recording finishes") }
    let idleFile = try facts(idleResult.fileURL).unwrapped("idle file")
    check(abs(idleFile.duration - (2 + 1.0 / 30)) < 0.1, "a recording of an unchanging screen still lasts until stop (\(idleFile.duration) s)")
    let idleSamples = sampleTimes(idleResult.fileURL)
    check(abs(idleSamples.count - 61) <= 1 && decodedInTime(idleSamples),
          "with B-frames an unchanging screen's frame is repeated each frame until stop (\(idleSamples.count) frames), each decoded before it shows"
          + " (at most \(latestDecode(idleSamples)) after)")

    // A screen that changes now and then, with the timer's repeats between: a frame each frame, every change at its time.
    let sparseURL = TestEnv.temporary.appendingPathComponent("sparse-\(UUID().uuidString).mp4")
    let sparse = try RecordingWriter(url: sparseURL, pixelSize: CGSize(width: 320, height: 240), options: RecordingOptions(), microphone: false,
                                     systemAudio: false, waitsForEncoder: true)
    func at(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 90_000) }
    let changes: [(seconds: Double, shade: UInt8)] = [(0, 20), (1.0 / 30, 60), (0.6, 100), (0.64, 140), (1.5, 180), (3, 220)]
    for change in changes {
        if change.seconds == 3 { sparse.repeatLastFrame(upTo: at(2.2)) }
        sparse.append(.video(pixelBuffer(width: 320, height: 240, shade: change.shade), at(change.seconds)))
    }
    final class Finished: @unchecked Sendable { var value = false }
    let sparseFinished = Finished()
    sparse.finish(at: at(4)) { _ in sparseFinished.value = true }
    _ = waitUntil { sparseFinished.value }
    let sparseSamples = sampleTimes(sparseURL)
    let shown = sparseSamples.map(\.pts).sorted()
    let widest = zip(shown, shown.dropFirst()).map { $1 - $0 }.max() ?? 1
    // The longest gap (0.6 to 0.64) and a frame after it.
    check(sparse.keepsFrameRate && abs(shown.count - 120) <= 1 && widest < 1.5 / 30 + 0.001 && decodedInTime(sparseSamples, within: widest + 1.0 / 30),
          "with B-frames the frames the screen didn't send are repeated: \(shown.count) frames, at most "
          + String(format: "%.3f s", widest) + " apart, each decoded before it shows (at most \(latestDecode(sparseSamples)) after)")
    let shades = [0.3, 0.62, 1, 2, 3.5].map { shade(of: sparseURL, at: $0) ?? 0 }
    check(zip(shades, [60, 100, 140, 180, 220]).allSatisfy { abs(Int($0) - $1) < 12 }, "each change shows from its time on, between repeats (\(shades))")

    // Stop while paused ends where the pause began.
    let stopSource = FakeCaptureSource(), stopClock = FakeClock()
    let (stopPaused, _) = makeRecorder("stop-paused", source: stopSource, clock: stopClock)
    _ = start(stopPaused)
    feed(stopSource, clock: stopClock, seconds: 1)
    stopPaused.pause()
    stopClock.seconds += 5
    guard case .success(let stoppedPaused)? = finish(stopPaused) else { return check(false, "recording stopped while paused finishes") }
    check(abs(stoppedPaused.duration - 1) < 0.05, "stopping while paused doesn't add the pause")

    // Discard deletes everything and reports nothing.
    let discardSource = FakeCaptureSource(), discardClock = FakeClock()
    let (discarding, _) = makeRecorder("discard", source: discardSource, clock: discardClock)
    _ = start(discarding)
    feed(discardSource, clock: discardClock, seconds: 0.5)
    let discardFolder = try discarding.recordingFolder.unwrapped("discard folder")
    var finished = false
    discarding.onFinish = { _ in finished = true }
    discarding.discard()
    check(waitUntil { !FileManager.default.fileExists(atPath: discardFolder.path) } && !finished && discardSource.stopped,
          "discard deletes the recording without calling onFinish")

    // No frames at all: a failure, and nothing is left behind.
    let emptySource = FakeCaptureSource(), emptyClock = FakeClock()
    let (empty, _) = makeRecorder("empty", source: emptySource, clock: emptyClock)
    _ = start(empty)
    let emptyFolder = try empty.recordingFolder.unwrapped("empty folder")
    guard case .failure(let emptyError)? = finish(empty) else { return check(false, "a recording without frames fails") }
    check((emptyError as? ScreenRecorderError) == .noFrames && waitUntil { !FileManager.default.fileExists(atPath: emptyFolder.path) },
          "a recording without frames fails and is deleted")

    // A capture source that can't start leaves nothing behind.
    let failing = FakeCaptureSource()
    failing.startError = ScreenRecorderError.displayUnavailable
    let (failingRecorder, failingDirectory) = makeRecorder("failing", source: failing, clock: FakeClock())
    check((start(failingRecorder) as? ScreenRecorderError) == .displayUnavailable, "a start error is reported")
    check(waitUntil { ((try? FileManager.default.contentsOfDirectory(atPath: failingDirectory.path)) ?? []).isEmpty }, "a failed start leaves no folder")
    let missing = FakeCaptureSource()
    missing.displayFrame = nil
    check((start(makeRecorder("missing", source: missing, clock: FakeClock()).0) as? ScreenRecorderError) == .displayUnavailable,
          "recording a display that isn't connected fails to start")
}

private func runRecordingStopChecks() throws {
    // GIF limit.
    let gifSource = FakeCaptureSource(), gifClock = FakeClock()
    let (gif, _) = makeRecorder("gif", source: gifSource, clock: gifClock)
    var options = RecordingOptions()
    options.format = .gif
    _ = start(gif, options: options)
    feed(gifSource, clock: gifClock, seconds: 1)
    gif.tick()
    var gifOutcome: Result<RecordingResult, Error>?
    gif.onFinish = { gifOutcome = $0 }
    check(gifOutcome == nil, "a GIF recording keeps going below the limit")
    gifClock.seconds += RecordingOptions.gifMaxDuration
    gif.tick()
    _ = waitUntil { gifOutcome != nil }
    guard case .success(let gifResult)? = gifOutcome else { return check(false, "GIF recording stops at the limit") }
    check(gifResult.stopReason == .gifLimit && abs(gifResult.duration - RecordingOptions.gifMaxDuration - 1) < 0.1 && gifSource.stopped,
          "GIF recording stops itself at the limit and keeps what was recorded")

    // Low disk space during the recording.
    let diskSource = FakeCaptureSource(), diskClock = FakeClock()
    let (disk, _) = makeRecorder("disk", source: diskSource, clock: diskClock)
    _ = start(disk)
    feed(diskSource, clock: diskClock, seconds: 1)
    disk.tick()
    disk.freeSpace = { _ in 200_000_000 }
    var diskOutcome: Result<RecordingResult, Error>?
    disk.onFinish = { diskOutcome = $0 }
    for _ in 0..<25 { disk.tick() }
    _ = waitUntil { diskOutcome != nil }
    guard case .success(let diskResult)? = diskOutcome else { return check(false, "low disk space stops the recording") }
    check(diskResult.stopReason == .lowDiskSpace && abs(diskResult.duration - 1) < 0.1, "low disk space stops the recording and keeps it")
    let (full, _) = makeRecorder("full", source: FakeCaptureSource(), clock: FakeClock())
    full.freeSpace = { _ in 10_000_000 }
    check((start(full) as? ScreenRecorderError) == .lowDiskSpace, "recording doesn't start on a full disk")

    // The display goes away: the stream errors and the recording is kept.
    let displaySource = FakeCaptureSource(), displayClock = FakeClock()
    let (unplugged, _) = makeRecorder("display", source: displaySource, clock: displayClock)
    _ = start(unplugged)
    feed(displaySource, clock: displayClock, seconds: 1)
    displaySource.displayFrame = nil
    var displayOutcome: Result<RecordingResult, Error>?
    unplugged.onFinish = { displayOutcome = $0 }
    displaySource.fail(NSError(domain: "SCStreamErrorDomain", code: -3815))
    _ = waitUntil { displayOutcome != nil }
    guard case .success(let displayResult)? = displayOutcome else { return check(false, "display disconnect keeps the recording") }
    check(displayResult.stopReason == .displayDisconnected && abs(displayResult.duration - 1) < 0.1, "a disconnected display finishes the recording")

    // Any other stream error keeps the recording too, with the reason.
    let errorSource = FakeCaptureSource(), errorClock = FakeClock()
    let (erroring, _) = makeRecorder("error", source: errorSource, clock: errorClock)
    _ = start(erroring)
    feed(errorSource, clock: errorClock, seconds: 1)
    var errorOutcome: Result<RecordingResult, Error>?
    erroring.onFinish = { errorOutcome = $0 }
    errorSource.fail(NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Stream broke"]))
    _ = waitUntil { errorOutcome != nil }
    guard case .success(let errorResult)? = errorOutcome else { return check(false, "a stream error keeps the recording") }
    check(errorResult.stopReason == .failed("Stream broke"), "a stream error finishes the recording with its reason")
}

private func runRecordingRecoveryChecks() throws {
    // A writer that never finished: copy its fragmented file mid-recording, as a crash would leave it.
    let source = FakeCaptureSource(), clock = FakeClock(), input = FakeInput()
    let (recorder, _) = makeRecorder("crash", source: source, clock: clock, input: input)
    var options = RecordingOptions()
    options.recordsSystemAudio = true
    _ = start(recorder, options: options)
    let beam = try RecordingCursorShape(.iBeam).unwrapped("the I-beam")
    input.send(.move(CGPoint(x: 260, y: 620)))
    input.send(.shape(beam))
    feed(source, clock: clock, seconds: 2, system: true)
    input.send(.move(CGPoint(x: 300, y: 600)))
    input.send(.down(.left, CGPoint(x: 300, y: 600), count: 1))
    recorder.logTyping()
    recorder.logMarker()
    feed(source, clock: clock, seconds: 3, system: true)
    let folder = try recorder.recordingFolder.unwrapped("crash folder")
    // The events are saved every two seconds (20 ticks) along the way.
    let partial = folder.appendingPathComponent(RecordingEventJournal.fileName)
    for _ in 0..<20 { recorder.tick() }
    check(waitUntil(5) { (try? String(contentsOf: partial, encoding: .utf8))?.contains("\"timeline\"") == true },
          "a recording saves its events along the way")
    let leftovers = TestEnv.temporary.appendingPathComponent("recovery", isDirectory: true)
    let crashed = leftovers.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: crashed, withIntermediateDirectories: true)
    for name in [RecordingRecovery.videoFileName, RecordingRecovery.infoFileName, RecordingEventJournal.fileName] {
        try FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: crashed.appendingPathComponent(name))
    }
    // The crash cut the last line short.
    let cutShort = try FileHandle(forWritingTo: crashed.appendingPathComponent(RecordingEventJournal.fileName))
    try cutShort.seekToEnd()
    try cutShort.write(contentsOf: Data(#"{"moves":[[1000.5,1"#.utf8))
    try cutShort.close()
    recorder.discard()
    // A folder without a video and one with garbage are deleted.
    let empty = leftovers.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
    let garbage = leftovers.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: garbage, withIntermediateDirectories: true)
    try Data(repeating: 7, count: 4096).write(to: garbage.appendingPathComponent(RecordingRecovery.videoFileName))

    let recovered = RecordingRecovery.scan(directory: leftovers)
    check(recovered.count == 1, "recovery finds the unfinished recording")
    check(!FileManager.default.fileExists(atPath: empty.path) && !FileManager.default.fileExists(atPath: garbage.path), "recovery deletes leftovers without a playable video")
    guard let found = recovered.first else { return }
    let file = try facts(found.result.fileURL).unwrapped("recovered file")
    check(file.duration >= 1.5 && file.frames > 30 && file.size == CGSize(width: 320, height: 240),
          "an unfinished recording is playable after recovery (\(file.duration) s, \(file.frames) frames)")
    check(found.title == "Fixture" && found.sourceApp == "Tests" && found.result.hasSystemAudio && !found.result.hasMicrophone && file.audioTracks == 1,
          "recovery keeps the title, source and sound of the recording")
    check(audioRoles(found.result.fileURL) == [.systemAudio], "a recovered system-sound track keeps its tag")
    let saved = found.result.eventsURL.flatMap(RecordingEvents.load(from:))
    check(saved.map { $0.cursor.first == .init(t: 0, x: 160, y: 120) && $0.cursor.last.map { abs($0.t - 2) < 0.002 && $0.x == 200 } == true
                      && $0.clicks.count == 1 && $0.typing.map(\.keys) == [1] && $0.markers.map { abs($0.t - 2) < 0.002 } == [true]
                      && $0.cursorChanges == [.init(t: 0, shape: 0)] && $0.cursorShapes.first?.kind == .iBeam
                      && $0.source.app == "Tests" && abs($0.duration - found.result.duration) < 0.002 && !$0.inVideo.cursor } == true,
          "a recording cut short keeps the events saved along the way, without the line the crash cut short")
    check(found.result.edit?.cursor?.shows == true && found.result.edit.map { !$0.isIdentity } == true,
          "a recovered recording still shows its pointer wherever it is handed out")
    if case .failed = found.result.stopReason { check(true, "a recovered recording explains why it was interrupted") }
    else { check(false, "a recovered recording explains why it was interrupted") }

    // Recovery leaves running recordings alone.
    let runningSource = FakeCaptureSource(), runningClock = FakeClock()
    let (running, runningDirectory) = makeRecorder("running", source: runningSource, clock: runningClock)
    _ = start(running)
    feed(runningSource, clock: runningClock, seconds: 0.5)
    let runningFolder = try running.recordingFolder.unwrapped("running folder")
    check(RecordingRecovery.scan(directory: runningDirectory).isEmpty && FileManager.default.fileExists(atPath: runningFolder.path),
          "recovery doesn't touch a recording in progress")
    running.discard()

    // finished() removes the in-progress folder once the file is in history.
    RecordingRecovery.finished(found.result.fileURL, directory: leftovers)
    check(!FileManager.default.fileExists(atPath: crashed.path), "a recording added to history leaves no in-progress folder")
    RecordingRecovery.finished(TestEnv.temporary.appendingPathComponent("elsewhere/recording.mp4"), directory: leftovers)
    check(FileManager.default.fileExists(atPath: TestEnv.temporary.path), "finished() ignores files outside the in-progress folder")
}

/// The pointer, clicks and keys written beside the video for the editor (`events.json`).
private func runRecordingEventsChecks() throws {
    func at(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 90_000) }
    func near(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 1e-6 } ?? false }
    var timeline = RecordingTimeline()
    check(timeline.videoTime(at(5)) == nil, "no moment is in the video before its first frame")
    timeline.start = at(10)
    timeline.pause(at: at(12))
    timeline.resume(at: at(15))
    check(near(timeline.videoTime(at(11)), 1) && near(timeline.videoTime(at(13)), 2) && near(timeline.videoTime(at(16)), 3) && timeline.videoTime(at(9)) == 0,
          "host time maps to video time: a pause is cut out, a moment in it is where the video goes on, one before the first frame is 0")

    // An area at 100, 500 (AppKit), 320 × 240: its top-left corner is 100, 740.
    let source = RecordingEvents.Source(kind: .area, frame: .init(x: 100, y: 0, width: 320, height: 240), scale: 2,
                                        videoSize: .init(width: 640, height: 480), displayID: 1, windowID: nil, app: nil)
    let inVideo = RecordingEvents.InVideo(cursor: true, clicks: true, keys: false, camera: false)
    let log = RecordingEventLog(area: CGRect(x: 100, y: 500, width: 320, height: 240))
    log.record(.move(CGPoint(x: 110, y: 730)), at: at(9))
    log.record(.move(CGPoint(x: 120, y: 720)), at: at(11))
    log.record(.move(CGPoint(x: 120.1, y: 720.1)), at: at(11.4))
    log.record(.down(.left, CGPoint(x: 120, y: 720), count: 1), at: at(11.5))
    log.record(.up(.left), at: at(11.6))
    log.record(.move(CGPoint(x: 200, y: 600)), at: at(13))
    log.record(.move(CGPoint(x: 210, y: 610)), at: at(14))
    log.record(.down(.right, CGPoint(x: 210, y: 610), count: 1), at: at(14))
    log.record(.up(.right), at: at(14.1))
    log.record(.down(.left, CGPoint(x: 300, y: 700), count: 2), at: at(16))
    log.key("⌘C", at: at(16.5))
    log.key("⌘V", at: at(13))
    for second in [16.5, 9.5, 10.5, 11.2, 11.9, 13] { log.typed(at: at(second)) }
    for second in [11.25, 9, 13, 16.2, 30, 11.25] { log.mark(at: at(second)) }
    log.record(.move(CGPoint(x: 0, y: 0)), at: at(30))
    let events = log.events(timeline: timeline, duration: 4, framesPerSecond: 30, source: source, inVideo: inVideo)
    check(events.cursor == [.init(t: 0, x: 10, y: 10), .init(t: 1, x: 20, y: 20), .init(t: 2, x: 110, y: 130)],
          "pointer positions are top-left points in the area; before the first frame and during a pause the last one is where the video goes on")
    check(events.clicks == [.init(t: 1.5, x: 20, y: 20, button: .left, end: 1.6, count: 1), .init(t: 3, x: 200, y: 40, button: .left, end: nil, count: 2)],
          "clicks keep their button, release and count; a click during a pause isn't in the video")
    check(events.keys == [.init(t: 3.5, text: "⌘C")] && events.duration == 4, "keys are on the video's time, those made while paused left out")
    check(events.markers == [.init(t: 1.25), .init(t: 3.2)],
          "markers are on the video's time, in order and once each; before the first frame, while paused and after the end they're left out")
    check(events.typing == [.init(t: 0.5, end: 1.9, keys: 3), .init(t: 3.5, end: 3.5, keys: 1)],
          "presses less than a second apart are one stretch of typing; before the first frame and while paused they're left out")
    let looks = try runCursorShapeChecks(timeline: timeline, source: source, inVideo: inVideo)

    // The file: compact pointer samples, and readers that refuse what they can't read.
    let data = try JSONEncoder().encode(events)
    let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    check((json?["cursor"] as? [[Double]])?.first == [0, 10, 10] && json?["version"] as? Int == RecordingEvents.currentVersion,
          "pointer samples are written as [t, x, y] in a versioned file")
    let url = TestEnv.temporary.appendingPathComponent("events-check.json")
    try events.write(to: url)
    check(RecordingEvents.load(from: url) == events, "an events file reads back as written")
    var newer = json ?? [:]
    newer["version"] = RecordingEvents.currentVersion + 1
    try JSONSerialization.data(withJSONObject: newer).write(to: url)
    check(RecordingEvents.load(from: url) == nil, "an events file from a newer version isn't misread")
    var minimal = json ?? [:]
    for key in ["cursor", "clicks", "keys", "typing", "markers", "cursorShapes", "cursorChanges"] { minimal[key] = nil }
    minimal["futureField"] = 1
    minimal["version"] = 1
    try JSONSerialization.data(withJSONObject: minimal).write(to: url)
    check(RecordingEvents.load(from: url).map { $0.cursor.isEmpty && $0.clicks.isEmpty && $0.typing.isEmpty && $0.cursorShapes.isEmpty
                                                && $0.cursorChanges.isEmpty && $0.source == source && $0.version == 1 } == true,
          "a version 1 file still reads, missing lists read as empty and unknown fields are ignored")
    try looks.write(to: url)
    check(RecordingEvents.load(from: url) == looks && RecordingEvents.currentVersion == 2, "the pointer's looks read back as written, in version 2")
    var unknownKind = try JSONSerialization.jsonObject(with: JSONEncoder().encode(looks)) as? [String: Any] ?? [:]
    var shapeObjects = unknownKind["cursorShapes"] as? [[String: Any]] ?? []
    if !shapeObjects.isEmpty { shapeObjects[0]["kind"] = "sparkles" }
    unknownKind["cursorShapes"] = shapeObjects
    try JSONSerialization.data(withJSONObject: unknownKind).write(to: url)
    check(RecordingEvents.load(from: url).map { $0.cursorShapes.first?.kind == nil && $0.cursorShapes.count == looks.cursorShapes.count } == true,
          "a pointer kind this version doesn't know reads as a pointer without a kind")
    check(RecordingEvents.load(from: TestEnv.temporary.appendingPathComponent("no-events.json")) == nil, "a recording without events has none")

    // The pointer is recorded beside the video unless it is to be drawn into it; a GIF always has it drawn in.
    var pointer = RecordingOptions()
    check(pointer.showsCursor && !pointer.pointerInPicture && !pointer.drawsPointer, "by default the pointer shows, recorded beside the video")
    pointer.pointerInPicture = true
    check(pointer.drawsPointer, "the pointer can be drawn into the video")
    pointer.pointerInPicture = false
    pointer.format = .gif
    check(pointer.drawsPointer, "a GIF has the pointer drawn in")
    pointer.showsCursor = false
    check(!pointer.drawsPointer, "a pointer turned off isn't drawn")
    let saved = try JSONDecoder().decode(RecordingOptions.self, from: Data(#"{"showsCursor":true,"format":"video","countdown":3}"#.utf8))
    check(saved.showsCursor && !saved.pointerInPicture && !saved.drawsPointer, "settings saved before this version record the pointer beside the video")

    // The engine follows the pointer while it records and writes the file beside the video.
    let input = FakeInput(), capture = FakeCaptureSource(), clock = FakeClock()
    let (recorder, _) = makeRecorder("events", source: capture, clock: clock, input: input)
    var options = RecordingOptions()
    options.showsCursor = false
    check(start(recorder, options: options) == nil && input.isRunning, "the pointer is followed from the start of a recording")
    let beam = try RecordingCursorShape(.iBeam).unwrapped("the I-beam"), arrow = try RecordingCursorShape(.arrow).unwrapped("the arrow")
    input.send(.move(CGPoint(x: 260, y: 620)))
    input.send(.shape(beam))
    feed(capture, clock: clock, seconds: 1)
    input.send(.shape(arrow))
    input.send(.down(.left, CGPoint(x: 120, y: 720), count: 1))
    clock.seconds += 0.1
    input.send(.up(.left))
    recorder.logKey("⌘S")
    // Typing at 1.1, 1.4 and 1.9 s, and again where the video goes on after a pause.
    for step in [0.0, 0.3, 0.5] { clock.seconds += step; recorder.logTyping() }
    recorder.logMarker()
    feed(capture, clock: clock, seconds: 0.2)
    recorder.pause()
    input.send(.down(.left, CGPoint(x: 150, y: 650), count: 1))
    recorder.logKey("⌘Z")
    recorder.logTyping()
    recorder.logMarker()
    clock.seconds += 2
    input.send(.move(CGPoint(x: 300, y: 600)))
    recorder.resume()
    recorder.logTyping()
    feed(capture, clock: clock, seconds: 1)
    guard case .success(let result)? = finish(recorder) else { return check(false, "a recording with events finishes") }
    check(!input.isRunning, "following the pointer stops with the recording")
    // The click and the keys are kept beside the video (`keepsOverlaysAsData`), so the edit draws them, without the pointer.
    check(result.edit?.cursor?.shows == false && result.edit?.clicks != nil && result.edit?.keys != nil && result.edit?.onlyDrawsRecordedData == true,
          "a pointer turned off stays off in the edit the recording starts with, which draws the clicks and keys recorded beside it")
    let written = try result.eventsURL.unwrapped("the recording's events file")
    let recorded = try RecordingEvents.load(from: written).unwrapped("readable events")
    let top = NSScreen.screens.first?.frame.maxY ?? 900
    check(recorded.source.kind == .area && recorded.source.frame == .init(x: 100, y: top - 740, width: 320, height: 240)
          && recorded.source.videoSize == .init(width: 320, height: 240) && recorded.source.scale == 1 && recorded.source.app == "Tests"
          && recorded.framesPerSecond == 30 && !recorded.inVideo.cursor && !recorded.inVideo.clicks && !recorded.inVideo.keys
          && recorded.shows?.clicks == true && recorded.shows?.keys == true && abs(recorded.duration - result.duration) < 0.002,
          "the events describe the recorded area, the video's size and what is drawn into it: nothing but the screen")
    check(recorded.cursor.first == .init(t: 0, x: 160, y: 120) && recorded.cursor.last.map { abs($0.t - 2.1) < 0.002 && $0.x == 200 && $0.y == 140 } == true,
          "the pointer is where it was when the video starts, and after a pause where it went meanwhile")
    check(recorded.clicks.count == 1 && recorded.clicks[0].x == 20 && abs(recorded.clicks[0].t - 1) < 0.002
          && recorded.clicks[0].end.map { abs($0 - 1.1) < 0.002 } == true, "a click is on the video's time with its release; one while paused isn't")
    check(recorded.keys.map(\.text) == ["⌘S"], "keys shown while recording are in the events; none while paused")
    check(recorded.markers.map { abs($0.t - 1.9) < 0.002 } == [true], "a marker added while recording is in the events on the video's time; none while paused")
    check(recorded.typing.count == 1 && recorded.typing[0].keys == 4 && abs(recorded.typing[0].t - 1.1) < 0.002 && abs(recorded.typing[0].end - 2.1) < 0.002,
          "typing is in the events as a stretch on the video's time, without the keys; none while paused, and the video's time runs on over a pause")
    check(recorded.cursorChanges.map(\.shape) == [0, 1] && recorded.cursorChanges.first?.t == 0 && recorded.cursorChanges.last.map { abs($0.t - 1) < 0.002 } == true
          && recorded.cursorShapes.map(\.kind) == [.iBeam, .arrow], "the pointer's looks are in the events, on the video's time")
    let partial = written.deletingLastPathComponent().appendingPathComponent(RecordingEventJournal.fileName)
    check(waitUntil(2) { !FileManager.default.fileExists(atPath: partial.path) }, "a finished recording deletes the events it saved along the way")

    // History keeps the events with the video.
    let store = CaptureStore(directory: TestEnv.temporary.appendingPathComponent("events-history", isDirectory: true), indexesText: false)
    let entry = try store.addRecording(result, title: "Events", sourceApp: nil)
    check(store.recordingEvents(for: entry.id) == recorded && !FileManager.default.fileExists(atPath: written.path)
          && store.eventsURL(entry.id).deletingLastPathComponent() == store.folder(entry.id), "the events move into history beside the video")
    _ = try? store.delete(entry.id)
}

/// The camera recorded beside the video: on the video's own timeline, at most 720p, with pauses cut out like the
/// screen's; into history and back from a crash with it.
private func runCameraTrackChecks() throws {
    check(RecordingCameraWriter.size(for: CGSize(width: 1920, height: 1080)) == CGSize(width: 1280, height: 720)
          && RecordingCameraWriter.size(for: CGSize(width: 640, height: 480)) == CGSize(width: 640, height: 480)
          && RecordingCameraWriter.size(for: CGSize(width: 1080, height: 1920)) == CGSize(width: 720, height: 1280),
          "the camera is written at most 1280 × 720, in its own aspect")
    let savedSwitch = RecordingOptions.keepsCameraAsTrack
    defer { RecordingOptions.keepsCameraAsTrack = savedSwitch }
    var options = RecordingOptions()
    options.showsCamera = true
    RecordingOptions.keepsCameraAsTrack = false
    check(!options.recordsCameraTrack && !RecordingGeometry.isMaster({ var o = options; o.showsCursor = false; o.showsClicks = false; o.showsKeystrokes = false; return o }()),
          "until the editor draws it, the camera is recorded into the video")
    RecordingOptions.keepsCameraAsTrack = true
    var gif = options
    gif.format = .gif
    check(options.recordsCameraTrack && !gif.recordsCameraTrack, "an MP4's camera is recorded beside it; a GIF's is drawn in")

    let capture = FakeCaptureSource(), clock = FakeClock()
    let (recorder, _) = makeRecorder("camera", source: capture, clock: clock)
    guard start(recorder, options: options) == nil, let frames = recorder.cameraFrames else { return check(false, "a recording with the camera beside it starts") }
    // The screen from 0 s; the camera from 1.2 s at 1920 × 1080, paused from 2.2 s for 1 s.
    feed(capture, clock: clock, seconds: 1.2)
    let picture = pixelBuffer(width: 1920, height: 1080, shade: 90)
    func filmed(_ seconds: Double) {
        for _ in 0..<Int(seconds * 30) { frames(picture, clock.time); feed(capture, clock: clock, seconds: 1.0 / 30) }
    }
    filmed(1)
    recorder.pause()
    for _ in 0..<5 { frames(picture, clock.time); clock.seconds += 0.2 }
    recorder.resume()
    filmed(1)
    recorder.placeCamera(CGRect(x: 300, y: 520, width: 120, height: 120))
    guard case .success(let result)? = finish(recorder) else { return check(false, "a recording with the camera beside it finishes") }
    let events = result.eventsURL.flatMap(RecordingEvents.load(from:))
    guard let camera = result.cameraURL, let track = events?.camera else { return check(false, "the camera is beside the recording") }
    check(camera.lastPathComponent == RecordingCameraWriter.fileName && camera.deletingLastPathComponent() == result.fileURL.deletingLastPathComponent()
          && track == .init(file: RecordingCameraWriter.fileName, size: .init(width: 1280, height: 720), mirrored: true, shape: .circle,
                            frame: .init(x: 200, y: 100, width: 120, height: 120), cornerRadius: 0.5)
          && events?.inVideo.camera == false && events?.shows?.camera == true,
          "the events name the camera's file, size, look and where its bubble was, and say it isn't in the video")
    // Which camera picture shows at a moment of the video.
    func shown(_ seconds: Double) -> Double? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: camera))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var actual: Double?
        let done = DispatchSemaphore(value: 0)
        generator.generateCGImageAsynchronously(for: CMTime(seconds: seconds, preferredTimescale: 600)) { image, time, _ in
            if image != nil { actual = time.seconds }
            done.signal()
        }
        done.wait()
        return actual
    }
    let file = try facts(camera).unwrapped("the camera's file")
    // Pictures every 1/30 s from 1.2 s and, after the pause, from 2.2 s.
    let first = shown(1.21), afterPause = shown(2.21), early = shown(0.5)
    print("NOTE: camera file \(file.frames) frames, \(file.duration) s, \(file.size); at 1.21 s shows \(first ?? -1), at 2.21 s \(afterPause ?? -1), at 0.5 s \(early ?? -1)")
    check(file.size == CGSize(width: 1280, height: 720) && file.frames == 60 && file.audioTracks == 0,
          "the camera is scaled down to 720p, without the pictures taken while paused")
    check(first.map { abs($0 - 1.2) < 0.02 } == true && afterPause.map { abs($0 - 2.2) < 0.02 } == true && early.map { $0 >= 1.19 } != false,
          "the camera's time is the video's: it starts where the camera came on, and goes on after a pause where the video does")

    // History keeps it with the video, and a crash keeps it too.
    let store = CaptureStore(directory: TestEnv.temporary.appendingPathComponent("camera-history", isDirectory: true), indexesText: false)
    let crashed = TestEnv.temporary.appendingPathComponent("camera-crash-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: crashed, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: result.fileURL, to: crashed.appendingPathComponent(RecordingRecovery.videoFileName))
    try FileManager.default.copyItem(at: camera, to: crashed.appendingPathComponent(RecordingCameraWriter.fileName))
    var withoutCamera = try events.unwrapped("the events")
    withoutCamera.camera = nil
    try withoutCamera.write(to: crashed.appendingPathComponent(RecordingEvents.fileName))
    let entry = try store.addRecording(result, title: "Camera", sourceApp: nil)
    check(store.cameraURL(entry.id) == store.folder(entry.id).appendingPathComponent(RecordingCameraWriter.fileName)
          && !FileManager.default.fileExists(atPath: camera.path), "the camera moves into history beside the video")
    let recovered = RecordingRecovery.recover(folder: crashed)
    check(result.edit?.bubble?.shows == true, "a recording with its camera beside it starts with an edit that draws the camera in")
    check(recovered?.result.cameraURL?.lastPathComponent == RecordingCameraWriter.fileName
          && recovered?.result.eventsURL.flatMap(RecordingEvents.load(from:))?.camera?.size == .init(width: 1280, height: 720)
          && recovered?.result.edit?.bubble?.shows == true,
          "a recording recovered after a crash keeps the camera beside it, and hands it out drawn in")
    _ = try? store.delete(entry.id)
    try? FileManager.default.removeItem(at: crashed)

    // Off, or for a GIF, there is no camera file and the bubble is in the video.
    let plain = FakeCaptureSource()
    let (other, _) = makeRecorder("camera-gif", source: plain, clock: clock)
    guard start(other, options: gif) == nil else { return check(false, "a GIF recording with the camera starts") }
    feed(plain, clock: clock, seconds: 0.5)
    check(other.cameraFrames == nil, "a GIF takes no camera pictures")
    guard case .success(let animation)? = finish(other) else { return check(false, "a GIF recording with the camera finishes") }
    check(animation.cameraURL == nil && animation.eventsURL.flatMap(RecordingEvents.load(from:)).map { $0.inVideo.camera && $0.camera == nil } == true,
          "a GIF's camera is drawn into it")
}

/// The pointer's looks: read from the system, recognized when standard, each kept once, and put on the video's time.
private func runCursorShapeChecks(timeline: RecordingTimeline, source: RecordingEvents.Source,
                                  inVideo: RecordingEvents.InVideo) throws -> RecordingEvents {
    func at(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 90_000) }
    let arrow = try RecordingCursorShape(.arrow).unwrapped("the arrow's shape")
    let beam = try RecordingCursorShape(.iBeam).unwrapped("the I-beam's shape")
    let hand = try RecordingCursorShape(.pointingHand).unwrapped("the hand's shape")
    check(arrow.kind == .arrow && beam.kind == .iBeam && hand.kind == .pointingHand && RecordingCursorShape(.resizeLeftRight)?.kind == .resizeLeftRight,
          "standard pointers are recognized")
    check(arrow.size == NSCursor.arrow.image.size && arrow.hotspot == NSCursor.arrow.hotSpot
          && NSBitmapImageRep(data: arrow.png).map { $0.pixelsWide >= Int(arrow.size.width * 2) } == true,
          "a shape keeps its size and hotspot in points, and its picture with at least two pixels per point")
    check(RecordingCursorShape.fingerprint(of: .arrow) == arrow.fingerprint && arrow.fingerprint != beam.fingerprint,
          "the same pointer has the same fingerprint, another one another")

    // A pointer an app drew itself: 20 × 16 points, its hotspot 3 right and 4 down from the top-left corner.
    let square = NSImage(size: NSSize(width: 20, height: 16), flipped: false) { rect in
        NSColor.systemRed.setFill(); rect.fill(); return true
    }
    let custom = try RecordingCursorShape(NSCursor(image: square, hotSpot: NSPoint(x: 3, y: 4))).unwrapped("a custom shape")
    let customPicture = NSBitmapImageRep(data: custom.png)
    check(custom.kind == nil && custom.size == CGSize(width: 20, height: 16) && custom.hotspot == CGPoint(x: 3, y: 4)
          && customPicture?.pixelsWide == 40 && customPicture?.pixelsHigh == 32, "any other pointer is kept as its picture, at twice its size")
    // Accessibility can make the pointer larger: still the arrow.
    let arrowSize = NSCursor.arrow.image.size
    let large = NSImage(size: NSSize(width: arrowSize.width * 1.75, height: arrowSize.height * 1.75), flipped: false) { rect in
        NSCursor.arrow.image.draw(in: rect); return true
    }
    let largeArrow = NSCursor(image: large, hotSpot: NSPoint(x: NSCursor.arrow.hotSpot.x * 1.75, y: NSCursor.arrow.hotSpot.y * 1.75))
    check(RecordingCursorShape.closestKind(to: largeArrow)?.kind == .arrow, "a larger arrow is still the arrow")
    if let current = NSCursor.currentSystem {
        let closest = RecordingCursorShape.closestKind(to: current)
        print("NOTE: the system pointer now: \(current.image.size) at \(current.hotSpot), \(closest.map { "\($0.kind) (\($0.difference))" } ?? "not a standard one")")
    } else {
        print("NOTE: the system pointer can't be read now (NSCursor.currentSystem is nil)")
    }

    // Read ten times a second on the main thread, so it must stay cheap.
    let sampler = RecordingCursorTracker()
    var started = CACurrentMediaTime()
    for index in 0..<200 { _ = sampler.event(for: index % 50 == 49 ? .iBeam : .arrow) }
    let perSample = (CACurrentMediaTime() - started) / 200 * 1000
    check(perSample < 2, "reading the pointer's looks takes under 2 ms a sample (\(String(format: "%.3f", perSample)) ms)")
    if NSCursor.currentSystem != nil {
        let live = RecordingCursorTracker()
        started = CACurrentMediaTime()
        for _ in 0..<100 { _ = live.event(for: NSCursor.currentSystem) }
        print("NOTE: reading the system pointer and its looks takes \(String(format: "%.3f", (CACurrentMediaTime() - started) * 10)) ms a sample")
    }

    let tracker = RecordingCursorTracker()
    check(tracker.event(for: .arrow) == .shape(arrow) && tracker.event(for: .arrow) == nil && tracker.event(for: nil) == .shape(nil)
          && tracker.event(for: nil) == nil && tracker.event(for: .iBeam) == .shape(beam) && tracker.event(for: .arrow) == .shape(arrow),
          "the pointer is reported when it first shows and each time it looks different or hides")
    check(RecordingCursorTracker().event(for: nil) == .shape(nil), "a pointer hidden from the start is reported hidden")

    // The video starts at 10 s and is paused from 12 s to 15 s; 4 s long.
    let log = RecordingEventLog(area: CGRect(x: 100, y: 500, width: 320, height: 240))
    log.record(.shape(arrow), at: at(9))
    log.record(.shape(beam), at: at(9.5))
    log.record(.shape(beam), at: at(10.5))
    log.record(.shape(nil), at: at(11))
    log.record(.shape(arrow), at: at(13))
    log.record(.shape(hand), at: at(14))
    log.record(.shape(arrow), at: at(16))
    log.record(.shape(custom), at: at(30))
    let looks = log.events(timeline: timeline, duration: 4, framesPerSecond: 30, source: source, inVideo: inVideo)
    check(looks.cursorChanges == [.init(t: 0, shape: 1), .init(t: 1, shape: nil), .init(t: 2, shape: 2), .init(t: 3, shape: 0)],
          "the pointer's looks change on the video's time: before the first frame and during a pause the last one is how the video goes on")
    check(looks.cursorShapes.map(\.id) == [0, 1, 2] && looks.cursorShapes.map(\.kind) == [.arrow, .iBeam, .pointingHand]
          && looks.cursorShapes.first.flatMap { Data(base64Encoded: $0.image) } == arrow.png
          && looks.cursorShapes.first.map { $0.size == .init(width: arrow.size.width, height: arrow.size.height)
                                             && $0.hotspot == .init(x: arrow.hotspot.x, y: arrow.hotspot.y) } == true,
          "each look is written once with its picture, and only those the video shows")
    check(looks.cursorShape(at: 0.5)?.kind == .iBeam && looks.cursorShape(at: 1.5) == nil && looks.cursorShape(at: 2.5)?.kind == .pointingHand
          && looks.cursorShape(at: 3.9)?.kind == .arrow, "the pointer's look at any moment, nil while hidden")
    return looks
}

/// What the master costs and keeps: colored text scrolling on a Retina screen, the hardest common screen content, written
/// with each encoding. Notes the bit rate, how close the picture stays to the screen (PSNR) and how much faster than real
/// time it encodes; fails when the default can't keep up with real time.
private func runMasterEncodingChecks() throws {
    let width = 3024, height = 1964, pageHeight = height * 2, seconds = 2.0
    let pageBytes = width * 4
    var page = [UInt8](repeating: 255, count: pageBytes * pageHeight)
    page.withUnsafeMutableBytes { buffer in
        guard let context = CGContext(data: buffer.baseAddress, width: width, height: pageHeight, bitsPerComponent: 8, bytesPerRow: pageBytes,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let colors: [NSColor] = [.black, .systemBlue, .systemRed, .systemPurple, .systemGreen, .darkGray]
        let words = ["let", "recording", "events", "pointer", "func", "zoom", "return", "timeline", "shape", "export", "=", "{", "}", "(", ")"]
        var y = CGFloat(pageHeight) - 60, line = 0
        while y > 20 {
            var x: CGFloat = 40
            for index in 0..<14 {
                let word = words[(line * 7 + index * 3) % words.count]
                let size: CGFloat = line % 9 == 0 ? 44 : 26
                let text = NSAttributedString(string: word + " ", attributes: [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
                                                                             .foregroundColor: colors[(line + index) % colors.count]])
                text.draw(at: NSPoint(x: x, y: y))
                x += text.size().width
            }
            y -= line % 9 == 0 ? 60 : 38
            line += 1
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    func frame(_ offset: Int) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        let destination = CVPixelBufferGetBaseAddress(pixels)!, rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        page.withUnsafeBytes { source in
            for row in 0..<height { memcpy(destination + row * rowBytes, source.baseAddress! + ((row + offset) % pageHeight) * pageBytes, pageBytes) }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        return pixels
    }
    /// Peak signal-to-noise ratio of the decoded frame at `index` against the screen it was made from, in dB.
    func psnr(_ url: URL, index: Int, fps: Int, offset: (Int) -> Int) -> Double? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var decoded: CGImage?
        let done = DispatchSemaphore(value: 0)
        generator.generateCGImageAsynchronously(for: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps))) { image, _, _ in
            decoded = image; done.signal()
        }
        done.wait()
        guard let decoded, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: pageBytes,
                                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let data = context.data else { return nil }
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var error = 0.0
        page.withUnsafeBytes { source in
            let screen = source.bindMemory(to: UInt8.self)
            for row in stride(from: 0, to: height, by: 3) {
                let from = ((row + offset(index)) % pageHeight) * pageBytes, to = row * pageBytes
                // Luma only: 4:2:0 chroma blurs colored text the same at any bit rate.
                for byte in stride(from: 0, to: pageBytes, by: 4) {
                    func luma(_ p: UnsafePointer<UInt8>, _ i: Int) -> Double { 0.0722 * Double(p[i]) + 0.7152 * Double(p[i + 1]) + 0.2126 * Double(p[i + 2]) }
                    let difference = luma(screen.baseAddress!, from + byte) - luma(UnsafePointer(pixels), to + byte)
                    error += difference * difference
                }
            }
        }
        let samples = Double((height + 2) / 3 * width)
        return 10 * log10(255 * 255 / max(error / samples, 1e-9))
    }

    let size = CGSize(width: width, height: height)
    func standard(_ fps: Int, _ codec: VideoCodec) -> Int {
        RecordingGeometry.bitRate(pixelSize: size, framesPerSecond: fps, quality: .standard, codec: codec)
    }
    var options = RecordingOptions()
    // The comparison behind `RecordingGeometry.encoding` runs with ENSHOT_MEASURE_MASTER=1; the defaults always do.
    let compares = ProcessInfo.processInfo.environment["ENSHOT_MEASURE_MASTER"] == "1"
    let comparison: [(name: String, fps: Int, encoding: RecordingWriter.Encoding)] = [
        ("H.264 30 fps, export rate, no B-frames", 30, .init(codec: .h264, bitRate: standard(30, .h264), reordersFrames: false)),
        ("H.264 60 fps, export rate, no B-frames", 60, .init(codec: .h264, bitRate: standard(60, .h264), reordersFrames: false)),
        ("H.264 60 fps, export rate, B-frames", 60, .init(codec: .h264, bitRate: standard(60, .h264), reordersFrames: true)),
        ("H.264 60 fps, 1.6x, B-frames", 60, .init(codec: .h264, bitRate: standard(60, .h264) * 8 / 5, reordersFrames: true)),
        ("HEVC 60 fps, export rate, B-frames", 60, .init(codec: .hevc, bitRate: standard(60, .hevc), reordersFrames: true)),
        ("HEVC 60 fps, 2.5x, B-frames", 60, .init(codec: .hevc, bitRate: standard(60, .hevc) * 5 / 2, reordersFrames: true)),
        ("HEVC 60 fps, 1.6x, no B-frames", 60, .init(codec: .hevc, bitRate: standard(60, .hevc) * 8 / 5, reordersFrames: false)),
        ("HEVC 60 fps, 1.6x, B-frames", 60, .init(codec: .hevc, bitRate: standard(60, .hevc) * 8 / 5, reordersFrames: true)),
        ("HEVC 30 fps, 1.6x, B-frames", 30, .init(codec: .hevc, bitRate: standard(30, .hevc) * 8 / 5, reordersFrames: true)),
        ("H.264 30 fps, export rate at High, no B-frames", 30,
         .init(codec: .h264, bitRate: RecordingGeometry.bitRate(pixelSize: size, framesPerSecond: 30, quality: .high, codec: .h264), reordersFrames: false)),
        ("HEVC 30 fps, master rate at High, B-frames", 30,
         .init(codec: .hevc, bitRate: RecordingGeometry.masterBitRate(pixelSize: size, framesPerSecond: 30, quality: .high), reordersFrames: true)),
        ("HEVC 60 fps, master rate at High, B-frames", 60,
         .init(codec: .hevc, bitRate: RecordingGeometry.masterBitRate(pixelSize: size, framesPerSecond: 60, quality: .high), reordersFrames: true)),
        // ProMotion's rate: whether the encoder keeps up at this size.
        ("HEVC 120 fps, master rate, B-frames", 120,
         .init(codec: .hevc, bitRate: RecordingGeometry.masterBitRate(pixelSize: size, framesPerSecond: 120, quality: .standard), reordersFrames: true)),
    ]
    let variants: [(name: String, fps: Int, encoding: RecordingWriter.Encoding)] = (compares ? comparison : []) + [
        ("default at 60 fps", 60, { options.framesPerSecond = 60; return RecordingGeometry.encoding(pixelSize: size, options: options) }()),
        ("default at 30 fps", 30, { options.framesPerSecond = 30; return RecordingGeometry.encoding(pixelSize: size, options: options) }()),
    ]
    // Scrolled 37 pixels a frame (two screens a second), and a page down every half second: new text all the time.
    func offset(_ index: Int, fps: Int) -> Int { index * 37 + index / (fps / 2) * 900 }
    for variant in variants {
        options.framesPerSecond = variant.fps
        let url = TestEnv.temporary.appendingPathComponent("master-\(UUID().uuidString).mp4")
        let writer = try RecordingWriter(url: url, pixelSize: size, options: options, microphone: false, systemAudio: false, waitsForEncoder: true,
                                         encoding: variant.encoding)
        let frames = Int(seconds * Double(variant.fps))
        let started = CACurrentMediaTime()
        for index in 0..<frames {
            writer.append(.video(frame(offset(index, fps: variant.fps)), CMTime(value: CMTimeValue(index), timescale: CMTimeScale(variant.fps))))
        }
        var finished = false
        writer.finish(at: CMTime(seconds: seconds, preferredTimescale: 600)) { _ in finished = true }
        _ = waitUntil(60) { finished }
        let speed = Double(frames) / (CACurrentMediaTime() - started)
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let quality = [frames / 4, frames / 2 + 1, frames * 3 / 4 + 2].compactMap {
            psnr(url, index: $0, fps: variant.fps) { offset($0, fps: variant.fps) }
        }
        let average = quality.isEmpty ? 0 : quality.reduce(0, +) / Double(quality.count)
        print(String(format: "NOTE: master %@: target %.1f Mbps, wrote %.1f Mbps (%.0f MB a minute of scrolling), PSNR %.1f dB, encoded at %.0f fps",
                     variant.name, Double(variant.encoding.bitRate) / 1e6, Double(bytes) * 8 / seconds / 1e6, Double(bytes) / seconds * 60 / 1e6,
                     average, speed))
        if variant.name.hasPrefix("default") {
            check(speed > Double(variant.fps), "the default master keeps up with \(variant.fps) fps on a Retina screen (\(Int(speed)) fps)")
        }
        try? FileManager.default.removeItem(at: url)
    }
}

/// The capture warms up during the countdown: nothing is written until `start`, which then begins at once with the
/// screen as it is, even when nothing on it changes.
private func runRecordingWarmUpChecks() throws {
    let source = FakeCaptureSource(), clock = FakeClock(), input = FakeInput()
    let (recorder, _) = makeRecorder("warm", source: source, clock: clock, input: input)
    check(recorder.warmUp(target: testTarget, options: RecordingOptions(), excludedWindows: [7]) == nil && source.request?.excludedWindows == [7]
          && input.isRunning, "warming up starts the capture, without the given windows, and follows the pointer")
    check(waitUntil(2) { recorder.isWarmForTesting }, "a warmed-up capture runs and waits")
    let folder = try recorder.recordingFolder.unwrapped("warm folder")
    feed(source, clock: clock, seconds: 1, shade: 40)
    input.send(.move(CGPoint(x: 150, y: 600)))
    // The screen doesn't change between the last frame of the countdown and the start.
    clock.seconds += 2
    check(recorder.elapsed == 0 && recorder.microphoneLevel == 0, "nothing is recorded while warmed up")
    var began: Error?? = nil
    recorder.start(target: testTarget, options: RecordingOptions(), excludedWindows: [7]) { began = .some($0) }
    guard case .some(.none) = began else { return check(false, "start after warming up begins at once") }
    check(true, "start after warming up begins at once")
    clock.seconds += 1
    check(abs(recorder.elapsed - 1) < 0.01, "the time starts at start, not at the warm-up")
    guard case .success(let result)? = finish(recorder) else { return check(false, "a warmed-up recording of a still screen finishes") }
    let file = try facts(result.fileURL).unwrapped("warmed-up file")
    check(abs(result.duration - 1) < 0.05 && abs(file.duration - 1) < 0.1 && file.frames >= 1,
          "the video starts with the screen as it was at start, without the countdown (\(file.duration) s)")
    let events = try result.eventsURL.flatMap(RecordingEvents.load).unwrapped("warmed-up events")
    check(events.cursor == [.init(t: 0, x: 50, y: 140)], "the pointer during the countdown is where the video starts")
    check(!ScreenRecorder.isActive(folder), "a warmed-up recording releases its folder when it ends")

    // What can't be recorded is known before the countdown.
    let (full, fullDirectory) = makeRecorder("warm-full", source: FakeCaptureSource(), clock: FakeClock())
    full.freeSpace = { _ in 10_000_000 }
    check((full.warmUp(target: testTarget, options: RecordingOptions(), excludedWindows: []) as? ScreenRecorderError) == .lowDiskSpace
          && ((try? FileManager.default.contentsOfDirectory(atPath: fullDirectory.path)) ?? []).isEmpty,
          "a full disk fails the warm-up at once, leaving nothing behind")

    // A cancelled countdown discards the warmed-up capture.
    let cancelSource = FakeCaptureSource(), cancelInput = FakeInput()
    let (cancelled, _) = makeRecorder("warm-cancel", source: cancelSource, clock: FakeClock(), input: cancelInput)
    _ = cancelled.warmUp(target: testTarget, options: RecordingOptions(), excludedWindows: [])
    _ = waitUntil(2) { cancelled.isWarmForTesting }
    let cancelFolder = try cancelled.recordingFolder.unwrapped("cancelled warm folder")
    cancelled.discard()
    check(waitUntil { !FileManager.default.fileExists(atPath: cancelFolder.path) } && cancelSource.stopped && !cancelInput.isRunning,
          "discarding a warmed-up capture stops it and deletes its folder")

    // A capture still starting when the countdown ends: recording begins as soon as it runs.
    let slow = FakeCaptureSource(), slowClock = FakeClock()
    slow.holdsStart = true
    let (slowRecorder, _) = makeRecorder("warm-slow", source: slow, clock: slowClock)
    _ = slowRecorder.warmUp(target: testTarget, options: RecordingOptions(), excludedWindows: [])
    var slowBegan: Error?? = nil
    slowRecorder.start(target: testTarget, options: RecordingOptions(), excludedWindows: []) { slowBegan = .some($0) }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    check(slowBegan == nil, "start waits for a capture that is still starting")
    slow.completeStart()
    _ = waitUntil { slowBegan != nil }
    guard case .some(.none) = slowBegan else { return check(false, "the recording begins once the slow capture runs") }
    feed(slow, clock: slowClock, seconds: 1)
    guard case .success(let slowResult)? = finish(slowRecorder) else { return check(false, "the slow-starting recording finishes") }
    check(abs(slowResult.duration - 1) < 0.05, "the recording begins once the slow capture runs")

    // The capture breaks during the countdown: start reports it.
    let broken = FakeCaptureSource()
    let (brokenRecorder, _) = makeRecorder("warm-broken", source: broken, clock: FakeClock())
    _ = brokenRecorder.warmUp(target: testTarget, options: RecordingOptions(), excludedWindows: [])
    _ = waitUntil(2) { brokenRecorder.isWarmForTesting }
    let brokenFolder = try brokenRecorder.recordingFolder.unwrapped("broken warm folder")
    var brokenFinish: Result<RecordingResult, Error>?
    brokenRecorder.onFinish = { brokenFinish = $0 }
    broken.fail(NSError(domain: "Test", code: 2, userInfo: [NSLocalizedDescriptionKey: "Stream broke early"]))
    _ = waitUntil(2) { !brokenRecorder.isWarmForTesting }
    if case .failure(let error)? = brokenFinish {
        check(error.localizedDescription == "Stream broke early", "a capture that breaks during the countdown says so at once")
    } else { check(false, "a capture that breaks during the countdown says so at once") }
    var brokenBegan: Error?? = nil
    brokenRecorder.start(target: testTarget, options: RecordingOptions(), excludedWindows: []) { brokenBegan = .some($0) }
    check(brokenBegan??.localizedDescription == "Stream broke early" && waitUntil { !FileManager.default.fileExists(atPath: brokenFolder.path) },
          "a capture that breaks during the countdown fails the start with its reason and leaves nothing")
}

/// A recorded window that moves is followed at the size recording started with; one that closes ends the recording.
private func runRecordingFollowChecks() throws {
    let source = FakeCaptureSource(), clock = FakeClock(), input = FakeInput()
    let (recorder, _) = makeRecorder("follow", source: source, clock: clock, input: input)
    var window = testTarget
    window.windowID = 77
    var began: Error?? = nil
    recorder.start(target: window, options: RecordingOptions(), excludedWindows: []) { began = .some($0) }
    guard waitUntil(20, { began != nil }), case .some(.none) = began else { return check(false, "a window recording starts") }
    check(source.request?.windowID == 77, "a window recording asks for the window alone")
    input.send(.move(CGPoint(x: 260, y: 620)))
    feed(source, clock: clock, seconds: 1)
    let display = try source.displayFrame.unwrapped("the fake display")
    recorder.follow(CGRect(x: 300, y: 400, width: 500, height: 100))
    check(source.moves == [RecordingGeometry.sourceRect(of: CGRect(x: 300, y: 400, width: 320, height: 240), displayFrame: display)],
          "the capture follows the window, at the size recording started with")
    input.send(.move(CGPoint(x: 480, y: 530)))
    feed(source, clock: clock, seconds: 1)
    recorder.follow(CGRect(x: 1300, y: -50, width: 320, height: 240))
    check(source.moves.last == CGRect(x: 1120, y: 660, width: 320, height: 240), "a window moved past the display's edge is recorded at the edge")
    recorder.follow(CGRect(x: 1300, y: -80, width: 320, height: 240))
    check(source.moves.count == 2, "a move that changes nothing recorded isn't passed on")
    feed(source, clock: clock, seconds: 0.5)
    var outcome: Result<RecordingResult, Error>?
    recorder.onFinish = { outcome = $0 }
    recorder.stop(because: .windowClosed)
    guard waitUntil(20, { outcome != nil }), case .success(let result)? = outcome else { return check(false, "a recording whose window closed finishes") }
    check(result.stopReason == .windowClosed && abs(result.duration - 2.5) < 0.05, "a closed window ends the recording, keeping it")
    let events = try result.eventsURL.flatMap(RecordingEvents.load).unwrapped("followed events")
    let top = NSScreen.screens.first?.frame.maxY ?? 900
    check(events.source.kind == .window && events.source.windowID == 77 && events.source.frame == .init(x: 100, y: top - 740, width: 320, height: 240),
          "the events name the window and where recording started")
    check(events.cursor.first == .init(t: 0, x: 160, y: 120) && events.cursor.contains { abs($0.t - 1) < 0.002 && $0.x == 180 && $0.y == 110 },
          "the pointer stays in the video's coordinates as the window moves")
}

/// 120 fps on a display that shows it (ProMotion), 30 and 60 anywhere.
private func runFrameRateChecks() throws {
    check(RecordingOptions.offeredFrameRates(maximum: 60) == [30, 60] && RecordingOptions.offeredFrameRates(maximum: 120) == [30, 60, 120]
          && RecordingOptions.offeredFrameRates(maximum: 144) == [30, 60, 120] && RecordingOptions.offeredFrameRates(maximum: 30) == [30, 60],
          "120 fps is offered only where a display refreshes that fast")
    var fast = RecordingOptions()
    fast.framesPerSecond = 120
    check(fast.validated().framesPerSecond == 120 && RecordingOptions.shownFrameRate(120, offered: [30, 60]) == 60
          && RecordingOptions.shownFrameRate(120, offered: [30, 60, 120]) == 120 && RecordingOptions.shownFrameRate(30, offered: [30, 60]) == 30,
          "120 fps stays chosen, and reads as 60 while no display shows it")
    let window = CGSize(width: 1920, height: 1080), retina = CGSize(width: 3024, height: 1964)
    check(RecordingGeometry.frameRate(120, format: .video, displayMaximum: 120, pixelSize: window) == 120
          && RecordingGeometry.frameRate(120, format: .video, displayMaximum: 60, pixelSize: window) == 60
          && RecordingGeometry.frameRate(120, format: .gif, displayMaximum: 120, pixelSize: window) == 60
          && RecordingGeometry.frameRate(60, format: .video, displayMaximum: 50, pixelSize: retina) == 60
          && RecordingGeometry.frameRate(30, format: .gif, displayMaximum: 60, pixelSize: window) == 30,
          "a recording is 120 fps only on a display that shows it and never as a GIF; 30 and 60 fps as chosen")
    // An M2's encoder keeps up with 105-112 fps at 3024 x 1964 (runMasterEncodingChecks); 120 fps gets about 70% of that.
    check(RecordingGeometry.frameRate(120, format: .video, displayMaximum: 120, pixelSize: retina) == 60
          && RecordingGeometry.frameRate(120, format: .video, displayMaximum: 120, pixelSize: CGSize(width: 2560, height: 1440)) == 120
          && RecordingGeometry.encodes(retina, at: 60) && !RecordingGeometry.encodes(CGSize(width: 2880, height: 1800), at: 120),
          "120 fps is recorded only for video small enough to encode that fast: a window or an area, not a Retina display's full screen")

    let fullScreen = FakeCaptureSource(), fullClock = FakeClock()
    fullScreen.refreshRate = 120
    fullScreen.scale = 2
    fullScreen.displayFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let (full, _) = makeRecorder("fps-retina", source: fullScreen, clock: fullClock)
    var whole: Error?? = nil
    full.start(target: RecordingTarget(displayID: 1, rect: CGRect(x: 0, y: 0, width: 1512, height: 982), windowID: nil, title: "Fixture", sourceApp: "Tests"),
               options: fast, excludedWindows: []) { whole = .some($0) }
    _ = waitUntil { whole != nil }
    check(fullScreen.request?.options.framesPerSecond == 60 && fullScreen.request?.pixelSize == CGSize(width: 3024, height: 1964),
          "120 fps chosen for a Retina display's full screen records at 60 fps")
    full.discard()

    for (rate, expected) in [(120, 120), (60, 60)] {
        let source = FakeCaptureSource(), clock = FakeClock()
        source.refreshRate = rate
        let (recorder, _) = makeRecorder("fps-\(rate)", source: source, clock: clock)
        guard start(recorder, options: fast) == nil else { return check(false, "a 120 fps recording starts on a \(rate) Hz display") }
        feed(source, clock: clock, seconds: 1, fps: Double(expected))
        guard case .success(let result)? = finish(recorder) else { return check(false, "a 120 fps recording on a \(rate) Hz display finishes") }
        let samples = sampleTimes(result.fileURL)
        let events = result.eventsURL.flatMap(RecordingEvents.load)
        check(source.request?.options.framesPerSecond == expected && abs(samples.count - expected) <= 1 && events?.framesPerSecond == expected
              && decodedInTime(samples, within: 2.0 / Double(expected)),
              "120 fps chosen on a \(rate) Hz display records at \(expected) fps (\(samples.count) frames in a second, \(latestDecode(samples)) decode lead)")
    }
}

/// HDR, when asked for, on a display that shows it: 10-bit HEVC (Main 10) tagged BT.2100 PQ.
private func runHDRChecks() throws {
    var options = RecordingOptions()
    check(!options.recordsHDR, "HDR is off unless it's turned on")
    options.showsCursor = false
    options.showsClicks = false
    options.showsKeystrokes = false
    let size = CGSize(width: 3024, height: 1964)
    check(!RecordingGeometry.isMaster(options) && RecordingGeometry.encoding(pixelSize: size, options: options, hdr: true)
          == .init(codec: .hevc, bitRate: RecordingGeometry.bitRate(pixelSize: size, framesPerSecond: 30, quality: .standard, codec: .hevc), reordersFrames: true, hdr: true)
          && RecordingGeometry.encoding(pixelSize: size, options: RecordingOptions(), hdr: true).hdr
          && !RecordingGeometry.encoding(pixelSize: size, options: options).hdr,
          "an HDR recording is HEVC with B-frames whatever codec is chosen, at that codec's bit rate")

    options.recordsHDR = true
    let offered = RecordingOptions.offersHDR
    defer { RecordingOptions.offersHDR = offered }
    RecordingOptions.offersHDR = false
    let held = FakeCaptureSource(), heldClock = FakeClock()
    held.hdrDisplay = true
    let (heldRecorder, _) = makeRecorder("hdr-held", source: held, clock: heldClock)
    guard start(heldRecorder, options: options) == nil else { return check(false, "a recording with HDR held back starts") }
    check(held.request?.hdr == false && held.request?.options.recordsHDR == false,
          "until the editor handles HDR, a recording with HDR turned on is SDR, on an HDR display too")
    heldRecorder.discard()
    RecordingOptions.offersHDR = true
    var gif = options
    gif.format = .gif
    for (label, hdrDisplay, chosen, expected) in [("on an HDR display", true, options, true), ("on an SDR display", false, options, false),
                                                  ("as a GIF", true, gif, false)] {
        let source = FakeCaptureSource(), clock = FakeClock()
        source.hdrDisplay = hdrDisplay
        let (recorder, _) = makeRecorder("hdr-" + label.replacingOccurrences(of: " ", with: "-"), source: source, clock: clock)
        guard start(recorder, options: chosen) == nil else { return check(false, "an HDR recording starts " + label) }
        check(source.request?.hdr == expected && source.request?.options.recordsHDR == expected, "HDR turned on records HDR " + label + ": \(expected)")
        recorder.discard()
    }

    let url = TestEnv.temporary.appendingPathComponent("hdr-\(UUID().uuidString).mp4")
    let writer = try RecordingWriter(url: url, pixelSize: CGSize(width: 320, height: 240), options: options, microphone: false, systemAudio: false,
                                     waitsForEncoder: true, encoding: RecordingGeometry.encoding(pixelSize: CGSize(width: 320, height: 240), options: options, hdr: true))
    for frame in 0..<30 {
        writer.append(.video(tenBitBuffer(width: 320, height: 240, level: UInt16(200 + frame * 20)), CMTime(value: CMTimeValue(frame), timescale: 30)))
    }
    final class Finished: @unchecked Sendable { var value = false }
    let finished = Finished()
    writer.finish(at: CMTime(value: 30, timescale: 30)) { _ in finished.value = true }
    _ = waitUntil { finished.value }
    let format = videoFormat(url)
    check(format?.codec == kCMVideoCodecType_HEVC && format?.profile == 2 && format?.primaries == (kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)
          && format?.transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
          && format?.matrix == (kCMFormatDescriptionYCbCrMatrix_ITU_R_2020 as String) && abs((facts(url)?.frames ?? 0) - 30) <= 1,
          "an HDR recording is written as HEVC Main 10 tagged BT.2020 and PQ (\(String(describing: format)))")
}

/// What a picked window is recorded with (`ScreenCaptureSource.windowOnly`).
private func runWindowOnlyChecks() {
    typealias Listed = ScreenCaptureSource.ListedWindow
    let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let wallpaperLevel = Int(CGWindowLevelForKey(.desktopWindow)) - 1, iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
    let app: pid_t = 100, other: pid_t = 200, windowManager: pid_t = 300, finder: pid_t = 400, own: pid_t = 500
    let windows: [Listed] = [
        Listed(id: 10, pid: app, layer: 0, frame: CGRect(x: 100, y: 100, width: 800, height: 600)),
        Listed(id: 11, pid: app, layer: 0, frame: CGRect(x: 950, y: 100, width: 500, height: 400)),
        Listed(id: 12, pid: app, layer: 0, frame: CGRect(x: 300, y: 128, width: 400, height: 300)),
        Listed(id: 13, pid: app, layer: 101, frame: CGRect(x: 120, y: 120, width: 200, height: 300)),
        Listed(id: 20, pid: other, layer: 0, frame: CGRect(x: 200, y: 200, width: 400, height: 300)),
        Listed(id: 30, pid: windowManager, layer: wallpaperLevel, frame: display),
        Listed(id: 31, pid: windowManager, layer: 20, frame: CGRect(x: 0, y: 200, width: 120, height: 600)),
        Listed(id: 40, pid: finder, layer: iconLevel, frame: display, isFinder: true),
        Listed(id: 41, pid: finder, layer: wallpaperLevel, frame: display, isFinder: true),
        Listed(id: 42, pid: finder, layer: 0, frame: CGRect(x: 1000, y: 500, width: 600, height: 400), isFinder: true),
        Listed(id: 50, pid: own, layer: 0, frame: CGRect(x: 0, y: 0, width: 900, height: 700)),
        Listed(id: 51, pid: own, layer: 3, frame: CGRect(x: 700, y: 500, width: 180, height: 180)),
        Listed(id: 52, pid: own, layer: 25, frame: CGRect(x: 300, y: 720, width: 400, height: 56)),
        Listed(id: 60, pid: 600, layer: wallpaperLevel, frame: CGRect(x: 2000, y: 0, width: 1920, height: 1080)),
        Listed(id: 70, pid: 0, layer: 0, frame: CGRect(x: 400, y: 400, width: 300, height: 200)),
    ]
    let plan = ScreenCaptureSource.windowOnly(windows, window: 10, ownPID: own, display: display, excluded: [52])
    check(plan?.apps == [app, own, windowManager],
          "a window is recorded with its own app (its menus), NeatShot (the camera) and the wallpaper's owner, not other apps or another display's wallpaper")
    check(plan?.excepted == [11, 31, 50, 52],
          "left out: the app's other windows, the rest of the wallpaper's owner, NeatShot's windows and HUD; kept: a sheet inside it, its menus, the camera")
    let inFinder = ScreenCaptureSource.windowOnly(windows, window: 42, ownPID: own, display: display, excluded: [])
    check(inFinder?.apps == [finder, own, windowManager] && inFinder?.excepted == [40, 41, 31, 50],
          "a Finder window is recorded without the desktop's icons")
    check(ScreenCaptureSource.windowOnly(windows, window: 99, ownPID: own, display: display, excluded: []) == nil
          && ScreenCaptureSource.windowOnly(windows, window: 70, ownPID: own, display: display, excluded: []) == nil,
          "a window that's gone, or without an app, is recorded as the display")

    // ScreenCaptureKit lists the window without its app, or not yet: the window server's listing gives its app.
    let served = Listed(id: 70, pid: app, layer: 0, frame: CGRect(x: 400, y: 400, width: 300, height: 200))
    let fromServer = ScreenCaptureSource.windowOnly(windows, window: 70, ownPID: own, display: display, excluded: [], owner: served)
    check(fromServer?.apps == [app, own, windowManager] && fromServer?.excepted == [10, 11, 12, 31, 50],
          "a window ScreenCaptureKit lists without its app is still recorded alone, with its app as the window server lists it")
    let unlisted = ScreenCaptureSource.windowOnly(windows, window: 99, ownPID: own, display: display, excluded: [],
                                                  owner: Listed(id: 99, pid: other, layer: 0, frame: CGRect(x: 1000, y: 600, width: 300, height: 200)))
    check(unlisted?.apps == [other, own, windowManager] && unlisted?.excepted == [20, 31, 50],
          "a window ScreenCaptureKit doesn't list yet is recorded alone too, its app's other windows and NeatShot's left out")
    check(ScreenCaptureSource.windowOnly(windows, window: 99, ownPID: own, display: display, excluded: [], owner: served) == nil
          && ScreenCaptureSource.windowOnly(windows, window: 99, ownPID: own, display: display, excluded: [],
                                            owner: Listed(id: 99, pid: 0, layer: 0, frame: .zero)) == nil,
          "the window server's listing of another window, or of one without an app, isn't used")
    check(ScreenCaptureSource.lists(10, in: windows, apps: [app]) && !ScreenCaptureSource.lists(10, in: windows, apps: [other])
          && !ScreenCaptureSource.lists(70, in: windows, apps: [app, 0]) && !ScreenCaptureSource.lists(99, in: windows, apps: [app]),
          "a window can be recorded alone once ScreenCaptureKit lists it with an app it lists too; otherwise the windows are listed again")

    // The window server's listing of a real window: this process's, where it is.
    let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 120, height: 80), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderFrontRegardless()
    defer { window.close() }
    // Listed once the window server has it.
    var listed: ScreenCaptureSource.ListedWindow?
    _ = waitUntil(5) { listed = ScreenCaptureSource.windowServerWindow(CGWindowID(window.windowNumber)); return listed != nil }
    let missing = ScreenCaptureSource.windowServerWindow(CGWindowID(UInt32.max - 7))
    // Off screen, the window server lists it a point smaller on each side.
    check(listed?.pid == getpid() && listed?.layer == 0 && listed.map { abs($0.frame.width - 120) <= 2 && abs($0.frame.height - 80) <= 2 } == true
          && missing == nil,
          "the window server lists a window with its app, level and size, and nothing for a window that isn't there "
          + "(\(String(describing: listed)) for \(window.windowNumber) in \(getpid()), \(String(describing: missing)))")
}

private extension Optional {
    func unwrapped(_ what: String) throws -> Wrapped {
        guard let self else { check(false, what + " exists"); throw RecordingError.unavailable }
        return self
    }
}
