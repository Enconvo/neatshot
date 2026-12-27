import AVFoundation
import Cocoa

/// Checks for the recording's sound: loudness measured as BS.1770 does, each track's volume, Even Out Voice and
/// Reduce Noise, in exports and in the editor's Sound tab.
func videoAudioChecks() throws {
    try videoLoudnessChecks()
    try videoVolumeChecks()
    try videoVoiceExportChecks()
    try videoNoiseChecks()
    try videoSoundTabChecks()
}

// MARK: - Fixtures

/// Writes a small MP4 whose only sound is a microphone track playing `sample` (of each 48 kHz sample's index).
private func makeVoiceVideo(name: String, seconds: Double = 3, _ sample: (Int) -> Float) throws -> URL {
    let folder = TestEnv.temporary.appendingPathComponent("voices", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent(name + ".mp4")
    for old in [url, VideoVoice.denoisedURL(source: url), folder.appendingPathComponent(name + ".voice.json")] { try? FileManager.default.removeItem(at: old) }
    let size = CGSize(width: 160, height: 90), fps = 10
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)
    ])
    video.expectsMediaDataInRealTime = true
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)
    ])
    writer.add(video)
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000
    ])
    audio.expectsMediaDataInRealTime = true
    audio.metadata = RecordingAudioRole.microphone.trackMetadata
    writer.add(audio)
    check(writer.startWriting(), "the voice video writer starts")
    writer.startSession(atSourceTime: .zero)
    func waitUntilReady(_ input: AVAssetWriterInput) {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !input.isReadyForMoreMediaData && Date() < deadline { usleep(1000) }
    }
    let perFrame = 48_000 / fps
    for frame in 0..<Int(seconds * Double(fps)) {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), Int32(frame * 8 % 256), CVPixelBufferGetDataSize(pixels))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        waitUntilReady(video)
        adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
        waitUntilReady(audio)
        audio.append(voiceSample(start: frame * perFrame, count: perFrame, sample))
    }
    video.markAsFinished()
    audio.markAsFinished()
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    finished.wait()
    check(writer.status == .completed, "the voice video \(name) is written")
    return url
}

private func voiceSample(start: Int, count: Int, _ sample: (Int) -> Float) -> CMSampleBuffer {
    var description = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                                  mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                                  mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                   extensions: nil, formatDescriptionOut: &format)
    let values = (0..<count).map { Int16((min(max(sample(start + $0), -1), 1) * 32_767).rounded()) }
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil, customBlockSource: nil,
                                       offsetToData: 0, dataLength: count * 2, flags: 0, blockBufferOut: &block)
    values.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: count * 2) }
    var buffer: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: count,
                                                         presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: 48_000),
                                                         packetDescriptions: nil, sampleBufferOut: &buffer)
    return buffer!
}

/// A 997 Hz sine, the tone BS.1770 is calibrated with.
private func tone(_ amplitude: Float, _ index: Int) -> Float { amplitude * Float(sin(2 * Double.pi * 997 * Double(index) / 48_000)) }

/// White noise, the same every run.
private final class Noise {
    private var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    func next() -> Float {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(state >> 40) / Float(1 << 24) * 2 - 1
    }
}

/// Recordings in memory, for editors opened here.
private final class VoiceLibrary: RecordingLibrary {
    var urls: [UUID: URL] = [:]
    var edits: [UUID: VideoEdit] = [:]

    func addRecording(_ result: RecordingResult, title: String, sourceApp: String?) throws -> CaptureEntry {
        let json = #"{"id":"\#(UUID().uuidString)","title":"t","createdAt":0,"updatedAt":0,"pixelWidth":1,"pixelHeight":1,"recognizedText":""}"#
        return try JSONDecoder().decode(CaptureEntry.self, from: Data(json.utf8))
    }
    func videoURL(for id: UUID) -> URL? { urls[id] }
    func videoEdit(for id: UUID) -> VideoEdit { edits[id] ?? VideoEdit() }
    func setVideoEdit(_ edit: VideoEdit, for id: UUID) throws { edits[id] = edit }
}

private struct VoiceTimeout: Error {}

/// Turns the main run loop until `done` or the timeout.
private func spin(_ timeout: TimeInterval = 60, _ done: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !done() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
}

