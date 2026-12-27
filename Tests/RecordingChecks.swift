import Cocoa
import PDFKit

/// Scrolling capture stitching, step recording and tutorials.
func runRecordingChecks() throws {
    let long = testImage(width: 320, height: 1600)
    let first = long.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 500))!
    let next = long.cropping(to: CGRect(x: 0, y: 220, width: 320, height: 500))!
    let third = long.cropping(to: CGRect(x: 0, y: 440, width: 320, height: 500))!
    let stitcher = ScrollStitcher(first: first)
    check(try stitcher.append(next), "scroll matcher finds a real overlapping viewport")
    check(stitcher.image.height == 720, "scroll stitching appends only newly revealed rows")
    check(try !stitcher.append(next) && stitcher.image.height == 720, "duplicate viewports are not appended")
    try stitcher.append(third)
    let expected = long.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 940))!
    check(NSBitmapImageRep(cgImage: stitcher.image).representation(using: .png, properties: [:]) == NSBitmapImageRep(cgImage: expected).representation(using: .png, properties: [:]), "multi-frame scroll stitching preserves pixels without gaps or duplicate seams")
    do { try stitcher.append(testImage(width: 320, height: 500)); check(false, "unrelated viewport rejected") }
    catch { check(true, "uncertain overlap leaves the current capture intact") }

    func withChrome(_ body: CGImage) -> CGImage {
        let context = CGContext(data: nil, width: body.width, height: body.height + 80, bitsPerComponent: 8, bytesPerRow: body.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: body.height + 30, width: body.width, height: 50))
        context.setFillColor(CGColor(red: 0.6, green: 0.2, blue: 0.1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: body.width, height: 30))
        context.draw(body, in: CGRect(x: 0, y: 30, width: body.width, height: body.height)); return context.makeImage()!
    }
    let stickyFirst = withChrome(long.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 420))!)
    let stickyNext = withChrome(long.cropping(to: CGRect(x: 0, y: 220, width: 320, height: 420))!)
    let sticky = ScrollStitcher(first: stickyFirst)
    try sticky.append(stickyNext)
    let stickyExpected = withChrome(long.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 640))!)
    check(NSBitmapImageRep(cgImage: sticky.image).representation(using: .png, properties: [:]) == NSBitmapImageRep(cgImage: stickyExpected).representation(using: .png, properties: [:]), "scroll stitching retains a sticky header/footer only once")
    let manual = ScrollStitcher(first: first)
    try manual.append(next, overlap: 280)
    check(manual.image.height == 720, "explicit overlap supports manual scroll alignment")
    let limited = ScrollStitcher(first: first, maxHeight: 600)
    do { try limited.append(next); check(false, "height limit enforced") }
    catch { check(limited.image.height == 500 && limited.frameCount == 1, "a stitching limit preserves the last valid capture") }
    // The HUD offers 1…height-1 px; a small overlap after a long scroll is valid.
    let small = ScrollStitcher(first: first)
    try small.append(long.cropping(to: CGRect(x: 0, y: 470, width: 320, height: 500))!, overlap: 30)
    check(pngData(small.image) == pngData(long.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 970))!), "a small manual overlap stitches exactly")
    let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    let tagged = ScrollStitcher(first: first.copy(colorSpace: p3)!)
    try tagged.append(next.copy(colorSpace: p3)!)
    check(tagged.image.height == 720 && tagged.image.colorSpace?.name == CGColorSpace.displayP3, "stitching keeps the display's color space")

    try runScrollMatcherChecks()
    try runScrollUndoChecks(long: long, first: first, next: next, third: third, withChrome: withChrome)
    try runScrollWorkerChecks(long: long, first: first, next: next, third: third, withChrome: withChrome)
    try runScrollControllerChecks(long: long, first: first, next: next)
    try runScrollAsyncChecks(first: first, next: next, third: third)
    try runScrollStateSnapshots(long: long, withChrome: withChrome)

    let png = NSBitmapImageRep(cgImage: testImage()).representation(using: .png, properties: [:])!
    var tutorial = TutorialDocument()
    tutorial.title = "测试 <script>alert(1)</script>"
    tutorial.steps = [TutorialStep(sequence: 0, title: "点击登录", imagePNG: png, logicalSize: NSSize(width: 300, height: 200), clickPoint: NSPoint(x: 80, y: 80), isRightClick: false),
        TutorialStep(sequence: 1, title: "打开设置", imagePNG: png, logicalSize: NSSize(width: 300, height: 200), clickPoint: NSPoint(x: 100, y: 100), isRightClick: false)]
    let html = try tutorial.html()
    check(html.contains("&lt;script&gt;") && !html.contains("<script>"), "tutorial HTML escapes user-entered content")
    check(html.components(separatedBy: "data:image/png;base64,").count == 3, "HTML tutorials embed every annotated screenshot without external resources")
    let markdown = TestEnv.temporary.appendingPathComponent("guide")
    try tutorial.exportMarkdown(to: markdown)
    check(FileManager.default.fileExists(atPath: markdown.appendingPathComponent("images/step-002.png").path), "Markdown export includes numbered image assets")
    let pdf = TestEnv.temporary.appendingPathComponent("guide.pdf")
    try tutorial.exportPDF(to: pdf)
    check(CGPDFDocument(pdf as CFURL)?.numberOfPages == 2, "PDF tutorial export creates one page per recorded step")
    var longNotes = tutorial
    longNotes.steps = [tutorial.steps[0]]
    longNotes.steps[0].note = (1...180).map { "Full tutorial note line \($0) END-\($0)" }.joined(separator: "\n")
    let paginated = TestEnv.temporary.appendingPathComponent("long-notes.pdf")
    try longNotes.exportPDF(to: paginated)
    check((CGPDFDocument(paginated as CFURL)?.numberOfPages ?? 0) > 1, "long tutorial notes continue onto additional PDF pages")
    check(PDFDocument(url: paginated)?.string?.contains("END-180") == true, "PDF export preserves the last line of long tutorial notes")

    try runTutorialModelChecks()
    try runTutorialEditorChecks()
    try runTutorialScreenshotChecks()
    try runTutorialFileSafetyChecks()
    try runStepRecorderChecks()
}

// MARK: - Scrolling capture

private func runScrollUndoChecks(long: CGImage, first: CGImage, next: CGImage, third: CGImage, withChrome: (CGImage) -> CGImage) throws {
    let undoable = ScrollStitcher(first: first)
    try undoable.append(next)
    check(abs((undoable.lastOverlap ?? 0) - 280.0 / 500.0) < 0.001 && undoable.frameBottoms == [500, 720], "each stitched frame records its overlap and boundary")
    let twoFrames = pngData(undoable.image)
    try undoable.append(third)
    check(undoable.canRemoveLast && undoable.removeLast(), "the last stitched frame can be taken back")
    check(pngData(undoable.image) == twoFrames && undoable.frameCount == 2 && undoable.overlaps.count == 1 && undoable.frameBottoms == [500, 720],
          "taking back a frame restores the previous image exactly")
    check(!undoable.removeLast() && undoable.frameCount == 2, "only the most recent frame can be taken back")
    try undoable.append(third)
    check(pngData(undoable.image) == pngData(long.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 940))!), "a retaken frame stitches like the original")

    let sticky = ScrollStitcher(first: withChrome(long.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 420))!))
    try sticky.append(withChrome(long.cropping(to: CGRect(x: 0, y: 220, width: 320, height: 420))!))
    let stickyTwo = pngData(sticky.image)
    try sticky.append(withChrome(long.cropping(to: CGRect(x: 0, y: 440, width: 320, height: 420))!))
    check(sticky.header == 50 && sticky.footer == 30, "fixed header and footer heights are detected")
    check(sticky.removeLast() && pngData(sticky.image) == stickyTwo, "taking back a frame keeps a fixed footer intact")
}

private func flatImage(width: Int, height: Int, gray: CGFloat) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: gray, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

