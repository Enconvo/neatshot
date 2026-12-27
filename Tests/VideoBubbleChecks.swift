import AVFoundation
import Cocoa
import ImageIO

/// Checks for the camera recorded beside the video, drawn as a bubble outside the zoom: its style, the renderer, the
/// composition's second video track, MP4 and GIF exports, and the editor's Camera controls and preview drag.
func videoBubbleChecks() throws {
    try videoBubbleStyleChecks()
    try videoBubbleRenderChecks()
    let film = try makeBubbleFilm(name: "bubble")
    try videoBubbleExportChecks(film)
    try videoBubbleEditorChecks(film)
}

// MARK: - Fixtures

/// A recording with the camera beside it: a blue screen for 3 s and, from 1 s, a camera whose left half is red and right
/// half green, in a folder of their own.
private struct BubbleFilm {
    var screen: URL
    var camera: URL
    var events: RecordingEvents
}

private func makeBubbleFilm(name: String) throws -> BubbleFilm {
    let folder = TestEnv.temporary.appendingPathComponent("bubbles/\(name)", isDirectory: true)
    try? FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let screen = folder.appendingPathComponent("screen.mp4"), camera = folder.appendingPathComponent(RecordingCameraWriter.fileName)
    try writeFilm(screen, size: CGSize(width: 320, height: 180), to: 3) { context, size in
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.9, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
    }
    try writeFilm(camera, size: CGSize(width: 160, height: 90), from: 1, to: 3) { context, size in
        context.setFillColor(CGColor(srgbRed: 0.95, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size.width / 2, height: size.height))
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.9, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height))
    }
    let source = RecordingEvents.Source(kind: .area, frame: .init(x: 0, y: 0, width: 320, height: 180), scale: 1,
                                        videoSize: .init(width: 320, height: 180), displayID: 1, windowID: nil, app: nil)
    var events = RecordingEvents(duration: 3, framesPerSecond: 10, source: source, inVideo: .init(cursor: true, clicks: true, keys: true, camera: false),
                                 shows: .init(cursor: true, clicks: false, keys: false, camera: true))
    // The live bubble was 60 points across, its middle 60 points in from the bottom right corner.
    events.camera = .init(file: RecordingCameraWriter.fileName, size: .init(width: 160, height: 90), mirrored: true, shape: .circle,
                          frame: .init(x: 230, y: 90, width: 60, height: 60), cornerRadius: 0.5)
    return BubbleFilm(screen: screen, camera: camera, events: events)
}

/// Writes an MP4 of `size` at 10 fps whose frames `paint` fills, from `start` to `end` seconds; empty before `start`, as
/// the camera's file is when the camera came on late.
private func writeFilm(_ url: URL, size: CGSize, from start: Double = 0, to end: Double, paint: (CGContext, CGSize) -> Void) throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)
    ])
    input.expectsMediaDataInRealTime = true
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)
    ])
    writer.add(input)
    check(writer.startWriting(), "the film writer starts")
    writer.startSession(atSourceTime: .zero)
    for frame in Int(start * 10)..<Int(end * 10) {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        paint(context, size)
        CVPixelBufferUnlockBaseAddress(pixels, [])
        let deadline = Date(timeIntervalSinceNow: 5)
        while !input.isReadyForMoreMediaData && Date() < deadline { usleep(1000) }
        adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
    }
    input.markAsFinished()
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    finished.wait()
    check(writer.status == .completed, "the film \(url.lastPathComponent) is written")
}

/// Recordings in memory, with their events.
private final class BubbleLibrary: RecordingLibrary {
    var urls: [UUID: URL] = [:]
    var edits: [UUID: VideoEdit] = [:]
    var events: [UUID: RecordingEvents] = [:]

