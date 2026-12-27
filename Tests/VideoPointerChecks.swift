import AVFoundation
import Cocoa
import ImageIO
import UniformTypeIdentifiers

/// The recorded pointer as the editor draws it: NeatShot's glyph for each standard shape, the recorded image for any
/// other, nothing where it was hidden, and changes too brief to see skipped.
func videoPointerChecks() throws {
    let kinds = ["arrow", "iBeam", "iBeamVertical", "crosshair", "pointingHand", "openHand", "closedHand", "resizeLeftRight", "resizeUpDown"]
    let glyphs = kinds.compactMap { VideoPointerGlyph.glyph(for: $0) }
    check(glyphs.count == kinds.count && VideoPointerGlyph.glyph(for: "contextualMenu") == nil && VideoPointerGlyph.glyph(for: nil) == nil,
          "NeatShot draws the standard pointer shapes itself, and only those")
    check(glyphs.allSatisfy { $0.hotSpot.x > 0 && $0.hotSpot.y > 0 && $0.hotSpot.x < $0.image.extent.width && $0.hotSpot.y < $0.image.extent.height },
          "each drawn pointer's hot spot is inside it")

    let custom = squarePNG(pixels: 32)
    let shapes: [Int: (kind: String?, size: CGSize, hotSpot: CGPoint, png: Data?)] = [
        1: ("arrow", CGSize(width: 17, height: 23), CGPoint(x: 4, y: 4), nil),
        2: ("iBeam", CGSize(width: 9, height: 18), CGPoint(x: 4, y: 9), nil),
        3: ("pointingHand", CGSize(width: 17, height: 20), CGPoint(x: 6, y: 1), nil),
        4: (nil, CGSize(width: 16, height: 16), CGPoint(x: 8, y: 8), custom),
        5: (nil, CGSize(width: 16, height: 16), CGPoint(x: 8, y: 8), Data("not a picture".utf8))
    ]
    let timeline = VideoPointerShapes(changes: [(0.2, 1), (1, 2), (2, 3), (2.03, 2), (3, nil), (3.5, 4), (4, 5), (5, 9)], shapes: shapes)
    func hotSpot(_ time: TimeInterval) -> CGPoint? { timeline.glyph(at: time)?.hotSpot }
    check(hotSpot(0) == VideoPointerGlyph.arrow?.hotSpot && hotSpot(0.5) == VideoPointerGlyph.arrow?.hotSpot,
          "the first recorded shape shows from the start")
    check(hotSpot(1.5) == VideoPointerGlyph.iBeam?.hotSpot && hotSpot(2.01) == VideoPointerGlyph.iBeam?.hotSpot,
          "over text the pointer is the text cursor, and a shape shown for under 0.08 s is skipped")
    check(timeline.glyph(at: 3.2) == nil, "a hidden pointer isn't drawn")
    let recorded = timeline.glyph(at: 3.7)
    check(recorded.map { $0.pixelsPerPoint == 2 && $0.hotSpot == CGPoint(x: 16, y: 16) && $0.image.extent.width == 32 } == true,
          "a shape NeatShot has no drawing for is drawn from its recorded image, at its size and hot spot")
    check(hotSpot(4.5) == VideoPointerGlyph.arrow?.hotSpot && hotSpot(5.5) == VideoPointerGlyph.arrow?.hotSpot,
          "a recorded image that can't be read, or a shape that wasn't saved, shows as the arrow")

    // As events.json has them.
    var events = makeTestEvents(duration: 4, clicks: [], pointer: true, pointerInVideo: false)
    events.cursorShapes = [
        .init(id: 0, kind: .iBeam, size: .init(width: 9, height: 18), hotspot: .init(x: 4, y: 9), image: ""),
        .init(id: 1, kind: .contextualMenu, size: .init(width: 16, height: 16), hotspot: .init(x: 8, y: 8), image: custom.base64EncodedString())
    ]
    events.cursorChanges = [.init(t: 0, shape: 0), .init(t: 1, shape: nil), .init(t: 2, shape: 1)]
    let recordedShapes = VideoPointerShapes(events: events)
    check(recordedShapes.glyph(at: 0.5)?.hotSpot == VideoPointerGlyph.iBeam?.hotSpot && recordedShapes.glyph(at: 1.5) == nil
          && recordedShapes.glyph(at: 2.5).map { $0.pixelsPerPoint == 2 && $0.image.extent.width == 32 } == true,
          "a recording's shapes draw as its events say: a known kind as NeatShot draws it, hidden, then a recorded image")
    check(VideoPointerShapes(events: makeTestEvents(duration: 4, clicks: [], pointer: true)).glyph(at: 1)?.hotSpot == VideoPointerGlyph.arrow?.hotSpot,
          "a recording from before shapes were logged shows the arrow")
    check(VideoEdit.asRecorded(events)?.cursor == VideoCursorStyle() && VideoEdit.asRecorded(events)?.isIdentity == false
          && VideoEdit.asRecorded(events, showsPointer: false)?.isIdentity == true
          && VideoEdit.asRecorded(makeTestEvents(duration: 4, clicks: [], pointer: true)) == nil,
          "a recording that left the pointer out starts with it drawn, so it's drawn wherever it's handed out unedited")
    var enlarged = events
    enlarged.source.cursorScale = 2.5
    check(VideoEdit.asRecorded(enlarged)?.cursor?.size == 2.5 && VideoCursorStyle(recorded: events).size == 1.5, "a pointer made bigger in Accessibility settings starts at that size")
    check(VideoPointerShapes(changes: [], shapes: [:]).glyph(at: 3)?.hotSpot == VideoPointerGlyph.arrow?.hotSpot,
          "a recording that logged no shapes shows the arrow throughout")

    try writeGlyphSheet(glyphs, name: "video-pointer-glyphs")
    try videoPointerMotionChecks()
}

