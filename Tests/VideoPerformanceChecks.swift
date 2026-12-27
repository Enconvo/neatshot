import Cocoa

/// The loading callbacks, timeline seeking and resize all run while the UI heartbeat is watched.
func runVideoPerformanceChecks() throws {
    let source = try makeTestVideo(name: "interface-performance", seconds: 4, size: CGSize(width: 1920, height: 1080))
    let previousLibrary = RecordingServices.library
    RecordingServices.library = TestEnv.store("video-performance")
    defer { RecordingServices.library = previousLibrary }
    // The first open after a build pages the code back in, so it is logged but not checked (ActionLatency times
    // first opens too); the checks measure the open after it.
    let first = openOffScreen(source)
    var firstBeat = CFAbsoluteTimeGetCurrent(), firstGap = 0.0
    let firstTimer = Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { _ in
        let now = CFAbsoluteTimeGetCurrent()
        firstGap = max(firstGap, (now - firstBeat) * 1000)
        firstBeat = now
    }
    waitForMedia(first.editor)
    let firstReadyMS = (CFAbsoluteTimeGetCurrent() - first.start) * 1000
    firstTimer.invalidate()
    first.editor.close()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))

    let (editor, start, creationMS) = openOffScreen(source)
    let window = editor.window!, content = window.contentView!
    var previousBeat = CFAbsoluteTimeGetCurrent(), maxGap = 0.0
    // Each gap and when it ended, so a miss says whether loading, scrubbing or resizing held the main thread.
    var beats: [(end: Double, gap: Double)] = []
    let timer = Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { _ in
        let now = CFAbsoluteTimeGetCurrent()
        let gap = (now - previousBeat) * 1000
        maxGap = max(maxGap, gap)
        beats.append((now, gap))
        previousBeat = now
    }
    defer { timer.invalidate(); editor.close() }
    waitForMedia(editor)
    check(editor.hasPosterForTesting && editor.hasTimelineMediaForTesting && editor.loadError == nil,
          "the video preview, filmstrip and both sound waveforms become ready")
    let scrubStart = CFAbsoluteTimeGetCurrent()
    let readyMS = (scrubStart - start) * 1000
    var seeks: [Double] = []
    for index in 0..<24 {
        let target = Double((index * 7) % 40) / 10
        let started = CFAbsoluteTimeGetCurrent()
        editor.seek(to: target)
        content.layoutSubtreeIfNeeded()
        if let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) { content.cacheDisplay(in: content.bounds, to: bitmap) }
        seeks.append((CFAbsoluteTimeGetCurrent() - started) * 1000)
        check(abs(editor.currentTime - target) < 0.001, "video scrub \(index + 1) moves the playhead to the requested time")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    let resizeStart = CFAbsoluteTimeGetCurrent()
    window.setContentSize(NSSize(width: 1300, height: 820))
    content.layoutSubtreeIfNeeded()
    let resizeMS = (CFAbsoluteTimeGetCurrent() - resizeStart) * 1000
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
    let warm = Array(seeks.dropFirst()).sorted()
    func phaseGap(_ phase: Range<Double>) -> Double { beats.filter { phase.contains($0.end) }.map(\.gap).max() ?? 0 }
    let report: [String: Any] = ["host": ProcessInfo.processInfo.hostName, "creationMS": creationMS, "mediaReadyMS": readyMS,
                               "seekMedianMS": warm[warm.count / 2], "seekMaxMS": seeks.max()!, "mainThreadMaxGapMS": maxGap,
                               "resizeMS": resizeMS, "seeksMS": seeks, "firstOpenCreationMS": first.creationMS,
                               "firstOpenMediaReadyMS": firstReadyMS, "firstOpenMainThreadMaxGapMS": firstGap]
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        .write(to: TestEnv.output.appendingPathComponent("video-interface-performance.json"), options: .atomic)
    print(String(format: "TIMING: video first open (not checked) create %.1f, ready %.1f, UI gap %.1f ms", first.creationMS, firstReadyMS, firstGap))
    print(String(format: "TIMING: video create %.1f, ready %.1f, scrub median %.1f / max %.1f, UI gap %.1f (loading %.1f, scrubbing %.1f, resizing %.1f), resize %.1f ms",
                 creationMS, readyMS, warm[warm.count / 2], seeks.max()!, maxGap, phaseGap(start..<scrubStart), phaseGap(scrubStart..<resizeStart), phaseGap(resizeStart..<Double.infinity), resizeMS))
    check(creationMS < 500 && readyMS < 3000, "the video editor opens and loads its media promptly")
    check(seeks.enumerated().allSatisfy { index, value in value < (index == 0 ? 250 : 100) } && maxGap < 100 && resizeMS < 100,
          "video loading, scrubbing and resizing keep the main thread responsive")
    try longTimelineChecks()
    try pointerExportTimings()
}