private func runScrollControllerChecks(long: CGImage, first: CGImage, next: CGImage) throws {
    let controller = ScrollCaptureController.shared
    let screen = NSScreen.main ?? NSScreen.screens[0]
    let region = NSRect(x: 120, y: max(40, screen.frame.height - 640), width: 320, height: 500)
    controller.start(screen: screen, region: region, first: first)
    check(ActivityMonitor.shared.current == .scrolling(frames: 1), "starting a scrolling capture shows it in the menu bar")
    let content = controller.window!.contentView!
    check(["scroll.auto", "scroll.add", "scroll.cancel", "scroll.finish"].allSatisfy { content.descendant($0, as: NSButton.self) != nil },
          "scrolling capture buttons have stable identifiers")
    controller.appendForDiagnostics(next)
    check(controller.stateForDiagnostics.frames == 2 && ActivityMonitor.shared.current == .scrolling(frames: 2), "each stitched frame updates the frame count")
    controller.appendForDiagnostics(next)
    check(controller.stateForDiagnostics.frames == 2 && controller.warningForDiagnostics == nil, "a repeated viewport adds nothing and is not a warning")

    let low = long.cropping(to: CGRect(x: 0, y: 620, width: 320, height: 500))!
    controller.appendForDiagnostics(low)
    check(controller.stateForDiagnostics.frames == 3 && controller.warningForDiagnostics?.contains("3") == true, "a frame with little overlap is stitched but flagged")
    try snapshot(window: controller.window!, name: "scroll-hud")
    content.descendant("scroll.retake", as: NSButton.self)?.performClick(nil)
    controller.waitForStitchingForDiagnostics()
    check(controller.stateForDiagnostics.frames == 2 && controller.stateForDiagnostics.height == 720 && controller.warningForDiagnostics == nil,
          "Retake This Frame removes the misaligned frame")

    controller.appendForDiagnostics(flatImage(width: 320, height: 500, gray: 0.8))
    check(controller.stateForDiagnostics.frames == 2 && controller.warningForDiagnostics != nil, "an unmatched frame is not stitched and is explained")
    content.descendant("scroll.overlap", as: NSButton.self)?.performClick(nil)
    check(controller.window?.firstResponder is NSTextView, "Enter Overlap… focuses the overlap field")
    controller.appendForDiagnostics(flatImage(width: 320, height: 500, gray: 0.6))
    check(!(controller.window?.firstResponder is NSTextView) && controller.warningForDiagnostics != nil,
          "a new problem closes the overlap field and gives Space and Return back to the HUD")
    controller.applyOverlapForDiagnostics("9999")
    check(controller.stateForDiagnostics.frames == 2, "an out-of-range manual overlap is rejected")
    controller.applyOverlapForDiagnostics("100")
    check(controller.stateForDiagnostics.frames == 3 && controller.stateForDiagnostics.height == 1120 && controller.warningForDiagnostics == nil,
          "a manual overlap stitches the unmatched frame")
    controller.cancelForDiagnostics()
    check(ActivityMonitor.shared.current == .idle && controller.window?.isVisible == false, "cancelling ends the scrolling activity")

    // Done while a frame is being captured (as during auto-scrolling) finishes once it arrives, with it.
    controller.start(screen: screen, region: region, first: first, then: .pin)
    var finished: CaptureDocument?, finishedThen: AfterCapture?
    controller.onFinishForDiagnostics = { finished = $0; finishedThen = $1 }
    defer { controller.onFinishForDiagnostics = nil }
    controller.beginFrameForDiagnostics()
    content.descendant("scroll.finish", as: NSButton.self)?.performClick(nil)
    check(finished == nil && controller.stateForDiagnostics.busy && controller.window?.isVisible == true, "Done waits for the frame being captured")
    controller.frameArrivedForDiagnostics(next)
    check(finished?.frameCount == 2 && finished?.baseCGImage?.height == 720 && ActivityMonitor.shared.current == .idle && controller.window?.isVisible == false,
          "Done finishes with the frame that was on its way")
    check(finishedThen == .pin, "a scrolling capture started by URL automation keeps its after-capture action")

    // A capture asked for while a scrolling capture runs brings its panel back rather than opening an overlay
    // whose scrolling mode would replace it.
    controller.start(screen: screen, region: region, first: first)
    controller.appendForDiagnostics(next)
    controller.window?.orderOut(nil)
    ScreenshotCoordinator.shared.startScreenshot(scrolling: true)
    ScreenshotCoordinator.shared.start(.area)
    check(!ScreenshotCoordinator.shared.isShowingOverlay && !ScreenshotCoordinator.shared.isCapturing
          && controller.stateForDiagnostics.frames == 2 && controller.window?.isVisible == true,
          "a capture shortcut during a scrolling capture shows its panel and keeps its frames")
    controller.cancelForDiagnostics()

    // Accessibility taken away during automatic scrolling pauses it with the permission notice, rather than
    // posting dropped scroll events until the page seems to end.
    let originalCanPost = ScrollCaptureController.canPostEvents
    var postChecks = 0
    ScrollCaptureController.canPostEvents = { postChecks += 1; return postChecks == 1 }
    controller.start(screen: screen, region: region, first: first)
    NoticeCenter.shared.dismissAll()
    content.descendant("scroll.auto", as: NSButton.self)?.performClick(nil)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
    check(postChecks == 2 && !controller.stateForDiagnostics.automatic && !controller.stateForDiagnostics.busy
          && controller.stateForDiagnostics.frames == 1 && NoticeCenter.shared.lastNoticeForTesting?.key == "permission.events",
          "automatic scrolling pauses and asks for access again when it's taken away")
    ScrollCaptureController.canPostEvents = originalCanPost
    NoticeCenter.shared.dismissAll()
    controller.cancelForDiagnostics()

    // Quit keeps a scrolling capture rather than dropping its frames, including one still on its way.
    controller.start(screen: screen, region: region, first: first)
    finished = nil
    controller.beginFrameForDiagnostics()
    let quit = AppQuitPreparation(finishRecording: { $0(true) }, finishSteps: { $0(true) }, saveGuides: { $0(true) }, projectsSaved: { true })
    var quitAnswer: Bool?
    quit.prepare { quitAnswer = $0 }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    check(quitAnswer == nil && finished == nil && controller.window?.isVisible == true, "Quit waits for the scrolling frame being captured")
    controller.frameArrivedForDiagnostics(next)
    waitUntil { quitAnswer != nil }
    check(finished?.frameCount == 2 && quitAnswer == true && ActivityMonitor.shared.current == .idle && controller.window?.isVisible == false,
          "Quit during a scrolling capture finishes it with every frame before replying")
    var idleAnswer: Bool?
    controller.prepareForQuit { idleAnswer = $0 }
    check(idleAnswer == true, "Quit without a scrolling capture doesn't wait for one")

    // The dimmed surroundings, at a small size that fits a snapshot.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560), styleMask: .borderless, backing: .buffered, defer: false)
    let page = RecordingFixturePage(frame: NSRect(x: 0, y: 0, width: 900, height: 560))
    let mask = ScrollMaskView(frame: page.bounds)
    mask.region = NSRect(x: 300, y: 50, width: 300, height: 420)
    mask.framePixels = NSSize(width: 600, height: 840)
    mask.headerHeight = 44
    mask.hint = .scrolling
    page.addSubview(mask)
    window.contentView = page
    try snapshot(window: window, name: "scroll-mask")
}

