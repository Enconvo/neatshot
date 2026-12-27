import AVFoundation
import Cocoa
import ImageIO

/// Checks for masks (blurred, pixelated or highlighted parts, drawn on the recording before the zoom) and the crop:
/// their model, the renderer at rest and zoomed in, MP4 and GIF exports, and the editor's Mask tab and crop.
func videoMaskChecks() throws {
    try videoMaskModelChecks()
    try videoMaskRenderChecks()
    try videoCropRenderChecks()
    let film = try makeStripeFilm(name: "masks")
    try videoMaskExportChecks(film)
    try videoMaskEditorChecks(film)
}

// MARK: - Fixtures

/// Black and white stripes 4 pixels wide, which a blur turns gray.
private func stripes(_ size: CGSize) -> CIImage {
    var image = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size))
    for x in stride(from: 0, to: Int(size.width), by: 8) {
        image = CIImage(color: .black).cropped(to: CGRect(x: CGFloat(x), y: 0, width: 4, height: size.height)).composited(over: image)
    }
    return image
}

/// Quarters: red top left, green top right, blue bottom left, white bottom right.
private func quarters(_ size: CGSize) -> CIImage {
    let half = CGSize(width: size.width / 2, height: size.height / 2)
    let colors: [(CIColor, CGPoint)] = [(CIColor(red: 1, green: 0, blue: 0), CGPoint(x: 0, y: half.height)), (CIColor(red: 0, green: 1, blue: 0), CGPoint(x: half.width, y: half.height)),
                                        (CIColor(red: 0, green: 0, blue: 1), .zero), (CIColor(red: 1, green: 1, blue: 1), CGPoint(x: half.width, y: 0))]
    return colors.reduce(CIImage.empty()) { image, entry in CIImage(color: entry.0).cropped(to: CGRect(origin: entry.1, size: half)).composited(over: image) }
}

/// A 3 s recording of stripes, 320 × 180 at 10 fps.
private func makeStripeFilm(name: String) throws -> URL {
    let folder = TestEnv.temporary.appendingPathComponent("masks/\(name)", isDirectory: true)
    try? FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("screen.mp4"), size = CGSize(width: 320, height: 180)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 4_000_000]
    ])
    input.expectsMediaDataInRealTime = true
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)
    ])
    writer.add(input)
    check(writer.startWriting(), "the stripe film writer starts")
    writer.startSession(atSourceTime: .zero)
    let context = CIContext()
    for frame in 0..<30 {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        context.render(stripes(size), to: buffer!)
        let deadline = Date(timeIntervalSinceNow: 5)
        while !input.isReadyForMoreMediaData && Date() < deadline { usleep(1000) }
        adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
    }
    input.markAsFinished()
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    finished.wait()
    check(writer.status == .completed, "the stripe film is written")
    return url
}

private final class MaskLibrary: RecordingLibrary {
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

private func spinFor(_ timeout: TimeInterval, _ done: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !done() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
}

/// The gray level (0–255) of `image` at `x`, `y` (counted from the top).
private func gray(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> Int {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: -x.rounded(.down), y: -(CGFloat(image.height) - 1 - y.rounded(.down)), width: CGFloat(image.width), height: CGFloat(image.height)))
    return (Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / 3
}

private func color(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> (r: Int, g: Int, b: Int) {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: -x.rounded(.down), y: -(CGFloat(image.height) - 1 - y.rounded(.down)), width: CGFloat(image.width), height: CGFloat(image.height)))
    return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
}

/// Whether the stripes show around `x`, `y` of an image `scale` times the stripes' size: the darkest and lightest of
/// a stripe's width of pixels differ a lot. A blur leaves them close.
private func striped(_ image: CGImage, _ x: CGFloat, _ y: CGFloat, scale: CGFloat = 1) -> Bool {
    let values = (0..<Int((8 * scale).rounded())).map { gray(image, x + CGFloat($0), y) }
    return (values.max() ?? 0) - (values.min() ?? 0) > 120
}

