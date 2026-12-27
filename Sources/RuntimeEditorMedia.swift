#if DEBUG
import AVFoundation
import Cocoa

/// A recording for RuntimeE2E's checks of the editor's sound and camera, kept as Record Screen keeps one on a Mac with
/// a microphone and a camera, which the mini hasn't: 4 s of a blue screen at 30 fps with a microphone track of a fan's
/// hum and a system audio track of a quiet 440 Hz tone, and beside it, from 1 s, the camera, its left half red and its
/// right half green, which showed as a bubble near the bottom right corner. `addSpeech` keeps one for the captions
/// check instead, its microphone speaking.
@MainActor
enum RuntimeEditorMedia {
    static let seconds = 4.0
    static let cameraStart = 1.0
    /// The recorded area, in points and pixels.
    static let size = CGSize(width: 640, height: 360)
    /// Where the live bubble was as recording stopped, in the area's top-left points.
    static let bubble = CGRect(x: 520, y: 240, width: 90, height: 90)
    private static let fps = 30, sampleRate = 48_000

    /// Writes the recording into `directory` and adds it to history with its events and camera; returns its entry.
    static func add(in directory: URL) throws -> UUID {
        let folder = directory.appendingPathComponent("editor-media", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let screen = folder.appendingPathComponent("screen.mp4"), camera = folder.appendingPathComponent(RecordingCameraWriter.fileName)
        try writeScreen(to: screen, seconds: seconds, microphone: hum(), systemAudio: { 0.05 * Float(sin(2 * Double.pi * 440 * Double($0) / Double(sampleRate))) })
        try writeCamera(to: camera)
        let source = RecordingEvents.Source(kind: .area, frame: .init(x: 0, y: 0, width: 640, height: 360), scale: 1,
                                            videoSize: .init(width: 640, height: 360), displayID: 1, windowID: nil, app: nil)
        var events = RecordingEvents(duration: seconds, framesPerSecond: fps, source: source,
                                     inVideo: .init(cursor: true, clicks: false, keys: false, camera: false),
                                     shows: .init(cursor: false, clicks: false, keys: false, camera: true))
        events.camera = .init(file: RecordingCameraWriter.fileName, size: .init(width: 320, height: 180), mirrored: true, shape: .circle,
                              frame: .init(x: bubble.minX, y: bubble.minY, width: bubble.width, height: bubble.height), cornerRadius: 0.5)
        let eventsURL = folder.appendingPathComponent(RecordingEvents.fileName)
        try events.write(to: eventsURL)
        let result = RecordingResult(fileURL: screen, duration: seconds, pixelSize: size, hasMicrophone: true, hasSystemAudio: true, stopReason: .user,
                                     eventsURL: eventsURL, edit: RecordingResult.startingEdit(events: events), cameraURL: camera)
        return try CaptureStore.shared.addRecording(result, title: "Sound and camera", sourceApp: nil).id
    }

    /// The recording `addSpeech` keeps, and where its phrases are said.
    struct Speech {
        let entry: UUID
        /// Each phrase's words (lowercased, without punctuation), and where its speech starts and ends in the recording.
        let phrases: [(words: [String], onset: TimeInterval, offset: TimeInterval)]
        /// Where the system audio speaks, in the pause between the phrases.
        let decoy: ClosedRange<TimeInterval>
        let duration: TimeInterval
    }

    static let speechScripts = ["Click the record button to start a new video.", "Captions are made on this Mac from your voice."]
    static let decoyScript = "Bananas are yellow."

    /// Keeps a recording for the captions check, as Record Screen keeps one with a microphone: a blue screen with
    /// `say` speaking `speechScripts` on the microphone, a pause between them, and saying `decoyScript` on the system
    /// audio in the pause, which captions must leave out. Throws when `say` can't speak here.
    static func addSpeech(in directory: URL) throws -> Speech {
        let folder = directory.appendingPathComponent("editor-speech", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let said = try speechScripts.enumerated().map { try spoken($1, in: folder.appendingPathComponent("phrase-\($0).wav")) }
        let decoy = try spoken(decoyScript, in: folder.appendingPathComponent("decoy.wav"))
        // The first phrase from 0.6 s; the decoy 0.6 s after it ends, and the second phrase 0.6 s after the decoy;
        // 0.8 s of quiet to end on, and whole frames.
        let rate = sampleRate, gap = Int(0.6 * Double(rate)), perFrame = sampleRate / fps
        let starts = [gap, gap + said[0].count + gap + decoy.count + gap]
        let decoyStart = gap + said[0].count + gap
        let total = (starts[1] + said[1].count + Int(0.8 * Double(rate)) + perFrame - 1) / perFrame * perFrame
        var microphone = [Float](repeating: 0, count: total), system = microphone
        for (start, samples) in zip(starts, said) { microphone.replaceSubrange(start..<start + samples.count, with: samples) }
        system.replaceSubrange(decoyStart..<decoyStart + decoy.count, with: decoy)
        // Where each is heard, inside what `say` wrote.
        func heard(_ samples: [Float], from start: Int) -> ClosedRange<TimeInterval> {
            let first = samples.firstIndex { abs($0) > 0.02 } ?? 0, last = samples.lastIndex { abs($0) > 0.02 } ?? samples.count - 1
            return Double(start + first) / Double(rate)...Double(start + last) / Double(rate)
        }
        let phrases = zip(speechScripts, zip(starts, said)).map { script, placed -> (words: [String], onset: TimeInterval, offset: TimeInterval) in
            let range = heard(placed.1, from: placed.0)
            return (words: script.lowercased().split(separator: " ").map { String($0.filter { $0.isLetter || $0.isNumber }) }, onset: range.lowerBound, offset: range.upperBound)
        }
        let duration = Double(total) / Double(rate)
        let screen = folder.appendingPathComponent("screen.mp4")
        try writeScreen(to: screen, seconds: duration, microphone: { $0 < total ? microphone[$0] : 0 }, systemAudio: { $0 < total ? system[$0] : 0 })
        let source = RecordingEvents.Source(kind: .area, frame: .init(x: 0, y: 0, width: 640, height: 360), scale: 1,
                                            videoSize: .init(width: 640, height: 360), displayID: 1, windowID: nil, app: nil)
        let events = RecordingEvents(duration: duration, framesPerSecond: fps, source: source,
                                     inVideo: .init(cursor: true, clicks: false, keys: false, camera: false),
                                     shows: .init(cursor: false, clicks: false, keys: false, camera: false))
        let eventsURL = folder.appendingPathComponent(RecordingEvents.fileName)
        try events.write(to: eventsURL)
        let result = RecordingResult(fileURL: screen, duration: duration, pixelSize: size, hasMicrophone: true, hasSystemAudio: true, stopReason: .user,
                                     eventsURL: eventsURL, edit: RecordingResult.startingEdit(events: events))
        let entry = try CaptureStore.shared.addRecording(result, title: "Speech", sourceApp: nil).id
        return Speech(entry: entry, phrases: phrases, decoy: heard(decoy, from: decoyStart), duration: duration)
    }

    /// `text` as `say` speaks it, at `sampleRate`, written to `url` on the way.
    private static func spoken(_ text: String, in url: URL) throws -> [Float] {
        func say(_ arguments: [String]) -> String? {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? String(decoding: output, as: UTF8.self) : nil
        }
        // The same voice every run where it's there.
        let voice = (say(["-v", "?"]) ?? "").contains("Samantha") ? ["-v", "Samantha"] : []
        guard say(voice + ["-o", url.path, "--file-format=WAVE", "--data-format=LEI16@\(sampleRate)", text]) != nil,
              let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else {
            throw NSError(domain: "ENShot.RuntimeEditorMedia", code: 1, userInfo: [NSLocalizedDescriptionKey: "say can't speak \"\(text)\" on this Mac"])
        }
        return Array(UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)))
    }

