import AVFoundation
import Cocoa
import ImageIO

/// Checks for the video editor and MP4/GIF export.
func runVideoEditorChecks() throws {
    try videoEditChecks()
    try videoExportChecks()
    try videoSceneChecks()
    try videoEditorWindowChecks()
    try videoAudioChecks()
    try videoBubbleChecks()
    try videoMaskChecks()
    try videoMarkerChecks()
    try videoDeviceChecks()
    try videoCaptionEditorChecks()
    try videoHDRChecks()
}

// MARK: - Fixtures

/// Writes a short MP4: frames whose red channel ramps with time, plus one sine-tone audio track per role.
func makeTestVideo(name: String, seconds: Double = 4, fps: Int = 30, size: CGSize = CGSize(width: 960, height: 540),
                           audio: [RecordingAudioRole] = [.microphone, .systemAudio], tagged: Bool = true) throws -> URL {
    let folder = TestEnv.temporary.appendingPathComponent("videos", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent(name + ".mp4")
    try? FileManager.default.removeItem(at: url)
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
    var audioInputs: [(AVAssetWriterInput, Double)] = []
    for (index, role) in audio.enumerated() {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
        ])
        input.expectsMediaDataInRealTime = true
        if tagged { input.metadata = role.trackMetadata }
        writer.add(input)
        audioInputs.append((input, 440 * Double(index + 1)))
    }
    check(writer.startWriting(), "the test video writer starts")
    writer.startSession(atSourceTime: .zero)

    let frames = Int(seconds * Double(fps))
    let samplesPerFrame = 48_000 / fps
    func waitUntilReady(_ input: AVAssetWriterInput) {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !input.isReadyForMoreMediaData && Date() < deadline { usleep(1000) }
    }
    for frame in 0..<frames {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.setFillColor(CGColor(srgbRed: CGFloat(frame) / CGFloat(max(1, frames - 1)), green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: CGFloat(frame % 60) / 60 * size.width, y: size.height / 3, width: size.width / 8, height: size.height / 3))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        waitUntilReady(video)
        adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
        for (input, frequency) in audioInputs {
            waitUntilReady(input)
            input.append(toneSample(frequency: frequency, start: frame * samplesPerFrame, count: samplesPerFrame))
        }
    }
    video.markAsFinished()
    audioInputs.forEach { $0.0.markAsFinished() }
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    finished.wait()
    check(writer.status == .completed, "the test video \(name) is written")
    return url
}

private func toneSample(frequency: Double, start: Int, count: Int) -> CMSampleBuffer {
    var description = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                                  mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                                  mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                   extensions: nil, formatDescriptionOut: &format)
    var values = [Int16](repeating: 0, count: count)
    for i in 0..<count { values[i] = Int16(sin(2 * .pi * frequency * Double(start + i) / 48_000) * 12_000) }
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil, customBlockSource: nil,
                                       offsetToData: 0, dataLength: count * 2, flags: 0, blockBufferOut: &block)
    values.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: count * 2) }
    var sample: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: count,
                                                         presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: 48_000),
                                                         packetDescriptions: nil, sampleBufferOut: &sample)
    return sample!
}

/// Draws the timeline as it shows and tells whether its filmstrip filled all of the recording in view with tiles.
private func filmstripFilled(_ timeline: VideoTimelineView) -> Bool {
    timeline.window?.contentView?.layoutSubtreeIfNeeded()
    guard let bitmap = timeline.bitmapImageRepForCachingDisplay(in: timeline.bounds) else { return false }
    timeline.cacheDisplay(in: timeline.bounds, to: bitmap)
    let track = timeline.filmTrackForTesting, tiles = timeline.filmTilesForTesting
    return tiles.count > 0 && tiles.from <= track.minX + 1 && tiles.to >= min(track.maxX, timeline.x(for: timeline.duration)) - 1
}

/// Runs the main run loop until `done` or the timeout.
private func waitFor(_ timeout: TimeInterval = 60, _ done: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !done() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
}

private func exportAndWait(_ start: (@escaping (Result<URL, Error>) -> Void) -> Void) -> Result<URL, Error>? {
    var result: Result<URL, Error>?
    start { result = $0 }
    waitFor { result != nil }
    return result
}

private struct MovieFacts {
    var duration: Double
    var size: CGSize
    var videoFrames: Int
    var audioTracks: Int
}

private func movieFacts(_ url: URL) throws -> MovieFacts {
    var facts: MovieFacts?
    var failure: Error?
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration).seconds
            let video = try await asset.loadTracks(withMediaType: .video).first!
            let size = try await video.load(.naturalSize)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
            reader.add(output)
            reader.startReading()
            var frames = 0
            while let sample = output.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(sample) }
            facts = MovieFacts(duration: duration, size: size, videoFrames: frames, audioTracks: audio.count)
        } catch { failure = error }
        done.signal()
    }
    done.wait()
    if let failure { throw failure }
    return facts!
}

