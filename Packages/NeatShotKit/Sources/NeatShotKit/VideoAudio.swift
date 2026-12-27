import Accelerate
import AVFoundation
import MediaToolbox

// The recording's sound in the editor and its exports: each track's volume, the voice brought to a steady loudness
// (measured as ITU-R BS.1770 does), and the voice with the noise around it taken out (Apple's Sound Isolation unit).

/// How loud a sound track is, as ITU-R BS.1770 measures it.
struct VideoLoudness: Codable, Equatable {
    /// Integrated loudness in LUFS as the track plays in a stereo export, where a mono track sounds in both channels;
    /// nil when there is nothing above the gates (silence).
    var integrated: Double?
    /// The loudest sample, in dBFS.
    var peak: Double
}

extension VideoEdit {
    /// How loud `role` plays, 0 when muted: its volume and, for the microphone, the change Even Out Voice makes to a
    /// voice measured as `voice`.
    func volume(of role: RecordingAudioRole, voice: VideoLoudness? = nil) -> Double {
        guard !mutes(role) else { return 0 }
        guard role == .microphone else { return systemVolume }
        guard evensOutVoice, let voice else { return microphoneVolume }
        return microphoneVolume * pow(10, VideoVoice.gain(for: voice) / 20)
    }

    /// Whether the sound plays other than as recorded, muting aside.
    var changesSound: Bool { microphoneVolume != 1 || systemVolume != 1 || evensOutVoice || reducesNoise }
}

/// The microphone's voice: its loudness, the change that evens it out, and a copy with the noise taken out, each made
/// once and kept beside the recording.
enum VideoVoice {
    /// The loudness Even Out Voice brings the microphone to, in LUFS: what voice is usually published at.
    static let target = -16.0
    /// The most Even Out Voice raises or lowers the microphone, in dB.
    static let largestChange = 12.0
    /// The loudest a raised microphone's samples get, in dBFS.
    static let highestPeak = -1.0
    static let sampleRate = 48_000.0
    static let volumes = 0.0...2.0

    /// The change in dB that brings `loudness` to `target`, at most `largestChange` either way, raising it no more than
    /// keeps its loudest sample at `highestPeak`; 0 for silence.
    static func gain(for loudness: VideoLoudness) -> Double {
        guard let integrated = loudness.integrated, integrated.isFinite else { return 0 }
        let wanted = min(max(target - integrated, -largestChange), largestChange)
        guard wanted > 0, loudness.peak.isFinite else { return wanted }
        return min(wanted, max(0, highestPeak - loudness.peak))
    }

    /// Where the microphone with its noise taken out is kept: beside `source`, named after it.
    static func denoisedURL(source: URL) -> URL {
        source.deletingLastPathComponent().appendingPathComponent(source.deletingPathExtension().lastPathComponent + ".voice.m4a")
    }

    private static func loudnessURL(source: URL) -> URL {
        source.deletingLastPathComponent().appendingPathComponent(source.deletingPathExtension().lastPathComponent + ".voice.json")
    }

    // MARK: Loudness

    /// What `loudness(source:denoised:)` keeps, for the file it measured.
    private struct Measured: Codable {
        var file: String
        var recorded: VideoLoudness?
        var denoised: VideoLoudness?
    }

    /// The file's size and date, which tell a measurement of it from one of an earlier file of the same name.
    private static func stamp(_ url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let date = values.contentModificationDate else { return nil }
        return "\(size) \(date.timeIntervalSince1970)"
    }

    /// The microphone of `source`, as recorded or with its noise taken out, measured once and kept beside it; nil when
    /// it has no microphone (or no copy without noise).
    static func loudness(source: URL, denoised: Bool) async throws -> VideoLoudness? {
        let file = loudnessURL(source: source)
        guard let stamp = stamp(source) else { return nil }
        var kept = (try? JSONDecoder().decode(Measured.self, from: Data(contentsOf: file))).flatMap { $0.file == stamp ? $0 : nil }
            ?? Measured(file: stamp)
        if let known = denoised ? kept.denoised : kept.recorded { return known }
        guard let microphone = try await microphone(of: source, denoised: denoised) else { return nil }
        let measured = try await measure(microphone.track, in: microphone.asset)
        // Measured again since, by another caller: either is right.
        if let again = (try? JSONDecoder().decode(Measured.self, from: Data(contentsOf: file))), again.file == stamp { kept = again }
        if denoised { kept.denoised = measured } else { kept.recorded = measured }
        try? JSONEncoder().encode(kept).write(to: file, options: .atomic)
        return measured
    }