/// How the drawn pointer moves: without trailing the recorded one, onto each click, without a hand's tremor, shrinking
/// as it clicks and going back to its start, or holding still, as the video ends; and the click sound.
private func videoPointerMotionChecks() throws {
    func events(duration: Double, clicks: [(t: Double, x: Double, y: Double)] = [], _ position: (Double) -> (Double, Double)) -> RecordingEvents {
        var events = makeTestEvents(duration: duration, clicks: clicks, pointer: true, pointerInVideo: false)
        events.cursor = stride(from: 0.0, through: duration, by: 1 / 60).map { t in
            let (x, y) = position(t)
            return RecordingEvents.CursorSample(t: t, x: x, y: y)
        }
        return events
    }
    let style = VideoCursorStyle()
    let smoothing = 0.03 + 0.25 * style.smoothing
    // A steady sweep: a spring run one way trails it by about its speed times the smoothing (46 points here).
    let sweep = events(duration: 3) { (100 + 300 * $0, 270) }
    if let path = VideoPointerPath(events: sweep, duration: 3, smoothing: smoothing) {
        check(abs(path.position(at: 1.5).x - 550.0 / 960) < 2.0 / 960 && abs(path.position(at: 1.5).y - 0.5) < 0.001,
              "the smoothed pointer keeps up with a steady move instead of trailing it (\((path.position(at: 1.5).x - 550.0 / 960) * 960) points)")
    } else { check(false, "a sweeping pointer makes a path") }
    // A jump onto a button and a click there: smoothing alone would land the click halfway.
    let jump = events(duration: 3, clicks: [(1, 500, 400)]) { $0 < 1 ? (100, 100) : (500, 400) }
    if let path = VideoPointerPath(events: jump, duration: 3, smoothing: smoothing) {
        let landed = path.position(at: 1)
        check(abs(landed.x - 500.0 / 960) < 0.003 && abs(landed.y - 400.0 / 540) < 0.003, "the drawn pointer is on the click's spot as it clicks (\(landed))")
    } else { check(false, "a jumping pointer makes a path") }
    // A hand's tremor: a point or so back and forth.
    let tremor = (0..<60).map { (index: Int) -> RecordingEvents.CursorSample in
        let x: Double = index % 2 == 0 ? 480.8 : 479.2, y: Double = index % 3 == 0 ? 270.6 : 270
        return RecordingEvents.CursorSample(t: Double(index) / 60, x: x, y: y)
    }
    let steadied = VideoPointerPath.steadied(tremor)
    check(steadied.count == 1 && VideoPointerPath.steadied(Array(tremor[0..<2]) + [RecordingEvents.CursorSample(t: 0.04, x: 484, y: 270)]).count == 2,
          "a tremor under 2 points is taken out (\(steadied.count) of 60 samples kept), and a real move is kept")
    var shaking = events(duration: 1) { _ in (480, 270) }
    shaking.cursor = tremor
    if let path = VideoPointerPath(events: shaking, duration: 1, smoothing: smoothing) {
        let xs = stride(from: 0.1, through: 0.9, by: 0.01).map { path.position(at: $0).x * 960 }
        check(xs.max()! - xs.min()! < 0.01, "a trembling pointer is drawn still (\(xs.max()! - xs.min()!) points)")
        check(path.restingTime(at: 0.9) > 0.1, "a trembling pointer counts as resting")
    } else { check(false, "a trembling pointer makes a path") }

    // Clicks shrink the pointer for a moment.
    let clicked = events(duration: 4, clicks: [(1, 480, 270)]) { _ in (480, 270) }
    var edit = VideoEdit()
    edit.cursor = style
    let renderer = VideoSceneRenderer(edit: edit, sourceSize: CGSize(width: 1920, height: 1080), duration: 4, events: clicked)
    check(renderer.pointerPulse(at: 0.99) == 1 && abs((renderer.pointerPulse(at: 1.036) ?? 0) - VideoCursorStyle.pulseScale) < 0.001
          && (renderer.pointerPulse(at: 1.08) ?? 0) > VideoCursorStyle.pulseScale && (renderer.pointerPulse(at: 1.08) ?? 1) < 1 && renderer.pointerPulse(at: 1.13) == 1,
          "a click shrinks the pointer to 85% and back within 0.12 s")
    edit.cursor?.pulsesOnClick = false
    check(VideoSceneRenderer(edit: edit, sourceSize: CGSize(width: 1920, height: 1080), duration: 4, events: clicked).pointerPulse(at: 1.036) == 1,
          "with Shrink on Click off a click leaves the pointer's size alone")

    // Hidden parts.
    let hides = VideoPointerHide.normalized([VideoPointerHide(start: 2, end: 2.1), VideoPointerHide(start: 1, end: 1.5), VideoPointerHide(start: 1.2, end: 3)], duration: 4)
    check(hides.map { "\($0.start)–\($0.end)" } == ["1.0–1.5", "1.5–3.0", "3.0–3.3"], "hidden parts are kept apart and long enough (\(hides.map { "\($0.start)–\($0.end)" }))")
    check(VideoPointerHide.visibility(hides, at: 1.2) == 0 && VideoPointerHide.visibility(hides, at: 1.5) == 0 && VideoPointerHide.visibility(hides, at: 0.5) == 1
          && (0.01..<0.99).contains(VideoPointerHide.visibility(hides, at: 0.93)) && (0.01..<0.99).contains(VideoPointerHide.visibility(hides, at: 3.37)),
          "the pointer is hidden in a hidden part, fading out just before it and back in just after")

    // The pointer's ending.
    let circling = events(duration: 4) { (480 + 200 * cos($0 * 2), 270 + 120 * sin($0 * 2)) }
    func ending(_ ending: VideoPointerEnding, end: TimeInterval? = nil) -> VideoSceneRenderer {
        var edit = VideoEdit()
        edit.cursor = style
        edit.cursor?.ending = ending
        edit.end = end
        return VideoSceneRenderer(edit: edit, sourceSize: CGSize(width: 1920, height: 1080), duration: 4, events: circling)
    }
    func distance(_ a: CGPoint?, _ b: CGPoint?) -> CGFloat { guard let a, let b else { return .infinity }; return hypot(a.x - b.x, a.y - b.y) }
    let recorded = ending(.recorded), loop = ending(.loop), freeze = ending(.freeze)
    check(distance(loop.pointerPosition(at: 3.999), loop.pointerPosition(at: 0)) < 0.002 && distance(loop.pointerPosition(at: 2.9), recorded.pointerPosition(at: 2.9)) == 0
          && distance(loop.pointerPosition(at: 3.5), recorded.pointerPosition(at: 3.5)) > 0.01,
          "Back to Start brings the pointer back to where it began over the last second")
    check(distance(freeze.pointerPosition(at: 3.6), freeze.pointerPosition(at: 3.99)) == 0 && distance(freeze.pointerPosition(at: 3.4), recorded.pointerPosition(at: 3.4)) == 0,
          "Hold Still keeps the pointer still for the last half second")
    let trimmed = ending(.loop, end: 3)
    check(distance(trimmed.pointerPosition(at: 2.999), trimmed.pointerPosition(at: 0)) < 0.002, "the ending follows the trimmed end")

    // The click sound, and where it's placed.
    guard let soundURL = VideoClickSound.url, let sound = waitAsync({ await VideoClickSound.track() }) else { check(false, "the click sound is made"); return }
    let file = try AVAudioFile(forReading: soundURL)
    check(abs(Double(file.length) / file.processingFormat.sampleRate - VideoClickSound.length) < 0.002, "the click sound is a short tick")
    let video = try makeTestVideo(name: "click-sounds", seconds: 4, size: CGSize(width: 320, height: 180), audio: [])
    let asset = AVURLAsset(url: video)
    guard let track = waitAsync({ try? await asset.loadTracks(withMediaType: .video).first }),
          let length = waitAsync({ try? await asset.load(.duration).seconds }) else { check(false, "the test video loads"); return }
    var cut = VideoEdit()
    cut.cuts = [VideoCut(start: 1.5, end: 2.5)]
    let composition = try VideoEditComposition(videoTrack: track, audioTracks: [], timeMap: VideoTimeMap(edit: cut, duration: length),
                                               clicks: (sound, [1, 2, 3, 3.01]))
    let placed = composition.clickTrack?.segments.filter { !$0.isEmpty }.map(\.timeMapping.target.start.seconds) ?? []
    check(placed.count == 2 && abs(placed[0] - 1) < 0.001 && abs(placed[1] - 2) < 0.001,
          "a click sounds where it shows in the edited video, not in a cut, nor over the one before (\(placed))")
    var sounded = VideoEdit()
    sounded.clickSounds = true
    let soundEvents = makeTestEvents(duration: 4, clicks: [(1, 100, 100), (3, 200, 100)])
    let exported = TestEnv.temporary.appendingPathComponent("click-sounds-out.mp4")
    var result: Result<URL, Error>?
    _ = VideoExport.mp4(from: video, edit: sounded, events: soundEvents, to: exported) { result = $0 }
    let deadline = Date(timeIntervalSinceNow: 60)
    while result == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    let audio = waitAsync { try? await AVURLAsset(url: exported).loadTracks(withMediaType: .audio).count }
    check((try? result?.get()) != nil && audio == 1, "a silent recording exports with its click sounds")
}