/// Runs the main run loop until `condition` holds (results of the stitching queue arrive on the main queue).
private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) {
    let end = Date(timeIntervalSinceNow: timeout)
    while !condition(), Date() < end { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
}

private func describe(_ outcome: ScrollStitchWorker.Outcome) -> String {
    switch outcome {
    case .appended: return "appended"
    case .duplicate: return "duplicate"
    case .removed: return "removed"
    case .notRemoved: return "not removed"
    case .failed(let error, _): return "failed \(error)"
    }
}

/// The stitching queue gives exactly what stitching on the main thread gave.
private func runScrollWorkerChecks(long: CGImage, first: CGImage, next: CGImage, third: CGImage, withChrome: (CGImage) -> CGImage) throws {
    func perform(_ worker: ScrollStitchWorker, _ operation: ScrollStitchWorker.Operation) -> ScrollStitchWorker.Result? {
        var result: ScrollStitchWorker.Result?
        worker.perform(operation) { result = $0 }
        waitUntil { result != nil }
        return result
    }
    func same(_ result: ScrollStitchWorker.Result?, _ direct: ScrollStitcher) -> Bool {
        guard let result else { return false }
        let state = result.state
        return pngData(state.image) == pngData(direct.image) && state.frameCount == direct.frameCount && state.overlaps == direct.overlaps
            && state.frameBottoms == direct.frameBottoms && state.header == direct.header && state.footer == direct.footer
            && state.frameHeight == direct.frameHeight && state.canRemoveLast == direct.canRemoveLast
            && result.thumbnail.map(pngData) == ScrollStitchWorker.downscale(direct.image, width: ScrollStitchWorker.thumbnailWidth).map(pngData)
    }
    let low = long.cropping(to: CGRect(x: 0, y: 620, width: 320, height: 500))!
    let flat = flatImage(width: 320, height: 500, gray: 0.7)
    for (label, frames) in [("plain", [first, next, next, third, flat, low]),
                            ("fixed header and footer", (0..<4).map { withChrome(long.cropping(to: CGRect(x: 0, y: $0 * 220, width: 320, height: 420))!) })] {
        let direct = ScrollStitcher(first: frames[0])
        let worker = ScrollStitchWorker(first: frames[0])
        var identical = same(worker.initial, direct), outcomes: [String] = [], expected: [String] = []
        for frame in frames.dropFirst() {
            do { expected.append(try direct.append(frame) ? "appended" : "duplicate") } catch { expected.append("failed \(error)") }
            let result = perform(worker, .append(frame, overlap: nil))
            outcomes.append(result.map { describe($0.outcome) } ?? "none")
            identical = identical && same(result, direct)
        }
        check(identical && outcomes == expected, "stitching on the queue matches stitching on the main thread, frame by frame (\(label))")
        check(worker.lastRanOnMainThreadForDiagnostics == false, "stitching and the preview's downscale run off the main thread (\(label))")
    }

    // Taking back and redoing a frame, and a failed frame handed back for a manual overlap.
    let direct = ScrollStitcher(first: first), worker = ScrollStitchWorker(first: first)
    for frame in [next, low] { _ = try direct.append(frame); _ = perform(worker, .append(frame, overlap: nil)) }
    _ = direct.removeLast()
    check(same(perform(worker, .removeLast), direct), "taking back a frame on the queue matches the main-thread result")
    check(perform(worker, .removeLast).map { describe($0.outcome) } == "not removed" && !direct.removeLast(), "only one frame can be taken back on the queue too")
    _ = try direct.append(low)
    _ = perform(worker, .append(low, overlap: nil))
    let lastFrame = direct.lastFrame
    _ = direct.removeLast(); _ = try direct.append(lastFrame, overlap: 100)
    check(same(perform(worker, .restitchLast(overlap: 100)), direct), "stitching the last frame again with an entered overlap matches the main-thread result")
    let unmatched = flatImage(width: 320, height: 500, gray: 0.4)
    if case .failed(let error, let frame)? = perform(worker, .append(unmatched, overlap: nil))?.outcome, case .noOverlap? = error as? StitchError {
        check(frame === unmatched, "an unmatched frame comes back for a manual overlap")
    } else { check(false, "an unmatched frame fails on the queue") }

    // Results come back in the order the operations were handed over.
    let ordered = ScrollStitchWorker(first: first)
    var counts: [Int] = []
    for frame in [next, next, third] { ordered.perform(.append(frame, overlap: nil)) { counts.append($0.state.frameCount) } }
    waitUntil { counts.count == 3 }
    check(counts == [2, 2, 3], "stitching results arrive in the order the frames were captured")

    let limited = ScrollStitchWorker(first: first, maxHeight: 900)
    let shifted = long.cropping(to: CGRect(x: 0, y: 350, width: 320, height: 500))!
    let accepted = perform(limited, .append(shifted, overlap: 150))!
    for overlap in [50, 0] {
        let rejected = perform(limited, .restitchLast(overlap: overlap))!
        check(describe(rejected.outcome).hasPrefix("failed") && rejected.state.image === accepted.state.image
              && rejected.state.frameCount == 2 && rejected.state.overlaps == accepted.state.overlaps
              && rejected.state.frameBottoms == accepted.state.frameBottoms && rejected.state.canRemoveLast,
              "a rejected manual overlap preserves every captured frame and its undo state (\(overlap))")
    }
    let corrected = perform(limited, .restitchLast(overlap: 200))!
    check(describe(corrected.outcome) == "appended" && corrected.state.frameCount == 2 && corrected.state.image.height == 800,
          "a failed seam correction can be retried with a valid overlap")
}

/// The HUD while frames are stitched in the background: Cancel, a new session and a display change ignore a late result.
private func runScrollAsyncChecks(first: CGImage, next: CGImage, third: CGImage) throws {
    let controller = ScrollCaptureController.shared
    let screen = NSScreen.main ?? NSScreen.screens[0]
    let region = NSRect(x: 120, y: max(40, screen.frame.height - 640), width: 320, height: 500)
    let content = controller.window!.contentView!
    controller.start(screen: screen, region: region, first: first)
    controller.appendForDiagnostics(next, wait: false)
    check(controller.stateForDiagnostics.busy && controller.stateForDiagnostics.frames == 1 && controller.stitchesInFlightForDiagnostics == 1,
          "a frame stays busy until its stitch is shown")
    check(content.descendant("scroll.add", as: NSButton.self)?.isEnabled == false, "no other frame can be added while one is stitched")
    controller.waitForStitchingForDiagnostics()
    check(!controller.stateForDiagnostics.busy && controller.stateForDiagnostics.frames == 2 && controller.stateForDiagnostics.height == 720,
          "the stitched frame is shown once the stitching queue hands it back")
    check(controller.stitchedOnMainThreadForDiagnostics == false, "the scrolling capture stitches off the main thread")

    controller.appendForDiagnostics(third, wait: false)
    controller.cancelForDiagnostics()
    controller.waitForStitchingForDiagnostics()
    check(controller.stateForDiagnostics.frames == 0 && !controller.stateForDiagnostics.busy && ActivityMonitor.shared.current == .idle
          && controller.window?.isVisible == false, "a stitch that lands after Cancel is ignored")

    controller.start(screen: screen, region: region, first: first)
    controller.appendForDiagnostics(next, wait: false)
    controller.start(screen: screen, region: region, first: first)
    controller.waitForStitchingForDiagnostics()
    check(controller.stateForDiagnostics.frames == 1 && controller.stateForDiagnostics.height == 500 && !controller.stateForDiagnostics.busy,
          "a stitch from an earlier session never reaches a new one")

    var finished: CaptureDocument?
    controller.onFinishForDiagnostics = { document, _ in finished = document }
    defer { controller.onFinishForDiagnostics = nil }
    controller.appendForDiagnostics(next, wait: false)
    controller.displayChangedForDiagnostics()
    check(!controller.stateForDiagnostics.busy && controller.warningForDiagnostics == StitchError.sizeMismatch.localizedDescription
          && content.descendant("scroll.add", as: NSButton.self)?.isEnabled == false && content.descendant("scroll.auto", as: NSButton.self)?.isEnabled == false,
          "a display change stops the capture and drops the frame on its way")
    controller.waitForStitchingForDiagnostics()
    check(controller.stateForDiagnostics.frames == 1, "a stitch that lands after the display changed is ignored")
    content.descendant("scroll.finish", as: NSButton.self)?.performClick(nil)
    check(finished?.frameCount == 1 && finished?.baseCGImage?.height == 500, "after a display change, Done keeps what was stitched before it")

    // Done while a frame is stitched (not only captured) waits for it.
    finished = nil
    controller.start(screen: screen, region: region, first: first)
    controller.appendForDiagnostics(next, wait: false)
    content.descendant("scroll.finish", as: NSButton.self)?.performClick(nil)
    check(finished == nil && controller.stateForDiagnostics.busy && controller.window?.isVisible == true, "Done waits for the frame being stitched")
    controller.waitForStitchingForDiagnostics()
    check(finished?.frameCount == 2 && finished?.baseCGImage?.height == 720 && ActivityMonitor.shared.current == .idle && controller.window?.isVisible == false,
          "Done finishes with the frame that was being stitched")

    // Automatic scrolling stops at the end of the page; a frame added by hand afterwards is no longer at the end.
    controller.start(screen: screen, region: region, first: first)
    controller.showAutomaticForDiagnostics()
    controller.appendForDiagnostics(first)
    controller.appendForDiagnostics(first)
    check(controller.statusForDiagnostics == "Reached the end" && !controller.stateForDiagnostics.automatic && controller.maskForDiagnostics.hint == nil,
          "two identical frames end automatic scrolling at the end of the page, without a scrolling hint")
    controller.appendForDiagnostics(next)
    check(controller.statusForDiagnostics == "Manual" && controller.stateForDiagnostics.frames == 2, "a frame added after the end of the page clears “Reached the end”")
    controller.cancelForDiagnostics()
}

/// Renders a window's content as `snapshot` does, for composing several windows into one picture.
private func render(_ window: NSWindow) -> NSBitmapImageRep {
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    let content = window.contentView!
    content.layoutSubtreeIfNeeded()
    content.displayIfNeeded()
    let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
    content.cacheDisplay(in: content.bounds, to: bitmap)
    return bitmap
}

/// Writes build/tests/<name>.png with `parts` side by side on the desktop color, top-aligned.
private func writeSideBySide(_ name: String, _ parts: [NSBitmapImageRep], gap: CGFloat = 24) throws {
    let width = parts.map(\.size.width).reduce(0, +) + gap * CGFloat(parts.count + 1)
    let height = (parts.map(\.size.height).max() ?? 0) + gap * 2
    let scale = parts.map { CGFloat($0.pixelsWide) / max(1, $0.size.width) }.max() ?? 1
    let output = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale), bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    output.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: output)
    Theme.desktop.setFill(); NSRect(x: 0, y: 0, width: width, height: height).fill()
    var x = gap
    for part in parts {
        part.draw(in: NSRect(x: x, y: height - gap - part.size.height, width: part.size.width, height: part.size.height))
        x += part.size.width + gap
    }
    NSGraphicsContext.restoreGraphicsState()
    try output.representation(using: .png, properties: [:])!.write(to: TestEnv.output.appendingPathComponent(name + ".png"))
}

/// A page under the scrolling capture region, with a fixed header and footer where the frames have them.
private final class ScrollFixturePage: NSView {
    var region = NSRect.zero
    override func draw(_ dirtyRect: NSRect) {
        Theme.desktop.setFill(); bounds.fill()
        let page = NSRect(x: region.minX - 40, y: 0, width: region.width + 80, height: bounds.height)
        NSColor.white.setFill(); page.fill()
        NSColor(red: 0.1, green: 0.3, blue: 0.7, alpha: 1).setFill(); NSRect(x: page.minX, y: region.maxY - 50, width: page.width, height: 50).fill()
        NSColor(red: 0.6, green: 0.2, blue: 0.1, alpha: 1).setFill(); NSRect(x: page.minX, y: region.minY, width: page.width, height: 30).fill()
        for row in 0..<13 {
            let y = region.maxY - 90 - CGFloat(row) * 30
            guard y > region.minY + 40 else { break }
            NSColor(hex: row % 4 == 0 ? 0x171A19 : 0xCDD2CF).setFill()
            NSRect(x: page.minX + 60, y: y, width: row % 4 == 0 ? 160 : 260 - CGFloat(row % 3) * 40, height: row % 4 == 0 ? 10 : 6).fill()
        }
    }
}