    func addRecording(_ result: RecordingResult, title: String, sourceApp: String?) throws -> CaptureEntry {
        let json = #"{"id":"\#(UUID().uuidString)","title":"t","createdAt":0,"updatedAt":0,"pixelWidth":1,"pixelHeight":1,"recognizedText":""}"#
        return try JSONDecoder().decode(CaptureEntry.self, from: Data(json.utf8))
    }
    func videoURL(for id: UUID) -> URL? { urls[id] }
    func videoEdit(for id: UUID) -> VideoEdit { edits[id] ?? VideoEdit() }
    func setVideoEdit(_ edit: VideoEdit, for id: UUID) throws { edits[id] = edit }
    func recordingEvents(for id: UUID) -> RecordingEvents? { events[id] }
}

private struct BubbleTimeout: Error {}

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
    guard let result else { throw BubbleTimeout() }
    return try result.get()
}

/// A pixel of `image` as 0–255 sRGB, `y` counted from the top.
private func rgb(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> (r: Int, g: Int, b: Int) {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: -x.rounded(.down), y: -(CGFloat(image.height) - 1 - y.rounded(.down)), width: CGFloat(image.width), height: CGFloat(image.height)))
    return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
}

private enum Shade { case red, green, blue }

private func shade(_ color: (r: Int, g: Int, b: Int)) -> Shade? {
    if color.r > 150 && color.g < 110 && color.b < 110 { return .red }
    if color.g > 150 && color.r < 110 && color.b < 110 { return .green }
    if color.b > 150 && color.r < 110 && color.g < 130 { return .blue }
    return nil
}

/// What shows in `image` (of a `canvas`) at the left and right of the bubble's `rect` (Core Image's bottom-left pixels).
private func sides(_ image: CGImage, _ rect: CGRect, canvas: CGSize) -> (left: Shade?, right: Shade?) {
    let scale = CGFloat(image.width) / canvas.width
    let y = (canvas.height - rect.midY) * scale
    return (shade(rgb(image, (rect.minX + rect.width * 0.3) * scale, y)), shade(rgb(image, (rect.minX + rect.width * 0.7) * scale, y)))
}

private func frame(of url: URL, at seconds: Double) throws -> CGImage {
    try waiting {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }
}

// MARK: - Style

