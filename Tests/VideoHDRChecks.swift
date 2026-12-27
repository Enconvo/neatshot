import AVFoundation
import Cocoa
import CoreImage
import VideoToolbox

/// Checks for recordings made at 120 fps and in HDR: the frame rates offered and exported, and an HDR recording
/// brought into standard range (keeping its white white) for the preview, the filmstrip, MP4 and GIF, or kept HDR in
/// an HEVC export.
func videoHDRChecks() throws {
    try videoFrameRateChecks()
    videoToneCurveChecks()
    let film = try makePQFilm()
    try videoHDRExportChecks(film)
    try videoHDREditorChecks(film)
}

// MARK: - Fixtures

/// PQ codes (10-bit video range) for about 26, 203 (the reference white) and 1000 nits, in three bands left to right.
private let bands: [UInt16] = [400, 573, 723]

/// 1 s of a 320 × 180 HDR recording at 10 fps, as Record in HDR writes it: HEVC Main 10, BT.2020 with the PQ curve.
private func makePQFilm() throws -> URL {
    let folder = TestEnv.temporary.appendingPathComponent("hdr", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("pq.mp4")
    try? FileManager.default.removeItem(at: url)
    let width = 320, height = 180
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String, AVVideoAverageBitRateKey: 4_000_000],
        AVVideoColorPropertiesKey: RecordingGeometry.hdrColorProperties
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    check(writer.startWriting(), "the HDR film writer starts")
    writer.startSession(atSourceTime: .zero)
    for index in 0..<10 {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        let luma = CVPixelBufferGetBaseAddressOfPlane(pixels, 0)!.assumingMemoryBound(to: UInt16.self)
        let row = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0) / 2
        // Ten bits at the top of each 16-bit sample.
        for y in 0..<height { for x in 0..<width { luma[y * row + x] = bands[min(2, x * 3 / width)] << 6 } }
        let chroma = CVPixelBufferGetBaseAddressOfPlane(pixels, 1)!.assumingMemoryBound(to: UInt16.self)
        chroma.update(repeating: 512 << 6, count: CVPixelBufferGetBytesPerRowOfPlane(pixels, 1) / 2 * CVPixelBufferGetHeightOfPlane(pixels, 1))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        CVBufferSetAttachment(pixels, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(pixels, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        CVBufferSetAttachment(pixels, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        let deadline = Date(timeIntervalSinceNow: 5)
        while !input.isReadyForMoreMediaData && Date() < deadline { usleep(1000) }
        adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 10))
    }
    input.markAsFinished()
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    finished.wait()
    check(writer.status == .completed, "the HDR film is written")
    return url
}

private final class HDRLibrary: RecordingLibrary {
    var urls: [UUID: URL] = [:]
    var edits: [UUID: VideoEdit] = [:]

    func addRecording(_ result: RecordingResult, title: String, sourceApp: String?) throws -> CaptureEntry {
        let json = #"{"id":"\#(UUID().uuidString)","title":"t","createdAt":0,"updatedAt":0,"pixelWidth":1,"pixelHeight":1,"recognizedText":""}"#
        return try JSONDecoder().decode(CaptureEntry.self, from: Data(json.utf8))
    }
    func videoURL(for id: UUID) -> URL? { urls[id] }
    func videoEdit(for id: UUID) -> VideoEdit { edits[id] ?? VideoEdit() }
    func setVideoEdit(_ edit: VideoEdit, for id: UUID) throws { edits[id] = edit }
    func recordingEvents(for id: UUID) -> RecordingEvents? { nil }
}

private struct HDRTimeout: Error {}

private func spinUntil(_ timeout: TimeInterval = 60, _ done: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !done() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
}

private func waiting<T>(_ work: @escaping () async throws -> T) throws -> T {
    var result: Result<T, Error>?
    Task { @MainActor in
        do { result = .success(try await work()) } catch { result = .failure(error) }
    }
    spinUntil { result != nil }
    guard let result else { throw HDRTimeout() }
    return try result.get()
}

/// The green level (0–255 sRGB) in the middle of each band of `image`.
private func levels(_ image: CGImage) -> [Int] {
    (0..<3).map { band in
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let x = (CGFloat(band) + 0.5) * CGFloat(image.width) / 3
        context.draw(image, in: CGRect(x: -x.rounded(.down), y: -CGFloat(image.height / 2), width: CGFloat(image.width), height: CGFloat(image.height)))
        return Int(pixel[1])
    }
}

/// Where a standard-range picture of the film should land: the dark band dark, the reference white white, 255 ±1 (not
/// the light gray Apple's own conversion makes of it), the highlight no darker.
private func standardRange(_ values: [Int]) -> Bool {
    values.count == 3 && values[0] > 60 && values[0] < 150 && values[1] >= 254 && values[2] >= values[1]
}