/// it3: the HUD and the mask in each state, side by side as in the design's mockup, in dark, light and Japanese.
private func runScrollStateSnapshots(long: CGImage, withChrome: (CGImage) -> CGImage) throws {
    let controller = ScrollCaptureController.shared
    let hud = controller.window!
    let content = hud.contentView!
    let screen = NSScreen.main ?? NSScreen.screens[0]
    let region = NSRect(x: 120, y: max(40, screen.frame.height - 640), width: 320, height: 500)
    let chrome = (0..<6).map { withChrome(long.cropping(to: CGRect(x: 0, y: $0 * 220, width: 320, height: 420))!) }
    let plain = [0, 220, 620].map { long.cropping(to: CGRect(x: 0, y: $0, width: 320, height: 500))! }
    func begin(_ frames: [CGImage]) {
        controller.start(screen: screen, region: region, first: frames[0])
        for frame in frames.dropFirst() { controller.appendForDiagnostics(frame) }
    }
    /// The same view twice while scrolling automatically: the end of the page.
    func reachEnd(_ frame: CGImage) { controller.appendForDiagnostics(frame); controller.appendForDiagnostics(frame) }
    let states: [(name: String, status: String, build: () -> Void)] = [
        ("start", "Manual", { begin([chrome[0]]) }),
        ("capturing", "Stitching…", { begin(Array(chrome[0...1])); controller.beginFrameForDiagnostics() }),
        ("auto", "Auto-scrolling", { begin(Array(chrome[0...2])); controller.showAutomaticForDiagnostics(); controller.beginFrameForDiagnostics() }),
        ("paused", "Paused", {
            begin(Array(chrome[0...2])); controller.showAutomaticForDiagnostics()
            content.descendant("scroll.auto", as: NSButton.self)?.performClick(nil)
        }),
        ("lowoverlap", "Needs attention", { begin(plain) }),
        ("nomatch", "Needs attention", { begin(Array(chrome[0...1]) + [flatImage(width: 320, height: 500, gray: 0.8)]) }),
        ("limit", "Needs attention", {
            controller.maxHeightForDiagnostics = 1000
            begin(Array(chrome[0...3]))
            controller.maxHeightForDiagnostics = nil
        }),
        ("done", "Reached the end", { begin(Array(chrome[0...2])); controller.showAutomaticForDiagnostics(); reachEnd(chrome[2]) }),
    ]
    for state in states {
        for variant in ["", "-light", "-ja"] {
            let build = {
                state.build()
                let page = ScrollFixturePage()
                let mask = ScrollMaskView()
                let shown = controller.maskForDiagnostics
                let height = hud.frame.height
                let canvas = NSRect(x: 0, y: 0, width: 640, height: height)
                page.frame = canvas; mask.frame = canvas
                page.region = NSRect(x: 160, y: height - 60 - region.height, width: region.width, height: region.height)
                mask.region = page.region
                mask.framePixels = shown.framePixels; mask.hint = shown.hint; mask.problem = shown.problem
                mask.headerHeight = shown.headerHeight; mask.footerHeight = shown.footerHeight
                page.addSubview(mask)
                let window = NSWindow(contentRect: canvas, styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = page
                if variant == "-light" { window.appearance = NSAppearance(named: .aqua); hud.appearance = NSAppearance(named: .aqua) }
                defer { hud.appearance = NSAppearance(named: .darkAqua); window.orderOut(nil) }
                let name = "it3-scroll-" + state.name + variant
                if variant != "-ja" { check(controller.statusForDiagnostics == state.status, "the scrolling HUD says “\(state.status)” in the \(state.name) state") }
                try writeSideBySide(name, [render(window), render(hud)])
                check(hud.frame.width == 340, "the scrolling HUD keeps the design's 340 pt width (\(name))")
                let buttons = ["scroll.auto", "scroll.add", "scroll.cancel", "scroll.finish"].compactMap { content.descendant($0, as: RecPillButton.self) }
                check(buttons.count == 4 && buttons.allSatisfy { $0.intrinsicContentSize.width <= $0.frame.width + 12 },
                      "the scrolling HUD's buttons show their whole titles (\(name))")
                hud.orderOut(nil)
            }
            if variant == "-ja" { try withLanguage("ja", build) } else { try build() }
        }
    }
    controller.cancelForDiagnostics()
}

/// A page-like backdrop for overlay snapshots.
private final class RecordingFixturePage: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Theme.desktop.setFill(); bounds.fill()
        let page = NSRect(x: 260, y: 0, width: 380, height: bounds.height)
        NSColor.white.setFill(); page.fill()
        NSColor(hex: 0x2F6FDB).setFill(); NSRect(x: page.minX, y: page.maxY - 136, width: page.width, height: 46).fill()
        for row in 0..<14 {
            let y = page.maxY - 170 - CGFloat(row) * 30
            NSColor(hex: row % 4 == 0 ? 0x171A19 : 0xCDD2CF).setFill()
            NSRect(x: page.minX + 60, y: y, width: row % 4 == 0 ? 160 : 260 - CGFloat(row % 3) * 40, height: row % 4 == 0 ? 10 : 6).fill()
        }
    }
}

// MARK: - Tutorials

/// A screenshot-like image: sidebar, toolbar with a blue button, and a table.
func tutorialFixtureImage(width: Int = 1280, height: Int = 800, accent: NSColor = NSColor(hex: 0x2F6FDB), seed: Int = 0) -> Data {
    let image = NSImage(size: NSSize(width: width, height: height), flipped: true) { rect in
        NSColor.white.setFill(); rect.fill()
        NSColor(hex: 0xF6F7F6).setFill(); NSRect(x: 0, y: 0, width: rect.width * 0.22, height: rect.height).fill()
        NSColor(hex: 0x171A19).setFill(); NSRect(x: rect.width * 0.03, y: rect.height * 0.06, width: rect.width * 0.14, height: 16).fill()
        for item in 0..<6 {
            (item == seed % 6 ? accent.withAlphaComponent(0.18) : NSColor(hex: 0xE2E5E3)).setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.width * 0.03, y: rect.height * 0.14 + CGFloat(item) * 44, width: rect.width * 0.16, height: 30), xRadius: 6, yRadius: 6).fill()
        }
        NSColor(hex: 0x171A19).setFill(); NSRect(x: rect.width * 0.27, y: rect.height * 0.08, width: rect.width * 0.14, height: 22).fill()
        accent.setFill(); NSBezierPath(roundedRect: NSRect(x: rect.width * 0.82, y: rect.height * 0.06, width: rect.width * 0.14, height: 52), xRadius: 8, yRadius: 8).fill()
        let table = NSRect(x: rect.width * 0.27, y: rect.height * 0.22, width: rect.width * 0.69, height: rect.height * 0.66)
        NSColor(hex: 0xF6F7F6).setFill(); NSRect(x: table.minX, y: table.minY, width: table.width, height: 54).fill()
        NSColor(hex: 0xE2E5E3).setStroke(); NSBezierPath(rect: table).stroke()
        for row in 1..<6 {
            let y = table.minY + 54 + CGFloat(row - 1) * 66
            NSColor(hex: 0xEEF0EF).setFill(); NSRect(x: table.minX, y: y, width: table.width, height: 1).fill()
            NSColor(hex: 0xCDD2CF).setFill(); NSRect(x: table.minX + 24, y: y + 26, width: CGFloat(140 + (row * 37 + seed * 11) % 120), height: 12).fill()
            NSRect(x: table.minX + table.width * 0.55, y: y + 26, width: 120, height: 12).fill()
        }
        return true
    }
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

/// A guide that looks like a real recording, in English.
func tutorialFixtureGuide() -> TutorialDocument {
    var guide = TutorialDocument()
    guide.title = "Set up a new teammate's account"
    let titles = ["Open the admin console", "Click “Members” in the sidebar", "Filter to “Pending” members", "Check the teammate isn't listed",
                  "Click “New Account”", "Enter the email and choose a role", "Click “Send Invitation”"]
    let start = Date(timeIntervalSince1970: 1_790_000_000)
    let size = NSSize(width: 640, height: 400)
    guide.steps = titles.enumerated().map { index, title in
        TutorialStep(sequence: index, createdAt: start.addingTimeInterval(Double(index) * 7.5), title: title,
                     note: index == 4 ? "Click “New Account” at the top right of the member list to open the form." : "",
                     imagePNG: tutorialFixtureImage(seed: index), logicalSize: size,
                     clickPoint: index == 4 ? NSPoint(x: 572, y: 362) : NSPoint(x: 80 + CGFloat(index) * 70, y: 260 - CGFloat(index) * 20),
                     isRightClick: false, redactions: index == 4 ? [CGRect(x: 220, y: 140, width: 160, height: 18)] : [],
                     appName: "Safari", windowTitle: "admin.team.local", screenPoint: NSPoint(x: 1242, y: 155))
    }
    return guide
}

/// The stored components around (x, y), without color matching, which would shift them by the file's color space.
private func pixels(_ data: Data, x: Int, yFromBottom y: Int) -> [[CGFloat]] {
    guard let bitmap = NSBitmapImageRep(data: data) else { return [] }
    return (-1...1).flatMap { dy in (-1...1).compactMap { dx -> [CGFloat]? in
        guard let color = bitmap.colorAt(x: x + dx, y: bitmap.pixelsHigh - 1 - (y + dy)) else { return nil }
        return [color.redComponent, color.greenComponent, color.blueComponent]
    } }
}