/// Runs `work`, turning the main run loop until it's done.
private func awaiting<T>(_ timeout: TimeInterval = 60, _ work: @escaping () async throws -> T) throws -> T {
    var result: Result<T, Error>?
    Task { @MainActor in
        do { result = .success(try await work()) } catch { result = .failure(error) }
    }
    spin(timeout) { result != nil }
    guard let result else { throw VoiceTimeout() }
    return try result.get()
}

/// The loudness of the first sound track of `url`; nil when it has none.
private func measured(_ url: URL) throws -> VideoLoudness? {
    try awaiting {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        return try await VideoVoice.measure(track, in: asset)
    }
}

private func audioTrackCount(_ url: URL) throws -> Int {
    try awaiting { try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).count }
}

private func duration(_ url: URL) throws -> Double {
    try awaiting { try await AVURLAsset(url: url).load(.duration).seconds }
}

/// Exports `source` as `edit` makes it into the voice exports folder.
private func exportVoice(_ source: URL, _ edit: VideoEdit, name: String) throws -> URL {
    let url = TestEnv.temporary.appendingPathComponent("voice-exports", isDirectory: true).appendingPathComponent(name + ".mp4")
    var result: Result<URL, Error>?
    VideoExport.mp4(from: source, edit: edit, to: url) { result = $0 }
    spin { result != nil }
    if case .failure(let error)? = result { print("NOTE: the \(name) export failed: \(error)") }
    check((try? result?.get()) == url, "the \(name) export succeeds")
    return url
}

private func near(_ value: Double?, _ expected: Double, _ tolerance: Double) -> Bool { value.map { abs($0 - expected) <= tolerance } ?? false }

private func describe(_ loudness: VideoLoudness?) -> String {
    guard let loudness else { return "no sound" }
    return "\(loudness.integrated.map { String(format: "%.2f LUFS", $0) } ?? "silent"), peak \(String(format: "%.2f", loudness.peak)) dBFS"
}

// MARK: - Loudness

private func videoLoudnessChecks() throws {
    func meter(_ samples: [Float], channels: Int = 1, chunk: Int? = nil) -> VideoLoudness {
        let meter = VideoLoudnessMeter(channels: channels)
        samples.withUnsafeBufferPointer { all in
            let step = (chunk ?? all.count / channels) * channels
            var offset = 0
            while offset < all.count {
                let count = min(step, all.count - offset)
                meter.add(UnsafeBufferPointer(rebasing: all[offset..<offset + count]))
                offset += count
            }
        }
        return meter.loudness
    }
    let frames = 48_000 * 5
    let mono = (0..<frames).map { tone(0.1, $0) }
    let plain = meter(mono)
    check(near(plain.integrated, -20, 0.2), "a −20 dBFS 997 Hz tone on the microphone measures −20 LUFS, as it plays in both channels (\(describe(plain)))")
    check(abs(plain.peak - -20) < 0.01, "the peak is the loudest sample (\(plain.peak) dBFS)")
    let both = meter(mono.flatMap { [$0, $0] }, channels: 2)
    check(near(both.integrated, -20, 0.2), "the tone in both channels of a stereo track measures the same (\(describe(both)))")
    let left = meter(mono.flatMap { [$0, 0] }, channels: 2)
    check(near(left.integrated, -23.01, 0.2), "the tone in one channel measures 3 dB less, as BS.1770 calibrates (\(describe(left)))")
    let chunked = meter(mono, chunk: 1_234)
    check(near(chunked.integrated, plain.integrated ?? 0, 0.01), "measuring in uneven pieces gives the same loudness (\(describe(chunked)))")

    let paused = meter(mono + [Float](repeating: 0, count: frames))
    check(near(paused.integrated, plain.integrated ?? 0, 0.3), "silence between words doesn't lower the loudness (\(describe(paused)))")
    let murmur = meter(mono + (0..<frames).map { tone(0.001, $0) })
    check(near(murmur.integrated, plain.integrated ?? 0, 0.3), "sound far under the voice is gated out (\(describe(murmur)))")
    check(meter([Float](repeating: 0, count: frames)).integrated == nil && meter([Float](repeating: 0, count: frames)).peak == -.infinity,
          "silence has no loudness")
    check(meter(Array(mono.prefix(9_600))).integrated == nil, "less than one 400 ms block has no loudness")
}

// MARK: - Volume