private func format(of url: URL) throws -> CMFormatDescription? {
    try waiting { try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first?.load(.formatDescriptions).first }
}

private func tag(_ format: CMFormatDescription?, _ key: CFString) -> String? {
    format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: key) as? String }
}

private func frame(of url: URL, at seconds: Double) throws -> CGImage {
    try waiting {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }
}

/// The linear values (reference white 1) in the middle of each band of the video's frame at `seconds`, read with all
/// ten bits as Core Image reads an HDR frame.
private func linearLevels(of url: URL, at seconds: Double) throws -> [Double] {
    let buffer: CVPixelBuffer? = try waiting {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: seconds, preferredTimescale: 600), duration: CMTime(seconds: 0.2, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
        reader.add(output)
        reader.startReading()
        return output.copyNextSampleBuffer().flatMap(CMSampleBufferGetImageBuffer)
    }
    guard let buffer else { return [] }
    let image = CIImage(cvPixelBuffer: buffer)
    return (0..<3).map { band in
        var pixel = [Float](repeating: 0, count: 4)
        let x = image.extent.minX + image.extent.width * (CGFloat(band) + 0.5) / 3
        VideoSceneCompositor.context.render(image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: x, y: image.extent.midY, width: 1, height: 1),
                                            format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        return Double(pixel[1])
    }
}

// MARK: - 120 fps

private func videoFrameRateChecks() throws {
    check(VideoExportSettings.frameRates(recorded: 120) == [120, 60, 30, 15] && VideoExportSettings.frameRates(recorded: 60) == [60, 30, 15]
          && VideoExportSettings.frameRates(recorded: 30) == [60, 30, 15], "120 fps is offered only for a recording made at 120")
    check(VideoExportSettings.frameRate(recorded: 120, moves: false) == 60 && VideoExportSettings.frameRate(recorded: 120, moves: true) == 60,
          "a 120 fps recording exports at 60 unless 120 is chosen")

    let previous = RecordingServices.library
    let library = HDRLibrary()
    RecordingServices.library = library
    defer { RecordingServices.library = previous }
    let source = try makeTestVideo(name: "fps-120", seconds: 1, fps: 120, size: CGSize(width: 320, height: 180), audio: [])
    let id = UUID()
    library.urls[id] = source
    let editor = VideoEditorWindowController(entryID: id, videoURL: source, edit: VideoEdit(), settings: TestEnv.settings)
    editor.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    defer { editor.close() }
    spinUntil(20) { editor.info != nil }
    editor.show(.export)
    guard let control = editor.window?.contentView?.descendant("video.export.fps", as: NSSegmentedControl.self) else {
        return check(false, "the export tab has its frame rates")
    }
    let labels = (0..<control.segmentCount).map { control.label(forSegment: $0) ?? "" }
    check(abs((editor.info?.framesPerSecond ?? 0) - 120) < 1 && labels == ["120", "60", "30", "15"] && editor.exportSettings.framesPerSecond == 60
          && control.selectedSegment == 1, "a 120 fps recording offers 120 and starts at 60 (\(labels), \(editor.exportSettings.framesPerSecond))")
    control.selectedSegment = 0
    _ = control.sendAction(control.action, to: control.target)
    check(editor.exportSettings.framesPerSecond == 120, "120 fps can be chosen")
    var exported: Result<URL, Error>?
    let output = TestEnv.temporary.appendingPathComponent("hdr/fps-120-export.mp4")
    VideoExport.mp4(from: source, settings: editor.exportSettings, to: output) { exported = $0 }
    spinUntil { exported != nil }
    let rate = try waiting { try await AVURLAsset(url: output).loadTracks(withMediaType: .video).first?.load(.nominalFrameRate) } ?? 0
    check((try? exported?.get()) == output && abs(rate - 120) < 2, "the export is made at 120 fps (\(rate))")
    let gif = editor.window?.contentView?.descendant("video.export.format", as: NSSegmentedControl.self)
    gif?.selectedSegment = 1
    gif.map { _ = $0.sendAction($0.action, to: $0.target) }
    check(!control.isEnabled(forSegment: 0) && !control.isEnabled(forSegment: 1) && control.isEnabled(forSegment: 2) && editor.exportSettings.framesPerSecond <= 30,
          "a GIF can't be 120 or 60 fps")

    let thirty = try makeTestVideo(name: "fps-30", seconds: 1, fps: 30, size: CGSize(width: 320, height: 180), audio: [])
    let other = UUID()
    library.urls[other] = thirty
    let plain = VideoEditorWindowController(entryID: other, videoURL: thirty, edit: VideoEdit(), settings: TestEnv.settings)
    plain.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    defer { plain.close() }
    spinUntil(20) { plain.info != nil }
    plain.show(.export)
    let rates = plain.window?.contentView?.descendant("video.export.fps", as: NSSegmentedControl.self)
    check(rates.map { control in (0..<control.segmentCount).map { control.label(forSegment: $0) ?? "" } } == ["60", "30", "15"],
          "a 30 fps recording isn't offered 120")
}

