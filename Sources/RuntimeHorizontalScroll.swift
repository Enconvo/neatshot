#if DEBUG
import Cocoa

/// Opt-in runtime check of a real sideways scrolling capture over the acceptance fixture's wide table (`--wide-fixture`,
/// Tests/WideTableFixture.swift): scrolling right by hand over the region adds a frame once the page stops, which
/// settles the capture sideways (the global scroll monitor); automatic scrolling then goes right to the end (the
/// sign of its posted wheel2); and the saved image is checked against the fixture's geometry: every column's color
/// strip exactly once and in order, between the sticky column and the fixed total column.
@MainActor
enum RuntimeHorizontalScroll {
    private struct Metrics: Decodable {
        struct Rect: Decodable { let x: Double, y: Double, width: Double, height: Double }
        struct Column: Decodable { let id: Int, fillColor: [Double], width: Double }
        struct Fixed: Decodable { let fillColor: [Double], rect: Rect }
        let version: Int, mode: String
        let captureRegion: Rect
        let documentWidth: Double, viewportWidth: Double, expectedWidth: Double, stripY: Double
        let columns: [Column]
        let sticky: Fixed, edge: Fixed
    }

    static func run(in directory: URL) async {
        var report: [String: Any] = ["host": ProcessInfo.processInfo.hostName, "scope": "horizontal-scrolling"]
        var checks: [String] = [], coveredRegion: NSRect?
        let controller = ScrollCaptureController.shared
        func verify(_ condition: Bool, _ label: String) throws {
            guard condition else { throw failure(label) }; checks.append(label)
        }
        func writeReport() {
            report["checks"] = checks; report["completedAt"] = ISO8601DateFormatter().string(from: Date())
            do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"), options: .atomic) }
            catch { NSLog("Horizontal scroll verification report: %@", error.localizedDescription) }
        }
        defer {
            let state = controller.stateForDiagnostics
            if report["frames"] == nil { report["frames"] = state.frames; report["warning"] = controller.warningForDiagnostics ?? "" }
            controller.capturedFrameForDiagnostics = nil
            controller.cancelForDiagnostics()
            writeReport()
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try verify(CGPreflightScreenCaptureAccess() && CGPreflightPostEventAccess(), "real screen capture and event delivery are permitted")
            guard let fixture = NSRunningApplication.runningApplications(withBundleIdentifier: "com.lionheart.enshort.fixture").first else {
                throw failure("Acceptance fixture is not running")
            }
            let metricsURL = directory.appendingPathComponent("fixture.json")
            try await wait("wide table fixture metrics") { FileManager.default.fileExists(atPath: metricsURL.path) }
            let metrics = try JSONDecoder().decode(Metrics.self, from: Data(contentsOf: metricsURL))
            try verify(metrics.version == 1 && metrics.mode == "wide" && metrics.columns.map(\.id) == Array(1...metrics.columns.count)
                       && metrics.documentWidth > metrics.viewportWidth, "the fixture is the wide table, wider than its viewport")
            let r = metrics.captureRegion
            let region = NSRect(x: r.x, y: r.y, width: r.width, height: r.height)
            coveredRegion = region
            guard NSScreen.screens.contains(where: { $0.frame.contains(NSPoint(x: region.midX, y: region.midY)) }) else {
                throw failure("Fixture selection is outside connected displays")
            }
            fixture.activate(options: []); try await pause(0.3)
            // Another app's window over the table (a privacy prompt, say) stays put while the table scrolls under it.
            let covering = windowsCovering(region, fixture: fixture)
            guard covering.isEmpty else { throw failure("The capture region is covered by " + covering.joined(separator: "; ")) }
            var captureNumber = 0
            controller.capturedFrameForDiagnostics = { image in
                captureNumber += 1
                try? CaptureDocument.png(from: image).write(to: directory.appendingPathComponent(String(format: "frame-%03d.png", captureNumber)))
            }

            // The scrolling capture, opened with its shortcut over a real selection, as a person would.
            guard let shortcut = HotKeyManager.shared.shortcut(for: .captureScrolling) else { throw failure("Scrolling shortcut is not configured") }
            let center = NSPoint(x: region.midX, y: region.midY)
            postMouse(.mouseMoved, at: center); try await pause(0.1)
            postKey(CGKeyCode(shortcut.keyCode), flags: CGEventFlags(rawValue: UInt64(shortcut.modifierFlags.rawValue)))
            try await wait("scrolling overlay opened by global shortcut") { ScreenshotCoordinator.shared.canvasForDiagnostics?.isAwaitingScreenImage == false }
            let start = NSPoint(x: region.minX, y: region.maxY), end = NSPoint(x: region.maxX, y: region.minY)
            postMouse(.mouseMoved, at: start); postMouse(.leftMouseDown, at: start); try await pause(0.05)
            for index in 1...12 {
                let fraction = CGFloat(index) / 12
                postMouse(.leftMouseDragged, at: NSPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction))
                try await pause(0.01)
            }
            postMouse(.leftMouseUp, at: end); try await pause(0.1); postKey(36)
            try await wait("real selection enters scrolling capture") { controller.window?.isVisible == true && controller.stateForDiagnostics.frames == 1 }
            guard let first = controller.imageForDiagnostics else { throw failure("Scrolling selection has no first frame") }
            try CaptureDocument.png(from: first).write(to: directory.appendingPathComponent("first.png"))
            let scale = Double(first.width) / region.width
            report["scale"] = scale

            // Scrolling right by hand, a third of the region, then stopping: one frame, and the capture is sideways.
            postMouse(.mouseMoved, at: center); try await pause(0.1)
            for _ in 0..<6 { postScroll(right: region.width / 18, at: center); try await pause(0.02) }
            try await wait("a frame added once the page stops", seconds: 6) {
                controller.stateForDiagnostics.frames == 2 && !controller.stateForDiagnostics.busy
            }
            let axis = controller.axisForDiagnostics
            report["axisAfterManual"] = "\(axis)"
            try verify(axis.axis == .horizontal && axis.settled && controller.warningForDiagnostics == nil,
                       "scrolling right by hand adds a frame that settles the capture sideways")

            try await click("scroll.auto", in: controller.window)
            try await wait("automatic scrolling reaches the table's end", seconds: 80) {
                let state = controller.stateForDiagnostics
                return !state.automatic && !state.busy
            }
            report["frames"] = controller.stateForDiagnostics.frames
            report["warning"] = controller.warningForDiagnostics ?? ""
            try verify(controller.stateForDiagnostics.frames > 2 && controller.warningForDiagnostics == nil,
                       "automatic scrolling goes right to the end without a match warning")

            let before = Set(try CaptureStore.shared.entries().map(\.id))
            try await click("scroll.finish", in: controller.window)
            try await wait("wide image saved") { (try? CaptureStore.shared.entries().contains { !before.contains($0.id) }) == true }
            guard let entry = try CaptureStore.shared.entries().first(where: { !before.contains($0.id) }) else { throw failure("No saved wide capture") }
            let document = try CaptureStore.shared.load(entry.id)
            guard let image = document.baseCGImage else { throw failure("The saved capture has no image") }
            try document.renderedPNG().write(to: directory.appendingPathComponent("scroll.png"))
            let expectedWidth = Int((metrics.expectedWidth * scale).rounded())
            report["width"] = image.width; report["height"] = image.height; report["expectedWidth"] = expectedWidth
            try verify(abs(image.width - expectedWidth) <= 4 && image.height == first.height,
                       "the wide image is the table's whole width at the region's height")
            report["strips"] = try verifyStrips(image, metrics: metrics, scale: scale)
            try verify(true, "every column's strip occurs exactly once and in order, after the sticky column and before the fixed one")

            report["status"] = "passed"
            // The verdict first: what follows is a diagnostic only (long-image recognition can omit otherwise intact
            // text), read off the main actor, and given up on after 15 s.
            writeReport()
            guard let text = await recognizedText(image, seconds: 15) else { report["headers"] = "recognition took over 15 s"; return }
            try? text.write(to: directory.appendingPathComponent("scroll-ocr.txt"), atomically: true, encoding: .utf8)
            guard let pattern = try? NSRegularExpression(pattern: #"col\s*(\d{2})"#, options: .caseInsensitive) else { return }
            report["headers"] = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> Int? in
                Range(match.range(at: 1), in: text).flatMap { Int(text[$0]) }
            }
        } catch {
            report["status"] = "incomplete"; report["error"] = error.localizedDescription
            if let region = coveredRegion, let fixture = NSRunningApplication.runningApplications(withBundleIdentifier: "com.lionheart.enshort.fixture").first {
                report["coveredBy"] = windowsCovering(region, fixture: fixture)
            }
        }
    }

    /// `image`'s text, read on a background queue; nil when that takes over `seconds`.
    private static func recognizedText(_ image: CGImage, seconds: Double) async -> String? {
        let languages = L10n.recognitionLanguages
        return await withCheckedContinuation { continuation in
            var done = false
            func finish(_ text: String?) { guard !done else { return }; done = true; continuation.resume(returning: text) }
            DispatchQueue.global(qos: .utility).async {
                let text = (try? CaptureRecognition.recognize(image, languages: languages).text) ?? ""
                DispatchQueue.main.async { finish(text) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { finish(nil) }
        }
    }

    /// Other apps' windows in front of the fixture's and over `region` (bottom-left origin), front to back, described.
    /// The menu bar, the Dock and anything above them are left out.
    private static func windowsCovering(_ region: NSRect, fixture: NSRunningApplication) -> [String] {
        let top = NSScreen.screens.first?.frame.height ?? 0
        let target = CGRect(x: region.minX, y: top - region.maxY, width: region.width, height: region.height)
        var covering: [String] = []
        for info in (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? [] {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary) else { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            if pid == fixture.processIdentifier && layer == 0 { break }
            let overlap = bounds.intersection(target)
            guard pid != ProcessInfo.processInfo.processIdentifier, pid != fixture.processIdentifier, (0..<20).contains(layer),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05, !overlap.isNull, overlap.width * overlap.height >= 400 else { continue }
            let name = info[kCGWindowName as String] as? String ?? ""
            covering.append((info[kCGWindowOwnerName as String] as? String ?? "?") + (name.isEmpty ? "" : " “\(name)”")
                            + " layer \(layer) at \(Int(bounds.minX)),\(Int(bounds.minY)) \(Int(bounds.width))×\(Int(bounds.height))")
        }
        return covering
    }

    /// The color strips along the line through them: the sticky column's, then each column's, then the fixed
    /// column's, each once, every column's as wide as it is in the table.
    private static func verifyStrips(_ image: CGImage, metrics: Metrics, scale: Double) throws -> [String] {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw failure("Cannot read the wide image's pixels") }
        let y = min(height - 1, Int(metrics.stripY * scale))
        // Labels: 0 the sticky column, 1…n the columns, n + 1 the fixed column.
        let palette = [metrics.sticky.fillColor] + metrics.columns.map(\.fillColor) + [metrics.edge.fillColor]
        func label(_ x: Int) -> Int? {
            let offset = (y * width + x) * 4
            let pixel = (0..<3).map { Double(bytes[offset + $0]) / 255 }
            let distances = palette.map { color in zip(color, pixel).map { abs($0 - $1) }.max() ?? 1 }
            guard let best = distances.indices.min(by: { distances[$0] < distances[$1] }), distances[best] <= 0.08 else { return nil }
            return best
        }
        var runs: [(label: Int, start: Int, length: Int)] = []
        for x in 0..<width {
            guard let current = label(x) else { continue }
            if let last = runs.last, last.label == current, last.start + last.length >= x - 2 {
                runs[runs.count - 1].length = x - last.start + 1
            } else {
                runs.append((current, x, 1))
            }
        }
        // Antialiased edges between two colors can pass for a third for a pixel or two.
        let strips = runs.filter { $0.length >= Int(8 * scale) }
        let summary = strips.map { "\($0.label)@\($0.start)+\($0.length)" }
        let labels = strips.map(\.label)
        guard labels == Array(0...(metrics.columns.count + 1)) else {
            throw failure("Strips out of order or repeated: \(summary.joined(separator: " "))")
        }
        for strip in strips where (1...metrics.columns.count).contains(strip.label) {
            let expected = metrics.columns[strip.label - 1].width * scale
            guard abs(Double(strip.length) - expected) <= 3 else {
                throw failure("Column \(strip.label)'s strip is \(strip.length) px, not \(Int(expected)) px: \(summary.joined(separator: " "))")
            }
        }
        return summary
    }

    // MARK: Events

    private static func failure(_ message: String) -> Error { NSError(domain: "ENShot.RuntimeHorizontalScroll", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    private static func pause(_ seconds: Double = 0.2) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private static func wait(_ description: String, seconds: Double = 12, until condition: () -> Bool) async throws {
        let end = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            guard Date() < end else { throw failure("Timed out: " + description) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    private static func quartz(_ point: NSPoint) -> CGPoint { CGPoint(x: point.x, y: NSScreen.screens.first!.frame.height - point.y) }
    private static func postMouse(_ type: CGEventType, at point: NSPoint, flags: CGEventFlags = []) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: quartz(point), mouseButton: .left)
        event?.setIntegerValueField(.mouseEventClickState, value: 1)
        if !flags.isEmpty { event?.flags = flags }
        event?.post(tap: .cghidEventTap)
    }
    private static func postKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
        let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)
        down?.flags = flags; down?.post(tap: .cghidEventTap)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
        up?.flags = []; up?.post(tap: .cghidEventTap)
    }
    /// A trackpad-like scroll that moves the page `right` points to the right, as automatic scrolling posts it.
    private static func postScroll(right: CGFloat, at point: NSPoint) {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -Int32(right.rounded()), wheel3: 0)
        event?.location = quartz(point)
        event?.post(tap: .cghidEventTap)
    }
    private static func click(_ identifier: String, in window: NSWindow?) async throws {
        guard let window, let view = window.contentView?.descendant(identifier) else { throw failure("Missing control: " + identifier) }
        let point = window.convertPoint(toScreen: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
        postMouse(.mouseMoved, at: point); postMouse(.leftMouseDown, at: point)
        try await pause(0.04); postMouse(.leftMouseUp, at: point)
        try await pause(0.1)
    }
}
#endif