private func videoBubbleStyleChecks() throws {
    let film = RecordingEvents.Camera(file: RecordingCameraWriter.fileName, size: .init(width: 1280, height: 720), mirrored: true, shape: .roundedRect,
                                      frame: .init(x: 200, y: 100, width: 120, height: 120), cornerRadius: 0.16)
    let recorded = VideoBubble(recorded: film, area: CGSize(width: 640, height: 360))
    check(abs(recorded.size - 1.0 / 3) < 1e-9 && abs(recorded.center.x - 260.0 / 640) < 1e-9 && abs(recorded.center.y - 160.0 / 360) < 1e-9
          && recorded.mirrors && recorded.shape == .roundedRect && recorded.cornerRadius == 0.16 && recorded.roundness == 0.16 && recorded.shows,
          "the bubble starts where, as big and as shaped as it was while recording")
    var unknown = film
    unknown.frame = nil
    unknown.shape = nil
    check(VideoBubble(recorded: unknown, area: CGSize(width: 640, height: 360)).center == VideoBubble().center
          && VideoBubble(recorded: unknown, area: CGSize(width: 640, height: 360)).shape == .circle, "a bubble whose place wasn't kept starts bottom right")

    let damaged = #"{"shows":false,"center":[2,-1],"size":5,"zoomedSize":0,"shape":"star"}"#
    let decoded = try JSONDecoder().decode(VideoBubble.self, from: Data(damaged.utf8))
    check(!decoded.shows && decoded.center == CGPoint(x: 1, y: 0) && decoded.cornerRadius == nil && decoded.roundness == 0.5 && decoded.size == VideoBubble.sizes.upperBound
          && decoded.zoomedSize == VideoBubble.zoomedSizes.lowerBound && decoded.shape == .circle && decoded.mirrors,
          "a saved bubble is kept on the canvas and in range, and what can't be read is the default")
    let saved = try JSONDecoder().decode(VideoBubble.self, from: JSONEncoder().encode(recorded))
    check(saved == recorded, "a bubble survives saving")

    let canvas = CGSize(width: 1000, height: 500)
    let bubble = VideoBubble()
    check(bubble.rect(canvas: canvas) == CGRect(x: 800, y: 40, width: 120, height: 120), "the bubble's square sits at its middle, a share of the shorter side")
    check(bubble.rect(canvas: canvas, zoomed: 1) == CGRect(x: 836, y: 40, width: 84, height: 84),
          "zoomed in, it shrinks to 70% toward its corner (\(bubble.rect(canvas: canvas, zoomed: 1)))")
    var corner = bubble
    corner.center = corner.place(in: .topLeft, canvas: canvas)
    check(abs(corner.center.x - 0.0775) < 1e-9 && abs(corner.center.y - 0.155) < 1e-9 && corner.corner(canvas: canvas) == .topLeft && bubble.corner(canvas: canvas) == nil,
          "a bubble put in a corner sits the margin from both edges, and knows it's there")
    check(corner.rect(canvas: canvas, zoomed: 1).minX == corner.rect(canvas: canvas).minX && corner.rect(canvas: canvas, zoomed: 1).maxY == corner.rect(canvas: canvas).maxY,
          "a bubble top left shrinks toward the top left")
    var outside = bubble
    outside.center = CGPoint(x: -1, y: 2)
    let kept = outside.clamped(canvas: canvas).center
    check(abs(kept.x - 0.06) < 1e-9 && abs(kept.y - 0.88) < 1e-9 && outside.rect(canvas: canvas) == CGRect(x: 0, y: 0, width: 120, height: 120),
          "a bubble moved off the canvas stays on it")

    let source = RecordingEvents.Source(kind: .area, frame: .init(x: 0, y: 0, width: 640, height: 360), scale: 1, videoSize: .init(width: 640, height: 360),
                                        displayID: 1, windowID: nil, app: nil)
    var events = RecordingEvents(duration: 3, framesPerSecond: 30, source: source, inVideo: .init(cursor: true, clicks: true, keys: true, camera: false))
    events.camera = film
    check(VideoEdit.asRecorded(events)?.bubble == recorded, "a recording handed out unedited draws the camera recorded beside it")
    events.inVideo.camera = true
    check(VideoEdit.asRecorded(events) == nil, "a camera in the picture isn't drawn again")
    var edit = VideoEdit()
    edit.bubble = recorded
    check(!edit.isIdentity && edit.changesPicture && edit.usesEvents, "drawing the camera is an edit that needs the events")
    edit.bubble?.shows = false
    check(edit.isIdentity && !edit.usesEvents, "a hidden camera leaves the recording as it is")
    check(try JSONDecoder().decode(VideoEdit.self, from: JSONEncoder().encode(VideoEdit())).bubble == nil, "an edit from before the camera has no bubble")

    let zooms = VideoCamera(zooms: [VideoZoom(start: 1, end: 3, scale: 2, focus: CGPoint(x: 0.3, y: 0.3))], pointer: nil)
    let partway = zooms.zoomedIn(at: 1.2)
    check(zooms.zoomedIn(at: 0.5) == 0 && zooms.zoomedIn(at: 2) == 1 && partway > 0 && partway < 1 && zooms.zoomedIn(at: 3.5) == 0,
          "the zoom's progress runs from 0 to 1 as it eases in, and back (\(partway))")
}

// MARK: - Renderer

