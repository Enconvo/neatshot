import AVFoundation
import Cocoa

/// Checks for the moments flagged while recording: flags on the editor's ruler, dragged edges snapping to them, and ;
/// and ' jumping between them.
func videoMarkerChecks() throws {
    let previous = RecordingServices.library
    let library = MarkerLibrary()
    RecordingServices.library = library
    defer { RecordingServices.library = previous }
    let size = CGSize(width: 320, height: 180)
    let source = try makeTestVideo(name: "markers", seconds: 4, fps: 10, size: size, audio: [])
    var events = makeTestEvents(duration: 4, size: size, clicks: [])
    events.markers = [.init(t: 2.5), .init(t: 1), .init(t: 9)]
    let id = UUID()
    library.urls[id] = source
    library.events[id] = events
    let editor = VideoEditorWindowController(entryID: id, videoURL: source, edit: VideoEdit(), settings: TestEnv.settings)
    let window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    defer { editor.close() }
    markerSpin(20) { editor.info != nil && editor.hasTimelineMediaForTesting }
    let timeline = editor.timeline
    check(timeline.markers == [1, 2.5], "the moments flagged while recording are on the ruler in order, one past the end left out (\(timeline.markers))")
    window.contentView?.layoutSubtreeIfNeeded()
    if let picture = timeline.bitmapImageRepForCachingDisplay(in: timeline.bounds) {
        timeline.cacheDisplay(in: timeline.bounds, to: picture)
        let scale = CGFloat(picture.pixelsWide) / max(1, timeline.bounds.width)
        let flag = picture.colorAt(x: Int(timeline.x(for: 1) * scale), y: Int((VideoTimelineView.rulerRect.maxY - 4) * scale))?.usingColorSpace(.sRGB)
        check(flag.map { $0.greenComponent > $0.redComponent + 0.2 && $0.greenComponent > $0.blueComponent + 0.15 } == true,
              "each is flagged on the ruler (\(flag.map { "\($0)" } ?? "none"))")
    } else {
        check(false, "the timeline draws")
    }
    check(window.contentView?.descendant("video.markerKeys", as: NSTextField.self).map { !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains("; '") } == true,
          "the footer says which keys jump between them")
    try snapshot(editor, name: "video-editor-markers")

    editor.seek(to: 0)
    let next = keyEvent("'", code: 39, window: window), back = keyEvent(";", code: 41, window: window)
    check(editor.handleKey(next) && abs(editor.currentTime - 1) < 0.01, "' jumps to the next marker (\(editor.currentTime))")
    check(editor.handleKey(next) && abs(editor.currentTime - 2.5) < 0.01, "and on to the one after (\(editor.currentTime))")
    check(!editor.handleKey(next) && abs(editor.currentTime - 2.5) < 0.01, "past the last there's none to jump to")
    check(editor.handleKey(back) && abs(editor.currentTime - 1) < 0.01, "; jumps back to the one before (\(editor.currentTime))")
    check(!editor.handleKey(keyEvent("'", code: 39, window: window, modifiers: .command)), "⌘' is left to the menu")

    // An edge dragged near a marker snaps to it, the playhead well away.
    editor.setCuts([VideoCut(start: 1.5, end: 2)], finished: true)
    editor.seek(to: 0.2)
    let film = VideoTimelineView.filmRect.midY
    let edge = timeline.convert(NSPoint(x: timeline.rect(of: editor.edit.cuts[0]).maxX - 2, y: film), to: nil)
    let near = timeline.convert(NSPoint(x: timeline.x(for: 2.5) + 3, y: film), to: nil)
    timeline.mouseDown(with: mouseEvent(.leftMouseDown, edge.x, edge.y, window: window))
    timeline.mouseDragged(with: mouseEvent(.leftMouseDragged, near.x, near.y, window: window))
    check(timeline.snapGuide == 2.5, "a cut's end dragged near a marker shows it snapping there (\(timeline.snapGuide.map { "\($0)" } ?? "none"))")
    timeline.mouseUp(with: mouseEvent(.leftMouseUp, near.x, near.y, window: window))
    check(editor.edit.cuts.first?.end == 2.5, "and lands on the marker (\(editor.edit.cuts.first?.end ?? 0))")

    // A recording without markers has none to jump to.
    let plainID = UUID()
    library.urls[plainID] = source
    library.events[plainID] = makeTestEvents(duration: 4, size: size, clicks: [])
    let plain = VideoEditorWindowController(entryID: plainID, videoURL: source, edit: VideoEdit(), settings: TestEnv.settings)
    plain.window!.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    plain.window!.orderFront(nil)
    defer { plain.close() }
    markerSpin(20) { plain.info != nil }
    check(plain.timeline.markers.isEmpty && !plain.handleKey(keyEvent("'", code: 39, window: plain.window!))
          && plain.window?.contentView?.descendant("video.markerKeys", as: NSTextField.self)?.isHiddenOrHasHiddenAncestor == true,
          "a recording without markers has none to jump to, and the footer doesn't mention them")
}

/// Recordings in memory, with their events.
private final class MarkerLibrary: RecordingLibrary {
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

private func markerSpin(_ timeout: TimeInterval, _ done: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !done() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
}