/// Whether the 3×3 block at (x, y) is the solid redaction fill. The noise texture never is.
private func isRedaction(_ data: Data?, x: Int, yFromBottom y: Int) -> Bool {
    guard let data, let fill = TutorialStyle.redaction.usingColorSpace(.sRGB) else { return false }
    let block = pixels(data, x: x, yFromBottom: y)
    let target = [fill.redComponent, fill.greenComponent, fill.blueComponent]
    return block.count == 9 && block.allSatisfy { zip($0, target).allSatisfy { abs($0 - $1) < 0.08 } }
}

private func runTutorialModelChecks() throws {
    let png = pngData(testImage(width: 600, height: 400))
    var step = TutorialStep(sequence: 0, title: "Redacted", imagePNG: png, logicalSize: NSSize(width: 300, height: 200),
                            clickPoint: NSPoint(x: 250, y: 30), isRightClick: false, redactions: [CGRect(x: 20, y: 120, width: 100, height: 40)])
    let rendered = try step.png(number: 1)
    check(isRedaction(rendered, x: 140, yFromBottom: 280), "redactions are burned into exported screenshots")
    check(!isRedaction(rendered, x: 20, yFromBottom: 20) && !isRedaction(rendered, x: 140, yFromBottom: 360), "areas outside a redaction are unchanged")
    let redactedPixel = try step.redactedImage()
    check(redactedPixel.width == 600 && redactedPixel.height == 400, "redaction keeps the screenshot's pixel size")
    step.redactions = []
    check(!isRedaction(try step.png(number: 1), x: 140, yFromBottom: 280), "removing a redaction restores the original pixels")

    var guide = tutorialFixtureGuide()
    guide.steps[1].redactions = [CGRect(x: 0, y: 0, width: 640, height: 400)]
    let html = try guide.html()
    let payloads = html.components(separatedBy: "data:image/png;base64,").dropFirst().compactMap { $0.split(separator: "\"").first.map(String.init) }
    let second = payloads.count > 1 ? Data(base64Encoded: payloads[1]) : nil
    check(isRedaction(second, x: 40, yFromBottom: 40), "HTML export uses the redacted screenshot")
    let markdown = TestEnv.temporary.appendingPathComponent("redacted-guide")
    try guide.exportMarkdown(to: markdown)
    let image = try Data(contentsOf: markdown.appendingPathComponent("images/step-002.png"))
    check(isRedaction(image, x: 40, yFromBottom: 40), "Markdown export uses the redacted screenshot")

    var markup = tutorialFixtureGuide()
    markup.title = "<b>Setup</b> *now*"
    markup.steps = [markup.steps[0]]
    markup.steps[0].note = "First line\nSecond line\n- not a list\n2. not numbered"
    let escapedFolder = TestEnv.temporary.appendingPathComponent("escaped-guide")
    try markup.exportMarkdown(to: escapedFolder)
    let readme = try String(contentsOf: escapedFolder.appendingPathComponent("README.md"), encoding: .utf8)
    check(readme.hasPrefix("# \\<b\\>Setup\\</b\\> \\*now\\*\n") && !readme.contains("<b>"), "Markdown export escapes titles so they read as typed")
    check(readme.contains("First line  \nSecond line  \n\\- not a list  \n2\\. not numbered\n"), "Markdown export keeps note line breaks and doesn't turn notes into lists")
    let escape = { TutorialDocument.escapeMarkdown($0) }
    let nbsp = "\u{00A0}"
    check(escape("Title\n===") == "Title  \n\\===" && escape("Title\n---") == "Title  \n\\---",
          "a note line of = or - doesn't turn the line above into a heading")
    check(escape("1) first") == "1\\) first" && escape("12. twelfth") == "12\\. twelfth" && escape("v1.2 is out") == "v1.2 is out",
          "\"1)\" and \"1.\" don't start numbered lists, and other numbers stay as typed")
    check(escape("    let x = 1") == String(repeating: nbsp, count: 4) + "let x = 1" && escape("\tindented") == String(repeating: nbsp, count: 4) + "indented",
          "four leading spaces or a tab don't start a code block, and the indent stays visible")
    check(escape("> quote") == "\\> quote" && escape("# heading") == "\\# heading" && escape("+ plus") == "\\+ plus"
          && escape("* star") == "\\* star" && escape("- dash") == "\\- dash",
          "lines starting with >, #, +, * or - stay plain text")
    check(escape("  - nested") == nbsp + nbsp + "\\- nested" && escape("   3) item") == String(repeating: nbsp, count: 3) + "3\\) item",
          "indented list markers are escaped too")

    var options = TutorialExportOptions()
    options.includeNotes = false
    check(!(try guide.html(options: options)).contains("top right of the member list"), "exports can leave out notes")
    check((try guide.html()).contains("top right of the member list"), "exports include notes by default")
    options = TutorialExportOptions(); options.onePerPage = false
    let twoUp = TestEnv.temporary.appendingPathComponent("two-up.pdf")
    try guide.exportPDF(to: twoUp, options: options)
    check(CGPDFDocument(twoUp as CFURL)?.numberOfPages == 4 && guide.estimatedPageCount(options: options) == 4, "PDF can place two steps on each page")
    options.footer = true
    let footer = TestEnv.temporary.appendingPathComponent("footer.pdf")
    try guide.exportPDF(to: footer, options: options)
    check(PDFDocument(url: footer)?.string?.contains("NeatShot") == true, "the PDF footer is optional")

    // Editing
    var edited = tutorialFixtureGuide()
    let ids = edited.steps.map(\.id)
    edited.moveStep(from: 0, to: 2)
    check(edited.steps.map(\.id) == [ids[1], ids[2], ids[0]] + ids[3...] && edited.steps.map(\.sequence) == Array(0..<7), "moving a step reorders and renumbers the guide")
    edited.mergeStep(at: 3)
    check(edited.steps.count == 6 && edited.steps[3].id == ids[3] && edited.steps[3].note.contains("Click “New Account”") && edited.steps[3].note.contains("top right"),
          "merging keeps the first screenshot and moves the next step's text into the notes")
    edited.mergeStep(at: 5)
    check(edited.steps.count == 6, "the last step has nothing to merge with")
    edited.deleteStep(at: 0)
    check(edited.steps.count == 5 && edited.steps.first?.id == ids[2] && edited.steps.map(\.sequence) == Array(0..<5), "deleting a step renumbers the rest")

    // Guides saved before redactions and marker colors existed.
    var legacySource = tutorialFixtureGuide()
    legacySource.steps = Array(legacySource.steps.prefix(2))
    var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacySource)) as! [String: Any]
    object.removeValue(forKey: "markerColor")
    object["steps"] = (object["steps"] as! [[String: Any]]).map { step in
        step.filter { !["redactions", "appName", "windowTitle", "screenPoint", "note", "createdAt"].contains($0.key) }
    }
    let legacyURL = TestEnv.temporary.appendingPathComponent("legacy.enshotguide")
    try JSONSerialization.data(withJSONObject: object).write(to: legacyURL)
    let legacy = try TutorialDocument.read(legacyURL)
    check(legacy.markerColor == Theme.annotationRed.hexString && legacy.steps.count == 2 && legacy.steps.allSatisfy { $0.redactions.isEmpty && $0.appName == nil && $0.note.isEmpty },
          "guides saved by earlier versions open with default marker and no redactions")
    var invalid = object
    invalid["markerColor"] = "not a color"
    try JSONSerialization.data(withJSONObject: invalid).write(to: legacyURL)
    do { _ = try TutorialDocument.read(legacyURL); check(false, "invalid marker color rejected") }
    catch { check(true, "a guide with an invalid marker color is rejected") }

    // Library
    let library = TestEnv.temporary.appendingPathComponent("recording-guides", isDirectory: true)
    var older = tutorialFixtureGuide(); older.title = "Older guide"; older.steps = Array(older.steps.prefix(3))
    try older.save(in: library)
    Thread.sleep(forTimeInterval: 0.02)
    let newer = tutorialFixtureGuide()
    try newer.save(in: library)
    var summaries = TutorialLibrary.summaries(in: library)
    check(summaries.map(\.id) == [newer.id, older.id] && summaries.map(\.stepCount) == [7, 3], "the guide list is newest first with step counts")
    check(TutorialLibrary.thumbnail(newer.id, in: library) != nil, "saving a guide writes a list thumbnail")
    check(try TutorialLibrary.load(older.id, in: library).title == "Older guide", "a listed guide loads by id")
    try FileManager.default.removeItem(at: library.appendingPathComponent(older.id.uuidString + ".summary.json"))
    summaries = TutorialLibrary.summaries(in: library)
    check(summaries.count == 2 && FileManager.default.fileExists(atPath: library.appendingPathComponent(older.id.uuidString + ".summary.json").path),
          "guides without a summary are listed and get one")
    var notifiedOnMain: Bool?
    let observer = NotificationCenter.default.addObserver(forName: .tutorialChanged, object: nil, queue: nil) { _ in notifiedOnMain = Thread.isMainThread }
    let saved = DispatchSemaphore(value: 0)
    DispatchQueue.global().async { try? newer.save(in: library); saved.signal() }
    saved.wait()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    NotificationCenter.default.removeObserver(observer)
    check(notifiedOnMain == true, "a guide saved in the background tells lists on the main thread")

    let copy = TestEnv.temporary.appendingPathComponent("copied.enshotguide")
    try FileManager.default.copyItem(at: TutorialLibrary.url(older.id, in: library), to: copy)
    check(try TutorialEditorWindow.guideForOpening(TutorialLibrary.url(older.id, in: library), library: library).id == older.id, "a guide opened from the library keeps its id")
    check(try TutorialEditorWindow.guideForOpening(copy, library: library).id != older.id, "a copy opened from elsewhere gets its own id instead of replacing the library's guide")
    try TutorialLibrary.delete(older.id, in: library)
    check(TutorialLibrary.summaries(in: library).map(\.id) == [newer.id]
          && !FileManager.default.fileExists(atPath: library.appendingPathComponent(older.id.uuidString + ".thumbnail.png").path),
          "deleting a guide removes it and its sidecar files")
    try? FileManager.default.removeItem(at: library)
}