    /// A fan's hum: noise, the same every run, with its highs taken out (two low-passes, about 300 Hz).
    private static func hum() -> (Int) -> Float {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15, low: (Float, Float) = (0, 0)
        return { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            low.0 += 0.04 * (Float(state >> 40) / Float(1 << 24) * 2 - 1 - low.0)
            low.1 += 0.04 * (low.0 - low.1)
            return 1.6 * low.1
        }
    }

    /// The screen, `seconds` long, with the microphone first and the system audio second, as the recorder writes them;
    /// each sound gives its sample at each index from the start.
    private static func writeScreen(to url: URL, seconds: Double, microphone: @escaping (Int) -> Float, systemAudio: @escaping (Int) -> Float) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)
        ])
        video.expectsMediaDataInRealTime = true
        let adaptor = pixelAdaptor(video, size)
        writer.add(video)
        let sounds = [RecordingAudioRole.microphone, .systemAudio].map { role in
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000
            ])
            input.expectsMediaDataInRealTime = true
            input.metadata = role.trackMetadata
            writer.add(input)
            return input
        }
        guard writer.startWriting() else { throw writer.error ?? VideoExportError.noVideo }
        writer.startSession(atSourceTime: .zero)
        let perFrame = sampleRate / fps
        for frame in 0..<Int((seconds * Double(fps)).rounded()) {
            ready(video)
            adaptor.append(try picture(adaptor, size) { context in
                context.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.9, alpha: 1))
                context.fill(CGRect(origin: .zero, size: size))
            }, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
            for (input, sample) in zip(sounds, [microphone, systemAudio]) {
                ready(input)
                input.append(try sound(start: frame * perFrame, count: perFrame, sample))
            }
        }
        try finish(writer, [video] + sounds)
    }

    /// The camera, from `cameraStart`: empty before, as its file is when the camera came on late.
    private static func writeCamera(to url: URL) throws {
        let size = CGSize(width: 320, height: 180)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)
        ])
        input.expectsMediaDataInRealTime = true
        let adaptor = pixelAdaptor(input, size)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? VideoExportError.noVideo }
        writer.startSession(atSourceTime: .zero)
        for frame in Int(cameraStart * Double(fps))..<Int(seconds * Double(fps)) {
            ready(input)
            adaptor.append(try picture(adaptor, size) { context in
                context.setFillColor(CGColor(srgbRed: 0.95, green: 0.1, blue: 0.1, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: size.width / 2, height: size.height))
                context.setFillColor(CGColor(srgbRed: 0.1, green: 0.9, blue: 0.1, alpha: 1))
                context.fill(CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height))
            }, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
        }
        try finish(writer, [input])
    }

    private static func pixelAdaptor(_ input: AVAssetWriterInput, _ size: CGSize) -> AVAssetWriterInputPixelBufferAdaptor {
        AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)
        ])
    }

    private static func ready(_ input: AVAssetWriterInput) {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !input.isReadyForMoreMediaData && Date() < deadline { usleep(1000) }
    }

    private static func picture(_ adaptor: AVAssetWriterInputPixelBufferAdaptor, _ size: CGSize, _ paint: (CGContext) -> Void) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let pixels = buffer else {
            throw VideoExportError.noVideo
        }
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            throw VideoExportError.noVideo
        }
        paint(context)
        return pixels
    }

    /// `count` samples of 16-bit mono sound from `start`, each from `sample`.
    private static func sound(start: Int, count: Int, _ sample: (Int) -> Float) throws -> CMSampleBuffer {
        var description = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
                                                      mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                                      mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                       extensions: nil, formatDescriptionOut: &format)
        let values = (0..<count).map { Int16((min(max(sample(start + $0), -1), 1) * 32_767).rounded()) }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: count * 2, flags: 0, blockBufferOut: &block)
        guard let format, let block else { throw VideoExportError.noVideo }
        values.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: count * 2) }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
                                                             presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(sampleRate)),
                                                             packetDescriptions: nil, sampleBufferOut: &buffer)
        guard let buffer else { throw VideoExportError.noVideo }
        return buffer
    }

    private static func finish(_ writer: AVAssetWriter, _ inputs: [AVAssetWriterInput]) throws {
        for input in inputs { input.markAsFinished() }
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        guard writer.status == .completed else { throw writer.error ?? VideoExportError.noVideo }
    }
}
#endif