private func flat(_ image: CGImage, _ x: CGFloat, _ y: CGFloat, scale: CGFloat = 1) -> Bool {
    let values = (0..<Int((8 * scale).rounded())).map { gray(image, x + CGFloat($0), y) }
    return (values.max() ?? 0) - (values.min() ?? 0) < 40
}

private func frame(of url: URL, at seconds: Double) throws -> CGImage {
    var result: Result<CGImage, Error>?
    Task { @MainActor in
        do {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            result = .success(try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image)
        } catch { result = .failure(error) }
    }
    spinFor(30) { result != nil }
    guard let result else { throw VideoExportError.noVideo }
    return try result.get()
}

// MARK: - Model

private func videoMaskModelChecks() throws {
    let mask = VideoMask(start: 1, end: 2, rect: CGRect(x: 0.9, y: -0.2, width: 0.3, height: 0.001), kind: .pixelate, amount: 3)
    check(mask.rect == CGRect(x: 0.7, y: 0, width: 0.3, height: VideoMask.smallest) && mask.amount == 1, "a mask's area stays on the picture, and its amount in range")
    let damaged = #"{"start":1,"end":2,"rect":"nowhere","kind":"smudge","amount":-1}"#
    let decoded = try JSONDecoder().decode(VideoMask.self, from: Data(damaged.utf8))
    check(decoded.rect == VideoMask.defaultRect && decoded.kind == .blur && decoded.amount == 0, "what a saved mask can't give reads as the default")
    check(try JSONDecoder().decode(VideoMask.self, from: JSONEncoder().encode(mask)) == mask, "a mask survives saving")

    let overlapping = [VideoMask(start: 2.9, end: 9), VideoMask(start: 1, end: 2), VideoMask(start: 1.5, end: 1.6), VideoMask(start: .nan, end: 1)]
    let kept = VideoMask.normalized(overlapping, duration: 3)
    check(kept.count == 3 && abs(kept[0].start - 2.7) < 1e-9 && kept[0].end == 3 && kept[1].start == 1 && kept[2].end - kept[2].start >= VideoMask.minimumLength - 1e-9,
          "masks stay inside the recording, at least their shortest, overlapping and in their order (\(kept.map { [$0.start, $0.end] }))")

    let blur = VideoMask(start: 1, end: 2)
    check(blur.strength(at: 0.99) == 0 && blur.strength(at: 1) == 1 && blur.strength(at: 1.99) == 1 && blur.strength(at: 2) == 0,
          "a blur covers from its first moment to its last, with no fade to show what it hides")
    let highlight = VideoMask(start: 1, end: 2, kind: .highlight)
    check(highlight.strength(at: 1) == 0 && highlight.strength(at: 1.05) > 0 && highlight.strength(at: 1.05) < 1 && highlight.strength(at: 1.5) == 1,
          "a highlight darkens the rest gently")

    check(VideoCrop.normalized(CGRect(x: 0, y: 0, width: 1, height: 1)) == nil && VideoCrop.normalized(CGRect(x: -1, y: 0, width: 5, height: 1)) == nil,
          "all of the recording is no crop")
    check(VideoCrop.normalized(CGRect(x: 0.95, y: 0.2, width: 0.01, height: 0.5)) == CGRect(x: 0.9, y: 0.2, width: VideoCrop.smallest, height: 0.5),
          "a crop keeps at least its smallest, inside the recording")
    let pixels = VideoCrop.pixels(CGRect(x: 0.1, y: 0.25, width: 0.333, height: 0.5), of: CGSize(width: 320, height: 180))
    check(pixels == CGRect(x: 32, y: 45, width: 107, height: 90), "a crop falls on whole pixels (\(pixels))")
    var edit = VideoEdit()
    edit.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
    check(edit.shownSize(of: CGSize(width: 320, height: 180)) == CGSize(width: 160, height: 180) && edit.changesPicture && !edit.isIdentity,
          "a crop changes the picture and its size")
    edit.crop = nil
    edit.masks = [blur]
    check(edit.changesPicture && !edit.isIdentity && !edit.usesEvents, "a mask changes the picture, without the recorded events")
    edit.crop = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    let saved = try JSONDecoder().decode(VideoEdit.self, from: JSONEncoder().encode(edit))
    check(saved.masks == edit.masks && saved.crop == edit.crop, "masks and the crop survive saving")
    let older = try JSONDecoder().decode(VideoEdit.self, from: Data(#"{"start":0,"crop":[[0,0],[1,1]],"masks":[{"start":"x"}]}"#.utf8))
    check(older.masks.isEmpty && older.crop == nil && older.start == 0, "a whole-picture crop or a broken mask reads as none, and the rest survives")
}

// MARK: - Renderer

private func videoMaskRenderChecks() throws {
    let size = CGSize(width: 320, height: 180)
    let source = stripes(size)
    func drawn(_ edit: VideoEdit, at time: TimeInterval) -> CGImage {
        let renderer = VideoSceneRenderer(edit: edit, sourceSize: size, duration: 3, events: nil)
        return VideoSceneCompositor.render(renderer.image(for: source, at: time, canvas: renderer.canvasSize), size: renderer.canvasSize)!
    }
    var edit = VideoEdit()
    // The middle of the picture, from 72 to 248 across and 54 to 126 down: on the stripes' edges.
    edit.masks = [VideoMask(start: 1, end: 2, rect: CGRect(x: 0.225, y: 0.3, width: 0.55, height: 0.4))]
    check(!VideoSceneRenderer(edit: edit, sourceSize: size, duration: 3, events: nil).isPlain, "a mask is drawn")
    let before = drawn(edit, at: 0.5), during = drawn(edit, at: 1.5)
    check(striped(before, 152, 90) && flat(during, 152, 90) && flat(during, 76, 58) && flat(during, 236, 122), "a blur covers its area while it shows")
    check(striped(during, 152, 20) && striped(during, 20, 90) && striped(during, 152, 150), "around it, the recording is as it was")

    // Zoomed in on the middle, twice: the view shows 80…240 across, so the blur covers all but its edges.
    edit.zooms = [VideoZoom(start: 1, end: 3, scale: 2, focus: CGPoint(x: 0.5, y: 0.5))]
    let zoomed = drawn(edit, at: 1.8)
    check(flat(zoomed, 152, 90, scale: 2) && flat(zoomed, 10, 30, scale: 2) && flat(zoomed, 290, 150, scale: 2), "zoomed in, the blur still covers what it covered")
    edit.masks[0].rect = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
    let small = drawn(edit, at: 1.8)
    check(flat(small, 152, 90, scale: 2) && striped(small, 10, 30, scale: 2), "a small blur grows with the zoom and leaves the rest (\(gray(small, 10, 30)))")
    edit.zooms = nil

    edit.masks = [VideoMask(start: 1, end: 2, rect: CGRect(x: 0.2, y: 0.3, width: 0.5, height: 0.4), kind: .pixelate)]
    let blocks = drawn(edit, at: 1.5)
    // The blocks start at the area's top left (64, 54) and are 5 pixels at this amount: 66 and 68 are in one, a black
    // stripe and a white one in the recording.
    check(gray(before, 66, 60) < 60 && gray(before, 68, 60) > 200 && abs(gray(blocks, 66, 60) - gray(blocks, 68, 60)) < 4 && striped(blocks, 152, 20),
          "pixelation turns its area into blocks (\(gray(blocks, 66, 60)), \(gray(blocks, 68, 60)))")

    // A07: when the pixelate filter fails (returns nil), the masked area must be filled opaquely rather than exposing unmasked pixels.
    let redSource = quarters(size)
    let failMask = VideoMask(start: 0, end: 3, rect: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.3), kind: .pixelate)
    let failedCI = VideoMask.draw([failMask], on: redSource, at: 1, pixelate: { _, _, _ in nil })
    let failedImg = VideoSceneCompositor.render(failedCI, size: size)!
    let covered = color(failedImg, 60, 40)
    let uncovered = color(failedImg, 10, 10)
    check(uncovered.r > 220 && uncovered.g < 30 && uncovered.b < 30, "outside the failed mask, the original red quarter stays intact (\(uncovered))")
    check(abs(covered.r - covered.g) < 10 && abs(covered.g - covered.b) < 10 && covered.r > 90 && covered.r < 210,
          "a failed pixelation filter covers the redacted area with an opaque gray fill instead of unmasked pixels (\(covered))")

    edit.masks = [VideoMask(start: 1, end: 2, rect: CGRect(x: 0.2, y: 0.3, width: 0.5, height: 0.4), kind: .highlight, amount: 1)]
    let picked = drawn(edit, at: 1.5), fading = drawn(edit, at: 1.05)
    check(striped(picked, 100, 90) && (0..<8).allSatisfy { gray(picked, 100 + CGFloat($0), 90) == gray(before, 100 + CGFloat($0), 90) },
          "a highlight leaves its area as it was")
    // The white stripes beside the area: at full amount the rest looks a quarter as bright.
    func lightest(_ image: CGImage) -> Int { (0..<8).map { gray(image, 20 + CGFloat($0), 20) }.max() ?? 0 }
    let white = lightest(before), darkened = lightest(picked), halfway = lightest(fading)
    check(white > 240 && darkened > 40 && darkened < 90 && halfway > darkened && halfway < white,
          "the rest darkens as the highlight eases in (\(white) → \(halfway) → \(darkened))")
}

private func videoCropRenderChecks() throws {
    let size = CGSize(width: 320, height: 180)
    let source = quarters(size)
    var edit = VideoEdit()
    edit.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
    let renderer = VideoSceneRenderer(edit: edit, sourceSize: size, duration: 3, events: nil)
    check(!renderer.isPlain && renderer.isCropped && renderer.shownSize == CGSize(width: 160, height: 180) && renderer.canvasSize == CGSize(width: 160, height: 180),
          "the canvas is made around the part kept")
    func drawn(_ renderer: VideoSceneRenderer, at time: TimeInterval, _ picture: CIImage = source) -> CGImage {
        VideoSceneCompositor.render(renderer.image(for: picture, at: time, canvas: renderer.canvasSize), size: renderer.canvasSize)!
    }
    func shade(_ c: (r: Int, g: Int, b: Int)) -> String {
        c.r > 200 && c.g > 200 && c.b > 200 ? "white" : c.r > 200 ? "red" : c.g > 200 ? "green" : c.b > 200 ? "blue" : "?"
    }
    let right = drawn(renderer, at: 0.5)
    check(shade(color(right, 5, 5)) == "green" && shade(color(right, 154, 5)) == "green" && shade(color(right, 5, 174)) == "white",
          "only the right half shows, all of it (\(shade(color(right, 5, 5))), \(shade(color(right, 5, 174))))")
    // A smaller copy of the recording (the editor's paused frame) is cropped alike.
    let half = drawn(renderer, at: 0.5, source.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5)))
    check(shade(color(half, 5, 5)) == "green" && shade(color(half, 5, 174)) == "white", "a smaller copy of the recording crops alike")

    // A zoom on the middle of the green quarter, at a point of the whole recording, stays there in the crop.
    edit.zooms = [VideoZoom(start: 1, end: 3, scale: 2, focus: CGPoint(x: 0.75, y: 0.25))]
    let zoomed = drawn(VideoSceneRenderer(edit: edit, sourceSize: size, duration: 3, events: nil), at: 2)
    check([CGPoint(x: 5, y: 5), CGPoint(x: 154, y: 5), CGPoint(x: 5, y: 85), CGPoint(x: 154, y: 85)].allSatisfy { shade(color(zoomed, $0.x, $0.y)) == "green" },
          "a zoom aims at the same spot of the recording in the crop")
    // A mask on the recording lands on the same spot in the crop: a highlight across the middle of the right half
    // leaves it and darkens the green above.
    edit.zooms = nil
    edit.masks = [VideoMask(start: 0, end: 3, rect: CGRect(x: 0.5, y: 0.4, width: 0.5, height: 0.2), kind: .highlight, amount: 1)]
    let masked = drawn(VideoSceneRenderer(edit: edit, sourceSize: size, duration: 3, events: nil), at: 1)
    check(shade(color(masked, 80, 80)) == "green" && color(masked, 80, 20).g < 100, "a mask is drawn on the recording before the crop (\(color(masked, 80, 20)))")
}