// MARK: - HDR

private func videoToneCurveChecks() {
    let values = stride(from: 0.0, through: Double(VideoHDR.headroom) + 1, by: 0.05).map { VideoHDR.toneMapped(CGFloat($0)) }
    check(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 } && values.allSatisfy { $0 >= 0 && $0 <= 1 }, "the tone curve rises, and stays in range")
    check(VideoHDR.toneMapped(0.5) == 0.5 && VideoHDR.toneMapped(VideoHDR.knee) == VideoHDR.knee && VideoHDR.toneMapped(VideoHDR.headroom) > 0.9999,
          "colors below the knee stay as they are, and the brightest reach white")
    let white = VideoHDR.toneMapped(1), encoded = (1.055 * pow(white, 1 / 2.4) - 0.055) * 255
    check(encoded >= 254, "the reference white (203 nits) stays white: 255 ±1 (\(encoded))")
    let highlight = VideoHDR.toneMapped(1000.0 / 203)
    check(highlight > white && highlight < 1 && VideoHDR.toneMapped(4000.0 / 203) > highlight,
          "a 1000-nit highlight lands above the white and short of clipping (\(highlight))")
    let slope = (VideoHDR.toneMapped(VideoHDR.knee + 0.00001) - VideoHDR.knee) / 0.00001
    check(abs(slope - 1) < 0.01, "the curve bends smoothly at the knee (\(slope))")
}

private func videoHDRExportChecks(_ film: URL) throws {
    let info = try waiting { try await VideoExport.info(of: film) }
    let standard = try makeTestVideo(name: "hdr-sdr", seconds: 1, fps: 10, size: CGSize(width: 320, height: 180), audio: [])
    let standardInfo = try waiting { try await VideoExport.info(of: standard) }
    check(info.isHDR && !standardInfo.isHDR, "an HDR recording is told from a standard one")
    let source = try linearLevels(of: film, at: 0.5)
    check(source.count == 3 && source[0] > 0.08 && source[0] < 0.2 && abs(source[1] - 1) < 0.08 && source[2] > 3.5,
          "Core Image reads the film's reference white at 1 and its highlight above (\(source))")

    let output = TestEnv.temporary.appendingPathComponent("hdr", isDirectory: true)
    let mp4 = output.appendingPathComponent("standard.mp4")
    var result: Result<URL, Error>?
    VideoExport.mp4(from: film, to: mp4) { result = $0 }
    spinUntil { result != nil }
    if case .failure(let error)? = result { print("NOTE: the standard-range export failed: \(error)") }
    let made = try format(of: mp4)
    check((try? result?.get()) == mp4 && made.map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_H264
          && tag(made, kCMFormatDescriptionExtension_TransferFunction) == (kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
          && tag(made, kCMFormatDescriptionExtension_ColorPrimaries) == (kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String),
          "an HDR recording exports as H.264 in standard range, tagged Rec. 709 (\(String(describing: tag(made, kCMFormatDescriptionExtension_TransferFunction))))")
    let shown = levels(try frame(of: mp4, at: 0.5))
    check(standardRange(shown), "the standard-range MP4 keeps the white white and the highlight within it (\(shown))")

    var looked = VideoEdit()
    looked.look = VideoLook()
    looked.look?.padding = 0.1
    let padded = output.appendingPathComponent("standard-look.mp4")
    var lookResult: Result<URL, Error>?
    VideoExport.mp4(from: film, edit: looked, to: padded) { lookResult = $0 }
    spinUntil { lookResult != nil }
    check((try? lookResult?.get()) == padded, "an HDR recording with a look exports")

    var keeping = VideoExportSettings()
    keeping.keepsHDR = true
    let hdr = output.appendingPathComponent("hdr.mp4")
    var hdrResult: Result<URL, Error>?
    VideoExport.mp4(from: film, settings: keeping, to: hdr) { hdrResult = $0 }
    spinUntil { hdrResult != nil }
    if case .failure(let error)? = hdrResult { print("NOTE: the HDR export failed: \(error)") }
    let kept = try format(of: hdr)
    check((try? hdrResult?.get()) == hdr && kept.map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_HEVC
          && (kept.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int }) == 10
          && tag(kept, kCMFormatDescriptionExtension_TransferFunction) == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
          && tag(kept, kCMFormatDescriptionExtension_ColorPrimaries) == (kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String),
          "Keep HDR exports HEVC Main 10, tagged BT.2020 and PQ")
    let bright = try linearLevels(of: hdr, at: 0.5)
    check(bright.count == 3 && abs(bright[0] - source[0]) < 0.04 && abs(bright[1] - source[1]) < 0.1 && abs(bright[2] - source[2]) < 0.6,
          "the HDR export keeps the recording's levels, highlight and all (\(bright))")
    var asH264 = keeping
    asH264.codec = .h264
    let forced = output.appendingPathComponent("hdr-h264.mp4")
    var forcedResult: Result<URL, Error>?
    VideoExport.mp4(from: film, settings: asH264, to: forced) { forcedResult = $0 }
    spinUntil { forcedResult != nil }
    let forcedFormat = try format(of: forced)
    check((try? forcedResult?.get()) == forced && forcedFormat.map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_HEVC,
          "HDR is always HEVC")

    let gif = output.appendingPathComponent("standard.gif")
    var gifResult: Result<URL, Error>?
    VideoExport.gif(from: film, framesPerSecond: 10, to: gif) { gifResult = $0 }
    spinUntil { gifResult != nil }
    guard (try? gifResult?.get()) == gif, let images = CGImageSourceCreateWithURL(gif as CFURL, nil),
          let picture = CGImageSourceCreateImageAtIndex(images, 5, nil) else { return check(false, "an HDR recording exports a GIF") }
    let gifShown = levels(picture)
    check(standardRange(gifShown), "the GIF is in standard range, white kept white (\(gifShown))")
}