private func gifFacts(_ url: URL) -> (frames: Int, duration: Double, size: CGSize, loops: Bool)? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let count = CGImageSourceGetCount(source)
    var total = 0.0
    for index in 0..<count {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        total += (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0
    }
    let first = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let width = first?[kCGImagePropertyPixelWidth] as? Int ?? 0, height = first?[kCGImagePropertyPixelHeight] as? Int ?? 0
    let fileGIF = (CGImageSourceCopyProperties(source, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
    return (count, total, CGSize(width: width, height: height), (fileGIF?[kCGImagePropertyGIFLoopCount] as? Int) == 0)
}

/// The types of the boxes at the top of an MP4 file, in order ("ftyp", "moov", "mdat"…), read from their headers.
private func topLevelBoxes(_ url: URL) -> [String] {
    guard let file = try? FileHandle(forReadingFrom: url) else { return [] }
    defer { try? file.close() }
    let end = (try? file.seekToEnd()) ?? 0
    var offset: UInt64 = 0, types: [String] = []
    while offset + 8 <= end, types.count < 64 {
        try? file.seek(toOffset: offset)
        guard let header = try? file.read(upToCount: 16), header.count >= 8 else { break }
        let bytes = [UInt8](header)
        func number(_ range: Range<Int>) -> UInt64 { bytes[range].reduce(0) { $0 << 8 | UInt64($1) } }
        types.append(String(decoding: bytes[4..<8], as: UTF8.self))
        var size = number(0..<4)
        // 1: a 64-bit size follows the type; 0: the box runs to the end of the file.
        if size == 1, bytes.count >= 16 { size = number(8..<16) } else if size == 0 { size = end - offset }
        guard size >= 8 else { break }
        offset += size
    }
    return types
}

private func indexComesFirst(_ url: URL) -> Bool {
    let boxes = topLevelBoxes(url)
    guard let index = boxes.firstIndex(of: "moov"), let media = boxes.firstIndex(of: "mdat") else { return false }
    return index < media
}

// MARK: - VideoEdit

private func videoEditChecks() throws {
    var edit = VideoEdit()
    check(edit.isIdentity && edit.keptRange(duration: 10) == 0...10, "an empty edit keeps the whole recording")
    edit.start = 12; edit.end = 3
    let range = edit.keptRange(duration: 10)
    check(range.lowerBound < 10 && range.upperBound <= 10.01 && range.upperBound > range.lowerBound, "a trim past the end or reversed stays inside the recording")
    edit.start = .nan; edit.end = .infinity
    check(edit.keptRange(duration: 10) == 0...10, "non-finite trim values read as the whole recording")
    edit = VideoEdit(start: 2, end: 9.9999, mutesMicrophone: true, mutesSystemAudio: false)
    check(edit.clamped(duration: 10).end == nil && edit.clamped(duration: 10).start == 2, "an end at the very end is stored as nil")
    check(abs(VideoEdit(start: 1.5, end: 4).keptDuration(of: 10) - 2.5) < 0.0001, "kept duration is end minus start")
    check(edit.mutes(.microphone) && !edit.mutes(.systemAudio), "mutes(_:) maps roles to the edit's switches")

    let source = CGSize(width: 1792, height: 1008)
    check(VideoExport.outputSize(source: source, resolution: .original) == source, "original resolution keeps the size")
    check(VideoExport.outputSize(source: source, resolution: .hd720) == CGSize(width: 1280, height: 720), "720p scales the short side to 720")
    check(VideoExport.outputSize(source: CGSize(width: 801, height: 451), resolution: .original) == CGSize(width: 800, height: 450), "sizes are even for the encoder")
    check(VideoExport.outputSize(source: CGSize(width: 640, height: 360), resolution: .hd1080) == CGSize(width: 640, height: 360), "exports are never scaled up")
    check(VideoExport.outputSize(source: CGSize(width: 3024, height: 1964), resolution: .original, format: .gif).width <= CGFloat(RecordingOptions.gifMaxPixelWidth),
          "GIFs are at most 1280 px wide")
    check(VideoExport.resolutions(for: source) == [.original, .hd720, .sd480], "only smaller resolutions are offered")
    check(VideoExport.outputSize(source: CGSize(width: 0, height: CGFloat.nan), resolution: .original).width >= 2, "a broken size doesn't produce an empty video")
    let fiveK = VideoExport.outputSize(source: CGSize(width: 5120, height: 2880), resolution: .original)
    check(fiveK.width <= 4096 && fiveK.width * fiveK.height <= 4096 * 2304 && abs(fiveK.width / fiveK.height - 16.0 / 9) < 0.01
          && VideoExport.outputSize(source: CGSize(width: 5120, height: 2880), resolution: .original, codec: .hevc) == CGSize(width: 5120, height: 2880),
          "H.264 exports fit its limits, HEVC keeps a 5K recording's size (\(fiveK))")

    let info = VideoFileInfo(duration: 60, pixelSize: source, framesPerSecond: 30, byteCount: 0, audioRoles: [.microphone, .systemAudio])
    let full = VideoExport.estimatedByteCount(info: info, edit: VideoEdit(), settings: VideoExportSettings())
    let half = VideoExport.estimatedByteCount(info: info, edit: VideoEdit(start: 0, end: 30), settings: VideoExportSettings())
    var small = VideoExportSettings(); small.quality = .small; small.codec = .hevc
    check(full > half && half > 0 && abs(Double(full) / Double(half) - 2) < 0.01, "the size estimate follows the trimmed length")
    check(VideoExport.estimatedByteCount(info: info, edit: VideoEdit(), settings: small) < full / 2, "smaller quality and HEVC estimate a smaller file")
    var gif = VideoExportSettings(); gif.format = .gif
    check(VideoExport.estimatedByteCount(info: info, edit: VideoEdit(), settings: gif)
          == VideoExport.estimatedByteCount(info: info, edit: VideoEdit(start: 0, end: 30), settings: gif), "the GIF estimate stops at the 30 s limit")

    // High meets YouTube's recommended upload rates (support.google.com/youtube/answer/1722171), in H.264.
    let youTube: [(width: CGFloat, height: CGFloat, fps: Int, megabits: Double)] = [
        (1920, 1080, 30, 8), (1920, 1080, 60, 12), (2560, 1440, 30, 16), (2560, 1440, 60, 24), (3840, 2160, 30, 35), (3840, 2160, 60, 53)]
    let short = youTube.filter { Double(VideoExport.bitRate(width: $0.width, height: $0.height, framesPerSecond: $0.fps, quality: .high, codec: .h264)) < $0.megabits * 1_000_000 }
    check(short.isEmpty, "High meets YouTube's upload bit rates from 1080p to 4K at 30 and 60 fps (short: \(short))")
    check(VideoExportSettings.frameRate(recorded: 30, moves: true) == 60 && VideoExportSettings.frameRate(recorded: 30, moves: false) == 30
          && VideoExportSettings.frameRate(recorded: 60, moves: false) == 60, "exports start at 60 fps when the picture moves between frames, else at the recording's")
}

// MARK: - Export

private func videoExportChecks() throws {
    let source = try makeTestVideo(name: "source")
    let sourceData = try Data(contentsOf: source)
    var info: VideoFileInfo?
    VideoExport.info(of: source) { info = try? $0.get() }
    waitFor { info != nil }
    check(info.map { abs($0.duration - 4) < 0.1 && $0.pixelSize == CGSize(width: 960, height: 540) } == true, "info reads duration and size")
    check(info?.audioRoles == [.microphone, .systemAudio], "info finds the microphone and system sound tracks")
    check(abs((info?.framesPerSecond ?? 0) - 30) < 1, "info reads the frame rate")

    // Tags win over track order.
    let reversed = try makeTestVideo(name: "reversed", seconds: 1, size: CGSize(width: 160, height: 90), audio: [.systemAudio, .microphone])
    var reversedInfo: VideoFileInfo?
    VideoExport.info(of: reversed) { reversedInfo = try? $0.get() }
    waitFor { reversedInfo != nil }
    check(reversedInfo?.audioRoles == [.systemAudio, .microphone], "audio track names survive the MP4 and identify the tracks")
    let untagged = try makeTestVideo(name: "untagged", seconds: 1, size: CGSize(width: 160, height: 90), audio: [.systemAudio], tagged: false)
    var untaggedInfo: VideoFileInfo?
    VideoExport.info(of: untagged) { untaggedInfo = try? $0.get() }
    waitFor { untaggedInfo != nil }
    check(untaggedInfo?.audioRoles == [.microphone], "an untagged single track reads as the microphone")

    let output = TestEnv.temporary.appendingPathComponent("exports", isDirectory: true)
    // Trim, mute the system sound, 15 fps, 480p.
    var settings = VideoExportSettings()
    settings.framesPerSecond = 15; settings.resolution = .sd480; settings.codec = .hevc
    var progressValues: [Double] = []
    let trimmed = output.appendingPathComponent("trimmed.mp4")
    let edit = VideoEdit(start: 1, end: 3, mutesMicrophone: false, mutesSystemAudio: true)
    let result = exportAndWait { done in
        VideoExport.mp4(from: source, edit: edit, settings: settings, to: trimmed, progress: { progressValues.append($0) }, completion: done)
    }
    if case .failure(let error)? = result { print("NOTE: trimmed export failed: \(error)") }
    check((try? result?.get()) == trimmed, "the trimmed MP4 export succeeds")
    let facts = try movieFacts(trimmed)
    check(abs(facts.duration - 2) < 0.15, "the export is as long as the kept part (\(facts.duration))")
    check(facts.size == CGSize(width: 852, height: 480), "the export is scaled to 480p (\(facts.size))")
    check(abs(facts.videoFrames - 30) <= 2, "the export has 15 frames per second (\(facts.videoFrames) frames)")
    check(facts.audioTracks == 1, "the muted system sound is left out, the microphone kept")
    check(!progressValues.isEmpty && progressValues.last == 1 && progressValues == progressValues.sorted(), "progress rises to 1")
    // Once when every frame is written, while the file is finished (its index moved to the front), and again when done.
    check(progressValues.filter { $0 == 1 }.count == 2, "progress says when only finishing the file is left (\(progressValues.suffix(3)))")
    check(try Data(contentsOf: source) == sourceData, "exporting never changes the recording")
    // A browser opening a share link reads the index first, so it starts playing without fetching the end of the file.
    check(indexComesFirst(trimmed), "the export's index comes before its media (\(topLevelBoxes(trimmed)))")
    // The writer's scratch file from moving the index goes only with the writer, so this also finds a writer kept after the export.
    let hidden = ((try? FileManager.default.contentsOfDirectory(atPath: output.path)) ?? []).filter { $0.hasPrefix(".") }
    check(hidden.isEmpty, "the export leaves nothing else beside it (\(hidden))")

    let silent = output.appendingPathComponent("silent.mp4")
    let silentResult = exportAndWait { VideoExport.mp4(from: source, edit: VideoEdit(start: 0, end: nil, mutesMicrophone: true, mutesSystemAudio: true), to: silent, completion: $0) }
    check((try? silentResult?.get()) != nil, "an export without sound succeeds")
    let silentFacts = try movieFacts(silent)
    check(silentFacts.audioTracks == 0 && abs(silentFacts.duration - 4) < 0.15, "muting both tracks leaves no audio track")
    check(abs(silentFacts.videoFrames - 120) <= 2 && silentFacts.size == CGSize(width: 960, height: 540), "the default export keeps size and 30 fps")
    check(indexComesFirst(silent), "an export without sound has its index first too (\(topLevelBoxes(silent)))")

    // An existing file is replaced only once the export is done.
    let existing = output.appendingPathComponent("existing.mp4")
    try Data("old".utf8).write(to: existing)
    let replaced = exportAndWait { VideoExport.mp4(from: source, edit: VideoEdit(start: 3), to: existing, completion: $0) }
    let replacedFacts = try movieFacts(existing)
    check((try? replaced?.get()) != nil && replacedFacts.duration > 0.8, "exporting over an existing file replaces it")

    let overwrite = exportAndWait { VideoExport.mp4(from: source, to: source, completion: $0) }
    if case .failure(let error)? = overwrite { check(error as? VideoExportError == .wouldOverwriteSource, "exporting onto the recording itself is refused") }
    else { check(false, "exporting onto the recording itself is refused") }
    check(try Data(contentsOf: source) == sourceData, "the refused export left the recording alone")

    let cancelFolder = output.appendingPathComponent("cancel", isDirectory: true)
    let cancelled = cancelFolder.appendingPathComponent("cancelled.mp4")
    let cancelResult = exportAndWait { done in
        let task = VideoExport.mp4(from: source, to: cancelled, completion: done)
        task.cancel()
    }
    if case .failure(let error)? = cancelResult { check(error as? VideoExportError == .cancelled, "a cancelled export reports cancelled") }
    else { check(false, "a cancelled export reports cancelled") }
    let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: cancelFolder.path)) ?? []
    check(leftovers.isEmpty, "a cancelled export leaves no file behind (\(leftovers))")

    // GIF: 2 s at 10 fps.
    let gifURL = output.appendingPathComponent("clip.gif")
    var gifProgress: [Double] = []
    let gifResult = exportAndWait { done in
        VideoExport.gif(from: source, edit: VideoEdit(start: 0.5, end: 2.5), framesPerSecond: 10, to: gifURL, progress: { gifProgress.append($0) }, completion: done)
    }
    if case .failure(let error)? = gifResult { print("NOTE: GIF export failed: \(error)") }
    let gif = gifFacts(gifURL)
    check(gif?.frames == 20, "the GIF has one frame per tenth of a second (\(gif?.frames ?? -1))")
    check(abs((gif?.duration ?? 0) - 2) < 0.05, "the GIF plays as long as the kept part")
    check(gif?.size == CGSize(width: 960, height: 540) && gif?.loops == true, "the GIF keeps the size and loops")
    check(gifProgress.last == 1 && gifProgress.filter { $0 == 1 }.count == 2, "GIF progress reaches 1, first while the file is finished")
    if let first = CGImageSourceCreateWithURL(gifURL as CFURL, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }),
       let last = CGImageSourceCreateWithURL(gifURL as CFURL, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 19, nil) }) {
        check(redChannel(first) < redChannel(last), "GIF frames run forward in time")
    }

    // Memory while encoding a 720p GIF (frames must not pile up until the end).
    let big = try makeTestVideo(name: "big", seconds: 4, fps: 30, size: CGSize(width: 1280, height: 720), audio: [])
    let baseline = memoryFootprint()
    var peak = baseline
    _ = exportAndWait { done in
        VideoExport.gif(from: big, framesPerSecond: 30, to: output.appendingPathComponent("big.gif"), progress: { _ in peak = max(peak, memoryFootprint()) }, completion: done)
    }
    print("MEMORY: 720p GIF export of 120 frames peaked at +\((peak - baseline) / 1_000_000) MB")
    check(peak - baseline < 150_000_000, "a GIF export keeps one frame in memory, not all (grew \((peak - baseline) / 1_000_000) MB)")
    check(gifFacts(output.appendingPathComponent("big.gif")).map { $0.frames == 120 && $0.size == CGSize(width: 1280, height: 720) } == true, "the 720p GIF has every frame")

    // The 30 s limit.
    let long = try makeTestVideo(name: "long", seconds: 34, fps: 5, size: CGSize(width: 160, height: 90), audio: [])
    let longGIF = output.appendingPathComponent("long.gif")
    _ = exportAndWait { VideoExport.gif(from: long, framesPerSecond: 2, to: longGIF, completion: $0) }
    let longFacts = gifFacts(longGIF)
    check(longFacts?.frames == 60 && abs((longFacts?.duration ?? 0) - 30) < 0.05, "a GIF stops at 30 seconds")

    let gifCancel = cancelFolder.appendingPathComponent("cancelled.gif")
    let gifCancelResult = exportAndWait { done in VideoExport.gif(from: long, framesPerSecond: 10, to: gifCancel, completion: done).cancel() }
    if case .failure(let error)? = gifCancelResult { check(error as? VideoExportError == .cancelled, "a cancelled GIF export reports cancelled") }
    else { check(false, "a cancelled GIF export reports cancelled") }
    check(((try? FileManager.default.contentsOfDirectory(atPath: cancelFolder.path)) ?? []).isEmpty, "a cancelled GIF leaves no file behind")
}

private func redChannel(_ image: CGImage) -> Int {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return Int(pixel[0])
}

// MARK: - Editor window

/// Recordings in memory, so the editor runs without the real history.
private final class FakeRecordingLibrary: RecordingLibrary {
    var urls: [UUID: URL] = [:]
    var edits: [UUID: VideoEdit] = [:]
    var events: [UUID: RecordingEvents] = [:]
    var added: [(result: RecordingResult, title: String)] = []

    func addRecording(_ result: RecordingResult, title: String, sourceApp: String?) throws -> CaptureEntry {
        added.append((result, title))
        let json = #"{"id":"\#(UUID().uuidString)","title":"t","createdAt":0,"updatedAt":0,"pixelWidth":1,"pixelHeight":1,"recognizedText":""}"#
        return try JSONDecoder().decode(CaptureEntry.self, from: Data(json.utf8))
    }
    func videoURL(for id: UUID) -> URL? { urls[id] }
    func videoEdit(for id: UUID) -> VideoEdit { edits[id] ?? VideoEdit() }
    func setVideoEdit(_ edit: VideoEdit, for id: UUID) throws { edits[id] = edit }
    func recordingEvents(for id: UUID) -> RecordingEvents? { events[id] }
}