private func videoBubbleRenderChecks() throws {
    let film = try makeBubbleFilm(name: "bubble-render")
    let canvas = CGSize(width: 320, height: 180)
    let screen = CIImage(color: CIColor(red: 0.1, green: 0.2, blue: 0.9)).cropped(to: CGRect(origin: .zero, size: canvas))
    let camera = CIImage(color: CIColor(red: 0.95, green: 0.1, blue: 0.1)).cropped(to: CGRect(x: 0, y: 0, width: 80, height: 90))
        .composited(over: CIImage(color: CIColor(red: 0.1, green: 0.9, blue: 0.1)).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 90)))
    var edit = VideoEdit()
    edit.bubble = VideoEdit.asRecorded(film.events)?.bubble
    edit.bubble?.mirrors = false
    edit.zooms = [VideoZoom(start: 1, end: 2.5, scale: 2, focus: CGPoint(x: 0.2, y: 0.2))]
    let renderer = VideoSceneRenderer(edit: edit, sourceSize: canvas, duration: 3, events: film.events)
    check(renderer.bubble != nil && !renderer.isPlain, "the renderer draws the bubble")
    func drawn(_ picture: CIImage?, at time: TimeInterval, _ renderer: VideoSceneRenderer = renderer) -> CGImage {
        VideoSceneCompositor.render(renderer.image(for: screen, camera: picture, at: time, canvas: canvas), size: canvas)!
    }
    let rest = renderer.bubbleRect(at: 0.5, canvas: canvas)!
    check(abs(rest.midX - 260) <= 1 && abs(rest.midY - 60) <= 1 && abs(rest.width - 60) <= 1, "the bubble is where it was while recording (\(rest))")
    let still = sides(drawn(camera, at: 0.5), rest, canvas: canvas)
    check(still.left == .red && still.right == .green, "the bubble shows the camera as filmed (\(still))")
    var mirrored = edit
    mirrored.bubble?.mirrors = true
    let flipped = sides(drawn(camera, at: 0.5, VideoSceneRenderer(edit: mirrored, sourceSize: canvas, duration: 3, events: film.events)), rest, canvas: canvas)
    check(flipped.left == .green && flipped.right == .red, "a mirrored bubble shows the camera as a mirror does (\(flipped))")
    let outside = drawn(camera, at: 0.5)
    check(shade(rgb(outside, 40, 40)) == .blue && shade(rgb(outside, rest.minX + 2, canvas.height - rest.maxY + 2)) == .blue,
          "around the round bubble, the recording shows")
    check(sides(drawn(nil, at: 0.5), rest, canvas: canvas) == (.blue, .blue), "without a camera picture at a moment, no bubble")

    let zoomed = renderer.bubbleRect(at: 1.75, canvas: canvas)!
    check(abs(zoomed.width - 42) <= 1 && abs(zoomed.maxX - rest.maxX) <= 1 && abs(zoomed.minY - rest.minY) <= 1,
          "zoomed in, the bubble shrinks toward its corner (\(zoomed))")
    let inZoom = sides(drawn(camera, at: 1.75), zoomed, canvas: canvas)
    check(inZoom.left == .red && inZoom.right == .green, "the zoom doesn't magnify or move the camera (\(inZoom))")

    var hidden = edit
    hidden.bubble?.shows = false
    hidden.zooms = []
    check(VideoSceneRenderer(edit: hidden, sourceSize: canvas, duration: 3, events: film.events).isPlain, "a hidden camera draws nothing")
    var inPicture = film.events
    inPicture.inVideo.camera = true
    check(VideoSceneRenderer(edit: edit, sourceSize: canvas, duration: 3, events: inPicture).bubble == nil, "a camera in the picture isn't drawn again")
}

// MARK: - Exports