/// How fast a recording that only needs its pointer drawn exports, as a copy or share of it unedited does: logged as a
/// multiple of real time, for a 1080p recording and a full-screen Retina one.
private func pointerExportTimings() throws {
    for (name, size, seconds) in [("1080p30", CGSize(width: 1920, height: 1080), 6.0), ("3024x1964", CGSize(width: 3024, height: 1964), 4.0)] {
        let source = try makeTestVideo(name: "pointer-export-" + name, seconds: seconds, size: size, audio: [.microphone])
        var events = makeTestEvents(duration: seconds, size: CGSize(width: size.width / 2, height: size.height / 2), clicks: [], pointer: true, pointerInVideo: false)
        events.cursor = stride(from: 0.0, through: seconds, by: 1 / 60).map { t in
            RecordingEvents.CursorSample(t: t, x: size.width / 4 * (1 + 0.6 * cos(t * 2)), y: size.height / 4 * (1 + 0.6 * sin(t * 3)))
        }
        guard let edit = VideoEdit.asRecorded(events) else { check(false, "a recording without its pointer starts with it drawn"); continue }
        let url = TestEnv.temporary.appendingPathComponent("pointer-export-\(name)-out.mp4")
        let started = CFAbsoluteTimeGetCurrent()
        var result: Result<URL, Error>?
        _ = VideoExport.mp4(from: source, edit: edit, events: events, to: url) { result = $0 }
        let deadline = Date(timeIntervalSinceNow: 120)
        while result == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        let elapsed = CFAbsoluteTimeGetCurrent() - started
        check((try? result?.get()) != nil, "a \(name) recording exports with its pointer drawn")
        print(String(format: "TIMING: pointer-only export %@ %.1f s of video in %.2f s (%.1f× real time)", name, seconds, elapsed, seconds / elapsed))
        // A typical edit: a zoom in and out, the pointer drawn; with motion blur and without.
        var typical = edit
        typical.zooms = [VideoZoom(start: 0.5, end: seconds - 0.5, scale: 1.6)]
        var times: [Double] = []
        for blur in [0.5, 0] {
            typical.motionBlur = blur
            var done: Result<URL, Error>?
            let began = CFAbsoluteTimeGetCurrent()
            _ = VideoExport.mp4(from: source, edit: typical, events: events, to: url) { done = $0 }
            let deadline = Date(timeIntervalSinceNow: 120)
            while done == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
            check((try? done?.get()) != nil, "a \(name) recording with a zoom exports \(blur > 0 ? "with" : "without") motion blur")
            times.append(CFAbsoluteTimeGetCurrent() - began)
        }
        print(String(format: "TIMING: zoom + pointer export %@ with motion blur %.2f s, without %.2f s (%.2f×)", name, times[0], times[1], times[0] / max(0.001, times[1])))
    }
}