private func videoVolumeChecks() throws {
    func gain(_ integrated: Double?, _ peak: Double) -> Double { VideoVoice.gain(for: VideoLoudness(integrated: integrated, peak: peak)) }
    check(abs(gain(-24, -20) - 8) < 1e-9, "a voice at −24 LUFS is raised 8 dB to −16")
    check(abs(gain(-10, -1) - -6) < 1e-9, "a loud voice is lowered")
    check(abs(gain(-40, -30) - 12) < 1e-9 && abs(gain(-2, -0.1) - -12) < 1e-9, "Even Out Voice changes a voice by at most 12 dB")
    check(abs(gain(-30, -3) - 2) < 1e-9, "a voice is raised only as far as its loudest sample stays under −1 dBFS")
    check(gain(-30, 0) == 0 && gain(nil, -20) == 0, "a voice already at full scale, or silence, is left as it is")

    check(VideoAudioGain.limited(0.5) == 0.5 && VideoAudioGain.limited(-0.7) == -0.7, "the limiter leaves samples under −3 dBFS alone")
    let bent = [0.8, 0.95, 1.2, 1.6, 4, 100].map { VideoAudioGain.limited(Float($0)) }
    check(bent.allSatisfy { $0 > VideoAudioGain.knee && $0 <= VideoAudioGain.ceiling } && bent == bent.sorted() && VideoAudioGain.limited(-4) == -bent[4],
          "the limiter bends louder samples toward −1 dBFS, in order, without passing it (\(bent))")
    var floats: [Float] = [0.3, 0.8, -0.8]
    VideoAudioGain.apply(2, to: &floats, count: floats.count)
    check(abs(floats[0] - 0.6) < 1e-6 && floats[1] <= VideoAudioGain.ceiling && floats[1] > 0.88 && floats[2] == -floats[1],
          "raising a track doubles it and limits what would clip (\(floats))")
    var shorts: [Int16] = [8_000, 30_000, -30_000]
    VideoAudioGain.apply(2, to: &shorts, count: shorts.count)
    check(abs(Int(shorts[0]) - 16_000) <= 2 && shorts[1] > 28_800 && shorts[1] <= 29_200 && shorts[2] == -shorts[1],
          "16-bit samples are raised and limited the same way (\(shorts))")

    var edit = VideoEdit()
    check(edit.isIdentity && !edit.changesSound && edit.volume(of: .microphone) == 1 && edit.volume(of: .systemAudio) == 1,
          "a recording plays as recorded until its sound is changed")
    edit.microphoneVolume = 1.5
    edit.systemVolume = 0.5
    check(!edit.isIdentity && edit.volume(of: .microphone) == 1.5 && edit.volume(of: .systemAudio) == 0.5, "each track plays at its own volume")
    edit.mutesSystemAudio = true
    check(edit.volume(of: .systemAudio) == 0, "a muted track plays at no volume")
    edit.evensOutVoice = true
    let voice = VideoLoudness(integrated: -24, peak: -20)
    check(abs(edit.volume(of: .microphone, voice: voice) - 1.5 * pow(10, 8.0 / 20)) < 1e-9 && edit.volume(of: .microphone) == 1.5
          && edit.volume(of: .systemAudio, voice: voice) == 0, "Even Out Voice adds its change to the microphone's volume once the voice is measured")
    check(!VideoEdit(evensOutVoice: true).isIdentity && !VideoEdit(reducesNoise: true).isIdentity, "evening out or quieting the voice is an edit")

    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(VideoEdit())) as! [String: Any]
    var loud = encoded
    loud["microphoneVolume"] = 5
    loud["systemVolume"] = -1
    let clamped = try JSONDecoder().decode(VideoEdit.self, from: JSONSerialization.data(withJSONObject: loud))
    check(clamped.microphoneVolume == 2 && clamped.systemVolume == 0, "saved volumes are kept between 0 and 200%")
    var older = encoded
    for key in ["microphoneVolume", "systemVolume", "evensOutVoice", "reducesNoise"] { older.removeValue(forKey: key) }
    let earlier = try JSONDecoder().decode(VideoEdit.self, from: JSONSerialization.data(withJSONObject: older))
    check(earlier == VideoEdit() && !earlier.changesSound, "an edit saved before the Sound tab plays as recorded")
}

// MARK: - Exports