private func videoBubbleExportChecks(_ film: BubbleFilm) throws {
    let media = try waiting { await VideoExport.cameraTrack(beside: film.screen, events: film.events) }
    check(media.map { abs($0.range.start.seconds - 1) < 0.02 && abs($0.range.end.seconds - 3) < 0.15 } == true,
          "the camera is found beside the recording, filmed from 1 s (\(String(describing: media?.range.start.seconds)))")
    var missing = film.events
    missing.camera?.file = "../elsewhere/\(RecordingCameraWriter.fileName)"
    check(try waiting { await VideoExport.cameraTrack(beside: film.screen.deletingLastPathComponent().appendingPathComponent("x/screen.mp4"), events: missing) } == nil,
          "a camera file outside the recording's folder isn't read")

    let asset = AVURLAsset(url: film.screen)
    let video = try waiting { try await asset.loadTracks(withMediaType: .video).first! }
    func composed(_ edit: VideoEdit) throws -> VideoEditComposition {
        try VideoEditComposition(videoTrack: video, audioTracks: [], timeMap: VideoTimeMap(edit: edit, duration: 3), camera: media.map { ($0.track, $0.range) })
    }
    check(try composed(VideoEdit()).camera != nil && composed(VideoEdit()).composition.tracks(withMediaType: .video).count == 2,
          "the camera plays as a second video track")
    check(try composed(VideoEdit(start: 0, end: 0.8)).camera == nil && composed(VideoEdit(start: 0, end: 0.8)).composition.tracks(withMediaType: .video).count == 1,
          "a kept part from before the camera came on has no camera track")

    var edit = VideoEdit()
    edit.bubble = VideoEdit.asRecorded(film.events)?.bubble
    edit.cuts = [VideoCut(start: 0.5, end: 1.5)]
    let canvas = CGSize(width: 320, height: 180)
    let rect = VideoSceneRenderer(edit: edit, sourceSize: canvas, duration: 3, events: film.events).bubbleRect(at: 2, canvas: canvas)!
    let output = TestEnv.temporary.appendingPathComponent("bubble-exports", isDirectory: true)
    let mp4 = output.appendingPathComponent("bubble.mp4")
    var result: Result<URL, Error>?
    VideoExport.mp4(from: film.screen, edit: edit, events: film.events, to: mp4) { result = $0 }
    spinUntil { result != nil }
    if case .failure(let error)? = result { print("NOTE: the camera export failed: \(error)") }
    check((try? result?.get()) == mp4, "the MP4 with the camera exports")
    let before = sides(try frame(of: mp4, at: 0.25), rect, canvas: canvas)
    check(before == (.blue, .blue), "before the camera came on, there's no bubble (\(before))")
    let after = sides(try frame(of: mp4, at: 1.2), rect, canvas: canvas)
    check(after.left == .green && after.right == .red, "after the cut, the bubble shows the camera, mirrored as it was recorded (\(after))")

    let gif = output.appendingPathComponent("bubble.gif")
    var gifResult: Result<URL, Error>?
    VideoExport.gif(from: film.screen, edit: edit, events: film.events, framesPerSecond: 10, to: gif) { gifResult = $0 }
    spinUntil { gifResult != nil }
    check((try? gifResult?.get()) == gif, "the GIF with the camera exports")
    guard let images = CGImageSourceCreateWithURL(gif as CFURL, nil), CGImageSourceGetCount(images) > 15,
          let early = CGImageSourceCreateImageAtIndex(images, 2, nil), let late = CGImageSourceCreateImageAtIndex(images, 12, nil) else {
        return check(false, "the camera GIF has its frames")
    }
    let gifScale = CGFloat(early.width) / canvas.width
    check(abs(gifScale - 1) < 0.01, "the GIF is as big as the recording (\(early.width))")
    let gifBefore = sides(early, rect, canvas: canvas), gifAfter = sides(late, rect, canvas: canvas)
    check(gifBefore == (.blue, .blue) && gifAfter.left == .green && gifAfter.right == .red, "the GIF draws the bubble once the camera is on (\(gifBefore), \(gifAfter))")
}

// MARK: - Editor