private func runTutorialEditorChecks() throws {
    let guide = tutorialFixtureGuide()
    let ids = guide.steps.map(\.id)
    let editor = TutorialEditorWindow(guide: guide)
    editor.saveDirectory = TestEnv.temporary.appendingPathComponent("editor-guides", isDirectory: true)
    let content = editor.window!.contentView!
    let identifiers = ["tutorial.title", "tutorial.continue", "tutorial.redact", "tutorial.export", "tutorial.steps", "tutorial.previous", "tutorial.next",
                       "tutorial.editScreenshot", "tutorial.merge", "tutorial.delete", "tutorial.canvas", "tutorial.stepTitle", "tutorial.notes", "tutorial.moveMarker"]
    let missing = identifiers.filter { content.descendant($0, as: NSView.self) == nil }
    check(missing.isEmpty, "tutorial editor controls have stable identifiers \(missing)")

    editor.select(4)
    try snapshot(editor, name: "tutorial-editor")
    editor.window!.appearance = NSAppearance(named: .aqua)
    try snapshot(editor, name: "tutorial-editor-light")
    editor.window!.appearance = nil

    check(editor.moveStep(from: 0, toRow: 3) && Array(editor.guide.steps.map(\.id).prefix(3)) == [ids[1], ids[2], ids[0]], "dragging a step reorders the list")
    check(editor.guide.steps[editor.selected].id == ids[4], "the selected step stays selected after reordering")
    editor.window!.undoManager?.undo()
    check(editor.guide.steps.map(\.id) == ids, "reordering can be undone")
    editor.select(5)
    editor.mergeWithNext()
    check(editor.guide.steps.count == 6 && editor.guide.steps[5].note.contains("Send Invitation"), "Merge with Next combines the steps")
    editor.deleteStep()
    check(editor.guide.steps.count == 5 && editor.selected == 4, "deleting the last step selects the one before it")
    editor.window!.undoManager?.undo()
    editor.window!.undoManager?.undo()
    check(editor.guide.steps.map(\.id) == ids, "merging and deleting can be undone")

    editor.select(2)
    let stepTitle = content.descendant("tutorial.stepTitle", as: NSTextField.self)!
    for text in ["Fil", "Filter by status"] {
        stepTitle.stringValue = text
        editor.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: stepTitle))
    }
    editor.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: stepTitle))
    check(editor.guide.steps[2].title == "Filter by status", "editing a step title updates the guide")
    editor.window!.undoManager?.undo()
    check(editor.guide.steps[2].title == "Filter to “Pending” members" && stepTitle.stringValue == editor.guide.steps[2].title,
          "a title edit is undone as one step")

    let canvas = content.descendant("tutorial.canvas", as: TutorialStepCanvas.self)!
    editor.select(0)
    let notes = content.descendant("tutorial.notes", as: NSTextView.self)!
    notes.string = "Typed before redacting"
    editor.textDidChange(Notification(name: NSText.didChangeNotification, object: notes))
    canvas.mode = .redact
    let rect = canvas.imageRect
    func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
        let location = canvas.convert(point, to: nil)
        return mouseEvent(type, location.x, location.y, window: editor.window!)
    }
    canvas.mouseDown(with: event(.leftMouseDown, NSPoint(x: rect.minX + 20, y: rect.minY + 20)))
    canvas.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: rect.minX + 120, y: rect.minY + 80)))
    canvas.mouseUp(with: event(.leftMouseUp, NSPoint(x: rect.minX + 120, y: rect.minY + 80)))
    check(editor.guide.steps[0].redactions.count == 1 && editor.guide.steps[0].redactions[0].width > 20, "dragging in Redact mode adds a redaction to the step")
    check(editor.guide.steps[0].note == "Typed before redacting", "redacting keeps a note typed while the step was shown")
    canvas.deleteSelectedRedaction()
    check(editor.guide.steps[0].redactions.isEmpty, "a selected redaction can be deleted")

    canvas.mode = .placeMarker
    let target = NSPoint(x: rect.midX, y: rect.midY)
    canvas.mouseDown(with: event(.leftMouseDown, target))
    let placed = editor.guide.steps[0].clickPoint
    check(abs(placed.x - 320) < 2 && abs(placed.y - 200) < 2 && canvas.mode == .normal, "Move Marker places the marker where you click")

    // A popover's material isn't captured, so the snapshot gets a plain card behind it.
    let export = TutorialExportViewController(guide: editor.guide)
    let backing = TutorialPaneView(fill: Theme.card)
    backing.addSubview(export.view)
    export.view.translatesAutoresizingMaskIntoConstraints = false
    export.view.pinEdges(to: backing)
    let exportWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
    exportWindow.contentView = backing
    exportWindow.setContentSize(backing.fittingSize)
    try snapshot(window: exportWindow, name: "tutorial-export")
    check(export.format == TutorialExportViewController.lastFormat, "the export popover remembers the last format")
    editor.window!.close()

    // Saved changes go to the editor's folder, never the user's library.
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    check(FileManager.default.fileExists(atPath: editor.saveDirectory.appendingPathComponent(guide.id.uuidString + ".enshotguide").path),
          "closing the editor saves pending changes")

    // Opening a guide that is already open (e.g. from the library) keeps the editor's newer copy.
    let reopened = tutorialFixtureGuide()
    let opened = TutorialEditorWindow.open(reopened)!
    opened.saveDirectory = TestEnv.temporary.appendingPathComponent("editor-open", isDirectory: true)
    let guideTitle = opened.window!.contentView!.descendant("tutorial.title", as: NSTextField.self)!
    guideTitle.stringValue = "Edited title"
    opened.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: guideTitle))
    opened.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: guideTitle))
    check(TutorialEditorWindow.open(reopened) === opened && opened.guide.title == "Edited title", "opening an open guide again keeps its unsaved edits")
    let autosaved = opened.saveDirectory.appendingPathComponent(reopened.id.uuidString + ".enshotguide")
    let deadline = Date(timeIntervalSinceNow: 5)
    while Date() < deadline, (try? TutorialDocument.read(autosaved))?.title != "Edited title" { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
    check((try? TutorialDocument.read(autosaved))?.title == "Edited title", "autosave writes the guide in the background after a pause")
    var recorded = reopened
    recorded.title = "From the recorder"
    TutorialEditorWindow.open(recorded, reload: true)
    check(opened.guide.title == "From the recorder", "the recorder's guide with new steps replaces the open copy")
    opened.window!.close()
}

