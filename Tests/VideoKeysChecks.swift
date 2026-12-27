import Cocoa
import CoreImage

/// The recorded keys as the editor draws them: run together as the live display runs them, in a card over the canvas
/// that zooms don't move, and left out where cut or hidden.
func videoKeysChecks() {
    let keys: [RecordingEvents.Key] = [.init(t: 1, text: "⌘C"), .init(t: 2, text: "H"), .init(t: 2.2, text: "E"), .init(t: 2.4, text: "Y"),
                                       .init(t: 2.6, text: "⌘V"), .init(t: 10, text: "A")]
    let cards = VideoKeyCard.cards(keys)
    check(cards.map(\.text) == ["⌘C", "HEY", "⌘V", "A"] && cards.map(\.follows) == [false, true, true, false],
          "typed letters run into a word, a shortcut stands alone, and a key while a card shows replaces it (\(cards.map(\.text)))")
    check(cards.first.map { $0.start == 1 && $0.end == 2 } == true && cards[1].text(at: 2.1) == "H" && cards[1].text(at: 2.3) == "HE"
          && abs(cards[2].end - (2.6 + VideoKeysStyle.holdTime)) < 0.0001 && cards[1].end == 2.6,
          "a card shows from its first key to the next card, or a moment after its last key")

    let size = CGSize(width: 960, height: 540)
    func pixels(_ image: CIImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: Int(size.width * size.height) * 4)
        VideoSceneCompositor.context.render(image, toBitmap: &bytes, rowBytes: Int(size.width) * 4, bounds: CGRect(origin: .zero, size: size),
                                            format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return bytes
    }
    let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(origin: .zero, size: size))
    let plain = pixels(gray)
    /// The rows (top down) that differ from the plain picture.
    func changedRows(_ bytes: [UInt8]) -> ClosedRange<Int>? {
        let rows = (0..<Int(size.height)).filter { y in
            stride(from: 0, to: Int(size.width), by: 2).contains { x in abs(Int(bytes[(y * Int(size.width) + x) * 4]) - Int(plain[(y * Int(size.width) + x) * 4])) > 6 }
        }
        guard let first = rows.first, let last = rows.last else { return nil }
        return first...last
    }
    var events = makeTestEvents(duration: 12, size: size, clicks: [])
    events.keys = keys
    var edit = VideoEdit()
    edit.keys = VideoKeysStyle()
    func frame(_ edit: VideoEdit, _ events: RecordingEvents, at time: TimeInterval) -> [UInt8] {
        pixels(VideoSceneRenderer(edit: edit, sourceSize: size, duration: 12, events: events).image(for: gray, at: time, canvas: size))
    }
    let renderer = VideoSceneRenderer(edit: edit, sourceSize: size, duration: 12, events: events)
    // For a look: the typed word over a picture with a look and a zoom, written to build/tests.
    var looked = edit
    looked.look = VideoLook.presets[1].look
    looked.zooms = [VideoZoom(start: 1.5, end: 4, scale: 1.6, focus: CGPoint(x: 0.3, y: 0.4))]
    let review = VideoSceneRenderer(edit: looked, sourceSize: size, duration: 12, events: events)
        .image(for: gray, at: 2.5, canvas: VideoSceneLayout.canvasSize(source: size, look: looked.look ?? VideoLook()))
    if let drawn = VideoSceneCompositor.context.createCGImage(review, from: review.extent) {
        try? NSBitmapImageRep(cgImage: drawn).representation(using: .png, properties: [:])?.write(to: TestEnv.output.appendingPathComponent("video-keys-card.png"))
    }
    check(renderer.drawsKeys && !renderer.isPlain && renderer.movesBetweenFrames, "keys recorded apart from the picture are drawn")
    let shown = changedRows(frame(edit, events, at: 1.5))
    // The live display's card: 52 points high, 40 above the bottom, here a pixel a point (rows count from the top).
    check(changedRows(frame(edit, events, at: 0.5)) == nil && shown.map { $0.lowerBound > 400 && $0.lowerBound < 460 && $0.upperBound < 540 } == true,
          "a shortcut shows in a card near the bottom while it's pressed, and nothing before (rows \(shown.map { "\($0)" } ?? "none"))")
    check(changedRows(frame(edit, events, at: 6)) == nil, "the card goes a moment after the last key")
    var top = edit
    top.keys?.position = .top
    check(changedRows(frame(top, events, at: 1.5)).map { $0.upperBound < 140 } == true, "the card can sit at the top instead")
    var zoomed = edit
    zoomed.zooms = [VideoZoom(start: 0.5, end: 3, scale: 2, focus: CGPoint(x: 0.2, y: 0.8))]
    check(changedRows(frame(zoomed, events, at: 1.5)) == shown, "a zoom neither moves nor magnifies the card")
    var hidden = edit
    hidden.hiddenKeys = [1]
    check(changedRows(frame(hidden, events, at: 1.5)) == nil && changedRows(frame(hidden, events, at: 2.1)) != nil,
          "a card hidden on the keys lane isn't drawn, and the others still are")
    var cut = edit
    cut.cuts = [VideoCut(start: 0.8, end: 1.2)]
    check(changedRows(frame(cut, events, at: 1.5)) == nil, "keys pressed in a cut aren't drawn")
    var burnedIn = events
    burnedIn.inVideo.keys = true
    check(!VideoSceneRenderer(edit: edit, sourceSize: size, duration: 12, events: burnedIn).drawsKeys, "keys already in the picture aren't drawn again")
    // 23 letters at twice the size would be wider than the picture.
    var long = events
    long.keys = (0..<40).map { RecordingEvents.Key(t: 1 + Double($0) * 0.05, text: "W") }
    var large = edit
    large.keys?.size = 2
    let wide = frame(large, long, at: 2.12)
    let columns = (0..<Int(size.width)).filter { x in abs(Int(wide[(410 * Int(size.width) + x) * 4]) - Int(plain[0])) > 6 }
    check(!columns.isEmpty && (columns.first ?? 0) > 0 && (columns.last ?? Int(size.width)) < Int(size.width) - 1,
          "a long run of letters stays inside the picture (\(columns.first ?? -1)–\(columns.last ?? -1))")
}