    /// The microphone track of `source`, or of its copy without noise, with the asset it is read from; nil when there
    /// is none.
    static func microphone(of source: URL, denoised: Bool) async throws -> (asset: AVURLAsset, track: AVAssetTrack)? {
        if denoised {
            let copy = denoisedURL(source: source)
            guard FileManager.default.fileExists(atPath: copy.path) else { return nil }
            let asset = AVURLAsset(url: copy)
            return try await asset.loadTracks(withMediaType: .audio).first.map { (asset, $0) }
        }
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let roles = await VideoExport.audioRoles(of: tracks)
        return zip(tracks, roles).first { $0.1 == .microphone }.map { (asset, $0.0) }
    }

    /// Measures all of `track`, of `asset`.
    static func measure(_ track: AVAssetTrack, in asset: AVAsset) async throws -> VideoLoudness {
        let descriptions = try await track.load(.formatDescriptions)
        let channels = descriptions.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame }
            .map { max(1, min(8, Int($0))) } ?? 1
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? VideoExportError.failed(L("The recording couldn't be read.")) }
        let meter = VideoLoudnessMeter(channels: channels)
        var samples: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            samples.removeAll(keepingCapacity: true)
            samples.append(contentsOf: repeatElement(0, count: length / MemoryLayout<Float>.size))
            _ = samples.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            samples.withUnsafeBufferPointer { meter.add($0) }
        }
        if reader.status == .failed { throw reader.error ?? VideoExportError.failed(L("The recording couldn't be read.")) }
        return meter.loudness
    }

    // MARK: Noise

    /// Makes the copy of the microphone of `source` with the noise taken out, once: callers asking while it's being
    /// made wait for the same one. `progress` hears how much is done, 0 to 1, whoever started it, and has heard 1
    /// by the time the copy is returned.
    static func denoisedCopy(source: URL, progress: (@MainActor @Sendable (Double) -> Void)? = nil) async throws -> URL {
        let copy = denoisedURL(source: source)
        if isCurrent(copy, of: source) { return copy }
        return try await VideoVoiceWork.shared.run(copy, progress: progress) { report in
            try await renderDenoised(source: source, to: copy, report: report)
            return copy
        }
    }

    /// Whether `copy` exists and was made after `source`.
    static func isCurrent(_ copy: URL, of source: URL) -> Bool {
        guard let made = (try? copy.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              let recorded = (try? source.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return false }
        return made >= recorded
    }

    /// The Sound Isolation unit; nil where the system has none.
    private static func isolation() -> AVAudioUnitEffect? {
        let description = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
                                                    componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard AudioComponentFindNext(nil, [description]) != nil else { return nil }
        return AVAudioUnitEffect(audioComponentDescription: description)
    }

    /// Plays the microphone of `source`, from the start of the recording, through Sound Isolation into an AAC file at
    /// `destination`, as long as the recording.
    private static func renderDenoised(source: URL, to destination: URL, report: @Sendable (Double) async -> Void) async throws {
        guard let (asset, microphone) = try await microphone(of: source, denoised: false) else {
            throw VideoExportError.failed(L("This recording has no microphone."))
        }
        guard let isolation = isolation() else { throw VideoExportError.failed(L("Noise reduction isn't available on this Mac.")) }
        if #available(macOS 15.0, *) {
            isolation.auAudioUnit.parameterTree?.parameter(withAddress: AUParameterAddress(kAUSoundIsolationParam_SoundToIsolate))?.value =
                AUValue(kAUSoundIsolationSoundType_HighQualityVoice)
        }
        let duration = try await asset.load(.duration).seconds
        let total = Int((duration * sampleRate).rounded())
        guard total > 0, let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { throw VideoExportError.noVideo }

        // Read as one track mixed down, which starts with silence where the microphone starts late.
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [microphone], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? VideoExportError.failed(L("The recording couldn't be read.")) }
        defer { reader.cancelReading() }

        let queue = VideoSampleQueue()
        let engine = AVAudioEngine()
        // Called from `renderOffline` within this task, as is everything else touching `queue`, one at a time.
        let feed = AVAudioSourceNode(format: format) { _, _, count, buffers in
            if let data = UnsafeMutableAudioBufferListPointer(buffers).first?.mData?.assumingMemoryBound(to: Float.self) {
                queue.take(into: data, count: Int(count))
            }
            return noErr
        }
        engine.attach(feed)
        engine.attach(isolation)
        engine.connect(feed, to: isolation, format: format)
        engine.connect(isolation, to: engine.mainMixerNode, format: format)
        let chunk: AVAudioFrameCount = 4096
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: chunk)
        try engine.start()
        defer { engine.stop() }
        guard let rendered = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: chunk),
              let kept = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: chunk) else { throw VideoExportError.noVideo }

        let partial = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: partial) }
        do {
            let file = try AVAudioFile(forWriting: partial, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            // What the unit holds back comes out late: that much is left out at the start and made up at the end.
            var skip = Int((isolation.auAudioUnit.latency * sampleRate).rounded())
            var written = 0, reported = 0.0, ended = false
            while written < total {
                try Task.checkCancellation()
                while !ended, queue.count < Int(chunk) {
                    if let sample = output.copyNextSampleBuffer() { queue.append(sample) } else { ended = true }
                }
                if reader.status == .failed { throw reader.error ?? VideoExportError.failed(L("The recording couldn't be read.")) }
                guard try engine.renderOffline(chunk, to: rendered) == .success,
                      let from = rendered.floatChannelData?[0], let to = kept.floatChannelData?[0] else {
                    throw VideoExportError.failed(L("The noise couldn't be reduced."))
                }
                let dropped = min(skip, Int(rendered.frameLength))
                skip -= dropped
                let count = min(Int(rendered.frameLength) - dropped, total - written)
                guard count > 0 else { continue }
                to.update(from: from + dropped, count: count)
                kept.frameLength = AVAudioFrameCount(count)
                try file.write(from: kept)
                written += count
                let done = Double(written) / Double(total)
                if done - reported >= 0.01 || written == total {
                    reported = done
                    await report(done)
                }
            }
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: partial, to: destination)
    }
}