/// Motion blur: moments averaged across the shutter while the camera or the pointer moves, and still frames as before.
func videoMotionBlurChecks() {
    let size = CGSize(width: 640, height: 360)
    func pixels(_ image: CIImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: Int(size.width * size.height) * 4)
        VideoSceneCompositor.context.render(image, toBitmap: &bytes, rowBytes: Int(size.width) * 4, bounds: CGRect(origin: .zero, size: size),
                                            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return bytes
    }
    func solid(_ value: CGFloat) -> CIImage { CIImage(color: CIColor(red: value, green: value, blue: value)).cropped(to: CGRect(origin: .zero, size: size)) }
    // Added up in linear light, as a shutter does: half of white is sRGB 188, not 128.
    let mean = pixels(VideoSceneRenderer.average([solid(1), solid(0)]))
    check(abs(Int(mean[0]) - 188) <= 2 && mean[3] == 255 && pixels(VideoSceneRenderer.average([solid(0.6), solid(0.6), solid(0.6)]))[0] == pixels(solid(0.6))[0],
          "averaging frames weighs each the same (\(mean[0]))")
    check(VideoSceneRenderer.sampleCount(0.5, most: 8) == 1 && VideoSceneRenderer.sampleCount(1, most: 8) == 2 && VideoSceneRenderer.sampleCount(6, most: 8) == 4
          && VideoSceneRenderer.sampleCount(100, most: 8) == 8 && VideoSceneRenderer.sampleCount(100, most: 4) == 4,
          "what barely moves isn't blurred; what moves more takes a moment each 1.5 px, up to the most allowed")

    // Black on the left, white on the right: how wide the edge between them is shows the blur.
    let halves = solid(1).cropped(to: CGRect(x: 320, y: 0, width: 320, height: 360)).composited(over: solid(0))
    func edgeWidth(_ bytes: [UInt8], row: Int) -> Int {
        (0..<Int(size.width)).filter { x in (13...242).contains(bytes[(row * Int(size.width) + x) * 4]) }.count
    }
    var zoomed = VideoEdit()
    zoomed.zooms = [VideoZoom(start: 0.5, end: 3.5, scale: 2, focus: CGPoint(x: 0.3, y: 0.5))]
    let renderer = VideoSceneRenderer(edit: zoomed, sourceSize: size, duration: 4, events: nil)
    let sharp = pixels(renderer.image(for: halves, at: 0.8, canvas: size)), blurred = pixels(renderer.image(for: halves, at: 0.8, canvas: size, shutter: 1 / 30.0))
    check(edgeWidth(sharp, row: 180) <= 2 && edgeWidth(blurred, row: 180) >= 4,
          "while the camera zooms its picture is blurred along the move (edge \(edgeWidth(sharp, row: 180)) → \(edgeWidth(blurred, row: 180)) px)")
    check(pixels(renderer.image(for: halves, at: 2, canvas: size, shutter: 1 / 30.0)) == pixels(renderer.image(for: halves, at: 2, canvas: size)),
          "a frame where the camera holds still is drawn exactly as without blur")
    let scene = VideoSceneSource(renderer: renderer, timeMap: VideoTimeMap(edit: zoomed, duration: 4))
    scene.frameDuration = 1 / 30.0
    check(pixels(scene.image(for: halves, at: 0.8, canvas: size)) == blurred, "exports and the preview blur each frame over its own length")
    var unblurred = zoomed
    unblurred.motionBlur = 0
    check(pixels(VideoSceneRenderer(edit: unblurred, sourceSize: size, duration: 4, events: nil).image(for: halves, at: 0.8, canvas: size, shutter: 1 / 30.0)) == sharp,
          "with motion blur off a moving camera stays sharp")

    // The pointer sweeping across a still picture.
    var sweep = makeTestEvents(duration: 4, clicks: [], pointer: true, pointerInVideo: false)
    sweep.cursor = stride(from: 0.0, through: 4, by: 1 / 60).map { RecordingEvents.CursorSample(t: $0, x: 200 + 300 * $0, y: 270) }
    var pointed = VideoEdit()
    pointed.cursor = VideoCursorStyle()
    let pointer = VideoSceneRenderer(edit: pointed, sourceSize: size, duration: 4, events: sweep)
    let gray = pixels(solid(0.5))
    func pointerWidth(_ bytes: [UInt8]) -> Int {
        // Off the gray by more than resampling rounds it.
        let columns = (0..<Int(size.width)).filter { x in (0..<Int(size.height)).contains { y in abs(Int(bytes[(y * Int(size.width) + x) * 4]) - Int(gray[0])) > 6 } }
        return (columns.max() ?? 0) - (columns.min() ?? 0)
    }
    let still = pointerWidth(pixels(pointer.image(for: solid(0.5), at: 2, canvas: size))), moving = pointerWidth(pixels(pointer.image(for: solid(0.5), at: 2, canvas: size, shutter: 1 / 30.0)))
    check(moving >= still + 2, "a moving pointer is blurred along its way (\(still) → \(moving) px wide)")
}