/// Writes build/tests/<name>.png with the row of controls `view` sits in, as `window` shows it.
private func writeRow(_ name: String, of view: NSView, in window: NSWindow, margin: CGFloat = 12) throws {
    let bitmap = render(window)
    let content = window.contentView!, row = view.superview ?? view
    let rect = row.convert(row.bounds, to: content).insetBy(dx: -margin, dy: -margin).intersection(content.bounds)
    let scale = CGFloat(bitmap.pixelsWide) / max(1, content.bounds.width)
    let pixels = CGRect(x: rect.minX * scale, y: (content.bounds.height - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale).integral
    guard let cropped = bitmap.cgImage?.cropping(to: pixels) else { check(false, "\(name) can be cut from the window"); return }
    try pngData(cropped).write(to: TestEnv.output.appendingPathComponent(name + ".png"))
    window.orderOut(nil)
}

/// it4: Edit Screenshot opens a step's screenshot in the image editor, and Save there puts it back into the step.
private func runTutorialScreenshotChecks() throws {
    let a = UUID(), b = UUID(), s = UUID()
    check(TutorialEditorWindow.screenshotDocumentID(guide: a, step: s) == TutorialEditorWindow.screenshotDocumentID(guide: a, step: s)
          && TutorialEditorWindow.screenshotDocumentID(guide: a, step: s) != TutorialEditorWindow.screenshotDocumentID(guide: b, step: s),
          "a step's screenshot always opens in the same editor, and the same step of a copied guide in its own")

    // The marker follows the screenshot's content through a background, and a crop that cuts the click away.
    let fixture = tutorialFixtureGuide().steps[4]
    var framed = try CaptureDocument(image: fixture.redactedImage(), logicalSize: fixture.logicalSize, title: "Framed")
    framed.beautify = BeautifyStyle(background: "#FFFFFF", ratio: .auto, padding: 40, cornerRadius: 0, shadow: 0)
    let moved = try fixture.replacingScreenshot(with: framed, png: try framed.renderedPNG())
    check(moved.clickPoint == NSPoint(x: fixture.clickPoint.x + 40, y: fixture.clickPoint.y + 40) && moved.logicalSize == NSSize(width: 720, height: 480)
          && moved.redactions.isEmpty, "an edited screenshot's background moves the marker with the content")
    framed.beautify = nil
    framed.crop = CGRect(x: 0, y: 0, width: 100, height: 100)
    check(try fixture.replacingScreenshot(with: framed, png: try framed.renderedPNG()).clickPoint == NSPoint(x: 100, y: 100),
          "a marker whose click was cropped away stays on the screenshot's edge")

    // With nothing else being written, these small screenshots are prepared and saved before each call returns.
    waitUntil(60) { CaptureWork.pendingCount == 0 }
    let directory = TestEnv.temporary.appendingPathComponent("tutorial-screenshots", isDirectory: true)
    let history = TestEnv.store("tutorial-screenshots-history")
    let original = tutorialFixtureGuide()
    let tutorial = TutorialEditorWindow.open(original)!
    tutorial.saveDirectory = directory
    let window = tutorial.window!
    let button = window.contentView!.descendant("tutorial.editScreenshot", as: ENButton.self)!
    tutorial.select(4)
    window.contentView!.layoutSubtreeIfNeeded()
    check(button.isEnabled && button.title == L("Edit Screenshot") && button.intrinsicContentSize.width <= button.frame.width + 0.5,
          "the step toolbar offers Edit Screenshot")
    for (suffix, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
        window.appearance = NSAppearance(named: appearance)
        try writeRow("it4-tut-edit-button-\(suffix)", of: button, in: window)
    }
    window.appearance = nil
    window.makeKeyAndOrderFront(nil)

    var opened: ProjectEditorController?
    tutorial.editScreenshot { opened = $0 }
    check(opened != nil, "Edit Screenshot opens the step's screenshot in the image editor")
    let editor = opened!, canvas = editor.canvas, content = editor.window!.contentView!
    let before = tutorial.guide.steps[4]
    check(canvas.document.annotations.isEmpty && canvas.document.logicalSize == before.logicalSize && isRedaction(canvas.document.basePNG, x: 600, yFromBottom: 298),
          "the image editor shows the step's screenshot with its redactions and without the click marker")
    let title = content.descendant("editor.title", as: NSTextField.self)!
    check(!title.isEditable && title.stringValue == before.title && content.descendant("editor.save", as: ENButton.self)?.title == L("Save to Guide"),
          "the step's editor is named after the step and saves to the guide")
    editor.selectInspector(.info)
    check(content.descendant("editor.info.copyText", as: NSView.self)!.isHiddenOrHasHiddenAncestor && content.descendant("editor.info.title", as: NSTextField.self)?.isEditable == false,
          "the step's editor doesn't offer history's recognized text or renaming")
    editor.selectInspector(.annotate)
    var again: ProjectEditorController?
    tutorial.editScreenshot { again = $0 }
    check(again === editor, "editing the same step again brings its open editor to the front")

    func drag(_ from: NSPoint, _ to: NSPoint) {
        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            let location = canvas.convert(point, to: nil)
            return mouseEvent(type, location.x, location.y, window: editor.window!)
        }
        canvas.mouseDown(with: event(.leftMouseDown, from))
        canvas.mouseDragged(with: event(.leftMouseDragged, to))
        canvas.mouseUp(with: event(.leftMouseUp, to))
    }
    canvas.tool = .rectangle
    drag(NSPoint(x: 440, y: 290), NSPoint(x: 540, y: 370))
    canvas.tool = nil
    for (suffix, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
        editor.window!.appearance = NSAppearance(named: appearance)
        try snapshot(editor, name: "it4-tut-edit-editor-\(suffix)")
    }
    editor.window!.appearance = nil
    canvas.setCrop(CGRect(x: 100, y: 50, width: 500, height: 330))
    check(editor.isDirty && canvas.document.annotations.count == 1 && tutorial.guide.steps[4].imagePNG == before.imagePNG,
          "editing the screenshot leaves the step alone until it is saved")

    // Save: the step gets exactly what the editor renders, as one undoable change, and History gets nothing.
    let expected = try canvas.document.renderedPNG()
    var saved = 0
    editor.onSaved = { _ in saved += 1 }
    check(editor.save(to: history) && !editor.isDirty && saved == 1, "Save to Guide saves the step's screenshot")
    let edited = tutorial.guide.steps[4]
    check(edited.imagePNG == expected && edited.logicalSize == NSSize(width: 500, height: 330) && edited.clickPoint == NSPoint(x: 472, y: 312)
          && edited.redactions.isEmpty && edited.id == before.id && edited.title == before.title,
          "the step gets the edited screenshot, its marker moves with the crop, and its redactions are part of the pixels")
    check(tutorial.guide.steps.indices.allSatisfy { $0 == 4 || tutorial.guide.steps[$0].imagePNG == original.steps[$0].imagePNG },
          "saving one step's screenshot changes no other step")
    check(((try? history.entries()) ?? []).isEmpty && CaptureStore.shared.entry(canvas.document.id) == nil, "a step's screenshot isn't added to History")
    let undo = window.undoManager!
    check(undo.canUndo && undo.undoActionName == L("Edit Screenshot"), "saving the screenshot is an undoable change in the guide")
    undo.undo()
    let restored = tutorial.guide.steps[4]
    check(restored.imagePNG == before.imagePNG && restored.redactions == before.redactions && restored.clickPoint == before.clickPoint && !undo.canUndo,
          "one undo restores the step's screenshot, marker and redactions")
    undo.redo()
    check(tutorial.guide.steps[4].imagePNG == expected, "redo puts the edited screenshot back")
    let file = TutorialLibrary.url(original.id, in: directory)
    waitUntil { (try? TutorialDocument.read(file))?.steps[4].imagePNG == expected }
    check((try? TutorialDocument.read(file))?.steps[4].imagePNG == expected, "the guide is autosaved with the edited screenshot")

    // Closing without saving ("Don't Save") changes nothing.
    canvas.setCrop(nil)
    check(editor.isDirty, "a further edit is unsaved")
    editor.close()
    check(tutorial.guide.steps[4].imagePNG == expected, "closing the image editor without saving leaves the step as it was")

    // The step is deleted while its screenshot is open: Save fails, keeps the changes and writes no other step.
    tutorial.select(2)
    var staleOpened: ProjectEditorController?
    tutorial.editScreenshot { staleOpened = $0 }
    let stale = staleOpened!, staleID = tutorial.guide.steps[2].id
    stale.canvas.setCrop(CGRect(x: 10, y: 10, width: 300, height: 200))
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    tutorial.deleteStep()
    let afterDelete = tutorial.guide.steps.map(\.imagePNG)
    check(!stale.save(to: history) && stale.isDirty && tutorial.guide.steps.map(\.imagePNG) == afterDelete,
          "saving a deleted step's screenshot fails without touching the guide, and the editor keeps the changes")
    undo.undo()
    check(stale.save(to: history) && !stale.isDirty && tutorial.guide.steps.first { $0.id == staleID }?.logicalSize == NSSize(width: 300, height: 200),
          "once the deletion is undone, the same editor saves into the step")
    stale.close()

    // The guide is closed while step screenshots are open: Save writes the saved guide, or fails once it is deleted.
    tutorial.select(0)
    var firstOpened: ProjectEditorController?
    tutorial.editScreenshot { firstOpened = $0 }
    tutorial.select(1)
    var secondOpened: ProjectEditorController?
    tutorial.editScreenshot { secondOpened = $0 }
    let first = firstOpened!, second = secondOpened!
    first.canvas.setCrop(CGRect(x: 0, y: 0, width: 320, height: 200))
    second.canvas.setCrop(CGRect(x: 0, y: 0, width: 200, height: 100))
    window.close()
    let closed = try TutorialLibrary.load(original.id, in: directory)
    check(first.save(to: history) && !first.isDirty, "a step's screenshot can still be saved after its guide was closed")
    let reread = try TutorialLibrary.load(original.id, in: directory)
    check(reread.steps[0].logicalSize == NSSize(width: 320, height: 200) && reread.steps.map(\.id) == closed.steps.map(\.id)
          && reread.steps.indices.allSatisfy { $0 == 0 || reread.steps[$0].imagePNG == closed.steps[$0].imagePNG },
          "the closed guide's file gets the screenshot in that step and no other")
    try TutorialLibrary.delete(original.id, in: directory)
    check(!second.save(to: history) && second.isDirty && !FileManager.default.fileExists(atPath: file.path),
          "saving into a guide that was deleted fails without bringing it back")
    first.close(); second.close()
}

// MARK: - Step recorder