/// One copy without noise made at a time for each file, shared by whoever asks meanwhile; all of them hear its progress.
private actor VideoVoiceWork {
    typealias Progress = @MainActor @Sendable (Double) -> Void
    static let shared = VideoVoiceWork()
    private var running: [URL: Task<URL, Error>] = [:]
    private var listeners: [URL: [Progress]] = [:]

    /// `make` is given what to tell how far it got; that returns once the listeners have heard it.
    func run(_ key: URL, progress: Progress?, _ make: @escaping @Sendable (_ report: @escaping @Sendable (Double) async -> Void) async throws -> URL) async throws -> URL {
        if let progress { listeners[key, default: []].append(progress) }
        if let task = running[key] { return try await task.value }
        let task = Task { try await make { await self.report($0, for: key) } }
        running[key] = task
        defer { running[key] = nil; listeners[key] = nil }
        return try await task.value
    }

    private func report(_ done: Double, for key: URL) async {
        guard let heard = listeners[key], !heard.isEmpty else { return }
        await MainActor.run { for listener in heard { listener(done) } }
    }
}

/// Decoded samples waiting for the Sound Isolation unit, silence once they run out.
private final class VideoSampleQueue: @unchecked Sendable {
    private var samples: [Float] = []
    private var start = 0

    var count: Int { samples.count - start }

    func append(_ sample: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        if start > 0 { samples.removeFirst(start); start = 0 }
        let length = CMBlockBufferGetDataLength(block), old = samples.count
        samples.append(contentsOf: repeatElement(0, count: length / MemoryLayout<Float>.size))
        _ = samples.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: bytes.baseAddress! + old * MemoryLayout<Float>.size)
        }
    }

    func take(into data: UnsafeMutablePointer<Float>, count: Int) {
        let available = min(count, self.count)
        if available > 0 { samples.withUnsafeBufferPointer { data.update(from: $0.baseAddress! + start, count: available) } }
        if available < count { (data + available).update(repeating: 0, count: count - available) }
        start += available
    }
}

/// ITU-R BS.1770 loudness of 48 kHz samples, interleaved: K-weighted, in 400 ms blocks a quarter apart, gated at
/// −70 LUFS and then at 10 LU under the loudness of the blocks left.
final class VideoLoudnessMeter {
    private let channels: Int
    private var filters: [(setup: vDSP_biquad_Setup, delay: [Float])]
    /// Mean square of each 100 ms, summed over the channels.
    private var segments: [Double] = []
    private var partial: Double = 0
    private var filled = 0
    private var peak: Float = 0
    private var filtered: [Float] = []
    private static let segmentLength = Int(VideoVoice.sampleRate / 10)

    init(channels: Int) {
        self.channels = max(1, channels)
        // The high shelf for the head, then the high pass, at 48 kHz.
        let coefficients: [Double] = [1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585,
                                      1.0, -2.0, 1.0, -1.99004745483398, 0.99007225036621]
        filters = (0..<max(1, channels)).map { _ in (vDSP_biquad_CreateSetup(coefficients, 2)!, [Float](repeating: 0, count: 2 * 2 + 2)) }
    }

    deinit { filters.forEach { vDSP_biquad_DestroySetup($0.setup) } }