// MARK: - Exports

private func videoMaskExportChecks(_ film: URL) throws {
    var edit = VideoEdit()
    edit.masks = [VideoMask(start: 0.5, end: 2.5, rect: CGRect(x: 0.225, y: 0.3, width: 0.55, height: 0.4))]
    edit.zooms = [VideoZoom(start: 1.5, end: 3, scale: 2, focus: CGPoint(x: 0.5, y: 0.5))]
    let output = TestEnv.temporary.appendingPathComponent("mask-exports", isDirectory: true)
    let mp4 = output.appendingPathComponent("masked.mp4")
    var result: Result<URL, Error>?
    VideoExport.mp4(from: film, edit: edit, to: mp4) { result = $0 }
    spinFor(60) { result != nil }
    if case .failure(let error)? = result { print("NOTE: the masked export failed: \(error)") }
    check((try? result?.get()) == mp4, "the MP4 with a mask exports")
    let early = try frame(of: mp4, at: 0.2), covered = try frame(of: mp4, at: 1), closer = try frame(of: mp4, at: 2.2)
    check(striped(early, 152, 90) && flat(covered, 152, 90) && striped(covered, 152, 20), "the MP4 blurs the area while the mask shows, and only it")
    check(flat(closer, 152, 90, scale: 2) && flat(closer, 12, 30, scale: 2), "zoomed in, the MP4 keeps the blur on what it covers")

    let gif = output.appendingPathComponent("masked.gif")
    var gifResult: Result<URL, Error>?
    VideoExport.gif(from: film, edit: edit, framesPerSecond: 10, to: gif) { gifResult = $0 }
    spinFor(60) { gifResult != nil }
    check((try? gifResult?.get()) == gif, "the GIF with a mask exports")
    guard let images = CGImageSourceCreateWithURL(gif as CFURL, nil), CGImageSourceGetCount(images) > 25,
          let first = CGImageSourceCreateImageAtIndex(images, 2, nil), let middle = CGImageSourceCreateImageAtIndex(images, 10, nil),
          let late = CGImageSourceCreateImageAtIndex(images, 22, nil) else { return check(false, "the masked GIF has its frames") }
    check(striped(first, 152, 90) && flat(middle, 152, 90) && striped(middle, 152, 20) && flat(late, 12, 30, scale: 2),
          "the GIF blurs the area while the mask shows, zoomed in too")

    var cropped = VideoEdit()
    cropped.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
    let small = output.appendingPathComponent("cropped.mp4")
    var cropResult: Result<URL, Error>?
    VideoExport.mp4(from: film, edit: cropped, to: small) { cropResult = $0 }
    spinFor(60) { cropResult != nil }
    let picture = try frame(of: small, at: 1)
    check((try? cropResult?.get()) == small && picture.width == 160 && picture.height == 180 && striped(picture, 60, 90),
          "the cropped MP4 is the size of the part kept (\(picture.width) × \(picture.height))")
    // Big enough for the bit rate to be over its floor.
    let screen = VideoFileInfo(duration: 3, pixelSize: CGSize(width: 1920, height: 1080), framesPerSecond: 30, byteCount: 0, audioRoles: [])
    check(VideoExport.estimatedByteCount(info: screen, edit: cropped, settings: VideoExportSettings())
          < VideoExport.estimatedByteCount(info: screen, edit: VideoEdit(), settings: VideoExportSettings()), "a crop makes the estimate smaller")
}

