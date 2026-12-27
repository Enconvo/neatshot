import AVFoundation
import Cocoa

/// Checks for a phone recording's device frame: where the screen and its frame sit, the frame drawn around the video
/// and zoomed with it, the MP4 export, and the Look tab's switch and colors.
func videoDeviceChecks() throws {
    try videoDeviceModelChecks()
    try videoDeviceRenderChecks()
    let size = CGSize(width: 300, height: 600)
    let film = try makeTestVideo(name: "phone", seconds: 3, fps: 10, size: size, audio: [])
    try videoDeviceExportChecks(film)
    try videoDeviceEditorChecks(film, size: size)
}

private let iPhone = RecordingEvents.Device(.iPhone, frame: .silver)

// MARK: - Model

private func videoDeviceModelChecks() throws {
    let source = CGSize(width: 300, height: 600)
    let framed = VideoLook(device: iPhone)
    check(!framed.isPlain && VideoLook().device == nil, "a look with a device frame isn't plain, and none has one by default")
    // 4% of the shorter side around the screen: 12 pixels.
    let canvas = VideoSceneLayout.canvasSize(source: source, look: framed)
    check(canvas == CGSize(width: 324, height: 624), "the canvas grows by the frame around the screen (\(canvas))")
    let layout = VideoSceneLayout(source: source, canvas: canvas, look: framed)
    check(layout.content == CGRect(x: 12, y: 12, width: 300, height: 600) && layout.outer == CGRect(x: 0, y: 0, width: 324, height: 624),
          "the screen keeps its pixels, the frame just around it (\(layout.content), \(layout.outer.map { "\($0)" } ?? "none"))")
    check(abs(layout.cornerRadius - 40.5) < 0.01 && abs(layout.outerRadius - 52.5) < 0.01,
          "the screen has the phone's corners and the frame follows them (\(layout.cornerRadius), \(layout.outerRadius))")
    var rounded = framed
    rounded.roundness = 1
    check(VideoSceneLayout(source: source, canvas: canvas, look: rounded).cornerRadius == layout.cornerRadius, "Corners don't change a framed screen")
    let tablet = VideoLook(device: RecordingEvents.Device(.iPad, frame: .silver)), landscape = CGSize(width: 800, height: 600)
    let iPad = VideoSceneLayout(source: landscape, canvas: VideoSceneLayout.canvasSize(source: landscape, look: tablet), look: tablet)
    check(abs(iPad.cornerRadius - 21) < 0.01 && iPad.canvas == CGSize(width: 848, height: 648), "an iPad's screen has its own, smaller corners (\(iPad.cornerRadius))")

    let plain = VideoLook(roundness: 1)
    let unframed = VideoSceneLayout(source: source, canvas: VideoSceneLayout.canvasSize(source: source, look: plain), look: plain)
    check(VideoSceneLayout.canvasSize(source: source, look: plain) == source && unframed.outer == nil && unframed.cornerRadius == 15,
          "without a frame, the canvas and corners are as before")

    // In a shape, padded: the screen and frame fit together, centered.
    var padded = framed
    padded.aspect = .wide
    padded.padding = 0.1
    let wide = VideoSceneLayout.canvasSize(source: source, look: padded)
    let inside = VideoSceneLayout(source: source, canvas: wide, look: padded)
    let room = CGRect(origin: .zero, size: wide).insetBy(dx: 0.1 * wide.height, dy: 0.1 * wide.height)
    check(wide == CGSize(width: 576, height: 324) && inside.outer.map { room.insetBy(dx: -1, dy: -1).contains($0) && abs($0.midX - wide.width / 2) < 0.5 } == true
          && abs(inside.content.width / inside.content.height - 0.5) < 0.001,
          "in 16:9 with padding, the framed screen fits inside the padding, centered (\(wide), \(inside.outer.map { "\($0)" } ?? "none") in \(room))")

    let decoder = JSONDecoder()
    let saved = try JSONEncoder().encode(framed)
    check(try decoder.decode(VideoLook.self, from: saved) == framed, "the device frame is saved with the look")
    let old = try decoder.decode(VideoLook.self, from: Data(#"{"background":"mist","padding":0.06}"#.utf8))
    check(old.device == nil && old.background == "mist", "a look saved before there were frames has none")
    let odd = try decoder.decode(VideoLook.self, from: Data(#"{"background":"mist","device":{"kind":"watch","frameColor":"red"}}"#.utf8))
    check(odd.device == nil && odd.background == "mist", "an unknown device reads as none, the rest as saved")
}

// MARK: - Rendering

/// 0–255 sRGB at pixel `x`, `y` from the top left.
private func color(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> (r: Int, g: Int, b: Int) {
    pixelColor(image, (x + 0.5) / CGFloat(image.width), (y + 0.5) / CGFloat(image.height))
}

private func isSilver(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r > 200 && c.g > 200 && c.b > 200 && abs(c.r - c.b) < 14 }
private func isBlack(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r < 24 && c.g < 24 && c.b < 24 }
private func isGraphite(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r < 50 && c.g < 50 && c.b < 54 && c.r > 12 }
private func isSky(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.b > 200 && c.r < 120 && c.g > 90 && c.g < 200 }

private func videoDeviceRenderChecks() throws {
    let size = CGSize(width: 300, height: 600)
    let source = CIImage(color: CIColor(red: 0.2, green: 0.6, blue: 1, alpha: 1, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)
        .cropped(to: CGRect(origin: .zero, size: size))
    func drawn(_ edit: VideoEdit, at time: TimeInterval = 0.5) -> CGImage {
        let renderer = VideoSceneRenderer(edit: edit, sourceSize: size, duration: 3, events: nil)
        return VideoSceneCompositor.render(renderer.image(for: source, at: time, canvas: renderer.canvasSize), size: renderer.canvasSize)!
    }
    var edit = VideoEdit()
    edit.look = VideoLook(device: iPhone)
    check(!VideoSceneRenderer(edit: edit, sourceSize: size, duration: 3, events: nil).isPlain, "a device frame is drawn")
    let picture = drawn(edit)
    check(picture.width == 324 && picture.height == 624, "the frame is drawn on a canvas its size (\(picture.width) × \(picture.height))")
    check(isSilver(color(picture, 6, 312)) && isSilver(color(picture, 162, 6)) && isSilver(color(picture, 318, 312)) && isSilver(color(picture, 162, 618)),
          "the frame goes around the screen (\(color(picture, 6, 312)))")
    check(isSky(color(picture, 162, 312)) && isSky(color(picture, 13, 312)) && isSky(color(picture, 162, 13)), "the screen shows the recording, up to its edge (\(color(picture, 13, 312)))")
    // The frame's corner and the screen's share a center, 52.5 pixels in; 46 out from it along the diagonal is between
    // the screen's corner (40.5) and the frame's (52.5).
    check(isSilver(color(picture, 20, 20)) && isSilver(color(picture, 303, 603)), "the screen's rounded corners show the frame (\(color(picture, 20, 20)))")
    check(isBlack(color(picture, 1, 1)) && isBlack(color(picture, 322, 622)), "outside the frame's rounded corners, the canvas (\(color(picture, 1, 1)))")

    // On a light background, padded, with a shadow: the shadow and padding go around the frame.
    edit.look = VideoLook(background: "mist", padding: 0.1, shadow: 1, device: RecordingEvents.Device(.iPhone, frame: .graphite))
    let renderer = VideoSceneRenderer(edit: edit, sourceSize: size, duration: 3, events: nil)
    let layout = renderer.layout(for: renderer.canvasSize)
    let onBackground = drawn(edit)
    guard let outer = layout.outer else { return check(false, "a padded frame has its outside") }
    let band = (outer.minX + layout.content.minX) / 2, middle = CGFloat(onBackground.height) / 2
    check(isGraphite(color(onBackground, band, middle)) && isSky(color(onBackground, layout.content.minX + 3, middle)),
          "padded, the frame is still just around the screen (\(color(onBackground, band, middle)))")
    let far = color(onBackground, 3, middle), near = color(onBackground, outer.minX - 3, middle)
    check(near.r + near.g + near.b < far.r + far.g + far.b - 20, "the shadow falls around the frame (\(near) beside it, \(far) away)")

    // Zoomed in by a quarter (the least) on the middle: the frame grows with the screen.
    edit.zooms = [VideoZoom(start: 1, end: 3, scale: 1.25, focus: CGPoint(x: 0.5, y: 0.5))]
    let zoomed = drawn(edit, at: 2)
    let center = renderer.canvasSize.width / 2, moved = center + (band - center) * 1.25
    check(isGraphite(color(zoomed, moved, middle)) && isSky(color(zoomed, band + 3, middle)),
          "zoomed in, the frame moves out with the screen (\(color(zoomed, moved, middle)) at \(Int(moved)), \(color(zoomed, band + 3, middle)) inside)")
}

// MARK: - Export

private func videoDeviceExportChecks(_ film: URL) throws {
    var edit = VideoEdit()
    edit.look = VideoLook(device: RecordingEvents.Device(.iPhone, frame: .gold))
    let output = TestEnv.temporary.appendingPathComponent("device-exports", isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let mp4 = output.appendingPathComponent("framed.mp4")
    try? FileManager.default.removeItem(at: mp4)
    var result: Result<URL, Error>?
    VideoExport.mp4(from: film, edit: edit, to: mp4) { result = $0 }
    deviceSpin(60) { result != nil }
    if case .failure(let error)? = result { print("NOTE: the framed export failed: \(error)") }
    check((try? result?.get()) == mp4, "the MP4 in a device frame exports")
    let picture = try deviceFrame(of: mp4, at: 1)
    let bezel = color(picture, 6, 312), screen = color(picture, 162, 100), corner = color(picture, 1, 1)
    check(picture.width == 324 && picture.height == 624, "the MP4 is the framed size (\(picture.width) × \(picture.height))")
    // Gold is 201, 183, 156; the recording's top is 102 green, 153 blue.
    check(bezel.r > 180 && bezel.g > 160 && bezel.g < 205 && bezel.b > 130 && bezel.b < 180, "the MP4 has the gold frame (\(bezel))")
    check(abs(screen.g - 102) < 20 && abs(screen.b - 153) < 20 && isBlack(corner), "and the recording in it, the corners outside it dark (\(screen), \(corner))")
}

private func deviceFrame(of url: URL, at seconds: Double) throws -> CGImage {
    var result: Result<CGImage, Error>?
    Task { @MainActor in
        do {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            result = .success(try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image)
        } catch { result = .failure(error) }
    }
    deviceSpin(30) { result != nil }
    guard let result else { throw VideoExportError.noVideo }
    return try result.get()
}

// MARK: - Editor

private func videoDeviceEditorChecks(_ film: URL, size: CGSize) throws {
    let previous = RecordingServices.library, previousLook = TestEnv.settings.defaultVideoLook, previousFrame = TestEnv.settings.phoneDeviceFrame
    let library = DeviceLibrary()
    RecordingServices.library = library
    TestEnv.settings.defaultVideoLook = nil
    TestEnv.settings.phoneDeviceFrame = true
    defer {
        RecordingServices.library = previous
        TestEnv.settings.defaultVideoLook = previousLook
        TestEnv.settings.phoneDeviceFrame = previousFrame
    }
    var events = makeTestEvents(duration: 3, size: size, clicks: [])
    events.source.kind = .phone
    let goldPhone = RecordingEvents.Device(.iPhone, frame: .gold), silverPhone = RecordingEvents.Device(.iPhone, frame: .silver)
    events.source.device = goldPhone
    let id = UUID()
    library.urls[id] = film
    library.events[id] = events
    let editor = VideoEditorWindowController(entryID: id, videoURL: film, edit: VideoEdit(), settings: TestEnv.settings)
    let window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    defer { editor.close() }
    deviceSpin(20) { editor.info != nil && editor.hasPosterForTesting }
    check(editor.edit.look?.device == goldPhone && library.edits[id]?.look?.device == goldPhone,
          "a phone recording first opens in its device frame, in the color it was recorded in")
    let canvas = editor.previewCanvasForTesting
    check(abs(canvas.width / canvas.height - 324.0 / 624) < 0.01, "the preview is the framed shape (\(canvas))")

    editor.show(.look)
    let content = window.contentView!
    content.layoutSubtreeIfNeeded()
    let toggle = content.descendant("video.look.device", as: NSSwitch.self)
    let gold = content.descendant("video.look.device.gold", as: SwatchButton.self), silver = content.descendant("video.look.device.silver", as: SwatchButton.self)
    check(toggle?.isHiddenOrHasHiddenAncestor == false && toggle?.state == .on && gold?.isChosen == true && silver?.isChosen == false,
          "the Look tab shows the frame on, in its color")
    check(content.descendant("video.look.corners")?.isHiddenOrHasHiddenAncestor == true, "Corners are hidden: the frame has the phone's")

    editor.seek(to: 1)
    deviceSpin(10) { editor.posterImageForTesting != nil }
    if let poster = editor.posterImageForTesting {
        let scale = CGFloat(poster.width) / 324, bezel = color(poster, 6 * scale, CGFloat(poster.height) / 2)
        check(bezel.r > 180 && bezel.b < 180 && bezel.r - bezel.b > 25, "the paused frame shows the gold frame (\(bezel))")
    } else {
        check(false, "the paused frame draws")
    }
    try snapshot(editor, name: "video-editor-device")

    silver?.performClick(nil)
    check(editor.edit.look?.device == silverPhone && library.edits[id]?.look?.device?.frameColor == .silver && silver?.isChosen == true,
          "a swatch changes the frame's color")
    content.descendant("video.look.preset.1", as: EditorPillButton.self)?.performClick(nil)
    check(editor.edit.look?.background == VideoLook.presets[1].look.background && editor.edit.look?.device?.frameColor == .silver
          && content.descendant("video.look.preset.1", as: EditorPillButton.self)?.isChosen == true,
          "a preset keeps the frame, and shows as chosen")
    content.descendant("video.look.saveDefault", as: NSButton.self)?.performClick(nil)
    check(TestEnv.settings.defaultVideoLook?.background == VideoLook.presets[1].look.background && TestEnv.settings.defaultVideoLook?.device == nil,
          "saving the look as the default leaves the phone's frame out")
    toggle?.state = .off
    _ = toggle.map { $0.sendAction($0.action, to: $0.target) }
    check(editor.edit.look?.device == nil && editor.edit.look?.background == VideoLook.presets[1].look.background
          && content.descendant("video.look.corners")?.isHiddenOrHasHiddenAncestor == false && silver?.isEnabled == false,
          "turning the frame off keeps the rest of the look, and brings Corners back")
    check(abs(editor.previewCanvasForTesting.width / editor.previewCanvasForTesting.height - 0.5) < 0.01, "and the preview is the screen's shape again")
    toggle?.state = .on
    _ = toggle.map { $0.sendAction($0.action, to: $0.target) }
    check(editor.edit.look?.device == goldPhone, "turned back on, it's the phone's own color again")
    TestEnv.settings.defaultVideoLook = nil

    // With Device frame off in Phone settings, a phone recording opens without one, and can be given one.
    TestEnv.settings.phoneDeviceFrame = false
    let bareID = UUID()
    library.urls[bareID] = film
    library.events[bareID] = events
    let bare = VideoEditorWindowController(entryID: bareID, videoURL: film, edit: VideoEdit(), settings: TestEnv.settings)
    bare.window!.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    bare.window!.orderFront(nil)
    defer { bare.close() }
    deviceSpin(20) { bare.info != nil }
    bare.show(.look)
    bare.window?.contentView?.layoutSubtreeIfNeeded()
    let bareToggle = bare.window?.contentView?.descendant("video.look.device", as: NSSwitch.self)
    check(bare.edit.look?.device == nil && bareToggle?.isHiddenOrHasHiddenAncestor == false && bareToggle?.state == .off,
          "with Device frame off for phones, it opens without one, and offers it")

    // A recording of the Mac's screen has no phone to frame.
    let screenID = UUID()
    library.urls[screenID] = film
    library.events[screenID] = makeTestEvents(duration: 3, size: size, clicks: [])
    TestEnv.settings.phoneDeviceFrame = true
    let screen = VideoEditorWindowController(entryID: screenID, videoURL: film, edit: VideoEdit(), settings: TestEnv.settings)
    screen.window!.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    screen.window!.orderFront(nil)
    defer { screen.close() }
    deviceSpin(20) { screen.info != nil }
    screen.show(.look)
    screen.window?.contentView?.layoutSubtreeIfNeeded()
    check(screen.edit.look?.device == nil && screen.window?.contentView?.descendant("video.look.device", as: NSSwitch.self)?.isHiddenOrHasHiddenAncestor == true,
          "a screen recording opens without a frame and doesn't offer one")
}

/// Recordings in memory, with their events.
private final class DeviceLibrary: RecordingLibrary {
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

private func deviceSpin(_ timeout: TimeInterval, _ done: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !done() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
}
