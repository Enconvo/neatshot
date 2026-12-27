import AVFoundation
import Cocoa
import ImageIO

/// Checks for what the video editor draws: the cuts' time map, zooms made from clicks, the camera, the look's canvas,
/// and that exported files show them.
func videoSceneChecks() throws {
    videoSceneModelChecks()
    try videoPointerChecks()
    videoMotionBlurChecks()
    videoSharpnessChecks()
    videoKeysChecks()
    try videoSceneExportChecks()
}

// MARK: - Fixtures

/// Events for a recording of `size` points: left clicks at the given times and points, and the pointer resting at each
/// click when `pointer` is on.
func makeTestEvents(duration: Double, size: CGSize = CGSize(width: 960, height: 540), clicks: [(t: Double, x: Double, y: Double)],
                    pointer: Bool = false, pointerInVideo: Bool = true, clicksInVideo: Bool = false) -> RecordingEvents {
    let source = RecordingEvents.Source(kind: .display, frame: .init(x: 0, y: 0, width: size.width, height: size.height), scale: 1,
                                        videoSize: .init(width: size.width, height: size.height), displayID: 1)
    var events = RecordingEvents(duration: duration, framesPerSecond: 30, source: source,
                                 inVideo: .init(cursor: pointerInVideo, clicks: clicksInVideo, keys: false, camera: false))
    events.clicks = clicks.map { RecordingEvents.Click(t: $0.t, x: $0.x, y: $0.y, button: .left, end: $0.t + 0.1, count: 1) }
    if pointer {
        events.cursor = [RecordingEvents.CursorSample(t: 0, x: size.width / 2, y: size.height / 2)]
            + clicks.map { RecordingEvents.CursorSample(t: max(0, $0.t - 0.3), x: $0.x, y: $0.y) }
    }
    return events
}

/// Writes a silent MP4 whose frames are four solid quarters: green top left, red top right, blue bottom left, white
/// bottom right. What a zoom shows is then plain from the colors.
func makeQuarterVideo(name: String, seconds: Double = 2, fps: Int = 30, size: CGSize = CGSize(width: 640, height: 360)) throws -> URL {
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
    check(writer.startWriting(), "the quarter test video writer starts")
    writer.startSession(atSourceTime: .zero)
    let half = CGSize(width: size.width / 2, height: size.height / 2)
    // Core Graphics counts from the bottom: the top quarters are the upper half of the context.
    let quarters: [(CGRect, CGColor)] = [
        (CGRect(origin: CGPoint(x: 0, y: half.height), size: half), CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)),
        (CGRect(origin: CGPoint(x: half.width, y: half.height), size: half), CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)),
        (CGRect(origin: .zero, size: half), CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)),
        (CGRect(origin: CGPoint(x: half.width, y: 0), size: half), CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ]
    for frame in 0..<Int(seconds * Double(fps)) {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        for (rect, color) in quarters { context.setFillColor(color); context.fill(rect) }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        let deadline = Date(timeIntervalSinceNow: 5)
        while !video.isReadyForMoreMediaData && Date() < deadline { usleep(1000) }
        adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
    }
    video.markAsFinished()
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    finished.wait()
    check(writer.status == .completed, "the quarter test video \(name) is written")
    return url
}

/// The movie's frame at `seconds`, exactly.
func movieFrame(_ url: URL, at seconds: Double) -> CGImage? {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    var image: CGImage?, done = false
    generator.generateCGImageAsynchronously(for: CMTime(seconds: seconds, preferredTimescale: 6000)) { result, _, _ in
        DispatchQueue.main.async { image = result; done = true }
    }
    let deadline = Date(timeIntervalSinceNow: 20)
    while !done && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    return image
}

/// The color of one pixel, in fractions of the width and height from the top left, as 0–255 sRGB.
func pixelColor(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> (r: Int, g: Int, b: Int) {
    let point = CGRect(x: min(CGFloat(image.width - 1), (x * CGFloat(image.width)).rounded(.down)),
                       y: min(CGFloat(image.height - 1), (y * CGFloat(image.height)).rounded(.down)), width: 1, height: 1)
    var pixel = [UInt8](repeating: 0, count: 4)
    guard let one = image.cropping(to: point),
          let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (0, 0, 0) }
    context.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
}

private func isGreen(_ color: (r: Int, g: Int, b: Int)) -> Bool { color.g > 170 && color.r < 90 && color.b < 90 }
private func isRed(_ color: (r: Int, g: Int, b: Int)) -> Bool { color.r > 170 && color.g < 90 && color.b < 90 }

private func waitForResult(_ start: (@escaping (Result<URL, Error>) -> Void) -> Void) -> Result<URL, Error>? {
    var result: Result<URL, Error>?
    start { result = $0 }
    let deadline = Date(timeIntervalSinceNow: 60)
    while result == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    return result
}