private func videoVoiceExportChecks() throws {
    let source = try makeVoiceVideo(name: "voice-quiet") { tone(0.063, $0) }
    let recorded = try awaiting { try await VideoVoice.loudness(source: source, denoised: false) }
    check(near(recorded?.integrated, -24, 0.3), "the quiet voice measures about −24 LUFS (\(describe(recorded)))")
    let kept = source.deletingLastPathComponent().appendingPathComponent("voice-quiet.voice.json")
    check(FileManager.default.fileExists(atPath: kept.path), "the voice's loudness is kept beside the recording")
    let again = try awaiting { try await VideoVoice.loudness(source: source, denoised: false) }
    check(again == recorded, "measuring again reads what was kept")
    check(try awaiting { try await VideoVoice.loudness(source: source, denoised: true) } == nil, "there is no voice without noise until one is made")

    let evened = try measured(exportVoice(source, VideoEdit(evensOutVoice: true), name: "evened"))
    check(near(evened?.integrated, VideoVoice.target, 1), "Even Out Voice exports the voice at −16 LUFS (\(describe(evened)))")
    let doubled = try measured(exportVoice(source, VideoEdit(microphoneVolume: 2), name: "doubled"))
    check(near(doubled?.integrated, (recorded?.integrated ?? 0) + 6.02, 0.5), "a microphone at 200% exports 6 dB louder (\(describe(doubled)))")
    let halved = try measured(exportVoice(source, VideoEdit(microphoneVolume: 0.5), name: "halved"))
    check(near(halved?.integrated, (recorded?.integrated ?? 0) - 6.02, 0.5), "a microphone at 50% exports 6 dB quieter (\(describe(halved)))")
    let silenced = try exportVoice(source, VideoEdit(microphoneVolume: 0), name: "silenced")
    let silencedTracks = try audioTrackCount(silenced), silencedLoudness = try measured(silenced)
    check(silencedTracks == 1 && silencedLoudness?.integrated == nil, "a microphone at 0% exports as silence (\(describe(silencedLoudness)))")
    let muted = try exportVoice(source, VideoEdit(mutesMicrophone: true), name: "muted")
    check(try audioTrackCount(muted) == 0, "a muted microphone is left out of the export")

    // A loud voice raised is limited, not clipped, even once encoded.
    let loud = try makeVoiceVideo(name: "voice-loud", seconds: 2) { tone(0.7, $0) }
    let raised = try measured(exportVoice(loud, VideoEdit(microphoneVolume: 2), name: "raised"))
    check((raised?.peak ?? 1) < -0.1 && (raised?.integrated ?? -99) > -4, "a loud voice raised is limited under full scale (\(describe(raised)))")
}

// MARK: - Noise

/// The progress the copy without noise reports, on the main actor.
private final class Heard: @unchecked Sendable { var values: [Double] = [] }