private func videoEditorWindowChecks() throws {
    check(VideoEditorFormat.clock(96.08) == "01:36.08" && VideoEditorFormat.clock(6.44, digits: 1) == "00:06.4", "clock times read mm:ss.cc")
    check(VideoEditorFormat.clock(59.999) == "01:00.00" && VideoEditorFormat.clock(3723.5) == "1:02:03.50", "clock times carry into minutes and hours")
    check(VideoEditorFormat.clock(.nan) == "00:00.00", "a broken time reads as zero")

    let minimum = NSSize(width: 1000, height: 680)
    check(VideoEditorWindowController.defaultFrame(in: NSRect(x: 0, y: 0, width: 2560, height: 1410), minSize: minimum)
          == NSRect(x: 170, y: 71, width: 2221, height: 1269), "the editor first opens over most of a large screen, centered")
    for visible in [NSRect(x: 2560, y: 0, width: 1728, height: 1079), NSRect(x: 0, y: 25, width: 3440, height: 1415),
                    NSRect(x: 0, y: 0, width: 1024, height: 743)] {
        let frame = VideoEditorWindowController.defaultFrame(in: visible, minSize: minimum)
        check(visible.contains(frame) && frame.width >= minimum.width && frame.height >= minimum.height
              && frame.width <= frame.height * 1.75 + 1 && abs(frame.midX - visible.midX) <= 1,
              "the editor's first frame fits \(Int(visible.width))×\(Int(visible.height)), centered and not too wide (\(frame))")
    }

    let previous = RecordingServices.library
    let library = FakeRecordingLibrary()
    RecordingServices.library = library
    defer { RecordingServices.library = previous }

    let source = try makeTestVideo(name: "editor", seconds: 4)
    var cancelledWaveformFinished = false
    var cancelledWaveform: [Float]?
    let cancelledWaveformTask = Task {
        cancelledWaveform = await VideoEditorMedia.waveform(url: source, trackIndex: 0, duration: 4, buckets: 80)
        cancelledWaveformFinished = true
    }
    cancelledWaveformTask.cancel()
    waitFor(5) { cancelledWaveformFinished }
    check(cancelledWaveformFinished && cancelledWaveform == nil, "closing before waveform loading cancels the detached decoder")
    let id = UUID()
    library.urls[id] = source
    library.edits[id] = VideoEdit(start: 0.5, end: 3.5, mutesMicrophone: false, mutesSystemAudio: true)

    check(VideoEditorWindowController.show(entryID: UUID()) == nil, "a recording that isn't in history doesn't open an editor")
    let shown = VideoEditorWindowController.show(entryID: id)
    check(shown != nil && VideoEditorWindowController.show(entryID: id) === shown, "opening a recording twice brings its editor back")
    shown?.close()

    // A recording deleted from history while its editor is open closes the editor.
    do {
        let store = TestEnv.store("video-editor-deleted")
        RecordingServices.library = store
        defer { RecordingServices.library = library }
        let copy = TestEnv.temporary.appendingPathComponent("deleted-while-open.mp4")
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: source, to: copy)
        let entry = try store.addRecording(RecordingResult(fileURL: copy, duration: 4, pixelSize: CGSize(width: 320, height: 200), hasMicrophone: false,
                                                           hasSystemAudio: false, stopReason: .user), title: "Deleted while open", sourceApp: nil)
        if let deleting = VideoEditorWindowController.show(entryID: entry.id) {
            deleting.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            try store.delete(entry.id)
            check(deleting.isClosed && deleting.window?.isVisible == false, "a recording deleted from history closes its open editor")
        } else { check(false, "a recording in history opens in the editor") }
    }

    let editor = VideoEditorWindowController(entryID: id, videoURL: source, edit: library.videoEdit(for: id), settings: TestEnv.settings)
    let window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    waitFor(20) { editor.info != nil && editor.hasTimelineMediaForTesting && editor.hasPosterForTesting }
    check(editor.info != nil && editor.loadError == nil, "the editor loads the recording")
    check(editor.hasTimelineMediaForTesting, "the filmstrip and both waveforms load")
    check(editor.hasPosterForTesting, "the paused frame shows in the preview")
    check(editor.timeline.start == 0.5 && editor.timeline.end == 3.5 && editor.timeline.mutesSystemAudio, "the saved edit shows on the timeline")
    check(abs(editor.currentTime - 0.5) < 0.01, "the playhead starts at the trim start")
    check((editor.timeline.microphone?.max() ?? 0) > 0.5, "the microphone waveform shows the tone")
    check(window.contentView?.descendant("video.subtitle", as: NSTextField.self)?.stringValue.contains("960 × 540") == true, "the header shows the recording's size")

    // Legacy scroll bar (17 pt, as on a Mac with a mouse): video.pane.look's 7-column swatch grid must fit inside its clip view.
    window.contentView?.layoutSubtreeIfNeeded()
    if let lookPane = window.contentView?.descendant("video.pane.look"),
       let lookScroll = lookPane.allSubviews.compactMap({ $0 as? NSScrollView }).first,
       let lookGrid = lookPane.allSubviews.compactMap({ $0 as? NSGridView }).first {
        let previousStyle = lookScroll.scrollerStyle
        let previousAutohides = lookScroll.autohidesScrollers
        lookScroll.scrollerStyle = .legacy
        lookScroll.autohidesScrollers = false
        lookScroll.tile()
        window.contentView?.layoutSubtreeIfNeeded()
        let clipWidth = lookScroll.contentView.bounds.width
        let documentWidth = lookScroll.documentView?.frame.width ?? .infinity
        let gridFrame = lookGrid.convert(lookGrid.bounds, to: lookScroll.contentView)
        check(clipWidth < lookScroll.bounds.width
              && documentWidth <= clipWidth + 0.5
              && gridFrame.maxX <= clipWidth - 19
              && lookGrid.fittingSize.width <= clipWidth - 40,
              "with a legacy scroll bar, video.pane.look's background swatch grid fits inside its clip view (grid \(Int(lookGrid.fittingSize.width)) pt, doc \(Int(documentWidth)) pt, clip \(Int(clipWidth)) pt)")
        lookScroll.scrollerStyle = previousStyle
        lookScroll.autohidesScrollers = previousAutohides
        lookScroll.tile()
        window.contentView?.layoutSubtreeIfNeeded()
    } else {
        check(false, "video.pane.look has a vertical scroll view and background swatch grid")
    }

    // Keys: I and O trim at the playhead, arrows step.
    editor.seek(to: 1)
    check(editor.handleKey(keyEvent("i", code: 34, window: window)) && editor.edit.start == 1 && library.edits[id]?.start == 1, "I sets and saves the start")
    editor.seek(to: 3)
    check(editor.handleKey(keyEvent("o", code: 31, window: window)) && editor.edit.end == 3 && library.edits[id]?.end == 3, "O sets and saves the end")
    editor.seek(to: 2)
    _ = editor.handleKey(keyEvent(String(Character(UnicodeScalar(NSRightArrowFunctionKey)!)), code: 124, window: window))
    check(abs(editor.currentTime - (2 + 1.0 / 30)) < 0.002, "→ steps one frame")
    _ = editor.handleKey(keyEvent(String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)), code: 123, window: window, modifiers: .shift))
    check(abs(editor.currentTime - (1 + 1.0 / 30)) < 0.002, "⇧← steps one second")
    check(!editor.handleKey(keyEvent("i", code: 34, window: window, modifiers: .command)), "⌘I is left to the menu")
    _ = editor.handleKey(keyEvent(" ", code: 49, window: window))
    waitFor(2) { editor.isPlaying }
    check(editor.isPlaying, "Space plays")
    _ = editor.handleKey(keyEvent(" ", code: 49, window: window))
    check(!editor.isPlaying, "Space pauses")

    // Dragging the start handle trims.
    window.contentView?.layoutSubtreeIfNeeded()
    let timeline = editor.timeline
    let handle = timeline.convert(NSPoint(x: timeline.x(for: editor.edit.start) - VideoTimelineView.handleWidth / 2, y: VideoTimelineView.filmRect.midY), to: nil)
    let target = timeline.convert(NSPoint(x: timeline.x(for: 2) - VideoTimelineView.handleWidth / 2, y: VideoTimelineView.filmRect.midY), to: nil)
    timeline.mouseDown(with: mouseEvent(.leftMouseDown, handle.x, handle.y, window: window))
    timeline.mouseDragged(with: mouseEvent(.leftMouseDragged, target.x, target.y, window: window))
    timeline.mouseUp(with: mouseEvent(.leftMouseUp, target.x, target.y, window: window))
    check(abs(editor.edit.start - 2) < 0.05 && abs((library.edits[id]?.start ?? 0) - 2) < 0.05, "dragging the start handle trims and saves (\(editor.edit.start))")
    let past = timeline.convert(NSPoint(x: timeline.x(for: 3.9), y: VideoTimelineView.filmRect.midY), to: nil)
    timeline.mouseDown(with: mouseEvent(.leftMouseDown, target.x, target.y, window: window))
    timeline.mouseDragged(with: mouseEvent(.leftMouseDragged, past.x, past.y, window: window))
    timeline.mouseUp(with: mouseEvent(.leftMouseUp, past.x, past.y, window: window))
    check(editor.edit.start <= (editor.edit.end ?? 4) - VideoTimelineView.minimumLength + 0.001, "the start handle can't pass the end")
    let middle = timeline.convert(NSPoint(x: timeline.x(for: 1.5), y: timeline.microphoneLane.midY), to: nil)
    let trimmedBefore = editor.edit
    timeline.mouseDown(with: mouseEvent(.leftMouseDown, middle.x, middle.y, window: window))
    timeline.mouseUp(with: mouseEvent(.leftMouseUp, middle.x, middle.y, window: window))
    check(abs(editor.currentTime - 1.5) < 0.05 && editor.edit == trimmedBefore, "clicking the timeline moves the playhead, not the trim")

    editor.resetTrim()
    check(editor.edit.start == 0 && editor.edit.end == nil && editor.edit.mutesSystemAudio, "Reset Trim keeps the mutes")
    editor.toggleMute(.microphone)
    check(library.edits[id]?.mutesMicrophone == true, "muting the microphone is saved")
    editor.toggleMute(.microphone)
    editor.toggleMute(.systemAudio)
    check(library.edits[id]?.mutesSystemAudio == false, "unmuting the system sound is saved")

    // Copy without changes puts the recording itself on the pasteboard.
    check(editor.edit.evensOutVoice, "a recording with a microphone first opens with its voice evened out")
    editor.setEvensOutVoice(false)
    editor.copyToClipboard()
    let copied = NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL]
    check(copied?.first?.standardizedFileURL == source.standardizedFileURL, "Copy without edits copies the recording file")

    check(window.appearance?.name == .darkAqua, "the video editor is always dark, like the recording bar")
    try snapshot(editor, name: "video-editor")

    // Export a trimmed GIF through the editor.
    editor.seek(to: 1); _ = editor.handleKey(keyEvent("i", code: 34, window: window))
    editor.seek(to: 2.5); _ = editor.handleKey(keyEvent("o", code: 31, window: window))
    var settings = VideoExportSettings(); settings.format = .gif; settings.framesPerSecond = 10
    editor.setExportSettingsForTesting(settings)
    let gifURL = TestEnv.temporary.appendingPathComponent("editor-exports/clip.gif")
    var exported: URL?
    editor.show(.export)
    editor.export(to: gifURL) { exported = $0 }
    check(!editor.exportButtonForTesting.isEnabled, "Export is disabled while exporting")
    try snapshot(editor, name: "video-editor-exporting")
    waitFor { exported != nil }
    check(exported == gifURL && gifFacts(gifURL)?.frames == 15, "the editor exports the kept part as GIF")
    check(editor.exportTask == nil && editor.exportButtonForTesting.isEnabled, "Export is enabled again after exporting")
    check(editor.exportSheet == nil && window.attachedSheet == nil, "an export made for the caller closes its sheet when done")

    // Each preset shows about how big its file would be.
    let presetSizes = (0..<VideoExportPreset.all.count).map { window.contentView?.descendant("video.export.preset.\($0)", as: VideoPresetButton.self)?.byteSize ?? "" }
    check(presetSizes.allSatisfy { !$0.isEmpty } && presetSizes[0] != presetSizes[2], "the presets show their estimated sizes (\(presetSizes))")

    // Export… runs under a sheet: progress and Cancel, then the file made, to show in Finder or copy.
    var revealed: [URL] = []
    let reveal = VideoEditorWindowController.revealInFinder
    VideoEditorWindowController.revealInFinder = { revealed.append($0) }
    defer { VideoEditorWindowController.revealInFinder = reveal }
    editor.setExportSettingsForTesting(VideoExportSettings())
    let sheetURL = TestEnv.temporary.appendingPathComponent("editor-exports/sheet.mp4")
    try? FileManager.default.removeItem(at: sheetURL)
    var finished: URL?
    editor.export(to: sheetURL, reveals: true) { finished = $0 }
    let sheet = editor.exportSheet
    check(sheet != nil && window.attachedSheet === sheet && sheet?.isFinished == false, "Export… shows its progress in a sheet")
    sheet?.setProgress(0.5)
    if let content = sheet?.contentView { try viewSnapshot(content, name: "video-editor-export-sheet") }
    sheet?.setProgress(1)
    sheet?.contentView?.layoutSubtreeIfNeeded()
    check(sheet?.percentForTesting == L("Finishing…") && sheet?.remainingForTesting == "" && sheet?.isSweepingForTesting == true,
          "once every frame is written the sheet says it's finishing, the bar sweeping rather than sitting full")
    if let content = sheet?.contentView { try viewSnapshot(content, name: "video-editor-export-finishing") }
    sheet?.setProgress(0.6)
    check(sheet?.percentForTesting == "60%" && sheet?.isSweepingForTesting == false, "and shows the fraction again if it's told one")
    waitFor { finished != nil && sheet?.isFinished == true }
    let written = (try? sheetURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    check(finished == sheetURL && sheet?.isFinished == true && window.attachedSheet === sheet && written > 0
          && sheet?.detailForTesting.hasPrefix(Format.bytes(written)) == true && sheet?.detailForTesting.contains("H.264") == true,
          "once written, the sheet stays to show the file's size and kind (\(sheet?.detailForTesting ?? ""))")
    if let content = sheet?.contentView { try viewSnapshot(content, name: "video-editor-export-done") }
    sheet?.contentView?.descendant("video.exportSheet.reveal", as: ENButton.self)?.performClick(nil)
    check(revealed == [sheetURL], "Show in Finder shows the exported file")
    sheet?.contentView?.descendant("video.exportSheet.copy", as: ENButton.self)?.performClick(nil)
    check((NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL])?.first?.standardizedFileURL == sheetURL.standardizedFileURL,
          "Copy puts the exported file on the clipboard")
    if let sheet { _ = sheet.performKeyEquivalent(with: keyEvent("\u{1b}", code: 53, window: sheet)) }
    check(editor.exportSheet == nil && window.attachedSheet == nil, "Esc closes the finished sheet")
    // Cancelled at once (the sheet's Esc), so the short test export can't finish first.
    let cancelledURL = TestEnv.temporary.appendingPathComponent("editor-exports/cancelled.mp4")
    try? FileManager.default.removeItem(at: cancelledURL)
    var cancelledDone = false
    editor.export(to: cancelledURL) { _ in cancelledDone = true }
    if let running = editor.exportSheet { _ = running.performKeyEquivalent(with: keyEvent("\u{1b}", code: 53, window: running)) }
    waitFor(20) { editor.exportTask == nil }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
    check(!cancelledDone && editor.exportSheet == nil && window.attachedSheet == nil && !FileManager.default.fileExists(atPath: cancelledURL.path),
          "Esc while exporting cancels it, closes the sheet and leaves no file")

    // Share hands the share menu an export made only once asked for, which reports a cancel as well as the file.
    var shared: [ShareItem] = []
    let presentShare = VideoEditorWindowController.presentShare
    VideoEditorWindowController.presentShare = { items, _ in shared = items }
    defer { VideoEditorWindowController.presentShare = presentShare }
    editor.setExportSettingsForTesting(VideoExportSettings())
    let shareButton = window.contentView?.descendant("video.header.share", as: ENButton.self)
    check(shareButton?.isEnabled == true, "the header has a Share button")
    shareButton?.performClick(nil)
    if case .exported(_, let captureID, let make)? = shared.first {
        check(editor.exportTask == nil && captureID == id, "Share exports nothing until the share asks for it")
        var made: Result<URL, Error>?
        make { made = $0 }
        waitFor { made != nil }
        let file = try? made?.get()
        check(file.map { FileManager.default.fileExists(atPath: $0.path) && $0.pathExtension == "mp4" } == true, "the share gets the file the export settings make")
        file.map { try? FileManager.default.removeItem(at: $0) }
        var stopped: Result<URL, Error>?
        make { stopped = $0 }
        if let running = editor.exportSheet { _ = running.performKeyEquivalent(with: keyEvent("\u{1b}", code: 53, window: running)) }
        waitFor(20) { stopped != nil }
        check(stopped.map { if case .failure = $0 { return true } else { return false } } == true, "a cancelled share export tells the share, so it stops waiting")
    } else { check(false, "Share offers the editor's export (\(shared.count) items)") }

    // Save as a new recording hands an MP4 of the kept part to history.
    editor.setExportSettingsForTesting(VideoExportSettings())
    let exportFolder = FileManager.default.temporaryDirectory.appendingPathComponent("ENShot-Exports")
    let earlierFolders = Set((try? FileManager.default.contentsOfDirectory(at: exportFolder, includingPropertiesForKeys: nil)) ?? [])
    editor.copyToClipboard()
    let copyFolders = Set(try FileManager.default.contentsOfDirectory(at: exportFolder, includingPropertiesForKeys: nil)).subtracting(earlierFolders)
    check(editor.exportTask != nil && copyFolders.count == 1, "copying a trimmed video starts an owned temporary export")
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString("newer copy during editor export", forType: .string)
    waitFor { editor.exportTask == nil }
    let undeliveredFiles = copyFolders.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
    check(editor.exportTask == nil && NSPasteboard.general.string(forType: .string) == "newer copy during editor export"
          && undeliveredFiles.isEmpty && FileManager.default.fileExists(atPath: source.path),
          "a stale editor copy preserves newer clipboard content, deletes its undelivered export and keeps the source "
          + "(\(NSPasteboard.general.string(forType: .string) ?? "no text"), left \(undeliveredFiles.map(\.lastPathComponent)))")
    editor.saveAsNewRecording()
    waitFor { !library.added.isEmpty }
    let added = library.added.first
    check(added.map { abs($0.result.duration - 1.5) < 0.01 && FileManager.default.fileExists(atPath: $0.result.fileURL.path) } == true,
          "Save as New Recording adds the trimmed MP4 to history")
    check(added?.result.fileURL.standardizedFileURL != source.standardizedFileURL && added?.result.hasMicrophone == true, "the new recording is a separate file with sound")
    check(added.map { (try? movieFacts($0.result.fileURL)).map { abs($0.duration - 1.5) < 0.15 } == true } == true, "the new recording is as long as the kept part")

    // A long name loses its middle in the header and stays clear of Copy and Export.
    let longName = source.deletingLastPathComponent().appendingPathComponent("Quarterly planning walkthrough for the design, research and engineering teams with the new onboarding flow, take 3.mp4")
    try? FileManager.default.removeItem(at: longName)
    try FileManager.default.copyItem(at: source, to: longName)
    let named = VideoEditorWindowController(entryID: UUID(), videoURL: longName, edit: VideoEdit(), settings: TestEnv.settings)
    named.window?.setContentSize(NSSize(width: 1000, height: 700))
    named.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    named.window?.orderFront(nil)
    waitFor(20) { named.info != nil && named.hasPosterForTesting }
    named.window?.contentView?.layoutSubtreeIfNeeded()
    if let field = named.window?.contentView?.descendant("video.title", as: NSTextField.self),
       let copy = named.window?.contentView?.descendant("video.header.copy", as: ENButton.self) {
        let fieldFrame = field.convert(field.bounds, to: nil), copyFrame = copy.convert(copy.bounds, to: nil)
        check(field.lineBreakMode == .byTruncatingMiddle && fieldFrame.maxX <= copyFrame.minX - 8 && (field.cell?.cellSize.width ?? 0) > field.bounds.width,
              "a long name is cut in its middle and stays clear of Copy and Export (\(fieldFrame.maxX) vs \(copyFrame.minX))")
    } else { check(false, "the header has the name and Copy") }
    try snapshot(named, name: "video-editor-long-title")
    named.close()

    try videoEditorSceneChecks(library: library, source: source)
    try videoEditorSpeedChecks(library: library, source: source)

    try withLanguage("ja") {
        let localized = VideoEditorWindowController(entryID: id, videoURL: source, edit: library.videoEdit(for: id), settings: TestEnv.settings)
        localized.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        localized.window?.orderFront(nil)
        waitFor(20) { localized.info != nil && localized.hasTimelineMediaForTesting && localized.hasPosterForTesting }
        try snapshot(localized, name: "video-editor-ja")
        let cut = (localized.window?.contentView?.allSubviews ?? []).compactMap { $0 as? NSTextField }.filter { field in
            guard !field.isHiddenOrHasHiddenAncestor, !field.isEditable, field.maximumNumberOfLines == 1, !field.stringValue.isEmpty,
                  let cell = field.cell else { return false }
            return cell.cellSize.width > field.bounds.width + 1
        }.map(\.stringValue)
        check(cut.isEmpty, "the Japanese video editor shows its labels and track names in full (cut: \(cut))")
        localized.close()
    }
    editor.close()

    // A GIF longer than 30 s can't be exported until it is trimmed.
    let long = try makeTestVideo(name: "editor-long", seconds: 33, fps: 5, size: CGSize(width: 320, height: 180), audio: [])
    let longEditor = VideoEditorWindowController(entryID: UUID(), videoURL: long, edit: VideoEdit(), settings: TestEnv.settings)
    waitFor(20) { longEditor.info != nil && longEditor.hasTimelineMediaForTesting && longEditor.hasPosterForTesting }
    var gif = VideoExportSettings(); gif.format = .gif
    longEditor.setExportSettingsForTesting(gif)
    let note = longEditor.window?.contentView?.descendant("video.export.gifNote", as: NSTextField.self)
    check(!longEditor.exportButtonForTesting.isEnabled && note?.isHidden == false, "a GIF over 30 s asks for a trim first")
    check(longEditor.timeline.hasMicrophone == false && longEditor.window?.contentView?.descendant("video.mute.microphone", as: SymbolButton.self)?.isEnabled == false,
          "a recording without sound has nothing to mute")
    longEditor.show(.export)
    longEditor.window?.contentView?.layoutSubtreeIfNeeded()
    check(note.map { $0.enclosingScrollView == nil && !$0.isHiddenOrHasHiddenAncestor && $0.visibleRect.height > 10 } == true,
          "the reason a GIF can't be exported stays in sight above Export, out of the scrolled settings")
    try snapshot(longEditor, name: "video-editor-gif-limit")
    longEditor.setSpeeds([VideoSpeed(start: 0, end: 8, rate: 4)], finished: true)
    check(longEditor.exportButtonForTesting.isEnabled && note?.isHidden == true, "the GIF limit counts a sped-up part at its played length")
    longEditor.setSpeeds([], finished: true)
    longEditor.seek(to: 29.5); _ = longEditor.handleKey(keyEvent("o", code: 31, window: longEditor.window!))
    check(longEditor.exportButtonForTesting.isEnabled && note?.isHidden == true, "trimming to 30 s allows the GIF")
    longEditor.close()

    // A file that isn't a video shows a message instead of failing.
    let broken = TestEnv.temporary.appendingPathComponent("videos/broken.mp4")
    try Data("not a movie".utf8).write(to: broken)
    let brokenEditor = VideoEditorWindowController(entryID: UUID(), videoURL: broken, edit: VideoEdit(), settings: TestEnv.settings)
    waitFor(10) { brokenEditor.loadError != nil }
    check(brokenEditor.loadError != nil && !brokenEditor.exportButtonForTesting.isEnabled, "an unreadable file shows an error and can't be exported")
    check(!brokenEditor.handleKey(keyEvent(" ", code: 49, window: brokenEditor.window!)), "keys do nothing without a video")
    brokenEditor.close()

    // Closing the editor releases it, its player and its observers.
    weak var released: VideoEditorWindowController?
    autoreleasepool {
        let temporary = VideoEditorWindowController(entryID: UUID(), videoURL: source, edit: VideoEdit(), settings: TestEnv.settings)
        released = temporary
        waitFor(20) { temporary.info != nil && temporary.hasTimelineMediaForTesting }
        temporary.close()
    }
    waitFor(2) { released == nil }
    check(released == nil, "a closed editor is released")

    // Opened and closed again and again: nothing is kept per editor.
    func editorCycle() -> [Weak] {
        autoreleasepool {
            let editor = VideoEditorWindowController(entryID: UUID(), videoURL: source, edit: VideoEdit(), settings: TestEnv.settings)
            waitFor(20) { editor.info != nil && editor.hasTimelineMediaForTesting }
            let references = [Weak(editor), Weak(editor.window!)]
            editor.close()
            return references
        }
    }
    let cycleBaseline = memoryFootprint()
    let editors = (0..<5).flatMap { _ in editorCycle() }
    waitFor(3) { editors.allSatisfy { $0.object == nil } }
    print("MEMORY: growth over 5 more video editor sessions \((memoryFootprint() - cycleBaseline) / 1_000_000) MB")
    check(editors.allSatisfy { $0.object == nil }, "video editors opened and closed repeatedly are all released with their windows")
    check(memoryFootprint() - cycleBaseline < 60_000_000, "reopening the video editor doesn't accumulate memory")
}