private func movieInfo(_ url: URL) -> (duration: Double, size: CGSize, frames: Int, audioTracks: Int)? {
    var facts: (Double, CGSize, Int, Int)?
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        defer { done.signal() }
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, let video = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await video.load(.naturalSize), let audio = try? await asset.loadTracks(withMediaType: .audio),
              let reader = try? AVAssetReader(asset: asset) else { return }
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var frames = 0
        while let sample = output.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(sample) }
        facts = (duration, size, frames, audio.count)
    }
    done.wait()
    return facts.map { (duration: $0.0, size: $0.1, frames: $0.2, audioTracks: $0.3) }
}

// MARK: - Model

private func videoSceneModelChecks() {
    // Cuts and the time map.
    var edit = VideoEdit(start: 1, end: 9)
    edit.cuts = [VideoCut(start: 6, end: 6.5), VideoCut(start: 3, end: 4)]
    let map = VideoTimeMap(edit: edit, duration: 10)
    check(map.parts == [1...3, 4...6, 6.5...9] && abs(map.duration - 6.5) < 0.0001, "cuts split the kept part in time order (\(map.parts))")
    check(abs(map.sourceTime(at: 2.5) - 4.5) < 0.0001 && abs(map.outputTime(at: 5) - 3) < 0.0001, "times map across a cut both ways")
    check(abs(map.outputTime(at: 3.5) - 2) < 0.0001 && !map.contains(3.5) && map.contains(5), "a moment that is cut maps to where the video goes on")
    check(abs(edit.keptDuration(of: 10) - 6.5) < 0.0001 && !edit.isIdentity, "the kept duration leaves the cuts out")
    var overlapping = VideoEdit()
    overlapping.cuts = [VideoCut(start: 2, end: 4), VideoCut(start: 3, end: 5), VideoCut(start: 11, end: 12)]
    let merged = overlapping.clamped(duration: 10)
    check(VideoTimeMap(edit: merged, duration: 10).parts == [0...2, 5...10], "overlapping cuts merge and cuts past the end are dropped")
    var everything = VideoEdit()
    everything.cuts = [VideoCut(start: 0, end: 10)]
    check(VideoTimeMap(edit: everything, duration: 10).duration > 0, "cutting everything still leaves a frame")

    // Speed-ups play their part faster: the time map shrinks it, both ways, and with cuts and the trim.
    var fast = VideoEdit()
    fast.speeds = [VideoSpeed(start: 1, end: 3, rate: 4)]
    let fastMap = VideoTimeMap(edit: fast, duration: 4)
    check(fastMap.parts == [0...1, 1...3, 3...4] && fastMap.rates == [1, 4, 1] && abs(fastMap.duration - 2.5) < 1e-9,
          "a speed-up splits the recording and plays its part 4 times faster (\(fastMap.parts), \(fastMap.duration) s)")
    check(abs(fastMap.sourceTime(at: 1.25) - 2) < 1e-9 && abs(fastMap.outputTime(at: 2) - 1.25) < 1e-9 && abs(fastMap.outputTime(at: 3.5) - 2) < 1e-9
          && fastMap.rate(at: 2) == 4 && fastMap.rate(at: 3.5) == 1, "times map through a speed-up both ways")
    check(abs(fast.keptDuration(of: 4) - 2.5) < 1e-9 && !fast.isIdentity, "the kept duration counts sped-up time")
    fast.cuts = [VideoCut(start: 0.5, end: 1.5)]
    fast.end = 3.5
    let mixed = VideoTimeMap(edit: fast, duration: 4)
    check(mixed.parts == [0...0.5, 1.5...3, 3...3.5] && mixed.rates == [1, 4, 1] && abs(mixed.duration - 1.375) < 1e-9,
          "a speed-up partly cut and trimmed keeps only its kept part (\(mixed.parts), \(mixed.duration) s)")
    var nearEdges = VideoEdit()
    nearEdges.speeds = [VideoSpeed(start: 0.004, end: 3.995, rate: 2)]
    let edges = VideoTimeMap(edit: nearEdges, duration: 4)
    check(edges.parts == [0...4] && edges.rates == [2], "slivers at a speed-up's ends join it rather than making parts of their own (\(edges.parts))")
    let squeezed = VideoSpeed.normalized([VideoSpeed(start: 2, end: 4, rate: 99), VideoSpeed(start: 1, end: 3, rate: .nan)], duration: 10)
    check(squeezed.map(\.start) == [1, 3] && squeezed.map(\.end) == [3, 4] && squeezed.map(\.rate) == [VideoSpeed.defaultRate, VideoSpeed.rateRange.upperBound],
          "overlapping speed-ups are put in order and apart, and their rates kept sane (\(squeezed.map { "\($0.start)–\($0.end) \($0.rate)×" }))")

    // Older edits read with the new parts empty; newer ones keep everything.
    let old = try? JSONDecoder().decode(VideoEdit.self, from: Data(#"{"start":1.5,"mutesMicrophone":true,"mutesSystemAudio":false}"#.utf8))
    check(old == VideoEdit(start: 1.5, end: nil, mutesMicrophone: true, mutesSystemAudio: false) && old?.zooms == nil && old?.cuts.isEmpty == true,
          "an edit saved before zooms reads with no zooms, cuts or look")
    var full = VideoEdit(start: 0.5, end: 3)
    full.cuts = [VideoCut(start: 1, end: 1.5)]
    full.zooms = [VideoZoom(start: 1, end: 3, scale: 2.5, focus: CGPoint(x: 0.2, y: 0.7)), VideoZoom(start: 4, end: 6, isAutomatic: true)]
    full.look = VideoLook.presets[1].look
    full.cursor = VideoCursorStyle()
    full.clicks = VideoClickStyle(color: "#10AEFF")
    full.speeds = [VideoSpeed(start: 1.5, end: 2.5, rate: 8)]
    let reread = (try? JSONEncoder().encode(full)).flatMap { try? JSONDecoder().decode(VideoEdit.self, from: $0) }
    check(reread == full, "an edit with cuts, zooms, a look, a pointer, click rings and speed-ups survives saving")
    check(old?.speeds.isEmpty == true && (try? JSONDecoder().decode(VideoEdit.self, from: Data(#"{"start":1,"speeds":[{"start":"x"}]}"#.utf8)))?.speeds.isEmpty == true,
          "old edits have no speed-ups, and damaged ones are dropped")
    let badRing = try? JSONDecoder().decode(VideoEdit.self, from: Data(#"{"clicks":{"color":"plaid"}}"#.utf8))
    check(badRing?.clicks == VideoClickStyle() && old?.clicks == nil, "click rings with an unknown color read as the default color; old edits have none")
    let damaged = try? JSONDecoder().decode(VideoEdit.self, from: Data(#"{"start":1,"zooms":"x","look":{"padding":"wide"},"cuts":[{"start":"a"}]}"#.utf8))
    check(damaged?.start == 1 && damaged?.zooms == nil && damaged?.cuts.isEmpty == true, "a damaged part of an edit is dropped, not the whole edit")

    // Zooms from clicks.
    let events = makeTestEvents(duration: 12, clicks: [(2, 240, 135), (3, 260, 150), (10, 720, 405)])
    let zooms = VideoZoom.automatic(from: events, duration: 12)
    check(zooms.count == 2 && zooms.allSatisfy(\.isAutomatic), "clicks close together share a zoom (\(zooms.count) zooms)")
    if zooms.count == 2 {
        check(abs(zooms[0].start - 1.15) < 0.001 && abs(zooms[0].end - 4.7) < 0.001, "a zoom starts before its first click and holds after the last (\(zooms[0].start)–\(zooms[0].end))")
        check(zooms.allSatisfy { $0.scale == VideoZoom.automaticScales.upperBound }, "clicks close together zoom in gently (\(zooms.map(\.scale)))")
        let clicked = VideoCamera(zooms: zooms, pointer: nil)
        check(clicked.state(at: 1.76).scale == zooms[0].scale && clicked.state(at: 1.7).scale < zooms[0].scale,
              "a zoom from clicks is fully in a quarter second before its first click, not after it")
        let smooth = VideoZoom.automatic(from: events, duration: 12, motion: .smooth)
        check(smooth.first.map { abs($0.start - 0.75) < 0.001 && VideoCamera(zooms: smooth, pointer: nil, motion: .smooth).state(at: 1.76).scale == $0.scale } == true,
              "a slower motion starts zooming in earlier, to be in as soon before the click")
        check(zooms[0].focus.map { abs($0.x - 250.0 / 960) < 0.001 && abs($0.y - 142.5 / 540) < 0.001 } == true, "without a recorded pointer a zoom aims at its clicks")
        check(abs(zooms[1].end - 11.7) < 0.001 && zooms[1].focus.map { abs($0.x - 0.75) < 0.001 && abs($0.y - 0.75) < 0.001 } == true, "the last zoom ends inside the recording")
    }
    let spread = VideoZoom.automatic(from: makeTestEvents(duration: 12, clicks: [(2, 96, 270), (3, 576, 270)]), duration: 12)
    check(spread.count == 1 && spread[0].scale == VideoZoom.automaticScales.lowerBound, "clicks spread out zoom in less, to keep them all in view")
    let followed = VideoZoom.automatic(from: makeTestEvents(duration: 12, clicks: [(2, 240, 135)], pointer: true), duration: 12)
    check(followed.count == 1 && followed[0].focus == nil, "with a recorded pointer a zoom follows it")
    check(VideoZoom.automatic(from: makeTestEvents(duration: 12, clicks: [(20, 10, 10), (5, 5000, 10)]), duration: 12).isEmpty,
          "clicks outside the recording make no zoom")
    let overlappingZooms = VideoZoom.normalized([VideoZoom(start: 1, end: 4), VideoZoom(start: 3, end: 3.1, scale: 99), VideoZoom(start: -2, end: .nan)], duration: 5)
    check(overlappingZooms.count == 2 && overlappingZooms[1].start >= overlappingZooms[0].end && overlappingZooms[1].scale == VideoZoom.scales.upperBound
          && overlappingZooms[1].end - overlappingZooms[1].start >= VideoZoom.minimumLength - 0.0001, "zooms are kept apart, long enough and in range")

    // The camera.
    let zoom = VideoZoom(start: 2, end: 6, scale: 2, focus: CGPoint(x: 0.25, y: 0.25))
    let camera = VideoCamera(zooms: [zoom], pointer: nil)
    check(camera.state(at: 1) == .still && camera.state(at: 7) == .still, "the camera is still outside zooms")
    check(camera.state(at: 4).scale == 2 && camera.state(at: 4).focus == CGPoint(x: 0.25, y: 0.25), "the camera holds the zoom's level and point")
    check(abs(camera.state(at: 2.3).scale - 2.squareRoot()) < 0.001,
          "halfway through zooming in the camera is halfway in proportion, √(1 × 2) (\(camera.state(at: 2.3).scale))")
    check(abs(camera.state(at: 2.6).scale - 2) < 0.000_001 && camera.state(at: 2.59).scale < 2, "a zoom moves in over 0.6 s by default")
    let ramp = stride(from: 2.0, through: 2.6, by: 0.02).map { camera.state(at: $0).scale }
    check(zip(ramp, ramp.dropFirst()).allSatisfy { $0 <= $1 + 0.000_001 }, "zooming in never backs off")
    let first = ramp[1] - ramp[0], middle = ramp[15] - ramp[14]
    check(first < middle / 4, "the zoom starts gently (\(first) vs \(middle))")
    check([0.05, 0.2, 0.4].allSatisfy { abs(camera.state(at: 2 + $0).scale - camera.state(at: 6 - $0).scale) < 0.000_001 },
          "zooming out mirrors zooming in")
    let slow = VideoCamera(zooms: [zoom], pointer: nil, motion: .smooth)
    check(abs(slow.state(at: 2.5).scale - 2.squareRoot()) < 0.001 && slow.state(at: 2.9).scale < 2 && slow.state(at: 3.01).scale == 2,
          "Smooth moves in over a second")
    let instantZoom = VideoZoom(start: 2, end: 6, scale: 2, motion: .instant)
    let instant = VideoCamera(zooms: [instantZoom], pointer: nil, motion: .smooth)
    check(stride(from: 1.5, through: 6.5, by: 0.01).allSatisfy { [1, 2].contains(instant.state(at: $0).scale) }
          && instant.state(at: 2.01).scale == 2 && instant.state(at: 5.99).scale == 2 && instant.state(at: 6.01) == .still,
          "an Instant zoom cuts in and out with no level in between, whatever the other zooms do")
    // Changing how zooms move keeps a zoom from clicks in by the same moment before its click; hand-made ones stay put.
    if let made = zooms.first {
        let quicker = made.moving(.instant, default: .focused, firstClick: 2)
        let slower = made.moving(.smooth, default: .focused, firstClick: nil)
        check(quicker.motion == .instant && abs(quicker.start - 1.75) < 0.001 && abs(slower.start - 0.75) < 0.001
              && made.moving(.smooth, default: .focused, firstClick: 2, earliest: 1).start == 1 && abs(slower.moving(nil, default: .focused, firstClick: 2).start - made.start) < 0.001,
              "a zoom from clicks starts later when it moves faster and earlier when slower, not before the zoom ahead of it (\(quicker.start), \(slower.start))")
    }
    check(zoom.moving(.smooth, default: .focused, firstClick: 3).start == 2, "a zoom added by hand keeps its start when its motion changes")
    check(VideoCameraState(scale: 2, focus: CGPoint(x: 0.25, y: 0.25)).visible == CGRect(x: 0, y: 0, width: 0.5, height: 0.5),
          "a zoom shows the part around its point")
    check(VideoCameraState(scale: 2, focus: CGPoint(x: 0.95, y: 0.5)).visible.maxX == 1, "near an edge the camera stops at the edge")
    // A zoom whose start is cut eases in where the video goes on, rather than starting zoomed in.
    var cutZoom = VideoEdit()
    cutZoom.zooms = [VideoZoom(start: 1, end: 3, scale: 2, focus: CGPoint(x: 0.5, y: 0.5))]
    cutZoom.cuts = [VideoCut(start: 0.5, end: 1.5)]
    let cutCamera = VideoSceneRenderer(edit: cutZoom, sourceSize: CGSize(width: 1920, height: 1080), duration: 4, events: nil).camera
    check(cutCamera.state(at: 1.5).scale < 1.01 && cutCamera.state(at: 1.8).scale > 1.05 && abs(cutCamera.state(at: 2.1).scale - 2) < 0.01,
          "a zoom cut at its start eases in after the cut (\(cutCamera.state(at: 1.5).scale), \(cutCamera.state(at: 2.1).scale))")
    let pathEvents = makeTestEvents(duration: 4, clicks: [(1, 240, 135), (3, 720, 405)], pointer: true)
    let pathCache = VideoPointerPathCache(events: pathEvents, duration: 4)
    var following = VideoEdit()
    following.zooms = [VideoZoom(start: 0.5, end: 3.5, scale: 2)]
    let cached = VideoSceneRenderer(edit: following, sourceSize: CGSize(width: 1920, height: 1080), duration: 4, events: pathEvents, paths: pathCache)
    let fresh = VideoSceneRenderer(edit: following, sourceSize: CGSize(width: 1920, height: 1080), duration: 4, events: pathEvents)
    check([1.0, 2.0, 3.0].allSatisfy { cached.camera.state(at: $0) == fresh.camera.state(at: $0) }
          && pathCache.path(smoothing: 0.35).map { $0.position(at: 2) } == VideoPointerPath(events: pathEvents, duration: 4, smoothing: 0.35)?.position(at: 2),
          "paths made once for a recording follow the pointer as paths made each time do")
    check(VideoCameraState(scale: 1.0000001, focus: CGPoint(x: 0.9, y: 0.1)).anchor.x.isFinite, "a barely started zoom has a sane anchor")
    let joined = VideoCamera(zooms: [VideoZoom(start: 2, end: 4, focus: CGPoint(x: 0.2, y: 0.2)), VideoZoom(start: 4.3, end: 6, focus: CGPoint(x: 0.8, y: 0.8))], pointer: nil)
    check(joined.state(at: 4.15).scale == 2, "zooms close together pass from one to the next without zooming out")
    check(joined.state(at: 4.15).focus.x > 0.2 && joined.state(at: 4.15).focus.x < 0.8, "between joined zooms the camera moves across")
    let apart = VideoCamera(zooms: [VideoZoom(start: 2, end: 4), VideoZoom(start: 5, end: 7)], pointer: nil)
    check(apart.state(at: 4.5) == .still, "zooms far apart zoom out in between")
    let pointer = VideoPointerPath(events: makeTestEvents(duration: 4, clicks: [(2, 720, 405)], pointer: true), duration: 4, smoothing: 0.2)
    let moving = VideoCamera(zooms: [VideoZoom(start: 1, end: 4)], pointer: pointer)
    check(moving.state(at: 3.5).focus.x > 0.7, "a zoom without a point follows the pointer (\(moving.state(at: 3.5).focus))")
    check(VideoCamera(zooms: [VideoZoom(start: 1, end: 4)], pointer: nil).state(at: 2.5).focus == CGPoint(x: 0.5, y: 0.5),
          "without a recorded pointer such a zoom aims at the middle")
    // Following, the camera rests while the pointer moves about near the middle of the view, and goes after it once it
    // nears an edge.
    var wandering = makeTestEvents(duration: 7, clicks: [], pointer: true)
    wandering.cursor = [(0, 480, 270), (1.5, 520, 290), (2.5, 450, 250), (3, 480, 270), (4, 860, 270), (7, 860, 270)]
        .map { RecordingEvents.CursorSample(t: $0.0, x: $0.1, y: $0.2) }
    if let path = VideoPointerPath(events: wandering, duration: 7, smoothing: 0.15) {
        let resting = VideoCamera(zooms: [VideoZoom(start: 0.5, end: 6.5, scale: 2)], pointer: path)
        let held = resting.state(at: 1.2).focus
        check(stride(from: 1.2, through: 3.2, by: 0.1).allSatisfy { resting.state(at: $0).focus == held },
              "the camera holds still while the pointer moves near the middle of the view")
        check(resting.state(at: 4.2).focus.x > held.x + 0.05 && abs(resting.state(at: 6).focus.x - 0.75) < 0.01,
              "once the pointer nears an edge the camera goes after it, up to the picture's edge (\(resting.state(at: 4.2).focus), \(resting.state(at: 6).focus))")
    } else { check(false, "a wandering pointer makes a path") }

    // The look's canvas and the export size.
    let source = CGSize(width: 1920, height: 1080)
    check(VideoSceneLayout.canvasSize(source: source, look: VideoLook()) == source, "Auto keeps the recording's shape")
    check(VideoSceneLayout.canvasSize(source: source, look: VideoLook(aspect: .vertical)) == CGSize(width: 1080, height: 1920), "9:16 stands the canvas up")
    check(VideoSceneLayout.canvasSize(source: source, look: VideoLook(aspect: .square)) == CGSize(width: 1080, height: 1080), "1:1 is square")
    check(VideoSceneLayout.canvasSize(source: source, look: VideoLook(aspect: .standard)) == CGSize(width: 1440, height: 1080), "4:3 keeps the short side")
    let padded = VideoSceneLayout(source: source, canvas: CGSize(width: 1080, height: 1080), look: VideoLook(aspect: .square, padding: 0.1))
    check(abs(padded.content.width - 864) < 0.5 && abs(padded.content.height - 486) < 0.5 && abs(padded.content.midY - 540) < 0.5,
          "padding insets the video, centered (\(padded.content))")
    check(VideoExport.outputSize(source: source, look: VideoLook(aspect: .square), resolution: .hd720) == CGSize(width: 720, height: 720),
          "the export size follows the canvas")
    let renderer = VideoSceneRenderer(edit: VideoEdit(), sourceSize: source, duration: 10, events: nil)
    var styled = VideoEdit()
    styled.look = VideoLook.presets[1].look
    check(renderer.isPlain && !VideoSceneRenderer(edit: styled, sourceSize: source, duration: 10, events: nil).isPlain, "only an edit with a look or zooms draws its frames")
    var drawn = VideoEdit()
    drawn.cursor = VideoCursorStyle()
    check(!VideoSceneRenderer(edit: drawn, sourceSize: source, duration: 4, events: makeTestEvents(duration: 4, clicks: [(1, 10, 10)], pointer: true)).drawsPointer,
          "a pointer already in the video isn't drawn again")
    check(VideoSceneRenderer(edit: drawn, sourceSize: source, duration: 4, events: makeTestEvents(duration: 4, clicks: [(1, 10, 10)], pointer: true, pointerInVideo: false)).drawsPointer,
          "a pointer recorded apart is drawn")

    // Click rings: drawn only for clicks the picture doesn't already ring, growing and fading in half a second.
    var ringed = VideoEdit()
    ringed.clicks = VideoClickStyle()
    let clickEvents = makeTestEvents(duration: 4, clicks: [(1, 480, 270)])
    check(!VideoSceneRenderer(edit: ringed, sourceSize: source, duration: 4, events: makeTestEvents(duration: 4, clicks: [(1, 480, 270)], clicksInVideo: true)).drawsClicks
          && !VideoSceneRenderer(edit: VideoEdit(), sourceSize: source, duration: 4, events: clickEvents).drawsClicks
          && !VideoSceneRenderer(edit: ringed, sourceSize: source, duration: 4, events: makeTestEvents(duration: 4, clicks: [])).drawsClicks,
          "rings are drawn only when asked for, for clicks the picture has no rings for")
    let rings = VideoSceneRenderer(edit: ringed, sourceSize: source, duration: 4, events: clickEvents)
    check(rings.drawsClicks && !rings.isPlain, "rings drawn at the clicks change the picture")
    let black = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: source))
    let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    func ringFrame(_ time: TimeInterval) -> CGImage? {
        context.createCGImage(rings.image(for: black, at: time, canvas: source), from: CGRect(origin: .zero, size: source))
    }
    // The click is at the middle of a 960-point screen recorded at 1920 pixels: 0.145 s in, the ring is 43 pixels out.
    if let early = ringFrame(1.145), let late = ringFrame(1.6), let before = ringFrame(0.9) {
        let edge = pixelColor(early, (960 + 43) / 1920, 0.5), middle = pixelColor(early, 0.5, 0.5)
        check(edge.r > 200 && edge.g > 150 && edge.b < 80, "a click's ring is drawn in its color around the click (\(edge))")
        check(middle.r > 20 && middle.r < 90 && middle.b < 20, "the ring is lightly filled (\(middle))")
        let gone = [pixelColor(late, (960 + 43) / 1920, 0.5), pixelColor(late, (960 + 56) / 1920, 0.5), pixelColor(before, (960 + 43) / 1920, 0.5)]
        check(gone.allSatisfy { $0.r < 10 && $0.g < 10 }, "the ring isn't there before the click or half a second after (\(gone))")
    } else { check(false, "frames with click rings can be drawn") }
    // Sped up 4×, a ring still takes half a second of the video; a click cut away rings nowhere.
    var hurried = ringed
    hurried.speeds = [VideoSpeed(start: 0.5, end: 3.5, rate: 4)]
    let quick = VideoSceneRenderer(edit: hurried, sourceSize: source, duration: 4, events: clickEvents)
    var cutAway = ringed
    cutAway.cuts = [VideoCut(start: 0.8, end: 1.5)]
    let skipped = VideoSceneRenderer(edit: cutAway, sourceSize: source, duration: 4, events: clickEvents)
    if let sped = context.createCGImage(quick.image(for: black, at: 1 + 0.145 * 4, canvas: source), from: CGRect(origin: .zero, size: source)),
       let after = context.createCGImage(skipped.image(for: black, at: 1.6, canvas: source), from: CGRect(origin: .zero, size: source)) {
        let edge = pixelColor(sped, (960 + 43) / 1920, 0.5), blank = pixelColor(after, (960 + 30) / 1920, 0.5)
        check(edge.r > 200 && edge.g > 150, "in a 4× part the ring grows over the same time of the video, not of the recording (\(edge))")
        check(!skipped.drawsClicks && blank.r < 10, "a click in a cut part gets no ring (\(blank))")
    } else { check(false, "frames with sped-up click rings can be drawn") }
}

// MARK: - Export

private func videoSceneExportChecks() throws {
    let output = TestEnv.temporary.appendingPathComponent("scene-exports", isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let quarters = try makeQuarterVideo(name: "quarters")
    check(movieFrame(quarters, at: 1).map { isGreen(pixelColor($0, 0.25, 0.25)) && isRed(pixelColor($0, 0.75, 0.25)) } == true,
          "the quarter video has green top left and red top right")

    // A zoom on the green quarter fills the frame with it while it holds (1.1–1.4 s), and not before.
    var zoomed = VideoEdit()
    zoomed.zooms = [VideoZoom(start: 0.5, end: 2, scale: 2, focus: CGPoint(x: 0.25, y: 0.25))]
    let zoomURL = output.appendingPathComponent("zoom.mp4")
    let zoomResult = waitForResult { VideoExport.mp4(from: quarters, edit: zoomed, to: zoomURL, completion: $0) }
    if case .failure(let error)? = zoomResult { print("NOTE: zoom export failed: \(error)") }
    check((try? zoomResult?.get()) == zoomURL, "the zoomed MP4 export succeeds")
    let zoomInfo = movieInfo(zoomURL)
    check(zoomInfo.map { $0.size == CGSize(width: 640, height: 360) && abs($0.duration - 2) < 0.1 } == true, "a zoom keeps the size and length")
    if let before = movieFrame(zoomURL, at: 0.2), let held = movieFrame(zoomURL, at: 1.25) {
        check(isRed(pixelColor(before, 0.75, 0.25)), "before the zoom the whole picture shows (\(pixelColor(before, 0.75, 0.25)))")
        let corners = [(0.05, 0.05), (0.95, 0.05), (0.05, 0.95), (0.95, 0.95), (0.5, 0.5)].map { pixelColor(held, $0.0, $0.1) }
        check(corners.allSatisfy(isGreen), "while the zoom holds its quarter fills the picture (\(corners))")
    } else { check(false, "the zoomed export's frames can be read") }

    // A square canvas with a solid background and padding.
    var squared = VideoEdit()
    squared.look = VideoLook(background: "#FF00FF", aspect: .square, padding: 0.1)
    let squareURL = output.appendingPathComponent("square.mp4")
    let squareResult = waitForResult { VideoExport.mp4(from: quarters, edit: squared, to: squareURL, completion: $0) }
    check((try? squareResult?.get()) == squareURL, "the square MP4 export succeeds")
    check(movieInfo(squareURL)?.size == CGSize(width: 360, height: 360), "a 1:1 look exports a square video (\(movieInfo(squareURL)?.size ?? .zero))")
    if let frame = movieFrame(squareURL, at: 1) {
        let corner = pixelColor(frame, 0.02, 0.02)
        check(corner.r > 200 && corner.b > 200 && corner.g < 70, "the background fills the canvas around the video (\(corner))")
        // The video is 288 × 162 in the middle: its top-left quarter's middle is at 108, 139.5.
        check(isGreen(pixelColor(frame, 108.0 / 360, 139.5 / 360)), "the video sits inside the padding (\(pixelColor(frame, 108.0 / 360, 139.5 / 360)))")
    } else { check(false, "the square export's frame can be read") }

    // Trim and cut: 0.5–3.5 without 1.5–2.5 is two seconds, with the sound cut the same way.
    let ramp = try makeTestVideo(name: "scene-cut", seconds: 4, size: CGSize(width: 320, height: 180), audio: [.microphone])
    var cut = VideoEdit(start: 0.5, end: 3.5)
    cut.cuts = [VideoCut(start: 1.5, end: 2.5)]
    let cutURL = output.appendingPathComponent("cut.mp4")
    let cutResult = waitForResult { VideoExport.mp4(from: ramp, edit: cut, to: cutURL, completion: $0) }
    check((try? cutResult?.get()) == cutURL, "the cut MP4 export succeeds")
    let cutInfo = movieInfo(cutURL)
    check(cutInfo.map { abs($0.duration - 2) < 0.1 && abs($0.frames - 60) <= 2 && $0.audioTracks == 1 } == true,
          "trims and cuts leave the kept seconds (\(cutInfo.map { "\($0.duration) s, \($0.frames) frames" } ?? "unreadable"))")
    if let before = movieFrame(cutURL, at: 0.9), let after = movieFrame(cutURL, at: 1.1) {
        // The red channel ramps with the recording's time: across the cut it jumps by the second left out.
        let jump = pixelColor(after, 0.5, 0.1).r - pixelColor(before, 0.5, 0.1).r
        check(jump > 40, "the cut part is left out of the picture (red jumps by \(jump))")
    } else { check(false, "the cut export's frames can be read") }
    let cutGIF = output.appendingPathComponent("cut.gif")
    _ = waitForResult { VideoExport.gif(from: ramp, edit: cut, framesPerSecond: 10, to: cutGIF, completion: $0) }
    let gifSource = CGImageSourceCreateWithURL(cutGIF as CFURL, nil)
    check(gifSource.map { CGImageSourceGetCount($0) } == 20, "a GIF leaves the cut out too (\(gifSource.map { CGImageSourceGetCount($0) } ?? -1) frames)")

    // A speed-up: 1–3 s at 4× makes the four seconds two and a half, with the sound kept in step.
    var sped = VideoEdit()
    sped.speeds = [VideoSpeed(start: 1, end: 3, rate: 4)]
    let spedURL = output.appendingPathComponent("sped.mp4")
    let spedResult = waitForResult { VideoExport.mp4(from: ramp, edit: sped, to: spedURL, completion: $0) }
    if case .failure(let error)? = spedResult { print("NOTE: sped-up export failed: \(error)") }
    check((try? spedResult?.get()) == spedURL, "the sped-up MP4 export succeeds")
    let spedInfo = movieInfo(spedURL)
    check(spedInfo.map { abs($0.duration - 2.5) < 0.1 && abs($0.frames - 75) <= 3 && $0.audioTracks == 1 } == true,
          "a sped-up part takes a quarter of its time (\(spedInfo.map { "\($0.duration) s, \($0.frames) frames, \($0.audioTracks) audio" } ?? "unreadable"))")
    if let output = movieFrame(spedURL, at: 1.25), let recorded = movieFrame(ramp, at: 2), let after = movieFrame(spedURL, at: 2.25), let later = movieFrame(ramp, at: 3.75) {
        let shown = [pixelColor(output, 0.5, 0.1).r - pixelColor(recorded, 0.5, 0.1).r, pixelColor(after, 0.5, 0.1).r - pixelColor(later, 0.5, 0.1).r]
        check(shown.allSatisfy { abs($0) < 12 }, "the sped-up video shows the recording's moments where the time map puts them (red differs by \(shown))")
    } else { check(false, "the sped-up export's frames can be read") }
    let spedGIF = output.appendingPathComponent("sped.gif")
    _ = waitForResult { VideoExport.gif(from: ramp, edit: sped, framesPerSecond: 10, to: spedGIF, completion: $0) }
    let spedGIFCount = CGImageSourceCreateWithURL(spedGIF as CFURL, nil).map { CGImageSourceGetCount($0) } ?? -1
    check(spedGIFCount == 25, "a GIF plays the sped-up part fast too (\(spedGIFCount) frames)")

    // A GIF draws the look as the video does.
    let squareGIF = output.appendingPathComponent("square.gif")
    _ = waitForResult { VideoExport.gif(from: quarters, edit: squared, framesPerSecond: 5, to: squareGIF, completion: $0) }
    let gifFrame = CGImageSourceCreateWithURL(squareGIF as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    check(gifFrame.map { $0.width == 360 && $0.height == 360 && isGreen(pixelColor($0, 108.0 / 360, 139.5 / 360)) } == true, "a GIF has the square canvas and the video in it")
    let zoomGIF = output.appendingPathComponent("zoom.gif")
    _ = waitForResult { VideoExport.gif(from: quarters, edit: zoomed, framesPerSecond: 5, to: zoomGIF, completion: $0) }
    // Frame 6 is 1.2 s in, while the zoom holds (1.1–1.4 s).
    let zoomGIFFrame = CGImageSourceCreateWithURL(zoomGIF as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 6, nil) }
    check(zoomGIFFrame.map { isGreen(pixelColor($0, 0.95, 0.95)) } == true, "a GIF zooms as the video does")
}