private func videoNoiseChecks() throws {
    // A fan's hum: noise with its highs taken out (two low-passes, about 300 Hz). The high-quality voice model keeps
    // broadband hiss, which white noise is, much as it keeps a voice's s and f.
    let noise = Noise()
    var low: (Float, Float) = (0, 0)
    let source = try makeVoiceVideo(name: "voice-noise") { _ in
        low.0 += 0.04 * (noise.next() - low.0)
        low.1 += 0.04 * (low.0 - low.1)
        return 1.6 * low.1
    }
    let recorded = try awaiting { try await VideoVoice.loudness(source: source, denoised: false) }
    check(recorded?.integrated != nil, "the fan noise is heard (\(describe(recorded)))")

    // Whichever of the two starts the work, both hear how far it got.
    let heard = Heard(), joined = Heard()
    let started = Date()
    let copies = try awaiting {
        async let first = VideoVoice.denoisedCopy(source: source) { heard.values.append($0) }
        async let second = VideoVoice.denoisedCopy(source: source) { joined.values.append($0) }
        async let third = VideoVoice.denoisedCopy(source: source)
        return try await [first, second, third]
    }
    print("TIMING: noise taken out of 3 s in \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
    let copy = VideoVoice.denoisedURL(source: source)
    check(copies == [copy, copy, copy] && FileManager.default.fileExists(atPath: copy.path), "the voice without noise is made once, beside the recording")
    for (who, values) in [("one asking", heard.values), ("another asking meanwhile", joined.values)] {
        check(!values.isEmpty && values.last == 1 && values == values.sorted(), "making it tells \(who) its progress up to 1 (\(values.count) steps)")
    }
    let lengths = (try duration(source), try duration(copy))
    check(abs(lengths.0 - lengths.1) < 0.05, "the voice without noise is as long as the recording (\(lengths))")
    check(VideoVoice.isCurrent(copy, of: source), "the copy is current for its recording")
    let quieted = try awaiting { try await VideoVoice.loudness(source: source, denoised: true) }
    check(quieted.map { $0.integrated.map { $0 < (recorded?.integrated ?? 0) - 20 } ?? true } == true,
          "Reduce Noise takes out the noise (\(describe(recorded)) → \(describe(quieted)))")

    let plain = try measured(exportVoice(source, VideoEdit(), name: "noisy"))
    let quiet = try measured(exportVoice(source, VideoEdit(reducesNoise: true), name: "quieted"))
    check(plain?.integrated != nil && (quiet?.integrated.map { $0 < (plain?.integrated ?? 0) - 20 } ?? true),
          "the export plays the voice without noise (\(describe(plain)) → \(describe(quiet)))")

    let later = Date(timeIntervalSinceNow: 60)
    try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: source.path)
    check(!VideoVoice.isCurrent(copy, of: source), "a recording changed since is made again")

    let system = try makeTestVideo(name: "voice-system", seconds: 1, size: CGSize(width: 160, height: 90), audio: [.systemAudio])
    do {
        _ = try awaiting { try await VideoVoice.denoisedCopy(source: system) }
        check(false, "a recording without a microphone has no noise to take out")
    } catch {
        check(error.localizedDescription == L("This recording has no microphone."), "a recording without a microphone has no noise to take out (\(error))")
    }
}

// MARK: - Sound tab

