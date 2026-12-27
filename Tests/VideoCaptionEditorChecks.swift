import AVFoundation
import Cocoa

/// Captions in the recording editor: their options saved with the edit, at the top or the bottom, burned into
/// exports without the lines the edit cuts, SRT and WebVTT beside an export, and the Sound tab: every state of making
/// them in words, making and cancelling, the list of lines (going to one, changing its words, removing it) and the
/// captions over the preview.
func videoCaptionEditorChecks() throws {
    try videoCaptionModelChecks()
    try videoCaptionRenderChecks()
    let film = try captionFilm("captions", audio: [.microphone])
    try videoCaptionExportChecks(film)
    try videoCaptionEditorWindowChecks(film)
    try videoCaptionSilentChecks()
}

/// Words of `text`, one every `step` seconds from `start`.
private func said(_ text: String, from start: TimeInterval, step: TimeInterval = 0.3) -> [CaptionWord] {
    text.split(separator: " ").enumerated().map { index, word in
        CaptionWord(text: String(word), start: start + Double(index) * step, end: start + Double(index) * step + 0.25)
    }
}

/// Two lines: "Hello and welcome to the demo." from 0.5 to 2.6, and "This is the second line." from 2.6 to the end.
private func twoLines(duration: TimeInterval = 4) -> RecordingCaptions {
    RecordingCaptions(language: "en-US", words: said("Hello and welcome to the demo.", from: 0.5) + said("This is the second line.", from: 2.6),
                      duration: duration, engine: "test", createdAt: Date(timeIntervalSince1970: 1_790_000_000))
}

/// A test film in a folder of its own, where its captions are kept beside it.
private func captionFilm(_ name: String, audio: [RecordingAudioRole]) throws -> URL {
    let made = try makeTestVideo(name: name, seconds: 4, fps: 10, size: CGSize(width: 640, height: 360), audio: audio)
    let folder = TestEnv.temporary.appendingPathComponent("caption-films/\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("video.mp4")
    try FileManager.default.copyItem(at: made, to: url)
    return url
}

private func captionSpin(_ timeout: TimeInterval, _ done: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !done() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
}

/// Ends the undo step the changes so far went into, as the next click would: ⌘Z then takes back only what follows.
private func endUndoStep() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }

/// 0–255 sRGB at pixel `x`, `y` from the top left.
private func color(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> (r: Int, g: Int, b: Int) {
    pixelColor(image, (x + 0.5) / CGFloat(image.width), (y + 0.5) / CGFloat(image.height))
}

/// Just inside the pill's lower edge, under its text, in pixels from the top of a `canvas` picture.
private func pillPoint(_ captions: RecordingCaptions, at time: TimeInterval, canvas: CGSize, style: CaptionStyle) -> CGPoint? {
    guard let pill = CaptionRenderer(captions: captions).layout(at: time, in: CGRect(origin: .zero, size: canvas), style: style)?.pill else { return nil }
    return CGPoint(x: pill.midX, y: canvas.height - pill.minY - 3)
}

// MARK: - Model

private func videoCaptionModelChecks() throws {
    let decoder = JSONDecoder()
    let empty = try decoder.decode(VideoCaptionOptions.self, from: Data("{}".utf8))
    check(empty == VideoCaptionOptions() && empty.shows && empty.burnsIn && !empty.writesFiles && empty.drawsInExports,
          "captions show and are burned into exports by default, without subtitle files")
    let odd = try decoder.decode(VideoCaptionOptions.self, from: Data(#"{"shows":false,"burnsIn":"yes","style":{"position":"top","size":9}}"#.utf8))
    check(!odd.shows && odd.burnsIn && odd.style.position == .top && odd.style.size == CaptionStyle.sizes.upperBound && !odd.drawsInExports,
          "saved options read leniently: a bad value is the default, a size is brought into range, hidden captions aren't burned in")
    check(try decoder.decode(CaptionStyle.self, from: Data(#"{"position":"middle"}"#.utf8)).position == .bottom, "an unknown position reads as the bottom")

    var edit = VideoEdit()
    check(edit.captions == nil && edit.isIdentity, "an edit has no caption options until captions are made")
    edit.captions = VideoCaptionOptions(style: CaptionStyle(appearance: .light, position: .top), writesFiles: true)
    check(try decoder.decode(VideoEdit.self, from: JSONEncoder().encode(edit)) == edit, "the caption options are saved with the edit")
    check(edit.changesPicture && !edit.isIdentity && !edit.onlyDrawsRecordedData, "burned-in captions change the picture")
    edit.captions?.burnsIn = false
    check(!edit.changesPicture && edit.isIdentity, "captions that aren't burned in leave the recording as it is")
    let old = try decoder.decode(VideoEdit.self, from: Data(#"{"start":1,"captions":"many"}"#.utf8))
    check(old.start == 1 && old.captions == nil, "an edit whose caption options can't be read keeps the rest")

    let english = ["en-US", "en-GB", "fr-FR", "zh-CN", "zh-TW"].map(Locale.init(identifier:))
    func closest(_ wanted: String, _ list: [Locale] = english) -> String? { CaptionTranscriber.closest(to: Locale(identifier: wanted), in: list)?.identifier }
    check(closest("en-GB") == "en-GB" && closest("en-AU") == "en-US" && closest("en") == "en-US" && closest("fr-CA") == "fr-FR",
          "the caption language is the user's: their region, else where the language is mostly spoken")
    check(closest("zh-Hans-CN") == "zh-CN" && closest("zh-Hant-TW") == "zh-TW" && closest("zh-Hant-US") == "zh-TW" && closest("zh-Hans-US") == "zh-CN",
          "Simplified and Traditional Chinese each find their own")
    check(closest("ko-KR") == nil && closest("de", []) == nil, "a language none speaks finds none")

    let captions = twoLines()
    let rect = CGRect(x: 0, y: 0, width: 640, height: 360)
    let bottom = CaptionRenderer(captions: captions).layout(at: 1.5, in: rect, style: CaptionStyle())?.pill
    let top = CaptionRenderer(captions: captions).layout(at: 1.5, in: rect, style: CaptionStyle(position: .top))?.pill
    if let bottom, let top {
        let edge = 360 * CaptionStyle().bottom
        check(abs(bottom.minY - edge) <= 1 && abs(rect.maxY - top.maxY - edge) <= 1 && top.size == bottom.size && top.midX == bottom.midX,
              "at the top a caption keeps the same space from the edge (\(bottom), \(top))")
    } else {
        check(false, "a caption is laid out at the top and the bottom")
    }
}

// MARK: - Rendering

private func videoCaptionRenderChecks() throws {
    let size = CGSize(width: 640, height: 360)
    let source = CIImage(color: CIColor(red: 0.3, green: 0.4, blue: 0.6, alpha: 1, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)
        .cropped(to: CGRect(origin: .zero, size: size))
    let captions = twoLines()
    var edit = VideoEdit()
    edit.captions = VideoCaptionOptions()
    func renderer(_ edit: VideoEdit, _ captions: RecordingCaptions? = captions) -> VideoSceneRenderer {
        VideoSceneRenderer(edit: edit, sourceSize: size, duration: 4, events: nil, captions: captions)
    }
    func drawn(_ renderer: VideoSceneRenderer, at time: TimeInterval) -> CGImage? {
        VideoSceneCompositor.render(renderer.image(for: source, at: time, canvas: size), size: size)
    }
    let burned = renderer(edit)
    check(burned.drawsCaptions && !burned.isPlain, "burned-in captions are drawn into the frames")
    check(!renderer(VideoEdit()).drawsCaptions && renderer(VideoEdit()).isPlain && !renderer(edit, nil).drawsCaptions,
          "without caption options, or without captions, nothing is drawn")
    var unburned = edit
    unburned.captions?.burnsIn = false
    var hidden = edit
    hidden.captions?.shows = false
    check(!renderer(unburned).drawsCaptions && !renderer(hidden).drawsCaptions, "captions not burned in, or hidden, aren't drawn into exports")

    guard let point = pillPoint(captions, at: 1.5, canvas: size, style: CaptionStyle()),
          let during = drawn(burned, at: 1.5), let before = drawn(burned, at: 0.2) else { check(false, "captioned frames draw"); return }
    let pill = color(during, point.x, point.y), bare = color(before, point.x, point.y)
    check(pill.b < 100 && pill.g < 90 && bare.b > 130, "the dark pill is drawn under a line, and nothing before it (\(pill), \(bare))")
    var light = edit
    light.captions?.style.appearance = .light
    if let image = drawn(renderer(light), at: 1.5) {
        let shown = color(image, point.x, point.y)
        check(shown.r > 220 && shown.g > 220 && shown.b > 220, "a light caption has a light pill (\(shown))")
    }
    var atTop = edit
    atTop.captions?.style.position = .top
    if let image = drawn(renderer(atTop), at: 1.5), let high = pillPoint(captions, at: 1.5, canvas: size, style: CaptionStyle(position: .top)) {
        let up = color(image, high.x, high.y), down = color(image, point.x, point.y)
        check(high.y < size.height / 3 && up.b < 100 && down.b > 130, "a caption at the top is drawn there, not at the bottom (\(up), \(down))")
    }

    // The second line's sound cut away: the video leaves it out, and what was said before it stays.
    var cut = edit
    cut.cuts = [VideoCut(start: 2.55, end: 3.98)]
    let trimmed = renderer(cut)
    check(trimmed.drawsCaptions, "a cut leaves the lines it doesn't cut")
    if let kept = drawn(trimmed, at: 1.5), let gone = drawn(trimmed, at: 3.2) {
        check(color(kept, point.x, point.y).b < 100 && color(gone, point.x, point.y).b > 130, "a line whose sound is cut isn't drawn")
    }
    var all = edit
    all.cuts = [VideoCut(start: 0.4, end: 3.98)]
    check(!renderer(all).drawsCaptions && renderer(all).isPlain, "with every line cut, the frames are plain again")
}

// MARK: - Export

private func videoCaptionExportChecks(_ film: URL) throws {
    let captions = twoLines()
    try captions.write(to: film.deletingLastPathComponent().appendingPathComponent(RecordingCaptions.fileName))
    check(RecordingCaptions.beside(film) == captions, "captions are read from beside a recording")
    let size = CGSize(width: 640, height: 360)
    guard let point = pillPoint(captions, at: 1.5, canvas: size, style: CaptionStyle()) else { check(false, "the caption is laid out"); return }
    func export(_ edit: VideoEdit, _ name: String) throws -> CGImage? {
        let url = TestEnv.temporary.appendingPathComponent("caption-\(name).mp4")
        var result: Result<URL, Error>?
        VideoExport.mp4(from: film, edit: edit, to: url) { result = $0 }
        captionSpin(60) { result != nil }
        guard (try? result?.get()) == url else { check(false, "the \(name) export finishes (\(String(describing: result)))"); return nil }
        return try captionFrame(of: url, at: 1.5)
    }
    var edit = VideoEdit()
    edit.captions = VideoCaptionOptions()
    if let burned = try export(edit, "burned") {
        let shown = color(burned, point.x, point.y)
        check(burned.width == 640 && shown.b < 110 && shown.g < 100, "an MP4 export burns the captions kept beside the recording in (\(shown))")
    }
    edit.captions?.burnsIn = false
    if let clean = try export(edit, "clean") {
        let shown = color(clean, point.x, point.y)
        check(shown.b > 120, "with Burn Into Video off, the export has none (\(shown))")
    }

    // Subtitle files for the video an edit makes: the trim moves every line earlier.
    var trimmed = VideoEdit(start: 0.5)
    trimmed.captions = VideoCaptionOptions(writesFiles: true)
    let video = TestEnv.temporary.appendingPathComponent("caption-sidecars/Demo.mp4")
    try FileManager.default.createDirectory(at: video.deletingLastPathComponent(), withIntermediateDirectories: true)
    let written = VideoEditorWindowController.writeCaptionFiles(captions, timeMap: VideoTimeMap(edit: trimmed, duration: 4), beside: video)
    let srt = (try? String(contentsOf: video.deletingPathExtension().appendingPathExtension("srt"), encoding: .utf8)) ?? ""
    let vtt = (try? String(contentsOf: video.deletingPathExtension().appendingPathExtension("vtt"), encoding: .utf8)) ?? ""
    check(written.map(\.lastPathComponent) == ["Demo.srt", "Demo.vtt"], "SRT and WebVTT files are written beside the video, named like it")
    check(srt.hasPrefix("1\n00:00:00,000 --> 00:00:02,100\nHello and welcome to the demo.") && vtt.hasPrefix("WEBVTT\n\n00:00:00.000 --> 00:00:02.100\n")
          && srt.contains("This is the second line."), "the files are timed for the trimmed video (\(srt.prefix(60)))")
}

private func captionFrame(of url: URL, at seconds: Double) throws -> CGImage {
    var result: Result<CGImage, Error>?
    Task { @MainActor in
        do {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            result = .success(try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image)
        } catch { result = .failure(error) }
    }
    captionSpin(30) { result != nil }
    guard let result else { throw VideoExportError.noVideo }
    return try result.get()
}

// MARK: - Editor

private final class CaptionLibrary: RecordingLibrary, RecordingCaptionLibrary {
    var urls: [UUID: URL] = [:]
    var edits: [UUID: VideoEdit] = [:]
    var saves = 0

    func addRecording(_ result: RecordingResult, title: String, sourceApp: String?) throws -> CaptureEntry {
        let json = #"{"id":"\#(UUID().uuidString)","title":"t","createdAt":0,"updatedAt":0,"pixelWidth":1,"pixelHeight":1,"recognizedText":""}"#
        return try JSONDecoder().decode(CaptureEntry.self, from: Data(json.utf8))
    }
    func videoURL(for id: UUID) -> URL? { urls[id] }
    func videoEdit(for id: UUID) -> VideoEdit { edits[id] ?? VideoEdit() }
    func setVideoEdit(_ edit: VideoEdit, for id: UUID) throws { edits[id] = edit }

    func file(_ id: UUID) -> URL? { urls[id]?.deletingLastPathComponent().appendingPathComponent(RecordingCaptions.fileName) }
    func captions(for id: UUID) -> RecordingCaptions? { file(id).flatMap(RecordingCaptions.load(from:)) }
    func setCaptions(_ captions: RecordingCaptions?, for id: UUID) throws {
        guard let file = file(id) else { throw CocoaError(.fileNoSuchFile) }
        saves += 1
        if let captions { try captions.write(to: file) } else { try? FileManager.default.removeItem(at: file) }
    }
}

/// What the stand-in for speech recognition answers.
private final class CaptionScript: @unchecked Sendable {
    var availability: [String: CaptionTranscriber.Availability] = [:]
    var result: Result<RecordingCaptions, Error> = .success(twoLines())
    /// Making waits until this is false (or it's cancelled).
    var holds = false
    var made: [String] = []
}

private func videoCaptionEditorWindowChecks(_ film: URL) throws {
    let previous = RecordingServices.library, previousMaker = VideoEditorWindowController.captionMaker
    let previousConfirm = VideoEditorWindowController.confirmReplacingCaptions, previousSettings = VideoEditorWindowController.openSettings
    let library = CaptionLibrary()
    RecordingServices.library = library
    let script = CaptionScript()
    let languages = ["en-US", "en-GB", "fr-FR"].map(Locale.init(identifier:))
    VideoEditorWindowController.captionMaker = VideoCaptionMaker(
        languages: { languages },
        availability: { script.availability[$0.identifier] ?? .ready },
        transcribe: { _, locale, _, progress in
            script.made.append(locale.identifier)
            progress(0.4)
            while script.holds, !Task.isCancelled { try await Task.sleep(nanoseconds: 10_000_000) }
            try Task.checkCancellation()
            return try script.result.get()
        })
    var opened: [URL] = []
    VideoEditorWindowController.openSettings = { opened.append($0) }
    defer {
        RecordingServices.library = previous
        VideoEditorWindowController.captionMaker = previousMaker
        VideoEditorWindowController.confirmReplacingCaptions = previousConfirm
        VideoEditorWindowController.openSettings = previousSettings
    }
    // The export checks left captions beside the film: this recording starts without.
    try? FileManager.default.removeItem(at: film.deletingLastPathComponent().appendingPathComponent(RecordingCaptions.fileName))
    let id = UUID()
    library.urls[id] = film
    let editor = VideoEditorWindowController(entryID: id, videoURL: film, edit: VideoEdit(), settings: TestEnv.settings)
    let window = editor.window!
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    defer { editor.close() }
    captionSpin(20) { editor.info != nil && editor.hasPosterForTesting }
    let overlay = editor.captionOverlayForTesting, content = window.contentView!
    check(overlay.isHidden && editor.captions == nil && editor.timeline.hiddenLanes.contains(.captions),
          "a recording without captions shows none over the preview, nor a lane for them")
    // Its controls would cost layout on every pass, so the section is made only when the Sound tab first shows.
    check(editor.captionsPaneForTesting == nil, "the captions section isn't made until the Sound tab shows")

    editor.show(.sound)
    guard let pane = editor.captionsPaneForTesting else { check(false, "the Sound tab has a captions section"); return }
    editor.show(.look)
    check(pane.superview == nil, "the captions section leaves the view tree while another tab shows")
    editor.show(.sound)
    check(pane.superview != nil && editor.captionsPaneForTesting === pane, "the Sound tab shows the same captions section again")
    captionSpin(5) { editor.captionStateForTesting == .ready(.ready) }
    check(editor.captionStateForTesting == .ready(.ready) && pane.canMakeForTesting && pane.statusForTesting == L("Made on this Mac from the microphone. Nothing is uploaded."),
          "the Sound tab offers Make Captions, made on this Mac (\(editor.captionStateForTesting))")
    check(pane.languagesForTesting.sorted() == ["en-GB", "en-US", "fr-FR"] && pane.chosenLanguageForTesting == editor.captionLanguageForTesting
          && pane.chosenLanguageForTesting != nil && !pane.showsLinesForTesting,
          "the language menu lists the languages that can be heard, with one chosen (\(pane.chosenLanguageForTesting ?? "none"))")
    check(content.descendant("video.captions")?.isHiddenOrHasHiddenAncestor == false, "the captions show in the Sound tab")

    // Each answer in plain words.
    func choose(_ identifier: String, _ availability: CaptionTranscriber.Availability) {
        script.availability[identifier] = availability
        guard let index = pane.languagesForTesting.firstIndex(of: identifier) else { check(false, "\(identifier) is offered"); return }
        pane.chooseLanguageForTesting(index)
        captionSpin(5) { editor.captionStateForTesting == .ready(availability) }
    }
    let british = VideoCaptionsPane.name(Locale(identifier: "en-GB")), french = VideoCaptionsPane.name(Locale(identifier: "fr-FR"))
    choose("en-GB", .needsModel)
    check(editor.captionLanguageForTesting == "en-GB" && pane.canMakeForTesting
          && pane.statusForTesting == L("Made on this Mac. The first time, NeatShot downloads the speech model for %@.", british),
          "the first time in a language, it says the speech model is downloaded (\(pane.statusForTesting))")
    choose("en-GB", .needsPermission)
    check(pane.canMakeForTesting && pane.statusForTesting == L("Made on this Mac. The first time, NeatShot asks to use Speech Recognition."),
          "before it's asked for, it says Speech Recognition is asked for")
    choose("en-GB", .denied)
    check(!pane.canMakeForTesting && pane.showsSettingsButtonForTesting
          && pane.statusForTesting == L("Speech Recognition is turned off for NeatShot. Turn it on in System Settings › Privacy & Security › Speech Recognition."),
          "with Speech Recognition turned off, it says so and offers System Settings")
    (content.descendant("video.captions.settings") as? NSButton)?.performClick(nil)
    check(opened == [VideoEditorWindowController.speechSettingsURL], "Open System Settings goes to Speech Recognition's privacy settings")
    choose("fr-FR", .unsupportedLanguage)
    check(!pane.canMakeForTesting && !pane.showsSettingsButtonForTesting
          && pane.statusForTesting == L("Captions can't be made in %@ on this Mac. Choose another language.", french),
          "a language this Mac can't hear says to choose another")
    choose("fr-FR", .unavailable)
    check(!pane.canMakeForTesting && pane.statusForTesting == L("Speech recognition isn't available on this Mac."), "without speech recognition, it says so")
    choose("en-US", .ready)
    check(pane.canMakeForTesting && editor.captionLanguageForTesting == "en-US", "choosing a language that can be heard offers Make Captions again")

    // Making, cancelled.
    script.holds = true
    (content.descendant("video.captions.make") as? NSButton)?.performClick(nil)
    captionSpin(5) { if case .making(let done, _) = editor.captionStateForTesting { return done >= 0.4 }; return false }
    check(editor.isMakingCaptionsForTesting && !pane.canMakeForTesting && content.descendant("video.captions.progress")?.isHiddenOrHasHiddenAncestor == false
          && pane.statusForTesting == L("Making captions… %d%%", 40) && script.made == ["en-US"],
          "Make Captions hears the recording in the language chosen and shows its progress (\(pane.statusForTesting))")
    (content.descendant("video.captions.cancel") as? NSButton)?.performClick(nil)
    captionSpin(5) { editor.captionStateForTesting == .ready(.ready) }
    check(!editor.isMakingCaptionsForTesting && editor.captions == nil && library.saves == 0 && pane.canMakeForTesting,
          "Cancel stops it, and nothing is kept")
    script.holds = false

    // Made.
    (content.descendant("video.captions.make") as? NSButton)?.performClick(nil)
    captionSpin(5) { editor.captions != nil }
    let table = pane.tableForTesting
    check(editor.captions == twoLines() && library.captions(for: id) == twoLines() && editor.edit.captions?.shows == true
          && library.edits[id]?.captions?.shows == true && table.numberOfRows == 2 && pane.showsLinesForTesting
          && pane.makeTitleForTesting == L("Make Captions Again") && editor.captionStateForTesting == .ready(.ready),
          "the captions made are kept beside the recording as captions.json, shown, and listed line by line")

    editor.seek(to: 1.5)
    check(!overlay.isHidden && overlay.accessibilityValue() as? String == "Hello and welcome to the demo." && table.selectedRow == 0,
          "at a line the preview shows it, and the list picks it out")
    if let point = pillPoint(twoLines(), at: 1.5, canvas: overlay.bounds.size, style: CaptionStyle()),
       let bitmap = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) {
        overlay.cacheDisplay(in: overlay.bounds, to: bitmap)
        let alpha = bitmap.colorAt(x: Int(point.x * CGFloat(bitmap.pixelsWide) / overlay.bounds.width),
                                   y: Int(point.y * CGFloat(bitmap.pixelsHigh) / overlay.bounds.height))?.alphaComponent ?? 0
        check(alpha > 0.7, "the caption is drawn over the preview where the export puts it (\(alpha))")
    }
    editor.seek(to: 0.2)
    check(overlay.accessibilityValue() as? String == "" && table.selectedRow == -1, "between lines there's none")
    table.selectRowIndexes([1], byExtendingSelection: false)
    check(abs(editor.currentTime - (2.6 + CaptionRenderer.fade)) < 0.001 && overlay.accessibilityValue() as? String == "This is the second line.",
          "clicking a line goes to it, once it has faded in (\(editor.currentTime))")

    // A cut leaves a line out of the video: it's dimmed and counted out.
    endUndoStep()
    editor.setCuts([VideoCut(start: 2.55, end: 3.98)], finished: true)
    check(content.descendant("video.captions.count", as: NSTextField.self)?.stringValue == L("%d of %d", 1, 2) && overlay.isHidden == false,
          "a line whose sound is cut is counted out of the list")
    editor.seek(to: 3.2)
    check(overlay.accessibilityValue() as? String == "", "the preview leaves out a line whose sound is cut, as the export does")
    window.undoManager?.undo()
    let count = content.descendant("video.captions.count", as: NSTextField.self)?.stringValue ?? "none"
    check(editor.edit.cuts.isEmpty && count == "2" && editor.captions == twoLines(), "undoing the cut brings the line back (\(count))")

    // The Captions lane on the timeline: a line is moved by dragging it, retimed by dragging an end, and its words
    // changed by double-clicking it.
    let timeline = editor.timeline
    content.layoutSubtreeIfNeeded()
    check(!timeline.hiddenLanes.contains(.captions) && timeline.captionsLane.height > 0 && timeline.captionLines == twoLines().lines,
          "once made, the captions have a lane of their own on the timeline")
    func timelinePoint(_ time: TimeInterval) -> NSPoint { timeline.convert(NSPoint(x: timeline.x(for: time), y: timeline.captionsLane.midY), to: nil) }
    let first = twoLines().lines[0], firstLength = first.end - first.start
    endUndoStep()
    let grab = timelinePoint(1.5), dropped = timelinePoint(1.2)
    timeline.mouseDown(with: mouseEvent(.leftMouseDown, grab.x, grab.y, window: window))
    check(abs(editor.currentTime - (first.start + CaptionRenderer.fade)) < 0.001, "clicking a caption on the timeline goes to it (\(editor.currentTime))")
    timeline.mouseDragged(with: mouseEvent(.leftMouseDragged, dropped.x, dropped.y, window: window))
    check(library.captions(for: id) == twoLines() && abs((timeline.captionLines.first?.start ?? 0) - (first.start - 0.3)) < 0.02,
          "while it's dragged it moves on the timeline, and nothing is saved yet")
    timeline.mouseUp(with: mouseEvent(.leftMouseUp, dropped.x, dropped.y, window: window))
    let moved = editor.captions?.lines.first
    check(moved.map { abs($0.start - (first.start - 0.3)) < 0.02 && abs(($0.end - $0.start) - firstLength) < 0.001 } == true
          && library.captions(for: id)?.lines.first == moved && editor.captions?.edited == true
          && abs((editor.captions?.words.first?.start ?? 0) - (twoLines().words[0].start - 0.3)) < 0.02,
          "letting go moves the caption and its words, keeping its length, and saves it (\(moved.map { "\($0.start)–\($0.end)" } ?? "none"))")
    window.undoManager?.undo()
    check(editor.captions == twoLines() && timeline.captionLines == twoLines().lines && library.captions(for: id) == twoLines(),
          "⌘Z puts it back, in one step")
    endUndoStep()
    let end = timelinePoint(first.end), edge = NSPoint(x: end.x - 2, y: end.y), shorter = timelinePoint(2.0)
    timeline.mouseDown(with: mouseEvent(.leftMouseDown, edge.x, edge.y, window: window))
    timeline.mouseDragged(with: mouseEvent(.leftMouseDragged, shorter.x, shorter.y, window: window))
    timeline.mouseUp(with: mouseEvent(.leftMouseUp, shorter.x, shorter.y, window: window))
    check(editor.captions.map { abs($0.lines[0].end - 2.0) < 0.02 && $0.lines[0].start == first.start && $0.lines[1] == twoLines().lines[1] } == true,
          "dragging a caption's end retimes it, and only it (\(editor.captions?.lines[0].end ?? 0))")
    window.undoManager?.undo()
    check(editor.captions == twoLines(), "and ⌘Z undoes that too")
    let labels = (timeline.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
    check(labels.contains(L("Caption: %@", "Hello and welcome to the demo.")) && labels.contains(L("Caption: %@", "This is the second line.")),
          "VoiceOver reads each caption on the timeline (\(labels.filter { $0.hasPrefix(L("Caption: %@", "")) }))")
    let second = timelinePoint(3.3)
    let titles = timeline.menu(for: mouseEvent(.rightMouseDown, second.x, second.y, window: window))?.items.map(\.title) ?? []
    check(titles == [L("Change Text…"), L("Remove Caption")], "a caption's menu changes its text or removes it (\(titles))")
    editor.show(.look)
    timeline.mouseDown(with: mouseEvent(.leftMouseDown, second.x, second.y, window: window, clickCount: 2))
    timeline.mouseUp(with: mouseEvent(.leftMouseUp, second.x, second.y, window: window, clickCount: 2))
    let editing = ((window.firstResponder as? NSTextView)?.delegate as? NSTextField)?.stringValue
    check(editor.tab == .sound && editing == "This is the second line.",
          "double-clicking a caption on the timeline opens the Sound tab to change its words (\(editing ?? "none"))")
    window.makeFirstResponder(nil)
    check(editor.captions == twoLines(), "leaving it unchanged changes nothing")

    // Changing a line's words, then removing a line.
    endUndoStep()
    if let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? VideoCaptionLineCell {
        cell.text.stringValue = "Hello, and welcome!"
        pane.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: cell.text))
        check(editor.captions?.lines.first?.text == "Hello, and welcome!" && editor.captions?.edited == true
              && library.captions(for: id)?.lines.first?.text == "Hello, and welcome!", "a line's words are changed in the list and saved")
        window.undoManager?.undo()
        check(editor.captions == twoLines() && library.captions(for: id) == twoLines(), "⌘Z puts the words back")
        window.undoManager?.redo()
        check(editor.captions?.lines.first?.text == "Hello, and welcome!", "and ⇧⌘Z changes them again")
    } else {
        check(false, "the list shows its lines")
    }
    endUndoStep()
    if let cell = table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? VideoCaptionLineCell {
        cell.remove.performClick(nil)
        check(editor.captions?.lines.count == 1 && table.numberOfRows == 1 && library.captions(for: id)?.lines.count == 1, "a line's × removes it")
        window.undoManager?.undo()
        check(editor.captions?.lines.count == 2 && table.numberOfRows == 2, "and ⌘Z brings it back")
    }

    // How they look.
    pane.setStyleForTesting(CaptionStyle(appearance: .light, size: 0.06, position: .top))
    check(editor.edit.captions?.style == CaptionStyle(appearance: .light, size: 0.06, position: .top) && overlay.style.position == .top
          && library.edits[id]?.captions?.style.appearance == .light, "the captions' size, place and background are saved with the edit and shown")
    (content.descendant("video.captions.position") as? NSSegmentedControl).map { control in
        control.selectedSegment = 0
        _ = control.sendAction(control.action, to: control.target)
    }
    check(editor.edit.captions?.style.position == .bottom && editor.edit.captions?.style.appearance == .light, "Position puts them back at the bottom")
    editor.seek(to: 1.5)
    pane.revealLines()
    try snapshot(editor, name: "video-editor-captions")

    // Export: Burn Into Video, subtitle files beside the video, Export Captions….
    editor.show(.export)
    let boxes = editor.captionExportForTesting
    check(boxes.shown && boxes.burns.state == .on && boxes.burns.isEnabled && boxes.files.state == .off, "the Export tab offers burning the captions in")
    boxes.files.performClick(nil)
    check(editor.edit.captions?.writesFiles == true, "Save SRT and WebVTT Beside It is kept with the edit")
    let exported = TestEnv.temporary.appendingPathComponent("caption-editor/Exported.mp4")
    try FileManager.default.createDirectory(at: exported.deletingLastPathComponent(), withIntermediateDirectories: true)
    var finished: URL?
    editor.export(to: exported, captionFiles: true) { finished = $0 }
    captionSpin(60) { finished != nil }
    let sidecar = (try? String(contentsOf: exported.deletingPathExtension().appendingPathExtension("srt"), encoding: .utf8)) ?? ""
    check(finished == exported && sidecar.contains("Hello, and welcome!")
          && FileManager.default.fileExists(atPath: exported.deletingPathExtension().appendingPathExtension("vtt").path),
          "Export… writes SRT and WebVTT files beside the video")
    check(editor.captionsFile(.webVTT)?.hasPrefix("WEBVTT") == true && editor.captionsFile(.srt)?.contains("Hello, and welcome!") == true,
          "Export Captions… has the captions as changed, as SubRip or WebVTT")
    editor.show(.sound)
    pane.setShownForTesting(false)
    check(overlay.isHidden && editor.edit.captions?.drawsInExports == false && editor.captionExportForTesting.burns.isEnabled == false,
          "hidden captions aren't shown or burned in")
    pane.setShownForTesting(true)

    // Made again: captions changed by hand are asked about first.
    var asked = 0
    VideoEditorWindowController.confirmReplacingCaptions = { _, answer in asked += 1; answer(false) }
    (content.descendant("video.captions.make") as? NSButton)?.performClick(nil)
    check(asked == 1 && !editor.isMakingCaptionsForTesting && editor.captions?.edited == true, "making again asks first, and No keeps the changes")
    VideoEditorWindowController.confirmReplacingCaptions = { _, answer in asked += 1; answer(true) }
    (content.descendant("video.captions.make") as? NSButton)?.performClick(nil)
    captionSpin(5) { editor.captions?.edited == false }
    check(asked == 2 && editor.captions == twoLines(), "and Make Again replaces them with what's heard")

    script.result = .success(RecordingCaptions(language: "en-US", words: []))
    (content.descendant("video.captions.make") as? NSButton)?.performClick(nil)
    captionSpin(5) { if case .failed = editor.captionStateForTesting { return true }; return false }
    check(editor.captionStateForTesting == .failed(L("No speech was heard in this recording.")) && editor.captions == twoLines(),
          "when no speech is heard it says so, and the captions there were stay")
    script.result = .failure(CaptionError.modelUnavailable)
    (content.descendant("video.captions.make") as? NSButton)?.performClick(nil)
    captionSpin(5) { editor.captionStateForTesting == .failed(CaptionError.modelUnavailable.localizedDescription) }
    check(pane.statusForTesting == CaptionError.modelUnavailable.localizedDescription && pane.canMakeForTesting, "a failure says why, and it can be tried again")
    script.result = .success(twoLines())

    // Opened again, the captions are there.
    let again = VideoEditorWindowController(entryID: id, videoURL: film, edit: library.videoEdit(for: id), settings: TestEnv.settings)
    again.window!.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    captionSpin(20) { again.info != nil }
    again.show(.sound)
    again.seek(to: 1.5)
    check(again.captions == twoLines() && again.captionsPaneForTesting?.tableForTesting.numberOfRows == 2 && !again.captionOverlayForTesting.isHidden,
          "opened again, the recording's captions are there")
    again.close()

    endUndoStep()
    (content.descendant("video.captions.removeAll") as? NSButton)?.performClick(nil)
    check(editor.captions == nil && library.captions(for: id) == nil && editor.edit.captions == nil && overlay.isHidden && !pane.showsLinesForTesting,
          "Remove Captions takes them away, and their file")
    check(editor.timeline.hiddenLanes.contains(.captions) && editor.timeline.captionLines.isEmpty, "and their lane")
    editor.show(.export)
    check(!editor.captionExportForTesting.shown, "without captions, the Export tab has nothing for them")
    window.undoManager?.undo()
    check(editor.captions == twoLines() && editor.edit.captions != nil && !editor.timeline.hiddenLanes.contains(.captions), "⌘Z brings them back")
}

/// A recording without a microphone has nothing to hear.
private func videoCaptionSilentChecks() throws {
    let previous = RecordingServices.library
    let library = CaptionLibrary()
    RecordingServices.library = library
    defer { RecordingServices.library = previous }
    let film = try captionFilm("captions-silent", audio: [.systemAudio])
    let id = UUID()
    library.urls[id] = film
    let editor = VideoEditorWindowController(entryID: id, videoURL: film, edit: VideoEdit(), settings: TestEnv.settings)
    editor.window!.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    defer { editor.close() }
    captionSpin(20) { editor.info != nil }
    editor.show(.sound)
    let pane = editor.captionsPaneForTesting
    check(editor.captionStateForTesting == .noMicrophone && pane?.canMakeForTesting == false && pane?.statusForTesting == CaptionError.noMicrophone.localizedDescription,
          "a recording without a microphone says there's nothing to make captions from")
}