/// Zooms from the recorded clicks, adding and removing zooms with keys, the look, and the paused preview matching the export.
private func videoEditorSceneChecks(library: FakeRecordingLibrary, source: URL) throws {
    let id = UUID()
    library.urls[id] = source
    library.events[id] = makeTestEvents(duration: 4, clicks: [(1, 240, 135)])
    let editor = VideoEditorWindowController(entryID: id, videoURL: source, edit: VideoEdit(), settings: TestEnv.settings)
    let window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    defer { editor.close() }
    waitFor(20) { editor.info != nil && editor.hasTimelineMediaForTesting && editor.hasPosterForTesting }
    check(filmstripFilled(editor.timeline), "once loaded, with nothing touched, the filmstrip fills the timeline (\(editor.timeline.filmTilesForTesting))")
    let made = editor.edit.zooms ?? []
    check(made.count == 1 && made.first?.isAutomatic == true && library.edits[id]?.zooms == made, "the first open makes a zoom from the click and saves it")
    check(made.first.map { abs($0.start - 0.15) < 0.01 && abs($0.end - 2.7) < 0.01 && $0.focus != nil } == true, "the zoom starts before the click and aims at it")
    check(editor.timeline.zooms == made && editor.playerItemForTesting?.videoComposition != nil, "the zoom shows on the timeline and plays")
    // Zooms are worked out for every frame, so a 30 fps recording with them exports and plays at 60.
    let fpsNote = window.contentView?.descendant("video.export.fpsNote", as: NSTextField.self)
    check(editor.exportSettings.framesPerSecond == 60 && editor.playerItemForTesting?.videoComposition?.frameDuration == CMTime(value: 1, timescale: 60)
          && fpsNote?.isHidden == true, "a recording with zooms exports and plays at 60 fps, with nothing against it in the sheet")
    window.contentView?.descendant("video.export.fps", as: NSSegmentedControl.self).map { control in
        control.selectedSegment = (0..<control.segmentCount).first { control.label(forSegment: $0) == "30" } ?? 1
        _ = control.sendAction(control.action, to: control.target)
    }
    check(editor.exportSettings.framesPerSecond == 30 && fpsNote?.isHidden == false && fpsNote?.stringValue.contains("60") == true,
          "30 fps can still be chosen, and the sheet says zooms look smoother at 60 (\(fpsNote?.stringValue ?? ""))")

    // Z adds a zoom in the free time at the playhead and chooses it.
    editor.seek(to: 3.2)
    check(editor.handleKey(keyEvent("z", code: 6, window: window)) && editor.edit.zooms?.count == 2, "Z adds a zoom at the playhead")
    let added = editor.edit.zooms?.last
    check(added.map { abs($0.start - 2.7) < 0.01 && abs($0.end - (editor.info?.duration ?? 4)) < 0.01 && !$0.isAutomatic } == true,
          "an added zoom fills the free time after the last one (\(added.map { "\($0.start)–\($0.end)" } ?? "none"))")
    check(editor.selectedZoomID == added?.id && editor.tab == .zoom && editor.timeline.selectedZoom == added?.id, "the added zoom is chosen in the Zoom tab")
    editor.setZoomScale(3)
    editor.setZoomFocus(CGPoint(x: 0.75, y: 0.25))
    check(library.edits[id]?.zooms?.last.map { $0.scale == 3 && $0.focus == CGPoint(x: 0.75, y: 0.25) } == true, "a zoom's level and point are saved")
    editor.show(.zoom)
    let motionPopup = window.contentView?.descendant("video.zoom.motion", as: NSPopUpButton.self)
    let allMotion = window.contentView?.descendant("video.zoom.allMotion", as: NSSegmentedControl.self)
    check(motionPopup?.indexOfSelectedItem == 0 && motionPopup?.titleOfSelectedItem?.contains(VideoZoomMotion.focused.name) == true && allMotion?.selectedSegment == 0,
          "a zoom moves like all the others, Focused, until it's given its own motion")
    editor.setZoomMotion(.instant)
    check(library.edits[id]?.zooms?.last.map { $0.motion == .instant && abs($0.start - 2.7) < 0.01 } == true && motionPopup?.titleOfSelectedItem == VideoZoomMotion.instant.name,
          "a zoom's own motion is saved, and a zoom added by hand keeps its start")
    editor.setAllZoomMotion(.smooth)
    check(library.edits[id]?.zoomMotion == .smooth && library.edits[id]?.zooms?.first.map { $0.start == 0 && $0.motion == nil } == true
          && library.edits[id]?.zooms?.last?.motion == .instant && allMotion?.selectedSegment == 1,
          "a slower motion for all zooms starts the zoom from the click earlier and leaves a zoom with its own motion alone")
    editor.setAllZoomMotion(.focused)
    editor.setZoomMotion(nil)
    check(library.edits[id]?.zooms?.first == made.first && library.edits[id]?.zooms?.last?.motion == nil && library.edits[id]?.zoomMotion == .focused,
          "going back to Focused puts the zoom from the click back where it was")
    editor.setLook(VideoLook.presets[1].look)
    check(library.edits[id]?.look == VideoLook.presets[1].look, "a look preset is saved")
    editor.seek(to: 3.5)
    waitFor(10) { editor.posterImageForTesting != nil }
    check(editor.posterImageForTesting.map { $0.width == 960 && $0.height == 540 } == true, "the paused frame is drawn with the look")
    try snapshot(editor, name: "video-editor-zoom")

    check(editor.handleKey(keyEvent("\u{1b}", code: 53, window: window)) && editor.selectedZoomID == nil, "Esc lets the zoom go")
    check(!editor.handleKey(keyEvent("\u{7f}", code: 51, window: window)), "⌫ without a chosen zoom is left alone")
    editor.selectZoom(added?.id)
    check(editor.handleKey(keyEvent("\u{7f}", code: 51, window: window)) && editor.edit.zooms == made && library.edits[id]?.zooms == made,
          "⌫ deletes the chosen zoom")
    editor.seek(to: 1.5)
    _ = editor.handleKey(keyEvent("z", code: 6, window: window))
    check(editor.edit.zooms?.count == 1 && editor.selectedZoomID == made.first?.id, "Z inside a zoom chooses it instead of stacking another")

    // What the paused preview shows is what the export writes: the same look, zoom and frame.
    editor.selectZoom(nil)
    editor.seek(to: 1.5)
    waitFor(10) { editor.posterImageForTesting != nil }
    let exportURL = TestEnv.temporary.appendingPathComponent("editor-exports/scene.mp4")
    var exported: URL?
    editor.setExportSettingsForTesting(VideoExportSettings())
    editor.export(to: exportURL) { exported = $0 }
    waitFor { exported != nil }
    if let poster = editor.posterImageForTesting, let frame = movieFrame(exportURL, at: 1.5) {
        check(frame.width == poster.width && frame.height == poster.height, "the preview and the export have the same canvas")
        var worst = 0
        for y in stride(from: 0.1, through: 0.9, by: 0.2) {
            for x in stride(from: 0.1, through: 0.9, by: 0.2) {
                let a = pixelColor(poster, x, y), b = pixelColor(frame, x, y)
                worst = max(worst, abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b))
            }
        }
        check(worst < 40, "the paused preview matches the exported frame (largest difference \(worst))")
    } else { check(false, "the preview and the exported frame can be read") }

    // ⌘C copies the frame at the playhead as the export draws it, at the export's size; the preview's menu offers it too.
    if let poster = editor.posterImageForTesting, let info = editor.info {
        NSPasteboard.general.clearContents()
        var copies = 0
        editor.frameCopied = { copies += 1 }
        check(window.tryToPerform(#selector(NSText.copy(_:)), with: nil), "⌘C in the video editor reaches Copy Frame")
        waitFor(20) { copies == 1 }
        editor.frameCopied = nil
        let size = VideoExport.outputSize(source: editor.edit.shownSize(of: info.pixelSize), look: editor.edit.look, resolution: editor.exportSettings.resolution,
                                          codec: editor.exportSettings.codec)
        if let copied = NSPasteboard.general.data(forType: .png).flatMap({ NSBitmapImageRep(data: $0)?.cgImage }) {
            var worst = 0
            for y in stride(from: 0.1, through: 0.9, by: 0.2) {
                for x in stride(from: 0.1, through: 0.9, by: 0.2) {
                    let a = pixelColor(poster, x, y), b = pixelColor(copied, x, y)
                    worst = max(worst, abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b))
                }
            }
            check(copied.width == Int(size.width) && copied.height == Int(size.height) && worst < 40,
                  "Copy Frame copies the paused frame with the look and zoom, at the export's size (\(copied.width)×\(copied.height) of \(size), largest difference \(worst))")
        } else { check(false, "Copy Frame puts an image on the pasteboard") }
        if let stage = window.contentView?.descendant("video.stage", as: NSView.self),
           let click = NSEvent.mouseEvent(with: .rightMouseDown, location: stage.convert(NSPoint(x: stage.bounds.midX, y: stage.bounds.midY), to: nil),
                                          modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            let item = stage.menu(for: click)?.items.first { $0.identifier?.rawValue == "video.stage.copyFrame" }
            check(item?.title == L("Copy Frame") && item?.keyEquivalent == "c" && item?.keyEquivalentModifierMask == .command,
                  "a right click on the preview offers Copy Frame (⌘C)")
        } else { check(false, "the preview can be right-clicked") }
        // At the very end, the last frame.
        editor.seek(to: info.duration)
        NSPasteboard.general.clearContents()
        copies = 0
        editor.frameCopied = { copies += 1 }
        editor.copyFrame()
        waitFor(20) { copies == 1 }
        editor.frameCopied = nil
        check(NSPasteboard.general.data(forType: .png) != nil, "Copy Frame at the very end copies the last frame")
        editor.seek(to: 1.5)
    } else { check(false, "the paused frame is drawn before Copy Frame") }

    // A square look makes a square preview.
    editor.setLook(VideoLook(background: "midnight", aspect: .square, padding: 0.08, roundness: 0.5, shadow: 0.6))
    waitFor(10) { editor.posterImageForTesting.map { $0.width == $0.height } == true }
    check(editor.posterImageForTesting.map { $0.width == 540 && $0.height == 540 } == true, "a 1:1 look shows a square preview")
    editor.show(.look)
    try snapshot(editor, name: "video-editor-look")

    // Without a look or zooms the recording plays as it is, and removed zooms aren't made again.
    editor.setLook(VideoLook())
    editor.removeAllZooms()
    check(library.edits[id]?.look == nil && library.edits[id]?.zooms == [] && editor.playerItemForTesting?.videoComposition == nil,
          "a plain edit plays the recording itself")

    // Cuts: X cuts a second from the playhead, its ends drag, ⌥-drag marks another, ⌫ restores the chosen one.
    editor.seek(to: 1)
    check(editor.handleKey(keyEvent("x", code: 7, window: window)) && editor.edit.cuts.count == 1, "X cuts at the playhead")
    let cut = editor.edit.cuts.first
    check(cut.map { abs($0.start - 1) < 0.001 && abs($0.end - 2) < 0.001 } == true && library.edits[id]?.cuts == editor.edit.cuts
          && editor.selectedCutID == cut?.id && editor.timeline.selectedCut == cut?.id, "the cut is a second long, saved and chosen")
    let playing = (editor.playerItemForTesting?.asset as? AVComposition)?.duration.seconds ?? 0
    check(abs(playing - ((editor.info?.duration ?? 4) - 1)) < 0.05 && abs(editor.edit.keptDuration(of: editor.info?.duration ?? 4) - 3) < 0.05,
          "the player and the kept length leave the cut out (\(playing) s)")
    window.contentView?.layoutSubtreeIfNeeded()
    let timeline = editor.timeline
    if let cut {
        let film = VideoTimelineView.filmRect.midY
        let edge = timeline.convert(NSPoint(x: timeline.rect(of: cut).maxX - 2, y: film), to: nil)
        let later = timeline.convert(NSPoint(x: timeline.x(for: 2.5), y: film), to: nil)
        timeline.mouseDown(with: mouseEvent(.leftMouseDown, edge.x, edge.y, window: window))
        timeline.mouseDragged(with: mouseEvent(.leftMouseDragged, later.x, later.y, window: window))
        check(abs(editor.currentTime - 2.5) < 0.05, "the playhead follows the cut's edge while it's dragged")
        timeline.mouseUp(with: mouseEvent(.leftMouseUp, later.x, later.y, window: window))
        check(editor.edit.cuts.first.map { abs($0.start - 1) < 0.001 && abs($0.end - 2.5) < 0.05 } == true && library.edits[id]?.cuts == editor.edit.cuts,
              "dragging a cut's end lengthens it (\(editor.edit.cuts.first.map { "\($0.start)–\($0.end)" } ?? "none"))")
    }
    let from = timeline.convert(NSPoint(x: timeline.x(for: 3), y: VideoTimelineView.filmRect.midY), to: nil)
    let to = timeline.convert(NSPoint(x: timeline.x(for: 3.5), y: VideoTimelineView.filmRect.midY), to: nil)
    timeline.mouseDown(with: mouseEvent(.leftMouseDown, from.x, from.y, window: window, modifiers: .option))
    timeline.mouseDragged(with: mouseEvent(.leftMouseDragged, to.x, to.y, window: window, modifiers: .option))
    timeline.mouseUp(with: mouseEvent(.leftMouseUp, to.x, to.y, window: window, modifiers: .option))
    let marked = editor.edit.cuts.last
    check(editor.edit.cuts.count == 2 && marked.map { abs($0.start - 3) < 0.05 && abs($0.end - 3.5) < 0.05 } == true && editor.selectedCutID == marked?.id,
          "⌥-dragging across the video cuts that part and chooses it")
    try snapshot(editor, name: "video-editor-cut")
    editor.seek(to: 1.5)
    _ = editor.handleKey(keyEvent("x", code: 7, window: window))
    check(editor.edit.cuts.count == 2 && editor.selectedCutID == editor.edit.cuts.first?.id, "X inside a cut chooses it")
    check(editor.handleKey(keyEvent("\u{7f}", code: 51, window: window)) && editor.edit.cuts.count == 1 && library.edits[id]?.cuts.count == 1,
          "⌫ restores the chosen cut")
    editor.selectZoom(nil)
    editor.selectCut(editor.edit.cuts.first?.id)
    _ = editor.handleKey(keyEvent("\u{1b}", code: 53, window: window))
    check(editor.selectedCutID == nil && editor.timeline.selectedCut == nil, "Esc lets the cut go")

    // ⌘Z takes the last change back, saved, and ⇧⌘Z brings it again.
    func settle() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
    let beforeUndo = editor.edit
    settle()
    editor.seek(to: 0.2)
    _ = editor.handleKey(keyEvent("x", code: 7, window: window))
    check(editor.edit.cuts.count == beforeUndo.cuts.count + 1, "a cut to take back")
    settle()
    check(window.undoManager?.canUndo == true, "the editor offers Undo")
    window.undoManager?.undo()
    check(editor.edit == beforeUndo && library.edits[id] == beforeUndo, "⌘Z takes the cut back and saves that")
    settle()
    window.undoManager?.redo()
    check(editor.edit.cuts.count == beforeUndo.cuts.count + 1 && library.edits[id]?.cuts.count == beforeUndo.cuts.count + 1, "⇧⌘Z cuts again")
    settle()
    window.undoManager?.undo()
    check(editor.edit == beforeUndo, "and ⌘Z takes it back again")

    // Zooming the timeline keeps the playhead in place, scrolling moves along, and times stay where they're drawn.
    editor.seek(to: 2)
    let playX = timeline.x(for: 2), second = timeline.x(for: 3) - timeline.x(for: 2)
    editor.zoomTimeline(to: 2)
    check(filmstripFilled(timeline), "right after zooming in, the filmstrip still fills what's in view (\(timeline.filmTilesForTesting))")
    check(abs(timeline.magnification - 2) < 0.01 && abs(timeline.x(for: 2) - playX) < 0.5, "zooming the timeline keeps the playhead where it is")
    check(abs(timeline.time(for: timeline.x(for: 2.3)) - 2.3) < 0.001 && abs((timeline.x(for: 3) - timeline.x(for: 2)) - 2 * second) < 1,
          "zoomed in, a second takes twice the room and times map both ways")
    let shownStart = timeline.visibleStart
    timeline.scroll(by: 0.5)
    check(abs(timeline.visibleStart - (shownStart + 0.5)) < 0.001, "scrolling moves along the recording (\(shownStart) → \(timeline.visibleStart))")
    timeline.reveal(0.1)
    check(timeline.visibleStart <= 0.1 && timeline.visibleStart + timeline.visibleLength >= 0.1, "a moment out of view is scrolled into it")
    waitFor(10) { timeline.detailFrameCount > 0 && timeline.neededDetail()?.indexes.isEmpty == true }
    check(timeline.detailFrameCount > 0 && timeline.detailStep > 0 && timeline.detailStep < 4.0 / 14 && timeline.neededDetail()?.indexes.isEmpty == true,
          "zoomed in, the filmstrip loads frames of its own for the tiles in view (\(timeline.detailFrameCount) at \(timeline.detailStep) s)")
    try snapshot(editor, name: "video-editor-timeline-zoom")
    check(editor.handleKey(keyEvent("-", code: 27, window: window)) && abs(timeline.magnification - 1) < 0.01 && timeline.visibleStart == 0,
          "− zooms the timeline out to the whole recording")
    check(timeline.detailFrameCount == 0 && timeline.neededDetail() == nil, "zoomed out, the filmstrip lets its extra frames go")
    editor.zoomTimeline(to: 99)
    check(abs(timeline.visibleLength - VideoTimelineView.shortestView) < 0.01, "the timeline zooms in to 1.5 seconds at most")
    let tenSteps = (0..<10).reduce(0.0) { sum, _ in sum + 0.2 }
    check(VideoEditorFormat.rulerLabel(tenSteps, step: 0.2) == "0:02.0" && VideoEditorFormat.rulerLabel(59.96, step: 0.1) == "1:00.0"
          && VideoEditorFormat.rulerLabel(75, step: 15) == "1:15", "ruler labels round to their step (\(VideoEditorFormat.rulerLabel(tenSteps, step: 0.2)))")
    editor.zoomTimeline(to: 1)

    // Dragged edges snap to the playhead (where it was as the drag began) and to other edges; ⌘ drags freely.
    let keptCuts = editor.edit.cuts
    editor.setCuts([VideoCut(start: 1, end: 1.5)], finished: true)
    editor.seek(to: 2)
    if let snapCut = editor.edit.cuts.first {
        let film = VideoTimelineView.filmRect.midY
        let edge = timeline.convert(NSPoint(x: timeline.rect(of: snapCut).maxX - 2, y: film), to: nil)
        let near = timeline.convert(NSPoint(x: timeline.x(for: 2) + 3, y: film), to: nil)
        timeline.mouseDown(with: mouseEvent(.leftMouseDown, edge.x, edge.y, window: window))
        timeline.mouseDragged(with: mouseEvent(.leftMouseDragged, near.x, near.y, window: window))
        check(timeline.snapGuide == 2, "a cut's end dragged near the playhead shows where it snaps (\(timeline.snapGuide.map { "\($0)" } ?? "none"))")
        timeline.mouseUp(with: mouseEvent(.leftMouseUp, near.x, near.y, window: window))
        check(editor.edit.cuts.first?.end == 2 && timeline.snapGuide == nil, "it snaps onto the playhead (\(editor.edit.cuts.first?.end ?? 0))")
        editor.setCuts([VideoCut(start: 1, end: 1.5)], finished: true)
        editor.seek(to: 2)
        let free = timeline.convert(NSPoint(x: timeline.rect(of: editor.edit.cuts[0]).maxX - 2, y: film), to: nil)
        timeline.mouseDown(with: mouseEvent(.leftMouseDown, free.x, free.y, window: window, modifiers: .command))
        timeline.mouseDragged(with: mouseEvent(.leftMouseDragged, near.x, near.y, window: window, modifiers: .command))
        timeline.mouseUp(with: mouseEvent(.leftMouseUp, near.x, near.y, window: window, modifiers: .command))
        check(editor.edit.cuts.first.map { $0.end > 2.001 && abs($0.end - 2) < 0.05 } == true, "with ⌘ held it lands where it's dropped (\(editor.edit.cuts.first?.end ?? 0))")
        // Dragged onto another cut, a cut stays its own until dropped, then the two merge and that's saved.
        editor.setCuts([VideoCut(start: 0.5, end: 1), VideoCut(start: 2, end: 2.5)], finished: true)
        let grabStart = timeline.convert(NSPoint(x: timeline.rect(of: editor.edit.cuts[1]).minX + 2, y: film), to: nil)
        let onto = timeline.convert(NSPoint(x: timeline.x(for: 0.8), y: film), to: nil)
        timeline.mouseDown(with: mouseEvent(.leftMouseDown, grabStart.x, grabStart.y, window: window))
        timeline.mouseDragged(with: mouseEvent(.leftMouseDragged, onto.x, onto.y, window: window))
        check(timeline.cuts.count == 2 && editor.edit.cuts.count == 2, "while dragged against another, a cut stays its own")
        timeline.mouseUp(with: mouseEvent(.leftMouseUp, onto.x, onto.y, window: window))
        check(editor.edit.cuts.count == 1 && editor.edit.cuts.first.map { $0.start == 0.5 && $0.end == 2.5 } == true && library.edits[id]?.cuts == editor.edit.cuts,
              "dropped against another, the cuts merge and that's saved (\(editor.edit.cuts.map { "\($0.start)–\($0.end)" }))")
        // A press that doesn't move leaves a cut, a zoom or the trim where they are, even beside the playhead.
        editor.setCuts([VideoCut(start: 1.02, end: 1.5)], finished: true)
        editor.setZooms([VideoZoom(start: 2.5, end: 3.5)], finished: true)
        editor.seek(to: 1)
        let pressed = editor.edit
        for point in [NSPoint(x: timeline.x(for: 1.25), y: film), NSPoint(x: timeline.x(for: 3), y: VideoTimelineView.zoomRect.midY),
                      NSPoint(x: timeline.x(for: 0) - VideoTimelineView.handleWidth + 2, y: film)] {
            let at = timeline.convert(point, to: nil)
            timeline.mouseDown(with: mouseEvent(.leftMouseDown, at.x, at.y, window: window))
            timeline.mouseUp(with: mouseEvent(.leftMouseUp, at.x, at.y, window: window))
        }
        check(editor.edit.cuts == pressed.cuts && editor.edit.zooms == pressed.zooms && editor.edit.start == pressed.start,
              "pressing a cut, a zoom or a trim handle without moving changes nothing")
        editor.setZooms([], finished: true)
        // Moving a cut whole, whichever edge comes near the playhead snaps to it.
        editor.setCuts([VideoCut(start: 2, end: 2.5)], finished: true)
        editor.seek(to: 1)
        let body = timeline.convert(NSPoint(x: timeline.x(for: 2.25), y: film), to: nil)
        let shifted = timeline.convert(NSPoint(x: timeline.x(for: 2.25) - (timeline.x(for: 2) - timeline.x(for: 1)) + 3, y: film), to: nil)
        timeline.mouseDown(with: mouseEvent(.leftMouseDown, body.x, body.y, window: window))
        timeline.mouseDragged(with: mouseEvent(.leftMouseDragged, shifted.x, shifted.y, window: window))
        timeline.mouseUp(with: mouseEvent(.leftMouseUp, shifted.x, shifted.y, window: window))
        check(editor.edit.cuts.count == 1 && editor.edit.cuts.first.map { $0.start == 1 && abs($0.end - 1.5) < 0.0001 } == true,
              "a moved cut snaps its edge to the playhead (\(editor.edit.cuts.map { "\($0.start)–\($0.end)" }))")
    }
    // ↑ ↓ go from edge to edge, Home and End to the trim's ends.
    editor.setCuts([VideoCut(start: 1, end: 1.5)], finished: true)
    editor.seek(to: 0.5)
    _ = editor.handleKey(keyEvent("\u{F701}", code: 125, window: window))
    let firstEdge = editor.currentTime
    _ = editor.handleKey(keyEvent("\u{F701}", code: 125, window: window))
    let secondEdge = editor.currentTime
    _ = editor.handleKey(keyEvent("\u{F700}", code: 126, window: window))
    check(abs(firstEdge - 1) < 0.02 && abs(secondEdge - 1.5) < 0.02 && abs(editor.currentTime - 1) < 0.02,
          "↓ and ↑ go to the next and previous edge (\(firstEdge), \(secondEdge), \(editor.currentTime))")
    _ = editor.handleKey(keyEvent("\u{F72B}", code: 119, window: window))
    let atEnd = editor.currentTime
    _ = editor.handleKey(keyEvent("\u{F729}", code: 115, window: window))
    check(abs(atEnd - (editor.info?.duration ?? 4)) < 0.05 && editor.currentTime < 0.02, "End and Home go to the trim's ends (\(atEnd), \(editor.currentTime))")
    editor.setCuts(keptCuts, finished: true)

    // A click on the picture plays it, and another pauses it.
    if let stage = window.contentView?.descendant("video.stage"), let content = window.contentView {
        let middle = stage.convert(NSPoint(x: stage.bounds.midX, y: stage.bounds.midY), to: nil)
        check(content.hitTest(middle) === stage, "the picture takes clicks, not the frames shown in it")
        editor.seek(to: 0.5)
        stage.mouseDown(with: mouseEvent(.leftMouseDown, middle.x, middle.y, window: window))
        stage.mouseUp(with: mouseEvent(.leftMouseUp, middle.x, middle.y, window: window))
        check(editor.isPlaying, "a click on the picture plays it")
        stage.mouseDown(with: mouseEvent(.leftMouseDown, middle.x, middle.y, window: window))
        stage.mouseUp(with: mouseEvent(.leftMouseUp, middle.x, middle.y, window: window))
        check(!editor.isPlaying, "another click pauses it")
    } else { check(false, "the editor has a stage") }
    check(editor.exportSettings.framesPerSecond == 30, "a frame rate chosen stays when the zooms change")
    let reopened = VideoEditorWindowController(entryID: id, videoURL: source, edit: library.videoEdit(for: id), settings: TestEnv.settings)
    waitFor(20) { reopened.info != nil }
    check(reopened.edit.zooms == [] && reopened.edit.cuts == library.edits[id]?.cuts && reopened.edit.cuts.count == 1,
          "removed zooms stay removed and cuts stay when the recording opens again")
    reopened.close()

    // A recording made without events opens without zooms.
    let plainID = UUID()
    library.urls[plainID] = source
    let plain = VideoEditorWindowController(entryID: plainID, videoURL: source, edit: VideoEdit(), settings: TestEnv.settings)
    waitFor(20) { plain.info != nil }
    plain.show(.zoom)
    check(plain.edit.zooms == [] && plain.window?.contentView?.descendant("video.zoom.auto", as: ENButton.self)?.isEnabled == false,
          "a recording without click data opens without zooms and can't make them")
    // Without pointer or key data their lanes are left out, and the preview gets the room.
    plain.window?.contentView?.layoutSubtreeIfNeeded()
    let plainStage = plain.window?.contentView?.descendant("video.stage")?.frame.height ?? 0, plainWindow = plain.window?.frame.height ?? 0
    check(plain.timeline.hiddenLanes == [.masks, .pointer, .keys, .captions] && plain.timeline.pointerLane.height == 0 && plain.timeline.keysLane.height == 0
          && abs(plain.timeline.frame.height - (VideoTimelineView.height - 136)) < 0.5 && plain.timeline.microphoneLane.minY == VideoTimelineView.maskRect.minY,
          "a recording without masks, pointer or key data shows none of their lanes, and the sound lanes move up (\(plain.timeline.frame.height) pt)")
    // Nothing moves between its frames: it exports at its own 30 fps, and 60 is said to be no smoother.
    plain.show(.export)
    let plainNote = plain.window?.contentView?.descendant("video.export.fpsNote", as: NSTextField.self)
    check(plain.exportSettings.framesPerSecond == 30 && plainNote?.isHidden == true, "a plain recording exports at its own frame rate")
    plain.window?.contentView?.descendant("video.export.preset.0", as: VideoPresetButton.self)?.performClick(nil)
    check(plain.exportSettings == { var best = VideoExportSettings(); best.quality = .high; return best }(), "Best keeps a plain recording's 30 fps")
    plain.setZooms([VideoZoom(start: 1, end: 2, scale: 2, focus: CGPoint(x: 0.5, y: 0.5))], finished: true)
    check(plain.exportSettings.framesPerSecond == 60 && plain.window?.contentView?.descendant("video.export.preset.0", as: VideoPresetButton.self)?.isChosen == true,
          "after a zoom is added, Best exports at 60 fps")
    plain.window?.contentView?.descendant("video.export.fps", as: NSSegmentedControl.self).map { control in
        control.selectedSegment = (0..<control.segmentCount).first { control.label(forSegment: $0) == "60" } ?? 0
        _ = control.sendAction(control.action, to: control.target)
    }
    plain.setZooms([], finished: true)
    check(plain.exportSettings.framesPerSecond == 60 && plainNote?.isHidden == false && plainNote?.stringValue.contains("30") == true,
          "60 fps chosen for a plain recording says it won't be smoother (\(plainNote?.stringValue ?? ""))")
    plain.close()

    // A pointer and clicks recorded apart from the picture: the pointer is drawn from the start, and rings can be added.
    let apart = UUID()
    library.urls[apart] = source
    library.events[apart] = makeTestEvents(duration: 4, clicks: [(1, 240, 135)], pointer: true, pointerInVideo: false)
    let drawn = VideoEditorWindowController(entryID: apart, videoURL: source, edit: VideoEdit(), settings: TestEnv.settings)
    waitFor(20) { drawn.info != nil }
    drawn.show(.look)
    drawn.window?.contentView?.layoutSubtreeIfNeeded()
    let drawnStage = drawn.window?.contentView?.descendant("video.stage")?.frame.height ?? 0
    check(drawn.timeline.hiddenLanes == [.masks, .keys, .captions] && drawn.timeline.pointerLane.height > 0 && drawn.window?.frame.height == plainWindow && drawnStage < plainStage - 30,
          "a recording with a pointer apart from the picture shows its lane, so its preview is shorter than one without (\(drawnStage) < \(plainStage))")
    check(drawn.edit.cursor == VideoCursorStyle() && library.edits[apart]?.cursor == VideoCursorStyle(),
          "a pointer recorded apart from the picture is drawn when the recording first opens")
    let ringSwitch = drawn.window?.contentView?.descendant("video.clicks.show", as: NSSwitch.self)
    check(ringSwitch?.isHiddenOrHasHiddenAncestor == false && ringSwitch?.state == .off, "a recording whose clicks have no rings offers them, off")
    ringSwitch?.state = .on
    _ = ringSwitch.map { $0.sendAction($0.action, to: $0.target) }
    check(drawn.edit.clicks == VideoClickStyle(color: TestEnv.settings.recordingOptions.clickColor),
          "turning rings on rings the clicks in Recording Settings' click color")
    drawn.window?.contentView?.descendant("video.clicks.color.2", as: SwatchButton.self)?.performClick(nil)
    check(drawn.edit.clicks?.color == SettingsWindowController.clickColors[2].hex && library.edits[apart]?.clicks?.color == SettingsWindowController.clickColors[2].hex,
          "a swatch changes the rings' color")
    let content = drawn.window?.contentView
    let pulse = content?.descendant("video.pointer.pulse", as: NSButton.self), ending = content?.descendant("video.pointer.ending", as: NSPopUpButton.self)
    let sounds = content?.descendant("video.clicks.sound", as: NSButton.self)
    check(pulse?.isHiddenOrHasHiddenAncestor == false && pulse?.state == .on && ending?.titleOfSelectedItem == VideoPointerEnding.recorded.name
          && sounds?.isHiddenOrHasHiddenAncestor == false && sounds?.state == .off,
          "a drawn pointer shrinks on clicks and moves as recorded to the end, and click sounds are offered, off")
    pulse?.performClick(nil)
    ending?.selectItem(at: VideoPointerEnding.allCases.firstIndex(of: .loop) ?? 0)
    _ = ending.map { $0.sendAction($0.action, to: $0.target) }
    check(library.edits[apart]?.cursor.map { !$0.pulsesOnClick && $0.ending == .loop } == true, "the click shrink and the pointer's ending are saved")
    sounds?.performClick(nil)
    check(library.edits[apart]?.clickSounds == true && drawn.playerItemForTesting?.asset is AVComposition
          && (drawn.playerItemForTesting?.asset as? AVComposition)?.tracks(withMediaType: .audio).count == 3,
          "click sounds are saved and play in the preview on a track of their own")
    drawn.setClickSounds(false)
    check(library.edits[apart]?.clickSounds == false && (drawn.playerItemForTesting?.asset as? AVComposition)?.tracks(withMediaType: .audio).count == 2,
          "turning click sounds off takes their track out")
    let blurSlider = content?.descendant("video.motionBlur", as: NSSlider.self)
    check(blurSlider?.isHiddenOrHasHiddenAncestor == false && blurSlider?.doubleValue == 0.5 && drawn.edit.motionBlur == 0.5, "motion blur is offered, at half a frame")
    drawn.setMotionBlur(0)
    check(library.edits[apart]?.motionBlur == 0 && blurSlider?.doubleValue == 0, "turning motion blur off is saved")
    // Hiding the pointer for a part, on its own lane.
    if let window = drawn.window {
        let lane = drawn.timeline.pointerLane
        let point = drawn.timeline.convert(NSPoint(x: drawn.timeline.x(for: 2), y: lane.midY), to: nil)
        drawn.timeline.mouseDown(with: mouseEvent(.leftMouseDown, point.x, point.y, window: window))
        drawn.timeline.mouseUp(with: mouseEvent(.leftMouseUp, point.x, point.y, window: window))
        let hidden = library.edits[apart]?.pointerHides ?? []
        check(hidden.count == 1 && abs(hidden[0].start - 1) < 0.01 && abs(hidden[0].end - 3) < 0.01 && drawn.selectedPointerHideID == hidden.first?.id,
              "a click on the pointer lane hides the pointer for two seconds around it and chooses that part")
        check(drawn.handleKey(keyEvent("\u{7f}", code: 51, window: window)) && library.edits[apart]?.pointerHides.isEmpty == true,
              "⌫ shows the pointer there again")
    } else { check(false, "the pointer recording's editor has a window") }
    drawn.seek(to: 1.12)
    waitFor(10) { drawn.posterImageForTesting != nil && drawn.hasTimelineMediaForTesting }
    check(filmstripFilled(drawn.timeline), "the pointer recording's filmstrip fills its timeline once loaded")
    try snapshot(drawn, name: "video-editor-pointer")
    drawn.close()

    // Keys and rings chosen to show while recording but kept out of the picture are drawn from the first open.
    let keyed = UUID()
    library.urls[keyed] = source
    var keyEvents = makeTestEvents(duration: 4, clicks: [(1, 240, 135)], pointer: true, pointerInVideo: false)
    keyEvents.shows = .init(cursor: true, clicks: true, keys: true, camera: false)
    keyEvents.keys = [.init(t: 0.5, text: "⌘C"), .init(t: 2.5, text: "⌘V")]
    keyEvents.typing = [.init(t: 0.2, end: 0.9, keys: 4), .init(t: 1.2, end: 3.6, keys: 20)]
    library.events[keyed] = keyEvents
    let keysEditor = VideoEditorWindowController(entryID: keyed, videoURL: source, edit: VideoEdit(), settings: TestEnv.settings)
    waitFor(20) { keysEditor.info != nil }
    check(keysEditor.edit.keys == VideoKeysStyle() && keysEditor.edit.clicks == VideoClickStyle(color: TestEnv.settings.recordingOptions.clickColor)
          && library.edits[keyed]?.keys == VideoKeysStyle(), "keys and rings shown while recording, apart from the picture, are drawn when it first opens")
    keysEditor.show(.look)
    let keysContent = keysEditor.window?.contentView
    let keysSwitch = keysContent?.descendant("video.keys.show", as: NSSwitch.self)
    check(keysSwitch?.isHiddenOrHasHiddenAncestor == false && keysSwitch?.state == .on, "the Look tab shows the keys switch, on")
    keysContent?.descendant("video.keys.position", as: NSSegmentedControl.self).map { control in
        control.selectedSegment = VideoKeysStyle.Position.allCases.firstIndex(of: .top) ?? 1
        _ = control.sendAction(control.action, to: control.target)
    }
    check(library.edits[keyed]?.keys?.position == .top, "the keys' place is saved")
    let keyCards = keysEditor.timeline.keyCards
    check(keyCards.map(\.text) == ["⌘C", "⌘V"], "the keys lane shows each key card (\(keyCards.map(\.text)))")
    if let window = keysEditor.window, let first = keyCards.first {
        let rect = keysEditor.timeline.rect(of: first)
        let point = keysEditor.timeline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        keysEditor.timeline.mouseDown(with: mouseEvent(.leftMouseDown, point.x, point.y, window: window))
        keysEditor.timeline.mouseUp(with: mouseEvent(.leftMouseUp, point.x, point.y, window: window))
        check(library.edits[keyed]?.hiddenKeys == [0.5] && keysEditor.timeline.isHidden(first), "a click on a key card leaves it out of the video")
        keysEditor.timeline.mouseDown(with: mouseEvent(.leftMouseDown, point.x, point.y, window: window))
        keysEditor.timeline.mouseUp(with: mouseEvent(.leftMouseUp, point.x, point.y, window: window))
        check(library.edits[keyed]?.hiddenKeys == [], "another click puts it back")
    } else { check(false, "the keys recording's editor has a window and key cards") }
    keysEditor.show(.speed)
    let typingButton = keysContent?.descendant("video.speed.typing", as: ENButton.self)
    check(typingButton?.isHiddenOrHasHiddenAncestor == false && keysEditor.typingSpeeds.map { [$0.start, $0.end] } == [[0.2, 3.6]],
          "typing with short pauses runs together, and a run over 2 s is offered to speed up (\(keysEditor.typingSpeeds.map { [$0.start, $0.end] }))")
    typingButton?.performClick(nil)
    check(library.edits[keyed]?.speeds.map { [$0.start, $0.end, $0.rate] } == [[0.2, 3.6, 2]] && typingButton?.isHiddenOrHasHiddenAncestor == true,
          "Speed Up Typing plays it at 2×, and then has nothing left to offer")
    try snapshot(keysEditor, name: "video-editor-keys")
    keysEditor.close()

    // The default look applies when a recording first opens, and None chosen later stays.
    let defaults = TestEnv.settings.defaultVideoLook
    TestEnv.settings.defaultVideoLook = VideoLook.presets[3].look
    defer { TestEnv.settings.defaultVideoLook = defaults }
    let fresh = UUID()
    library.urls[fresh] = source
    let first = VideoEditorWindowController(entryID: fresh, videoURL: source, edit: VideoEdit(), settings: TestEnv.settings)
    waitFor(20) { first.info != nil }
    check(first.edit.look == VideoLook.presets[3].look && library.edits[fresh]?.look == VideoLook.presets[3].look, "a new recording opens with the default look")
    first.setLook(VideoLook())
    first.close()
    let again = VideoEditorWindowController(entryID: fresh, videoURL: source, edit: library.videoEdit(for: fresh), settings: TestEnv.settings)
    waitFor(20) { again.info != nil }
    check(again.edit.look == nil, "a recording set to None doesn't get the default look again")
    again.close()
}