// MARK: - Editor

private func videoMaskEditorChecks(_ film: URL) throws {
    let previous = RecordingServices.library
    let library = MaskLibrary()
    RecordingServices.library = library
    defer { RecordingServices.library = previous }
    let id = UUID()
    library.urls[id] = film
    let editor = VideoEditorWindowController(entryID: id, videoURL: film, edit: VideoEdit(), settings: TestEnv.settings)
    let window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    defer { editor.close() }
    spinFor(20) { editor.info != nil && editor.hasPosterForTesting }
    let content = window.contentView!
    check(editor.timeline.hiddenLanes.contains(.masks), "a recording without masks opens without the mask lane")

    // Every tab's name fits its segment.
    let tabs = content.descendant("video.tabs", as: NSSegmentedControl.self)!
    content.layoutSubtreeIfNeeded()
    let room = tabs.bounds.width / CGFloat(tabs.segmentCount)
    let widest = (0..<tabs.segmentCount).map { (tabs.label(forSegment: $0) ?? "") as NSString }.map { $0.size(withAttributes: [.font: tabs.font as Any]).width }.max() ?? 0
    check(tabs.segmentCount == 6 && widest + 8 <= room, "the six tab names fit their segments (\(widest) of \(room) pt)")

    editor.show(.mask)
    content.layoutSubtreeIfNeeded()
    check(!editor.timeline.hiddenLanes.contains(.masks) && editor.timeline.maskLane.height > 0
          && content.descendant("video.mask.add", as: ENButton.self)?.isHiddenOrHasHiddenAncestor == false
          && content.descendant("video.mask.kind", as: NSSegmentedControl.self)?.isHiddenOrHasHiddenAncestor == true,
          "the Mask tab shows the mask lane, and how to add one")

    // Clicking the empty lane adds a blur there and chooses it.
    editor.addMask(around: 1.5)
    guard let added = editor.edit.masks.first else { return check(false, "a click on the lane adds a mask") }
    let duration = editor.info?.duration ?? 0
    check(editor.edit.masks.count == 1 && added.start == 0 && abs(added.end - duration) < 1e-9 && editor.selectedMaskID == added.id && editor.timeline.selectedMask == added.id
          && editor.tab == .mask && library.edits[id]?.masks == editor.edit.masks, "a click on the lane adds a mask as long as fits, chosen and saved")
    check(content.descendant("video.mask.kind", as: NSSegmentedControl.self)?.isHiddenOrHasHiddenAncestor == false
          && content.descendant("video.mask.kind", as: NSSegmentedControl.self)?.selectedSegment == 0, "the Mask tab shows the chosen blur")
    spinFor(0.1) { false }

    // Its area, dragged on the picture, is one step to undo.
    let area = CGRect(x: 0.225, y: 0.3, width: 0.55, height: 0.4)
    editor.setMaskArea(CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.3), continuous: true)
    editor.setMaskArea(area, continuous: false)
    check(editor.edit.masks.first?.rect == area && library.edits[id]?.masks.first?.rect == area, "the area is set and saved")
    window.undoManager?.undo()
    check(editor.edit.masks.first?.rect == VideoMask.defaultRect, "one Undo puts the area back")
    window.undoManager?.redo()
    spinFor(0.1) { false }

    editor.seek(to: 1)
    func blurred(_ poster: CGImage) -> Bool {
        let scale = CGFloat(poster.width) / 320
        return flat(poster, 152 * scale, 90 * scale, scale: scale) && striped(poster, 152 * scale, 20 * scale, scale: scale)
    }
    spinFor(10) { editor.posterImageForTesting.map(blurred) == true }
    let canvas = editor.previewCanvasForTesting
    check(editor.posterImageForTesting.map(blurred) == true, "the paused frame shows the blur")
    try snapshot(editor, name: "video-editor-mask")

    let kinds = content.descendant("video.mask.kind", as: NSSegmentedControl.self)!
    kinds.selectedSegment = 2
    _ = kinds.sendAction(kinds.action, to: kinds.target)
    check(editor.edit.masks.first?.kind == .highlight && library.edits[id]?.masks.first?.kind == .highlight, "the kind is chosen and saved")
    let amount = content.descendant("video.mask.amount", as: NSSlider.self)!
    amount.doubleValue = 0.2
    _ = amount.sendAction(amount.action, to: amount.target)
    check(editor.edit.masks.first?.amount == 0.2, "the amount is set")
    spinFor(0.1) { false }

    // M adds another at the playhead; they overlap and share the lane in rows.
    check(editor.handleKey(keyEvent("m", code: 46, window: window)) && editor.edit.masks.count == 2 && editor.selectedMaskID == editor.edit.masks.last?.id,
          "M adds a mask at the playhead and chooses it")
    let rows = editor.edit.masks.map { editor.timeline.rect(of: $0) }
    check(rows.count == 2 && rows[0].height < editor.timeline.maskLane.height / 2 && !rows[0].intersects(rows[1]), "overlapping masks share the lane in rows")
    spinFor(0.1) { false }
    check(editor.handleKey(keyEvent("\u{7f}", code: 51, window: window)) && editor.edit.masks.count == 1
          && editor.selectedMaskID == nil, "⌫ deletes the chosen mask")
    window.undoManager?.undo()
    check(editor.edit.masks.count == 2, "Undo brings it back")
    spinFor(0.1) { false }
    content.descendant("video.mask.removeAll", as: ENButton.self)?.performClick(nil)
    check(editor.edit.masks.isEmpty && library.edits[id]?.masks.isEmpty == true, "Remove All Masks removes them")
    editor.show(.look)
    check(editor.timeline.hiddenLanes.contains(.masks), "without masks, the lane goes with the Mask tab")

    // The crop.
    check(content.descendant("video.crop.reset", as: ENButton.self)?.isEnabled == false
          && content.descendant("video.crop.size", as: NSTextField.self)?.stringValue == Format.pixels(CGSize(width: 320, height: 180)),
          "the Look tab keeps all of the recording to begin with")
    editor.setCrop(CGRect(x: 0.5, y: 0, width: 0.5, height: 1), continuous: true)
    check(editor.edit.crop == nil, "while its edges are dragged, the crop isn't made yet")
    editor.setCrop(CGRect(x: 0.5, y: 0, width: 0.5, height: 1), continuous: false)
    let croppedCanvas = editor.previewCanvasForTesting
    check(editor.edit.crop == CGRect(x: 0.5, y: 0, width: 0.5, height: 1) && library.edits[id]?.crop == editor.edit.crop
          && abs(croppedCanvas.width / croppedCanvas.height - 160.0 / 180) < 0.02 && canvas.width > croppedCanvas.width
          && content.descendant("video.crop.size", as: NSTextField.self)?.stringValue == Format.pixels(CGSize(width: 160, height: 180))
          && content.descendant("video.crop.reset", as: ENButton.self)?.isEnabled == true,
          "the crop is made and saved, and the preview takes its shape (\(croppedCanvas))")
    try snapshot(editor, name: "video-editor-crop")
    content.descendant("video.crop.reset", as: ENButton.self)?.performClick(nil)
    check(editor.edit.crop == nil && library.edits[id]?.crop == nil, "Reset Crop keeps all of the recording again")
}