private func runStepRecorderChecks() throws {
    check(StepRecorder.fallbackTitle(rightClick: false, app: "Safari", point: .zero) == "Click in Safari", "steps without an element name name the app")
    check(StepRecorder.fallbackTitle(rightClick: true, app: nil, point: NSPoint(x: 12.4, y: 80.6)) == "Right-click at (12, 81)", "steps without an app name the position")
    check(!StepRecorder.shared.isRecording, "the recorder is idle until started")

    func node(_ role: String, subrole: String = "", editable: Bool = false, _ attributes: [String: String] = [:]) -> StepRecorder.AXNode {
        StepRecorder.AXNode(role: role, subrole: subrole, inEditableContent: editable, text: { attributes[$0] })
    }
    check(StepRecorder.name(along: [node(kAXImageRole), node(kAXButtonRole, [kAXTitleAttribute: "New Account"])]) == "New Account", "a click is named after the control around it")
    check(StepRecorder.name(along: [node(kAXStaticTextRole, [kAXValueAttribute: "Members"]), node(kAXRowRole)]) == "Members", "visible label text names a step")
    check(StepRecorder.name(along: [node(kAXStaticTextRole, [kAXValueAttribute: "my typed reply"]), node(kAXTextAreaRole, [kAXPlaceholderValueAttribute: "Message"])]) == "Message",
          "text inside a field is never read; the field is named by its label")
    check(StepRecorder.name(along: [node(kAXTextFieldRole, [kAXValueAttribute: "typed text"])]) == nil, "a field without a label isn't named after its contents")
    check(StepRecorder.name(along: [node(kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole, [kAXTitleAttribute: "Password"])]) == nil, "nothing is read from a secure field")
    check(StepRecorder.name(along: [node(kAXStaticTextRole, editable: true, [kAXValueAttribute: "Dear Sam"]), node(kAXGroupRole, editable: true)]) == nil,
          "editable web content is never read")

    let hud = StepRecorderHUD()
    hud.update(elapsed: 83, steps: 5, paused: false, saving: 0)
    check(["recorder.pause", "recorder.finish", "recorder.discard"].allSatisfy { hud.capsule.contentView?.descendant($0, as: NSView.self) != nil },
          "recorder controls have stable identifiers")
    try snapshot(window: hud.capsule, name: "step-recorder-hud")
    hud.update(elapsed: 95, steps: 5, paused: true, saving: 0)
    try snapshot(window: hud.capsule, name: "step-recorder-hud-paused")
    let guide = tutorialFixtureGuide()
    hud.showStep(number: 5, title: guide.steps[4].title, source: "Safari", thumbnail: try guide.steps[4].render(number: 5))
    try snapshot(window: hud.card, name: "step-recorder-toast")
    hud.hide()
}

/// A crafted PNG claiming `width` × `height` pixels without holding them: an IHDR and image data just large enough for
/// ImageIO to report that size (about 1/1000 of the raw pixels; it ignores a PNG with less), which can't be decoded.
private func pngHeader(width: UInt32, height: UInt32) -> Data {
    func bigEndian(_ value: UInt32) -> [UInt8] { [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
    func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        return ~crc
    }
    func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let typed: [UInt8] = Array(type.utf8) + body
        return bigEndian(UInt32(body.count)) + typed + bigEndian(crc32(typed))
    }
    let ihdr: [UInt8] = bigEndian(width) + bigEndian(height) + [8, 6, 0, 0, 0]
    let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    let data: [UInt8] = [0x78, 0x9C] + [UInt8](repeating: 0, count: Int(Double(height) * (1 + Double(width) * 4) / 1000))
    return Data(signature + chunk("IHDR", ihdr) + chunk("IDAT", data) + chunk("IEND", []))
}

/// Runs `work` off the main thread and reports whether it returned within `timeout`: a read that blocks on a FIFO
/// fails the check instead of hanging the run.
private func finishes(within timeout: TimeInterval = 5, _ work: @escaping () -> Bool) -> Bool {
    let done = DispatchSemaphore(value: 0)
    var result = false
    DispatchQueue.global().async { result = work(); done.signal() }
    return done.wait(timeout: .now() + timeout) == .success && result
}

/// it4 security: guides are other people's files too. Odd files and values are refused instead of hanging or trapping.
private func runTutorialFileSafetyChecks() throws {
    let folder = TestEnv.temporary.appendingPathComponent("tutorial-file-safety", isDirectory: true)
    try? FileManager.default.removeItem(at: folder)
    let library = folder.appendingPathComponent("Library/Guides", isDirectory: true)
    let guide = tutorialFixtureGuide()
    try guide.save(in: library)
    let permissions = try FileManager.default.attributesOfItem(atPath: library.path)[.posixPermissions] as? Int
    check(permissions == 0o700, "a new Guides folder can only be opened by its user")

    // A FIFO (or a link to one) named like a guide or its sidecars is refused at once.
    let fifo = folder.appendingPathComponent("pipe.enshotguide")
    check(mkfifo(fifo.path, 0o600) == 0, "a FIFO can be made for the check")
    let link = folder.appendingPathComponent("link.enshotguide")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fifo)
    check(finishes { (try? TutorialDocument.read(fifo)) == nil && (try? TutorialDocument.read(link)) == nil },
          "opening a FIFO named like a guide, or a link to one, fails instead of hanging the app")
    let guideLink = folder.appendingPathComponent("guide-link.enshotguide")
    try FileManager.default.createSymbolicLink(at: guideLink, withDestinationURL: TutorialLibrary.url(guide.id, in: library))
    check((try? TutorialDocument.read(guideLink))?.id == guide.id, "a link to a guide still opens it")
    let summary = library.appendingPathComponent(guide.id.uuidString + ".summary.json")
    let thumbnail = library.appendingPathComponent(guide.id.uuidString + ".thumbnail.png")
    for sidecar in [summary, thumbnail] {
        try FileManager.default.removeItem(at: sidecar)
        check(mkfifo(sidecar.path, 0o600) == 0, "a FIFO can take a sidecar's place")
    }
    check(finishes { TutorialLibrary.thumbnail(guide.id, in: library) == nil }, "a FIFO in place of a guide's thumbnail isn't read")
    check(finishes { TutorialLibrary.summaries(in: library).map(\.id) == [guide.id] },
          "a FIFO in place of a guide's summary isn't read; the guide is listed from its file")

    // Values that would trap or exhaust memory later make the step, and so its guide, invalid.
    let base = guide.steps[0]
    func refused(_ change: (inout TutorialStep) -> Void) -> Bool { var step = base; change(&step); return !step.isValid }
    check(base.isValid && !refused { $0.screenPoint = NSPoint(x: -1200, y: 99_999) }, "a recorded step is valid")
    check(refused { $0.screenPoint = NSPoint(x: 1e308, y: 0) } && refused { $0.screenPoint = NSPoint(x: 0, y: CGFloat.nan) }
          && refused { $0.screenPoint = NSPoint(x: 0, y: -1e6) }, "a click position on screen that can't be shown as a number is refused")
    check(refused { $0.clickPoint = NSPoint(x: 1e6, y: 0) } && refused { $0.clickPoint = NSPoint(x: CGFloat.infinity, y: 0) },
          "a marker position far outside any screenshot is refused")
    check(refused { $0.logicalSize = NSSize(width: 100_001, height: 400) } && refused { $0.logicalSize = NSSize(width: 640, height: CGFloat.nan) }
          && !refused { $0.logicalSize = NSSize(width: 100_000, height: 400) }, "a screenshot size above 100,000 points is refused")
    let jpeg = NSBitmapImageRep(cgImage: testImage()).representation(using: .jpeg, properties: [:])!
    check(refused { $0.imagePNG = jpeg } && refused { $0.imagePNG = Data("not an image".utf8) } && refused { $0.imagePNG = Data() },
          "a step's image must be a PNG")
    check(base.pngPixelSize.map { [$0.width, $0.height] } == [1280, 800], "a step's pixel size is read from its PNG header")
    let wide = pngHeader(width: 70_000, height: 10), huge = pngHeader(width: 20_000, height: 20_000)
    check(TutorialStep(sequence: 0, title: "", imagePNG: huge, logicalSize: NSSize(width: 10, height: 10), clickPoint: .zero, isRightClick: false)
            .pngPixelSize.map { [$0.width, $0.height] } == [20_000, 20_000]
          && !refused { $0.imagePNG = pngHeader(width: 6_000, height: 4_000) },
          "a PNG's size is read from its header alone")
    check(refused { $0.imagePNG = wide } && refused { $0.imagePNG = huge },
          "a PNG wider than 60,000 pixels, or with more pixels than a capture can have, is refused before it is decoded")

    // Such a step makes the whole file unreadable, so nothing downstream (step details, exports) ever sees it.
    var crafted = guide
    crafted.steps[2].screenPoint = NSPoint(x: 1e308, y: -1e308)
    let craftedURL = folder.appendingPathComponent("crafted.enshotguide")
    try JSONEncoder().encode(crafted).write(to: craftedURL)
    check((try? TutorialDocument.read(craftedURL)) == nil && (try? TutorialEditorWindow.guideForOpening(craftedURL, library: library)) == nil,
          "a guide file with an out-of-range click position doesn't open")
    crafted.steps[2] = guide.steps[2]
    crafted.steps[5].imagePNG = huge
    try JSONEncoder().encode(crafted).write(to: craftedURL)
    check((try? TutorialDocument.read(craftedURL)) == nil, "a guide file with an oversized screenshot doesn't open")

    // The export's suggested file name: the guide's title is text from anyone's file.
    var named = tutorialFixtureGuide()
    named.title = "../.hidden/a:b\\c\u{202E}fdp.app\n"
    let editor = TutorialEditorWindow.open(named)!
    editor.saveDirectory = folder
    let name = editor.fileBaseName
    check(!name.isEmpty && !name.hasPrefix(".") && !name.contains { "/:\\\n".contains($0) } && !name.unicodeScalars.contains("\u{202E}"),
          "an export is named after the guide without separators, a leading dot or direction-changing characters (\(name))")
    editor.window!.close()
    named = tutorialFixtureGuide()
    named.title = "  \n "
    let untitled = TutorialEditorWindow.open(named)!
    untitled.saveDirectory = folder
    check(untitled.fileBaseName == L("Guide"), "an untitled guide's export is named Guide")
    untitled.window!.close()
}
