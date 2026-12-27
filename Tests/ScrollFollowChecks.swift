import AppKit

/// Scrolling by hand adds frames by itself: once the page stops, or at once after half the region. Scrolling back,
/// a nudge or an unsolved problem adds none.
func runScrollFollowChecks() throws {
    let long = testImage(width: 320, height: 1600)
    func view(at y: Int) -> CGImage { long.cropping(to: CGRect(x: 0, y: y, width: 320, height: 500))! }
    let controller = ScrollCaptureController.shared
    let screen = NSScreen.main ?? NSScreen.screens[0]
    let region = NSRect(x: 120, y: max(40, screen.frame.height - 640), width: 320, height: 500)
    var frames: [CGImage] = []
    var asked = 0
    controller.frameSourceForDiagnostics = { asked += 1; return frames.isEmpty ? nil : frames.removeFirst() }
    defer { controller.frameSourceForDiagnostics = nil; controller.cancelForDiagnostics() }

    controller.start(screen: screen, region: region, first: view(at: 0))
    frames = [view(at: 220)]
    controller.scrolledForDiagnostics(dx: 0, dy: -120, follows: true)
    check(asked == 0, "a frame for scrolling by hand waits for the page to stop")
    followWait { controller.stateForDiagnostics.frames == 2 && !controller.stateForDiagnostics.busy }
    check(controller.stateForDiagnostics.frames == 2 && asked == 1, "scrolling down by hand adds a frame once the page stops")

    controller.scrolledForDiagnostics(dx: 0, dy: 200, follows: true)
    controller.scrolledForDiagnostics(dx: 0, dy: -4, follows: true)
    followRun(0.6)
    check(asked == 1 && controller.stateForDiagnostics.frames == 2, "scrolling back up or a nudge adds no frame")

    // The 196 points scrolled back count against it: 304 on is past half of 500.
    frames = [view(at: 440)]
    controller.scrolledForDiagnostics(dx: 0, dy: -500, follows: true)
    followRun(0.05)
    check(asked == 2, "scrolling on past half the region adds a frame without waiting for the page to stop")
    followWait { controller.stateForDiagnostics.frames == 3 && !controller.stateForDiagnostics.busy }
    check(controller.stateForDiagnostics.frames == 3 && controller.warningForDiagnostics == nil, "the frame taken while scrolling stitches")

    // A frame that can't be matched stops following until it's dealt with.
    frames = [followFlat(width: 320, height: 500)]
    controller.scrolledForDiagnostics(dx: 0, dy: -150, follows: true)
    followWait { asked == 3 && !controller.stateForDiagnostics.busy }
    check(controller.warningForDiagnostics != nil, "an unmatched frame from scrolling by hand is explained")
    controller.scrolledForDiagnostics(dx: 0, dy: -150, follows: true)
    followRun(0.6)
    check(asked == 3, "scrolling by hand adds nothing more while a frame's problem is shown")

    // Scrolling that only moves the hint, as the checks of the axis do, adds nothing.
    controller.cancelForDiagnostics()
    controller.start(screen: screen, region: region, first: view(at: 0))
    controller.scrolledForDiagnostics(dx: 0, dy: -120)
    followRun(0.6)
    check(asked == 3 && controller.stateForDiagnostics.frames == 1, "scrolling reported only for the hint adds no frame")
}

private func followRun(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
}

private func followWait(_ timeout: TimeInterval = 10, _ condition: () -> Bool) {
    let end = Date(timeIntervalSinceNow: timeout)
    while !condition(), Date() < end { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
}

private func followFlat(width: Int, height: Int) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}