private func videoBubbleEditorChecks(_ film: BubbleFilm) throws {
    let previous = RecordingServices.library
    let library = BubbleLibrary()
    RecordingServices.library = library
    defer { RecordingServices.library = previous }
    let id = UUID()
    library.urls[id] = film.screen
    library.events[id] = film.events
    let editor = VideoEditorWindowController(entryID: id, videoURL: film.screen, edit: VideoEdit(), settings: TestEnv.settings)
    let window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    defer { editor.close() }
    spinUntil(20) { editor.info != nil && editor.hasPosterForTesting }
    check(library.edits[id]?.bubble == VideoEdit.asRecorded(film.events)?.bubble && editor.edit.bubble?.shows == true,
          "a recording with the camera beside it first opens with the camera's bubble, as it was recorded")
    editor.show(.look)
    let content = window.contentView!
    content.layoutSubtreeIfNeeded()
    let toggle = content.descendant("video.camera.show", as: NSSwitch.self)
    check(toggle?.state == .on && toggle?.isHiddenOrHasHiddenAncestor == false && content.descendant("video.camera.corner", as: NSSegmentedControl.self)?.selectedSegment == -1,
          "the Look tab shows the camera, in no corner")

    editor.seek(to: 2)
    spinUntil(10) { editor.posterImageForTesting != nil }
    let canvas = editor.previewCanvasForTesting
    guard let rect = editor.bubbleRectForTesting, let poster = editor.posterImageForTesting else { return check(false, "the paused frame draws the bubble") }
    let paused = sides(poster, rect, canvas: canvas)
    check(paused.left == .green && paused.right == .red, "the paused frame shows the camera in its bubble (\(paused))")
    try snapshot(editor, name: "video-editor-camera")

    // Dragging it in the preview moves it, as one step to undo; near a corner it settles there.
    let start = editor.edit.bubble!
    editor.dragBubble(by: CGVector(dx: -0.2, dy: -0.1), finished: false)
    editor.dragBubble(by: CGVector(dx: -0.3, dy: -0.2), finished: true)
    check(abs((editor.edit.bubble?.center.x ?? 0) - (start.center.x - 0.3)) < 0.001 && abs((editor.edit.bubble?.center.y ?? 0) - (start.center.y - 0.2)) < 0.001
          && library.edits[id]?.bubble == editor.edit.bubble, "dragging the bubble moves and saves it")
    window.undoManager?.undo()
    check(editor.edit.bubble == start, "one Undo puts the dragged bubble back")
    let corner = start.place(in: .topLeft, canvas: canvas)
    editor.dragBubble(by: CGVector(dx: corner.x - start.center.x + 0.01, dy: corner.y - start.center.y - 0.01), finished: true)
    check(editor.edit.bubble?.corner(canvas: canvas) == .topLeft && content.descendant("video.camera.corner", as: NSSegmentedControl.self)?.selectedSegment == 0,
          "dropped near a corner, the bubble settles in it")

    let size = content.descendant("video.camera.size", as: NSSlider.self)!
    size.doubleValue = 0.4
    _ = size.sendAction(size.action, to: size.target)
    check(editor.edit.bubble?.size == 0.4 && editor.edit.bubble?.corner(canvas: canvas) == .topLeft, "a bubble in a corner stays in it as it grows")
    let corners = content.descendant("video.camera.corner", as: NSSegmentedControl.self)!
    corners.selectedSegment = 3
    _ = corners.sendAction(corners.action, to: corners.target)
    check(editor.edit.bubble?.corner(canvas: canvas) == .bottomRight && library.edits[id]?.bubble?.corner(canvas: canvas) == .bottomRight, "a corner button moves it there")
    let mirror = content.descendant("video.camera.mirror", as: NSButton.self)!
    mirror.performClick(nil)
    check(editor.edit.bubble?.mirrors == false, "Mirror turns off")

    toggle?.performClick(nil)
    check(editor.edit.bubble?.shows == false && library.edits[id]?.bubble?.shows == false && editor.bubbleRectForTesting == nil
          && content.descendant("video.camera.size", as: NSSlider.self)?.isEnabled == false, "Show Camera turns the bubble off and is saved")
    window.undoManager?.undo()
    check(editor.edit.bubble?.shows == true, "Undo shows it again")

    // A recording without the camera beside it has no camera controls.
    let plain = try makeTestVideo(name: "bubble-none", seconds: 1, size: CGSize(width: 160, height: 90), audio: [])
    let other = UUID()
    library.urls[other] = plain
    let without = VideoEditorWindowController(entryID: other, videoURL: plain, edit: VideoEdit(), settings: TestEnv.settings)
    without.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    defer { without.close() }
    spinUntil(20) { without.info != nil }
    without.show(.look)
    check(without.window?.contentView?.descendant("video.camera.show", as: NSSwitch.self)?.isHiddenOrHasHiddenAncestor == true && without.edit.bubble == nil,
          "a recording without the camera beside it shows no camera controls")
}