    func add(_ samples: UnsafeBufferPointer<Float>) {
        guard let base = samples.baseAddress else { return }
        let frames = samples.count / channels
        guard frames > 0 else { return }
        var loudest: Float = 0
        vDSP_maxmgv(base, 1, &loudest, vDSP_Length(frames * channels))
        peak = max(peak, loudest)
        if filtered.count < frames * channels { filtered = [Float](repeating: 0, count: frames * channels) }
        filtered.withUnsafeMutableBufferPointer { out in
            for channel in 0..<channels {
                vDSP_biquad(filters[channel].setup, &filters[channel].delay, base + channel, vDSP_Stride(channels),
                            out.baseAddress! + channel * frames, 1, vDSP_Length(frames))
            }
            var offset = 0
            while offset < frames {
                let take = min(Self.segmentLength - filled, frames - offset)
                for channel in 0..<channels {
                    var sum: Float = 0
                    vDSP_svesq(out.baseAddress! + channel * frames + offset, 1, &sum, vDSP_Length(take))
                    partial += Double(sum)
                }
                filled += take
                offset += take
                if filled == Self.segmentLength {
                    segments.append(partial / Double(Self.segmentLength))
                    partial = 0
                    filled = 0
                }
            }
        }
    }

    /// The loudness of what was added; a mono track as it plays in both channels of a stereo export.
    var loudness: VideoLoudness {
        let peakLevel = peak > 0 ? 20 * log10(Double(peak)) : -.infinity
        guard segments.count >= 4 else { return VideoLoudness(integrated: nil, peak: peakLevel) }
        let blocks = (0...(segments.count - 4)).map { index in segments[index..<index + 4].reduce(0, +) / 4 }
        func level(_ power: Double) -> Double { -0.691 + 10 * log10(power) }
        let audible = blocks.filter { $0 > 0 && level($0) > -70 }
        guard !audible.isEmpty else { return VideoLoudness(integrated: nil, peak: peakLevel) }
        let relative = level(audible.reduce(0, +) / Double(audible.count)) - 10
        let gated = audible.filter { level($0) > relative }
        guard !gated.isEmpty else { return VideoLoudness(integrated: nil, peak: peakLevel) }
        // A mono track sounds in both channels.
        let spread = channels == 1 ? 10 * log10(2.0) : 0
        return VideoLoudness(integrated: level(gated.reduce(0, +) / Double(gated.count)) + spread, peak: peakLevel)
    }
}

/// Raises or lowers a sound track as it plays or is exported, in an audio mix; its loudest samples are softly limited,
/// so a raised track never clips, even once encoded.
enum VideoAudioGain {
    /// Where limiting starts, −3 dBFS.
    static let knee: Float = 0.708
    /// The loudest a limited sample gets, −1 dBFS: AAC encoding overshoots a limited wave by about half a dB.
    static let ceiling: Float = 0.891

    private final class Context {
        let gain: Float
        var format: Format = .other
        enum Format { case float, int16, other }
        init(gain: Float) { self.gain = gain }
    }

    /// A tap multiplying by `gain`; nil if the system can't make one.
    static func tap(gain: Double) -> MTAudioProcessingTap? {
        let context = Unmanaged.passRetained(Context(gain: Float(gain))).toOpaque()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: context,
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: { tap in Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in
                let context = Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let description = format.pointee
                let isFloat = description.mFormatFlags & kAudioFormatFlagIsFloat != 0
                context.format = description.mFormatID != kAudioFormatLinearPCM ? .other
                    : isFloat && description.mBitsPerChannel == 32 ? .float
                    : !isFloat && description.mBitsPerChannel == 16 ? .int16 : .other
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
                let context = Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
                    guard let data = buffer.mData else { continue }
                    switch context.format {
                    case .float: VideoAudioGain.apply(context.gain, to: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4)
                    case .int16: VideoAudioGain.apply(context.gain, to: data.assumingMemoryBound(to: Int16.self), count: Int(buffer.mDataByteSize) / 2)
                    case .other: break
                    }
                }
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr, let tap else {
            Unmanaged<Context>.fromOpaque(context).release()
            return nil
        }
        return tap
    }

    static func apply(_ gain: Float, to samples: UnsafeMutablePointer<Float>, count: Int) {
        guard count > 0 else { return }
        var gain = gain
        vDSP_vsmul(samples, 1, &gain, samples, 1, vDSP_Length(count))
        var loudest: Float = 0
        vDSP_maxmgv(samples, 1, &loudest, vDSP_Length(count))
        guard loudest > knee else { return }
        for index in 0..<count { samples[index] = limited(samples[index]) }
    }

    static func apply(_ gain: Float, to samples: UnsafeMutablePointer<Int16>, count: Int) {
        for index in 0..<count { samples[index] = Int16((limited(Float(samples[index]) / 32_768 * gain) * 32_767).rounded()) }
    }

    /// `sample` as it is up to `knee`, then bent ever closer to `ceiling` without passing it.
    static func limited(_ sample: Float) -> Float {
        let magnitude = abs(sample)
        guard magnitude > knee else { return sample }
        let room = ceiling - knee
        return copysign(knee + room * tanh((magnitude - knee) / room), sample)
    }
}