/// Makes an editor for `source` and shows it off screen: when making it began, and how long that took.
private func openOffScreen(_ source: URL) -> (editor: VideoEditorWindowController, start: CFAbsoluteTime, creationMS: Double) {
    let start = CFAbsoluteTimeGetCurrent()
    let editor = VideoEditorWindowController(entryID: UUID(), videoURL: source, edit: VideoEdit(), settings: TestEnv.settings)
    let creationMS = (CFAbsoluteTimeGetCurrent() - start) * 1000
    editor.window!.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    editor.window!.orderFront(nil)
    return (editor, start, creationMS)
}

/// Runs the main loop until the editor's poster, filmstrip and waveforms are in, it fails to load, or 12 s pass.
private func waitForMedia(_ editor: VideoEditorWindowController) {
    let deadline = Date(timeIntervalSinceNow: 12)
    while !(editor.hasPosterForTesting && editor.hasTimelineMediaForTesting) && editor.loadError == nil && Date() < deadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
    }
}

/// A ten-minute recording with the timeline zoomed all the way in and scrolled from end to end: frames load only for
/// what's in view once scrolling stops, and scrolling keeps the main thread free.
private func longTimelineChecks() throws {
    let source = try makeTestVideo(name: "long-timeline", seconds: 600, fps: 2, size: CGSize(width: 320, height: 180), audio: [.microphone])
    let editor = VideoEditorWindowController(entryID: UUID(), videoURL: source, edit: VideoEdit(), settings: TestEnv.settings)
    let window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    defer { editor.close() }
    let deadline = Date(timeIntervalSinceNow: 30)
    while !editor.hasTimelineMediaForTesting && editor.loadError == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    check(editor.hasTimelineMediaForTesting, "a ten-minute recording's filmstrip and waveform load")
    let timeline = editor.timeline
    window.contentView?.layoutSubtreeIfNeeded()
    editor.zoomTimeline(to: timeline.maximumMagnification)
    check(abs(timeline.visibleLength - VideoTimelineView.shortestView) < 0.01, "the timeline zooms in to a second and a half of ten minutes")
    var previousBeat = CFAbsoluteTimeGetCurrent(), maxGap = 0.0
    let timer = Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { _ in
        let now = CFAbsoluteTimeGetCurrent()
        maxGap = max(maxGap, (now - previousBeat) * 1000)
        previousBeat = now
    }
    defer { timer.invalidate() }
    var scrolls: [Double] = []
    for _ in 0..<60 {
        let started = CFAbsoluteTimeGetCurrent()
        timeline.scroll(by: 10)
        if let bitmap = timeline.bitmapImageRepForCachingDisplay(in: timeline.bounds) { timeline.cacheDisplay(in: timeline.bounds, to: bitmap) }
        scrolls.append((CFAbsoluteTimeGetCurrent() - started) * 1000)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    check(timeline.visibleStart + timeline.visibleLength >= 599.9, "scrolling reaches the end of the recording")
    let settle = Date(timeIntervalSinceNow: 10)
    while timeline.neededDetail()?.indexes.isEmpty != true && Date() < settle { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    // One frame a step (no longer than a tile) across the view, and one more at each side.
    let inView = timeline.detailStep > 0 ? Int((timeline.visibleLength / timeline.detailStep).rounded(.up)) + 3 : 0
    check(timeline.neededDetail()?.indexes.isEmpty == true && timeline.detailFrameCount > 0 && timeline.detailFrameCount <= inView,
          "once scrolling stops, frames are made for what's in view only (\(timeline.detailFrameCount) of at most \(inView))")
    let sorted = scrolls.sorted()
    print(String(format: "TIMING: long timeline scroll median %.1f / max %.1f, UI gap %.1f ms, %d detail frames",
                 sorted[sorted.count / 2], sorted.last ?? 0, maxGap, timeline.detailFrameCount))
    check((sorted.last ?? 0) < 50 && maxGap < 100, "scrolling a zoomed-in ten-minute timeline keeps the main thread responsive")
}