private func videoSoundTabChecks() throws {
    let previous = RecordingServices.library
    let library = VoiceLibrary()
    RecordingServices.library = library
    defer { RecordingServices.library = previous }

    func open(_ source: URL) -> (VideoEditorWindowController, UUID) {
        let id = UUID()
        library.urls[id] = source
        let editor = VideoEditorWindowController(entryID: id, videoURL: source, edit: library.videoEdit(for: id), settings: TestEnv.settings)
        editor.window!.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        editor.window!.orderFront(nil)
        spin(20) { editor.info != nil }
        return (editor, id)
    }
    func settled(_ editor: VideoEditorWindowController) -> Bool {
        switch editor.voiceStateForTesting {
        case .evened, .silent, .failed: true
        case .idle, .measuring, .reducing: false
        }
    }
    let about = L("Brings your voice to the loudness most videos and podcasts use.")

    let source = try makeVoiceVideo(name: "voice-editor") { tone(0.063, $0) }
    let (editor, id) = open(source)
    defer { editor.close() }
    let window = editor.window!
    let content = window.contentView!
    check(editor.edit.evensOutVoice && library.edits[id]?.evensOutVoice == true, "a recording with a microphone first opens with Even Out Voice on")
    spin(20) { settled(editor) }
    guard case .evened(let change) = editor.voiceStateForTesting else {
        check(false, "the editor measures the voice (\(editor.voiceStateForTesting))")
        return
    }
    check(near(change, 8, 0.3), "the quiet voice is raised about 8 dB (\(change))")
    editor.show(.sound)
    window.contentView?.layoutSubtreeIfNeeded()
    let note = content.descendant("video.sound.evenOutNote", as: NSTextField.self)
    check(note?.stringValue == about + " " + L("Raised by %@ dB.", String(format: "%.1f", change)), "the Sound tab says how much the voice is raised (\(note?.stringValue ?? "none"))")
    check(content.descendant("video.sound.systemVolume", as: NSSlider.self)?.isHiddenOrHasHiddenAncestor == true
          && content.descendant("video.sound.empty", as: NSTextField.self)?.isHidden == true
          && content.descendant("video.sound.microphoneVolume", as: NSSlider.self)?.isHiddenOrHasHiddenAncestor == false,
          "a recording with only a microphone shows only the microphone")
    func microphoneMix() -> (volume: Float, raised: Bool)? {
        guard let parameters = editor.playerItemForTesting?.audioMix?.inputParameters.first else { return nil }
        var volume: Float = 0, end: Float = 0, range = CMTimeRange.zero
        _ = parameters.getVolumeRamp(for: .zero, startVolume: &volume, endVolume: &end, timeRange: &range)
        return (volume, parameters.audioTapProcessor != nil)
    }
    check(microphoneMix().map { $0.volume == 1 && $0.raised } == true, "the preview plays the voice raised")
    try snapshot(editor, name: "video-editor-sound")

    let slider = content.descendant("video.sound.microphoneVolume", as: NSSlider.self)!
    slider.doubleValue = 0.5
    _ = slider.sendAction(slider.action, to: slider.target)
    check(editor.edit.microphoneVolume == 0.5 && library.edits[id]?.microphoneVolume == 0.5, "the microphone volume is set and saved")
    // Undo groups what one turn of the run loop does: the next change is a step of its own, as a person's would be.
    spin(0.1) { false }
    slider.doubleValue = 0.25
    _ = slider.sendAction(slider.action, to: slider.target)
    let expected = 0.25 * pow(10, change / 20)
    check(microphoneMix().map { abs(Double($0.volume) - expected) < 0.01 && !$0.raised } == true,
          "a lowered microphone plays at its volume with the voice's change (\(String(describing: microphoneMix())))")
    window.undoManager?.undo()
    check(editor.edit.microphoneVolume == 0.5 && library.edits[id]?.microphoneVolume == 0.5 && slider.doubleValue == 0.5, "Undo puts the volume back")

    let evenOut = content.descendant("video.sound.evenOut", as: NSSwitch.self)!
    evenOut.performClick(nil)
    check(!editor.edit.evensOutVoice && library.edits[id]?.evensOutVoice == false && note?.stringValue == about, "Even Out Voice turns off and is saved")
    check(microphoneMix().map { $0.volume == 0.5 && !$0.raised } == true, "the voice then plays at its own volume")
    window.undoManager?.undo()
    spin(10) { settled(editor) }
    check(editor.edit.evensOutVoice && editor.voiceStateForTesting == .evened(change) && evenOut.state == .on, "Undo turns Even Out Voice back on")

    let reduce = content.descendant("video.sound.reduceNoise", as: NSSwitch.self)!
    reduce.performClick(nil)
    check(editor.edit.reducesNoise && library.edits[id]?.reducesNoise == true, "Reduce Noise turns on and is saved")
    spin(30) { editor.playsDenoisedVoiceForTesting && settled(editor) }
    check(editor.playsDenoisedVoiceForTesting && editor.noiseStateForTesting == .idle, "the preview plays the voice without noise once it is made")
    check(settled(editor), "the voice without noise is measured again (\(editor.voiceStateForTesting))")
    check(content.descendant("video.sound.noiseNote", as: NSTextField.self)?.stringValue
          == L("Takes out fans, hum and other noise around your voice. It's done once, on this Mac."), "the noise note reads as before once it's done")
    window.undoManager?.undo()
    check(!editor.edit.reducesNoise && !editor.playsDenoisedVoiceForTesting, "Undo plays the voice as recorded")
    spin(10) { settled(editor) }
    check(editor.voiceStateForTesting == .evened(change), "and evens it out as before")

    // A silent microphone, and a recording without sound.
    let silent = try makeVoiceVideo(name: "voice-silent", seconds: 2) { _ in 0 }
    let (hushed, _) = open(silent)
    defer { hushed.close() }
    spin(20) { settled(hushed) }
    hushed.show(.sound)
    check(hushed.voiceStateForTesting == .silent
          && hushed.window?.contentView?.descendant("video.sound.evenOutNote", as: NSTextField.self)?.stringValue
          == about + " " + L("No voice was heard in this recording."), "a silent microphone has nothing to even out")
    let mute = try makeTestVideo(name: "voice-none", seconds: 1, size: CGSize(width: 160, height: 90), audio: [])
    let (quiet, quietID) = open(mute)
    defer { quiet.close() }
    quiet.show(.sound)
    let quietContent = quiet.window!.contentView!
    check(quietContent.descendant("video.sound.empty", as: NSTextField.self)?.isHiddenOrHasHiddenAncestor == false
          && quietContent.descendant("video.sound.microphoneVolume", as: NSSlider.self)?.isHiddenOrHasHiddenAncestor == true
          && library.edits[quietID]?.evensOutVoice != true, "a recording without sound says so in the Sound tab")
}