/// Zoomed text: enlarged with Lanczos it comes closer to the same text drawn at the larger size than with bilinear
/// sampling, in the same place.
func videoSharpnessChecks() {
    let size = CGSize(width: 240, height: 60)
    func text(density: CGFloat) -> CGImage? {
        guard let context = CGContext(data: nil, width: Int(size.width * density), height: Int(size.height * density), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: size.width * density, height: size.height * density))
        context.scaleBy(x: density, y: density)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black]
        for (index, line) in ["The quick brown fox 0123456789", "Settings › General ijl1| rn m"].enumerated() {
            context.textPosition = CGPoint(x: 4, y: size.height - CGFloat(index + 1) * 20)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes)), context)
        }
        return context.makeImage()
    }
    func luma(_ image: CIImage, _ bounds: CGRect) -> [Double] {
        var bytes = [UInt8](repeating: 0, count: Int(bounds.width * bounds.height) * 4)
        VideoSceneCompositor.context.render(image, toBitmap: &bytes, rowBytes: Int(bounds.width) * 4, bounds: bounds, format: .RGBA8,
                                            colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return stride(from: 0, to: bytes.count, by: 4).map { (index: Int) -> Double in
            let red = 0.2126 * Double(bytes[index]), green = 0.7152 * Double(bytes[index + 1]), blue = 0.0722 * Double(bytes[index + 2])
            return red + green + blue
        }
    }
    func psnr(_ a: [Double], _ b: [Double]) -> Double {
        var squares = 0.0
        for (x, y) in zip(a, b) { squares += (x - y) * (x - y) }
        return 10 * log10(255 * 255 / max(1e-9, squares / Double(max(1, a.count))))
    }
    guard let small = text(density: 2), let large = text(density: 4) else { check(false, "the test text is drawn"); return }
    let source = CIImage(cgImage: small), bounds = CGRect(x: 0, y: 0, width: large.width, height: large.height)
    let truth = luma(CIImage(cgImage: large), bounds)
    let twice = CGAffineTransform(scaleX: 2, y: 2)
    let lanczos = psnr(luma(VideoSceneRenderer.placed(source, by: twice), bounds), truth)
    let bilinear = psnr(luma(source.clampedToExtent().transformed(by: twice, highQualityDownsample: true), bounds), truth)
    check(lanczos > bilinear + 0.5, "zoomed 2×, text is sharper than with bilinear sampling (\(String(format: "%.1f → %.1f dB", bilinear, lanczos)))")
    let moved = twice.concatenating(CGAffineTransform(translationX: 37, y: 11))
    let movedBounds = bounds.offsetBy(dx: 37, dy: 11)
    let aligned = psnr(luma(VideoSceneRenderer.placed(source, by: moved), movedBounds), truth)
    check(abs(aligned - lanczos) < 0.01, "and it lands where the transform puts it (\(String(format: "%.2f dB", aligned)))")
    check(VideoSceneRenderer.placed(source, by: .identity).extent.isInfinite, "a picture that isn't enlarged is resampled as before")
}