/// Speed-ups: S speeds up from the playhead, the rate is chosen in the Speed tab, by double-click or from the menu,
/// edges drag, ⌫ removes, ⌘Z takes back, and the player and the export leave out the time saved.
private func videoEditorSpeedChecks(library: FakeRecordingLibrary, source: URL) throws {
    let id = UUID()
    library.urls[id] = source
    let editor = VideoEditorWindowController(entryID: id, videoURL: source, edit: VideoEdit(), settings: TestEnv.settings)
    let window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    defer { editor.close() }
    waitFor(20) { editor.info != nil && editor.hasTimelineMediaForTesting && editor.hasPosterForTesting }
    window.contentView?.layoutSubtreeIfNeeded()
    let timeline = editor.timeline
    let content = window.contentView
    func playing() -> Double { (editor.playerItemForTesting?.asset as? AVComposition)?.duration.seconds ?? 0 }
    func settle() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }

    editor.seek(to: 1)
    check(editor.handleKey(keyEvent("s", code: 1, window: window)) && editor.edit.speeds.count == 1, "S speeds up at the playhead")
    let speed = editor.edit.speeds.first
    check(speed.map { abs($0.start - 1) < 0.001 && abs($0.end - 3) < 0.001 && $0.rate == 2 } == true && library.edits[id]?.speeds == editor.edit.speeds,
          "a speed-up runs two seconds from the playhead at 2× and is saved")
    check(editor.selectedSpeedID == speed?.id && editor.timeline.selectedSpeed == speed?.id && editor.tab == .speed && timeline.speeds == editor.edit.speeds,
          "the speed-up is chosen, on the timeline, in the Speed tab")
    check(abs(playing() - 3) < 0.05 && abs(editor.edit.keptDuration(of: 4) - 3) < 0.001, "the player and the kept length play the part in half the time (\(playing()) s)")
    check(content?.descendant("video.speed.played", as: NSTextField.self)?.stringValue == L("Plays in %@ instead of %@", "00:01.0", "00:02.0")
          && content?.descendant("video.speed.summary", as: NSTextField.self)?.stringValue == L("1 speed-up makes the video %@ shorter.", "00:01.0"),
          "the Speed tab says how long the part now plays and what it saves")
    editor.seek(to: 1.5)
    _ = editor.handleKey(keyEvent("s", code: 1, window: window))
    check(editor.edit.speeds.count == 1 && editor.selectedSpeedID == speed?.id, "S inside a speed-up chooses it instead of stacking another")

    // The rate: the Speed tab's control, a double-click on the segment, the menu and VoiceOver.
    if let rate = content?.descendant("video.speed.rate", as: NSSegmentedControl.self) {
        rate.selectedSegment = 2
        _ = rate.sendAction(rate.action, to: rate.target)
        check(editor.edit.speeds.first?.rate == 4 && library.edits[id]?.speeds.first?.rate == 4 && abs(playing() - 2.5) < 0.05,
              "choosing 4× is saved and the player follows (\(playing()) s)")
    } else { check(false, "the Speed tab has a rate control") }
    if let current = editor.edit.speeds.first {
        let body = timeline.convert(NSPoint(x: timeline.rect(of: current).midX, y: VideoTimelineView.speedRect.midY), to: nil)
        timeline.mouseDown(with: mouseEvent(.leftMouseDown, body.x, body.y, window: window))
        timeline.mouseUp(with: mouseEvent(.leftMouseUp, body.x, body.y, window: window))
        timeline.mouseDown(with: mouseEvent(.leftMouseDown, body.x, body.y, window: window, clickCount: 2))
        timeline.mouseUp(with: mouseEvent(.leftMouseUp, body.x, body.y, window: window, clickCount: 2))
        check(editor.edit.speeds.first.map { $0.rate == 8 && $0.start == current.start && $0.end == current.end } == true,
              "a double-click on a speed-up goes on to the next rate")
        let menu = timeline.menu(for: mouseEvent(.rightMouseDown, body.x, body.y, window: window))
        let titles = menu?.items.map(\.title) ?? []
        check(titles.contains(VideoEditorFormat.zoomScale(1.5)) && titles.contains(L("Remove Speed-Up"))
              && menu?.items.first { $0.title == VideoEditorFormat.zoomScale(8) }?.state == .on, "a speed-up's menu offers the rates, its own checked (\(titles))")
        if let item = menu?.items.first(where: { $0.title == VideoEditorFormat.zoomScale(1.5) }), let index = menu?.index(of: item) {
            menu?.performActionForItem(at: index)
        }
        check(editor.edit.speeds.first?.rate == 1.5, "choosing a rate from the menu sets it")
        let element = (timeline.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }.first { $0.accessibilityRole() == .slider && $0.accessibilityLabel() == L("Speed-Up %@", "1.5×") }
        check(element?.accessibilityPerformIncrement() == true && editor.edit.speeds.first?.rate == 2, "VoiceOver steps a speed-up to the next rate")
    }

    // Edges drag, the whole speed-up moves, and the player is made again only once dropped.
    if let current = editor.edit.speeds.first {
        let lane = VideoTimelineView.speedRect.midY
        let item = editor.playerItemForTesting
        let edge = timeline.convert(NSPoint(x: timeline.rect(of: current).maxX - 2, y: lane), to: nil)
        let later = timeline.convert(NSPoint(x: timeline.x(for: 3.5), y: lane), to: nil)
        timeline.mouseDown(with: mouseEvent(.leftMouseDown, edge.x, edge.y, window: window))
        timeline.mouseDragged(with: mouseEvent(.leftMouseDragged, later.x, later.y, window: window))
        check(editor.playerItemForTesting === item && editor.edit.speeds.first.map { abs($0.end - 3.5) < 0.05 } == true,
              "while a speed-up's end is dragged, the edit follows and the player waits")
        timeline.mouseUp(with: mouseEvent(.leftMouseUp, later.x, later.y, window: window))
        check(editor.edit.speeds.first.map { abs($0.start - 1) < 0.001 && abs($0.end - 3.5) < 0.05 } == true && library.edits[id]?.speeds == editor.edit.speeds
              && editor.playerItemForTesting !== item && abs(playing() - (4 - 2.5 + 2.5 / 2)) < 0.06,
              "dropped, the longer speed-up is saved and plays (\(editor.edit.speeds.map { "\($0.start)–\($0.end)" }), \(playing()) s)")
        let body = timeline.convert(NSPoint(x: timeline.x(for: 2), y: lane), to: nil)
        let shifted = timeline.convert(NSPoint(x: timeline.x(for: 2.25), y: lane), to: nil)
        timeline.mouseDown(with: mouseEvent(.leftMouseDown, body.x, body.y, window: window, modifiers: .command))
        timeline.mouseDragged(with: mouseEvent(.leftMouseDragged, shifted.x, shifted.y, window: window, modifiers: .command))
        timeline.mouseUp(with: mouseEvent(.leftMouseUp, shifted.x, shifted.y, window: window, modifiers: .command))
        check(editor.edit.speeds.first.map { abs($0.start - 1.25) < 0.05 && abs(($0.end - $0.start) - 2.5) < 0.05 } == true,
              "dragging a speed-up moves it whole (\(editor.edit.speeds.map { "\($0.start)–\($0.end)" }))")
    }

    // A click on the empty speed lane adds one in the room there; ⌫ removes the chosen one, ⌘Z brings it back.
    let empty = timeline.convert(NSPoint(x: timeline.x(for: 0.4), y: VideoTimelineView.speedRect.midY), to: nil)
    settle()
    timeline.mouseDown(with: mouseEvent(.leftMouseDown, empty.x, empty.y, window: window))
    timeline.mouseUp(with: mouseEvent(.leftMouseUp, empty.x, empty.y, window: window))
    let second = editor.edit.speeds.first
    check(editor.edit.speeds.count == 2 && second.map { $0.start == 0 && $0.end <= editor.edit.speeds[1].start + 0.001 } == true && editor.selectedSpeedID == second?.id,
          "a click on the empty speed lane adds a speed-up that fits the room before the next (\(editor.edit.speeds.map { "\($0.start)–\($0.end)" }))")
    try snapshot(editor, name: "video-editor-speed")
    let beforeDelete = editor.edit
    settle()
    check(editor.handleKey(keyEvent("\u{7f}", code: 51, window: window)) && editor.edit.speeds.count == 1 && library.edits[id]?.speeds.count == 1
          && editor.selectedSpeedID == nil, "⌫ removes the chosen speed-up")
    settle()
    window.undoManager?.undo()
    check(editor.edit == beforeDelete && library.edits[id] == beforeDelete, "⌘Z brings the speed-up back")
    editor.selectSpeed(editor.edit.speeds.last?.id)
    check(editor.handleKey(keyEvent("\u{1b}", code: 53, window: window)) && editor.selectedSpeedID == nil && timeline.selectedSpeed == nil, "Esc lets the speed-up go")
    editor.selectSpeed(editor.edit.speeds.last?.id)
    editor.seek(to: 3.5)
    _ = editor.handleKey(keyEvent("x", code: 7, window: window))
    check(editor.selectedCutID != nil && editor.selectedSpeedID == nil && timeline.selectedSpeed == nil, "choosing a cut lets the speed-up go")
    editor.selectCut(nil)
    editor.setCuts([], finished: true)

    // The Trim button's menu sets the start and end at the playhead and resets them.
    let trim = editor.makeTrimMenu()
    let reset = trim.items.first { $0.identifier?.rawValue == "video.trim.reset" }
    check(trim.items.map(\.identifier?.rawValue).contains("video.trim.start") && trim.items.first { $0.identifier?.rawValue == "video.trim.end" }?.keyEquivalent == "o"
          && reset?.isEnabled == false, "the Trim menu offers Set Start (I), Set End (O) and Reset Trim, off while untrimmed")
    editor.seek(to: 0.5)
    if let start = trim.items.firstIndex(where: { $0.identifier?.rawValue == "video.trim.start" }) { trim.performActionForItem(at: start) }
    check(editor.edit.start == 0.5 && editor.makeTrimMenu().items.first { $0.identifier?.rawValue == "video.trim.reset" }?.isEnabled == true,
          "Set Start from the Trim menu trims at the playhead, and Reset Trim is then offered")
    editor.resetTrim()

    // The export plays the sped-up parts faster with the rest of the sound kept.
    editor.setSpeeds([VideoSpeed(start: 1, end: 3, rate: 2)], finished: true)
    let exportURL = TestEnv.temporary.appendingPathComponent("editor-exports/speed.mp4")
    var exported: URL?
    editor.setExportSettingsForTesting(VideoExportSettings())
    editor.export(to: exportURL) { exported = $0 }
    waitFor { exported != nil }
    let facts = try movieFacts(exportURL)
    check(abs(facts.duration - 3) < 0.1 && facts.audioTracks >= 1, "the exported video is as long as the sped-up edit, with sound (\(facts.duration) s)")
}

private final class Weak { weak var object: AnyObject?; init(_ object: AnyObject) { self.object = object } }

/// Writes a PNG of a view that isn't a window's content (a sheet's) for visual review.
private func viewSnapshot(_ view: NSView, name: String) throws {
    let rendered = renderedTestBitmap(of: view)
    check(rendered != nil, "\(name): snapshot contains rendered pixels")
    try rendered?.representation(using: .png, properties: [:])?.write(to: TestEnv.output.appendingPathComponent(name + ".png"))
}

private func memoryFootprint() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
}