private func videoHDREditorChecks(_ film: URL) throws {
    let previous = RecordingServices.library
    let library = HDRLibrary()
    RecordingServices.library = library
    defer { RecordingServices.library = previous }
    let id = UUID()
    library.urls[id] = film
    let editor = VideoEditorWindowController(entryID: id, videoURL: film, edit: VideoEdit(), settings: TestEnv.settings)
    let window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    defer { editor.close() }
    spinUntil(20) { editor.info != nil && editor.hasTimelineMediaForTesting }
    let composition = editor.playerItemForTesting?.videoComposition
    check(editor.info?.isHDR == true && composition?.customVideoCompositorClass == VideoSceneToneMappingCompositor.self
          && composition?.colorTransferFunction == nil, "the preview plays an HDR recording in standard range, brought there by its own compositor")
    editor.seek(to: 0.5)
    spinUntil(10) { editor.posterImageForTesting != nil }
    let poster = editor.posterImageForTesting.map(levels) ?? []
    check(standardRange(poster), "the paused frame is in standard range, white kept white (\(poster))")
    let strip = editor.timeline.frames.first.map(levels) ?? []
    check(standardRange(strip), "so is the filmstrip (\(strip))")

    editor.show(.export)
    let content = window.contentView!
    content.layoutSubtreeIfNeeded()
    guard let box = content.descendant("video.export.hdr", as: NSButton.self) else { return check(false, "the export tab offers Keep HDR") }
    check(!box.isHiddenOrHasHiddenAncestor && box.state == .off && !editor.exportSettings.keepsHDR, "an HDR recording's export offers Keep HDR, off")
    box.performClick(nil)
    let codec = content.descendant("video.export.codec", as: NSSegmentedControl.self)
    check(editor.exportSettings.keepsHDR && editor.exportSettings.codec == .hevc && codec?.selectedSegment == 1 && codec?.isEnabled(forSegment: 0) == false,
          "Keep HDR exports HEVC")
    try snapshot(editor, name: "video-editor-hdr-export")
    box.performClick(nil)
    check(!editor.exportSettings.keepsHDR && codec?.isEnabled(forSegment: 0) == true, "turned off, H.264 can be chosen again")

    // A standard recording has no such choice.
    let standard = try makeTestVideo(name: "hdr-none", seconds: 1, fps: 10, size: CGSize(width: 320, height: 180), audio: [])
    let other = UUID()
    library.urls[other] = standard
    let plain = VideoEditorWindowController(entryID: other, videoURL: standard, edit: VideoEdit(), settings: TestEnv.settings)
    plain.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    defer { plain.close() }
    spinUntil(20) { plain.info != nil }
    plain.show(.export)
    check(plain.window?.contentView?.descendant("video.export.hdr", as: NSButton.self)?.isHiddenOrHasHiddenAncestor == true,
          "a standard recording's export doesn't offer Keep HDR")
}