/// Runs `work` off the main thread and waits for it.
private func waitAsync<T>(_ work: @escaping @Sendable () async -> T) -> T {
    let box = ResultBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.value = await work()
        done.signal()
    }
    done.wait()
    return box.value!
}

private final class ResultBox<T>: @unchecked Sendable { var value: T? }

/// A PNG of a red square `pixels` on a side.
private func squarePNG(pixels: Int) -> Data {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// The drawn pointers side by side on light and dark halves, a red dot on each hot spot, for reviewing the drawings.
private func writeGlyphSheet(_ glyphs: [VideoPointerGlyph.Glyph], name: String) throws {
    let cell: CGFloat = 140, size = CGSize(width: cell * CGFloat(glyphs.count), height: cell * 2)
    var sheet = CIImage(color: CIColor(red: 0.93, green: 0.93, blue: 0.95)).cropped(to: CGRect(x: 0, y: cell, width: size.width, height: cell))
        .composited(over: CIImage(color: CIColor(red: 0.16, green: 0.17, blue: 0.2)).cropped(to: CGRect(x: 0, y: 0, width: size.width, height: cell)))
    for (index, glyph) in glyphs.enumerated() {
        // Three pixels a point, as at size 1.5 in a 2× zoom.
        let scale = 3 / glyph.pixelsPerPoint
        for row in 0..<2 {
            let center = CGPoint(x: (CGFloat(index) + 0.5) * cell, y: (CGFloat(row) + 0.5) * cell)
            var image = glyph.image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let hot = CGPoint(x: glyph.hotSpot.x * scale, y: (glyph.image.extent.height - glyph.hotSpot.y) * scale)
            image = image.transformed(by: CGAffineTransform(translationX: center.x - hot.x, y: center.y - hot.y))
            let dot = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3))
            sheet = dot.composited(over: image.composited(over: sheet))
        }
    }
    let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    guard let image = context.createCGImage(sheet, from: CGRect(origin: .zero, size: size)) else { check(false, "the pointer sheet can be drawn"); return }
    let url = TestEnv.output.appendingPathComponent(name + ".png")
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    check(CGImageDestinationFinalize(destination), "the drawn pointers are saved for review as \(name).png")
}
