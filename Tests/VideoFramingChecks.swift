import AVFoundation
import Cocoa
import CoreImage

func runVideoFramingChecks() throws {
    let source = CGSize(width: 600, height: 200), canvas = CGSize(width: 200, height: 360)
    let context = CGContext(data: nil, width: 600, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for (index, color) in [NSColor.red, NSColor.green, NSColor.blue].enumerated() {
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: index * 200, y: 0, width: 200, height: 200))
    }
    let image = CIImage(cgImage: context.makeImage()!), ci = CIContext()
    func frame(_ edit: VideoEdit, at time: Double = 1, events: RecordingEvents? = nil) -> CGImage {
        let scene = VideoSceneRenderer(edit: edit, sourceSize: source, duration: 4, events: events)
        return ci.createCGImage(scene.image(for: image, at: time, canvas: canvas), from: CGRect(origin: .zero, size: canvas))!
    }
    var fit = VideoEdit()
    fit.look = VideoLook(aspect: .vertical)
    let fitted = frame(fit)
    check(pixelColor(fitted, 0.5, 0.05).g < 20 && pixelColor(fitted, 0.5, 0.5).g > 180,
          "Fit keeps the entire wide recording inside a portrait canvas")
    var fill = fit
    fill.look?.framing = .fill
    let filled = frame(fill)
    check([0.05, 0.5, 0.95].allSatisfy { pixelColor(filled, 0.5, $0).g > 180 },
          "Fill uniformly enlarges the recording to cover the portrait canvas without letterboxing")
    var follow = fill
    follow.look?.framing = .followPointer
    var events = makeTestEvents(duration: 4, size: source, clicks: [])
    events.cursor = stride(from: 0.0, through: 4.0, by: 1 / 60).map { t in
        .init(t: t, x: t < 2 ? -100 : 700, y: 100)
    }
    let left = frame(follow, at: 0.5, events: events), right = frame(follow, at: 3.5, events: events)
    check(pixelColor(left, 0.5, 0.5).r > 180 && pixelColor(right, 0.5, 0.5).b > 180,
          "Follow Pointer reframes across the recording even when no pointer or zoom is drawn")
    check(pixelColor(left, 0.05, 0.5).r > 180 && pixelColor(right, 0.95, 0.5).b > 180,
          "a pointer outside the recording cannot pan beyond the image edges")
    check(follow.usesEvents && VideoSceneRenderer(edit: follow, sourceSize: source, duration: 4, events: events).movesBetweenFrames,
          "following loads recorded pointer data and requests smooth synthesized frames")
    let noEvents = frame(follow)
    check(pixelColor(noEvents, 0.5, 0.05).g > 180, "Follow Pointer falls back to centered Fill when pointer data is absent")
    follow.crop = CGRect(x: 0.3, y: 0, width: 0.4, height: 1)
    let cropped = frame(follow, at: 0.5, events: events)
    check(pixelColor(cropped, 0.5, 0.5).g > 180, "reframing keeps the selected crop and interprets pointer positions inside it")
    let decoded = try JSONDecoder().decode(VideoLook.self, from: JSONEncoder().encode(follow.look))
    check(decoded.framing == .followPointer, "the chosen framing survives saving and reopening")
    let old = try JSONDecoder().decode(VideoLook.self, from: Data("{\"aspect\":\"vertical\"}".utf8))
    check(old.framing == .fit, "old recording edits retain their original Fit framing")

    // Verify the actual encoded export uses the same fill, not just the preview renderer.
    let video = try makeQuarterVideo(name: "framing-source", size: CGSize(width: 640, height: 360))
    var exported = VideoEdit()
    exported.look = VideoLook(aspect: .vertical, framing: .fill)
    let destination = TestEnv.temporary.appendingPathComponent("framing-fill.mp4")
    var result: Result<URL, Error>?
    VideoExport.mp4(from: video, edit: exported, to: destination) { result = $0 }
    let deadline = Date(timeIntervalSinceNow: 45)
    while result == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    check((try? result?.get()) == destination, "a portrait Fill MP4 exports successfully")
    if let output = movieFrame(destination, at: 1) {
        check(output.height > output.width && pixelColor(output, 0.2, 0.05).g > 150,
              "the exported portrait video is filled with recording pixels at its top edge")
    } else { check(false, "the portrait export can be decoded") }
}
