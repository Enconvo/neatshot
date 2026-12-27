#if DEBUG
import Cocoa
import AVFoundation
import Quartz
import ScreenCaptureKit

/// Opt-in integration checks confined to the separately built acceptance fixture.
/// Run inside the signed app so privacy checks and OS event delivery use its real identity.
@MainActor
enum RuntimeE2E {
    /// `data` is the rendered PNG, or, with automatic compression on (the default), a smaller encoding of the same image,
    /// which replaces a copied or dragged PNG shortly after.
    static func isRendered(_ data: Data?, _ rendered: Data) -> Bool {
        func pixels(_ data: Data?) -> CGSize? { data.flatMap(NSBitmapImageRep.init(data:)).map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) } }
        guard let data else { return false }
        return data == rendered || (AppSettings.shared.compressesImages && data.count < rendered.count && pixels(data) != nil && pixels(data) == pixels(rendered))
    }

    static func runIfRequested() {
        guard let index = CommandLine.arguments.firstIndex(of: "--runtime-e2e-output"), CommandLine.arguments.indices.contains(index + 1) else { return }
        let directory = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
        RecognitionHelper.startTracingReadings()
        Task {
            dismissTestCrashDialogs()
            if CommandLine.arguments.contains("--runtime-scroll-only") { await runScrolling(in: directory) }
            else if CommandLine.arguments.contains("--runtime-latency-only") { await runShortcutLatency(in: directory) }
            else if CommandLine.arguments.contains("--runtime-capture-flow-only") { await runCaptureFlowOnly(in: directory) }
            else if CommandLine.arguments.contains("--runtime-horizontal-scroll-only") { await RuntimeHorizontalScroll.run(in: directory) }
            else if CommandLine.arguments.contains("--runtime-open-image-only") { await RuntimeOpenImage.run(in: directory) }
            else if CommandLine.arguments.contains("--runtime-spoken-labels-only") { await RuntimeSpokenLabels.run(in: directory) }
            else if CommandLine.arguments.contains("--runtime-editor-features-only") { await runEditorFeatures(in: directory) }
            else { await run(in: directory) }
        }
    }

    /// Failed assertion runs leave macOS crash dialogs over the fixture. Ignore only this project's test process;
    /// unrelated notifications, permission questions and crashes remain visible and fail the coverage checks.
    private static func dismissTestCrashDialogs() {
        guard AXIsProcessTrusted() else { return }
        func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
            return value
        }
        func children(_ element: AXUIElement) -> [AXUIElement] { value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        func nodes(_ element: AXUIElement, depth: Int = 0) -> [AXUIElement] {
            [element] + (depth < 18 ? children(element).flatMap { nodes($0, depth: depth + 1) } : [])
        }
        func labels(_ element: AXUIElement) -> [String] {
            [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { value(element, $0) as? String }
        }
        for _ in 0..<12 {
            var dismissed = false
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.UserNotificationCenter") {
                let root = AXUIElementCreateApplication(app.processIdentifier)
                for window in value(root, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
                    let elements = nodes(window)
                    guard elements.contains(where: { labels($0).contains { $0.contains("ScreenshotTests") && $0.contains("quit unexpectedly") } }),
                          let ignore = elements.first(where: { value($0, kAXRoleAttribute) as? String == kAXButtonRole && labels($0).contains("Ignore") }) else { continue }
                    if AXUIElementPerformAction(ignore, kAXPressAction as CFString) == .success { dismissed = true }
                }
            }
            if !dismissed { break }
        }
    }

    private static func wait(_ description: String, seconds: Double = 12, until condition: () -> Bool) async throws {
        let end = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            guard Date() < end else { throw failure("Timed out: " + description) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    private static func failure(_ message: String) -> Error { NSError(domain: "ENShot.RuntimeE2E", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    private static func pause(_ seconds: Double = 0.2) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private static func press(_ identifier: String, in window: NSWindow?) throws {
        guard let button = window?.contentView?.descendant(identifier, as: NSButton.self) else { throw failure("Missing button: " + identifier) }
        button.performClick(nil)
    }
    private static func postMouse(_ type: CGEventType, at point: NSPoint, flags: CGEventFlags = []) {
        let top = NSScreen.screens.first!.frame.height
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: point.x, y: top - point.y), mouseButton: .left)
        // Separate single clicks: the recorder ignores the second click of a double-click.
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
    private static func click(_ identifier: String, in window: NSWindow?) async throws {
        guard let window, let view = window.contentView?.descendant(identifier) else { throw failure("Missing control: " + identifier) }
        let point = window.convertPoint(toScreen: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
        postMouse(.mouseMoved, at: point); postMouse(.leftMouseDown, at: point)
        try await pause(0.04); postMouse(.leftMouseUp, at: point)
        try await pause(0.1)
    }
    /// What the window server has under a control's center, front to back, and what AppKit hit-tests there: when a
    /// native click goes astray, the report says which window took it.
    private static func windowsUnder(_ identifier: String, in window: NSWindow) -> [String: Any] {
        guard let view = window.contentView?.descendant(identifier) else { return ["missing": identifier] }
        let point = window.convertPoint(toScreen: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
        let top = NSScreen.screens.first?.frame.height ?? 0
        let quartz = CGPoint(x: point.x, y: top - point.y)
        let windows = ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []).compactMap { info -> String? in
            guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0).contains(quartz) else { return nil }
            let number = info[kCGWindowNumber as String] as? Int ?? 0
            let ours = NSApp.window(withWindowNumber: number)
            return "\(number) \(info[kCGWindowOwnerName as String] ?? "?") layer \(info[kCGWindowLayer as String] ?? 0) alpha \(info[kCGWindowAlpha as String] ?? 0)"
                + (ours.map { " \(type(of: $0)) ignores \($0.ignoresMouseEvents) key \($0.isKeyWindow)" } ?? "")
        }
        // hitTest takes the content view's superview coordinates, which are the window's.
        let hit = window.contentView?.hitTest(window.convertPoint(fromScreen: point))
        return ["point": "\(point)", "target": window.windowNumber, "windows": windows,
                "hit": hit.map { String(describing: type(of: $0)) + " " + ($0.identifier?.rawValue ?? "") } ?? "none",
                "keyWindow": NSApp.keyWindow?.windowNumber ?? 0]
    }
    private static func capture(_ screen: NSScreen) async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            ScreenCaptureManager.shared.captureScreen(screen) { _, cg in
                if let cg { continuation.resume(returning: cg) } else { continuation.resume(throwing: CaptureError.captureFailed) }
            }
        }
    }

    // MARK: Recording pictures

    /// Frames decoded only on a second try, by what they are (the report's `decodeRetries`).
    private static var decodeRetries: [String] = []
    /// The frame a video shows at `seconds`, decoded exactly; after a failure, twice more allowing one shown up to a
    /// quarter second before (the pointer rests longer). An error says what was decoded, from which file and when.
    private static func frame(of url: URL, at seconds: Double, _ label: String) async throws -> CGImage {
        var failures: [String] = []
        for attempt in 0..<3 {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.requestedTimeToleranceBefore = attempt == 0 ? .zero : CMTime(value: 1, timescale: 4)
            generator.requestedTimeToleranceAfter = .zero
            do {
                let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
                if attempt > 0 { decodeRetries.append(label + String(format: " at %.2f s: ", seconds) + failures.joined(separator: "; ")) }
                return image
            } catch {
                failures.append(describe(error))
                try await pause(0.5)
            }
        }
        let duration = (try? await AVURLAsset(url: url).load(.duration).seconds).map { String(format: "%.2f s long", $0) } ?? "duration unreadable"
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { "\($0) bytes" } ?? "missing"
        throw failure("Decoding " + label + String(format: " at %.2f s failed: ", seconds) + url.path + " (\(duration), \(bytes)): "
                      + failures.joined(separator: "; "))
    }
    /// An error with its domain and code, and the error under it.
    private static func describe(_ error: Error) -> String {
        let error = error as NSError
        let under = (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { ", under it \($0.domain) \($0.code)" } ?? ""
        return "\(error.localizedDescription) (\(error.domain) \(error.code)\(under))"
    }
    /// A point on screen (AppKit) in a recording's area: top-left based points, as its events have them.
    private static func local(_ point: NSPoint, in events: RecordingEvents) -> CGPoint {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return CGPoint(x: point.x - events.source.frame.x, y: top - point.y - events.source.frame.y)
    }
    /// A moment well into each rest of the pointer at `points`, one after the other, from the recording's events.
    private static func restingTimes(at points: [NSPoint], in events: RecordingEvents) throws -> [Double] {
        var from = events.cursor.startIndex
        return try points.map { point in
            let spot = local(point, in: events)
            func isThere(_ sample: RecordingEvents.CursorSample) -> Bool { abs(sample.x - spot.x) < 1.5 && abs(sample.y - spot.y) < 1.5 }
            guard let arrival = events.cursor[from...].firstIndex(where: isThere) else { throw failure("The pointer's rest at \(spot) isn't in the events") }
            let leaving = events.cursor[arrival...].firstIndex { !isThere($0) }
            let moment = events.cursor[arrival].t + 0.8
            guard moment < (leaving.map { events.cursor[$0].t } ?? events.duration) - 0.1 else {
                throw failure("The pointer's rest at \(spot) is too short in the events")
            }
            from = leaving ?? events.cursor.endIndex
            return moment
        }
    }
    /// The share of pixels in the patch a pointer at `point` covers (drawn 1.5 times its size, from its tip) where a
    /// channel differs by more than a quarter between two frames of the same size.
    private static func changed(_ a: CGImage, _ b: CGImage, around point: NSPoint, in events: RecordingEvents) -> Double {
        let spot = local(point, in: events), scale = CGFloat(a.width) / events.source.frame.width
        let rect = CGRect(x: (spot.x - 3) * scale, y: (spot.y - 3) * scale, width: 33 * scale, height: 45 * scale).integral
        func pixels(_ image: CGImage) -> [UInt8]? {
            let width = Int(rect.width), height = Int(rect.height)
            guard let crop = image.cropping(to: rect),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let data = context.data else { return nil }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
        }
        guard a.width == b.width, a.height == b.height, let first = pixels(a), let second = pixels(b), !first.isEmpty else { return 1 }
        var differing = 0
        for index in stride(from: 0, to: first.count, by: 4)
        where (0..<3).contains(where: { abs(Int(first[index + $0]) - Int(second[index + $0])) > 64 }) { differing += 1 }
        return Double(differing) / Double(first.count / 4)
    }

    /// The color at `point` (on screen) in a frame of a recording of `frame`.
    private static func color(_ image: CGImage, at point: NSPoint, recording frame: CGRect) -> [Int] {
        let x = Int((point.x - frame.minX) / frame.width * CGFloat(image.width)), y = Int((frame.maxY - point.y) / frame.height * CGFloat(image.height))
        guard let crop = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = context.data else { return [] }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { Int(bytes[$0]) }
    }

    /// Speaker notes over what is recorded are on screen but not in the video (rec-flow's R8): the fixture's window
    /// recorded as an area with the notes over half of it shows, where they are, what a recording without them shows.
    private static func checkSpeakerNotes(fixture: NSRunningApplication, screen: NSScreen, report: inout [String: Any],
                                          verify: (Bool, String) throws -> Void) async throws {
        report["speakerNotesStep"] = "finding the fixture's window"
        guard let window = flowFixtureWindow(fixture) else { throw failure("The fixture's window isn't on screen") }
        let frame = window.frame.intersection(screen.frame)
        let settings = AppSettings.shared
        let savedToFolder = settings.recordingSavesToFolder, copies = settings.recordingCopiesToClipboard, savedNotes = settings.recordingNotes
        settings.recordingSavesToFolder = false
        settings.recordingCopiesToClipboard = false
        defer {
            settings.recordingSavesToFolder = savedToFolder
            settings.recordingCopiesToClipboard = copies
            settings.recordingNotes = savedNotes
        }
        let recorder = RecordingCoordinator.shared, store = CaptureStore.shared
        let local = frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        let notesFrame = NSRect(x: frame.midX, y: frame.minY + frame.height * 0.2, width: max(RecordingNotes.minimumSize.width, frame.width / 2 - 20),
                                height: max(RecordingNotes.minimumSize.height, frame.height * 0.6))
        func record(_ label: String, notes: Bool) async throws -> (video: URL, notesShown: Bool) {
            report["speakerNotesStep"] = "recording " + label
            var saved = savedNotes
            saved.isShown = notes
            saved.text = "NeatShot E2E: what to say, left out of the video."
            saved.frame = notesFrame
            settings.recordingNotes = saved
            let before = Set(try store.entries().map(\.id))
            recorder.presentSelection(on: screen, windows: [])
            guard let view = recorder.overlayView else { throw failure("Recording overlay did not open for " + label) }
            view.select(local)
            view.start()
            try await wait(label + " starts") { recorder.state == .recording }
            try await pause(1.6)
            // On screen while recording, where it was put.
            let listed = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).contains { info in
                (info[kCGWindowNumber as String] as? Int) == recorder.notes?.window.windowNumber
            }
            let shown = recorder.notes.map { $0.window.isVisible && $0.window.frame.intersects(frame) && listed } ?? false
            recorder.stop()
            try await wait(label + " saved", seconds: 30) {
                recorder.state == .idle && (try? store.entries().contains { !before.contains($0.id) && $0.isRecording }) == true
            }
            QuickCapturePanel.shared.window?.orderOut(nil)
            guard let made = try store.entries().first(where: { !before.contains($0.id) && $0.isRecording }),
                  let file = RecordingServices.library.videoURL(for: made.id) else { throw failure(label + " isn't in history") }
            return (file, shown)
        }
        let plain = try await record("the fixture without speaker notes", notes: false)
        let noted = try await record("the fixture with speaker notes over it", notes: true)
        try verify(noted.notesShown, "the speaker notes are on screen over the area while it's recorded")
        report["speakerNotesStep"] = "decoding the recordings"
        let without = try await Self.frame(of: plain.video, at: 1, "the fixture without speaker notes")
        let with = try await Self.frame(of: noted.video, at: 1, "the fixture with speaker notes over it")
        let points = [NSPoint(x: notesFrame.midX, y: notesFrame.midY), NSPoint(x: notesFrame.minX + 30, y: notesFrame.maxY - 40),
                      NSPoint(x: notesFrame.maxX - 30, y: notesFrame.minY + 18)].filter { frame.insetBy(dx: 2, dy: 2).contains($0) }
        let samples = points.map { (Self.color(without, at: $0, recording: frame), Self.color(with, at: $0, recording: frame)) }
        report["speakerNotes"] = ["notes": [notesFrame.minX, notesFrame.minY, notesFrame.width, notesFrame.height],
                                  "without": samples.map(\.0), "with": samples.map(\.1)]
        try verify(!samples.isEmpty && samples.allSatisfy { pair in pair.0.count == 3 && zip(pair.0, pair.1).allSatisfy { abs($0 - $1) < 24 } },
                   "where the speaker notes are, the video shows what is under them")
    }

    /// A picked window is recorded without what is in front of it (rec-flow's R7): a NeatShot window over the fixture's
    /// window, out past its edge, is in a recording of that area but not in one of the window, where the window itself
    /// still is. Then Resize Window sets the window to 1280 × 720 through Accessibility, and back.
    private static func checkWindowOnly(fixture: NSRunningApplication, screen: NSScreen, report: inout [String: Any],
                                        verify: (Bool, String) throws -> Void) async throws {
        report["windowOnlyStep"] = "finding the fixture's window"
        guard let window = flowFixtureWindow(fixture) else { throw failure("The fixture's window isn't on screen") }
        let frame = window.frame.intersection(screen.frame)
        let settings = AppSettings.shared
        let savedToFolder = settings.recordingSavesToFolder, copies = settings.recordingCopiesToClipboard
        settings.recordingSavesToFolder = false
        settings.recordingCopiesToClipboard = false
        defer { settings.recordingSavesToFolder = savedToFolder; settings.recordingCopiesToClipboard = copies }
        let cover = NSWindow(contentRect: NSRect(x: frame.midX, y: frame.minY + frame.height * 0.25, width: frame.width / 2 + 60, height: frame.height / 2),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        cover.isReleasedWhenClosed = false
        cover.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
        cover.orderFrontRegardless()
        defer { cover.orderOut(nil) }
        try await pause(0.4)

        let recorder = RecordingCoordinator.shared, store = CaptureStore.shared
        let local = frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        let picked = DetectedWindow(windowID: window.number, ownerName: "ENShotFixture", title: flowFixtureTitle, frame: local)
        func record(_ label: String, window: DetectedWindow?) async throws -> URL {
            report["windowOnlyStep"] = "recording " + label
            let before = Set(try store.entries().map(\.id))
            recorder.presentSelection(on: screen, windows: window.map { [$0] } ?? [])
            guard let view = recorder.overlayView else { throw failure("Recording overlay did not open for " + label) }
            view.select(local, window: window)
            try verify(view.target?.windowID == window?.windowID, label + " is chosen")
            view.start()
            try await wait(label + " starts") { recorder.state == .recording }
            try await pause(1.6)
            recorder.stop()
            try await wait(label + " saved", seconds: 30) {
                recorder.state == .idle && (try? store.entries().contains { !before.contains($0.id) && $0.isRecording }) == true
            }
            QuickCapturePanel.shared.window?.orderOut(nil)
            guard let made = try store.entries().first(where: { !before.contains($0.id) && $0.isRecording }),
                  let file = RecordingServices.library.videoURL(for: made.id) else { throw failure(label + " isn't in history") }
            return file
        }
        func color(_ image: CGImage, at point: NSPoint) -> [Int] { Self.color(image, at: point, recording: frame) }
        func isCover(_ rgb: [Int]) -> Bool { rgb.count == 3 && rgb[0] > 200 && rgb[1] < 70 && rgb[2] > 200 }
        let covered = NSPoint(x: frame.midX + frame.width / 4, y: frame.midY), clear = NSPoint(x: frame.minX + frame.width / 4, y: frame.midY)

        let areaVideo = try await record("the window's frame as an area", window: nil)
        let windowVideo = try await record("the window alone", window: picked)
        // Why it was recorded as the display, if it was.
        let miss = ScreenCaptureSource.lastWindowOnlyMiss
        report["windowOnlyStep"] = "decoding the recordings"
        let area = try await Self.frame(of: areaVideo, at: 1, "the window's frame as an area")
        let alone = try await Self.frame(of: windowVideo, at: 1, "the window alone")
        let areaCovered = color(area, at: covered), aloneCovered = color(alone, at: covered)
        let areaClear = color(area, at: clear), aloneClear = color(alone, at: clear)
        report["windowOnly"] = ["window": window.number, "areaCovered": areaCovered, "aloneCovered": aloneCovered, "areaClear": areaClear,
                                "aloneClear": aloneClear, "size": [alone.width, alone.height], "recordedAsDisplay": miss ?? "no"]
        try verify(isCover(areaCovered), "a window in front of the picked one is in a recording of its frame as an area (the check's starting point)")
        try verify(miss == nil, "the picked window is recorded on its own, not as the display (\(miss ?? ""))")
        try verify(!isCover(aloneCovered), "a window in front of the picked one isn't in a recording of the window")
        try verify(zip(areaClear, aloneClear).allSatisfy { abs($0 - $1) < 24 } && areaClear.count == 3,
                   "the picked window itself is recorded as it shows")
        cover.orderOut(nil)

        // Resize Window, and back to where the window was.
        report["windowOnlyStep"] = "resizing the window"
        guard AXIsProcessTrusted() else { report["windowResize"] = "not trusted"; return }
        let size = CGSize(width: 1280, height: 720)
        guard size.width <= screen.visibleFrame.width, size.height <= screen.visibleFrame.height else { report["windowResize"] = "screen too small"; return }
        let original = window.frame
        defer { _ = RecordingWindowSize.setFrame(window.number, original) }
        let result = RecordingWindowSize.resize(window.number, size, screen.visibleFrame)
        try await pause(0.3)
        let listed = flowFixtureWindow(fixture)?.frame
        report["windowResize"] = ["result": "\(result)", "listed": listed.map { [$0.minX, $0.minY, $0.width, $0.height] } ?? []]
        try verify(listed.map { RecordingWindowSize.matches($0, size) && screen.visibleFrame.insetBy(dx: -1, dy: -1).contains($0) } == true,
                   "Resize Window sets the window to 1280 × 720 on the screen, as the window server lists it")
        let restored = RecordingWindowSize.setFrame(window.number, original)
        try await pause(0.3)
        try verify(flowFixtureWindow(fixture)?.frame == original, "the window goes back to its frame (\(restored))")
    }

    /// The pointer recorded beside the video, as it leaves NeatShot (rec-flow's items): the video as captured has no
    /// pointer and its events have the pointer's looks; the copy saved and copied at stop has it drawn in, from one
    /// export that holds up neither the app nor the next recording; a second hand-off reuses that copy; "Draw it into
    /// the recording file" and "Show the pointer" off are handed out as captured, at once; and MCP returns both files.
    /// `entry` was just recorded with `options` while the pointer rested at `rests`, and its hand-offs at stop are running.
    private static func checkPointerHandOffs(entry: CaptureEntry, video: URL, rests: [NSPoint], elsewhere: NSPoint, region: NSRect, screen: NSScreen,
                                             options: RecordingOptions, savedRecordings: URL, exports: () -> Int,
                                             report: inout [String: Any], verify: (Bool, String) throws -> Void) async throws {
        let store = CaptureStore.shared, recorder = RecordingCoordinator.shared
        let kept = store.folder(entry.id).appendingPathComponent(RecordingShareCache.fileName)
        func size(_ url: URL) -> Int? { try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        func savedFiles() -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(at: savedRecordings, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles)) ?? [])
                .filter { $0.pathExtension == "mp4" }
        }
        func pasted() -> URL? {
            (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first { $0.pathExtension == "mp4" }
        }
        // While the export at stop runs, the main thread is watched for stalls.
        final class Stalls { var worst = 0.0, watching = true }
        let stalls = Stalls()
        let watcher = Task { @MainActor in
            var last = CACurrentMediaTime()
            while stalls.watching {
                try? await Task.sleep(nanoseconds: 20_000_000)
                let now = CACurrentMediaTime()
                if RecordingShareCache.isExporting { stalls.worst = max(stalls.worst, now - last - 0.02) }
                last = now
            }
        }
        defer { stalls.watching = false }
        let exportingAtStop = RecordingShareCache.isExporting

        /// Records the fixture area with `options`, doing `during` meanwhile.
        func record(_ options: RecordingOptions, _ label: String, during: () async throws -> Void) async throws -> (entry: CaptureEntry, video: URL, events: RecordingEvents) {
            AppSettings.shared.recordingOptions = options
            let before = Set(try store.entries().map(\.id))
            recorder.presentSelection(on: screen, windows: [])
            guard let view = recorder.overlayView else { throw failure("Recording overlay did not open for " + label) }
            view.select(region.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY))
            view.start()
            try await wait(label + " starts") { recorder.state == .recording }
            try await during()
            recorder.stop()
            try await wait(label + " saved", seconds: 30) {
                recorder.state == .idle && (try? store.entries().contains { !before.contains($0.id) && $0.isRecording }) == true
            }
            QuickCapturePanel.shared.window?.orderOut(nil)
            guard let made = try store.entries().first(where: { !before.contains($0.id) && $0.isRecording }),
                  let file = RecordingServices.library.videoURL(for: made.id), let events = store.recordingEvents(for: made.id) else {
                throw failure(label + " isn't in history with its events")
            }
            return (made, file, events)
        }
        func rest() async throws {
            for point in rests { postMouse(.mouseMoved, at: point); try await pause(1.4) }
        }

        // The next recording starts while the first one's export runs: "Draw it into the recording file".
        var burnedOptions = options
        burnedOptions.pointerInPicture = true
        let nextAsked = CACurrentMediaTime()
        var nextStartup = 0.0, exportingAsNextStarted = false, handOffWait = 0.0
        var firstSaved: URL?, firstCopied: URL?
        decodeRetries = []
        report["pointerHandOffsStep"] = "recording with the pointer drawn in, while the first recording is handed off"
        let burned = try await record(burnedOptions, "a recording with the pointer drawn in") {
            nextStartup = CACurrentMediaTime() - nextAsked
            exportingAsNextStarted = RecordingShareCache.isExporting
            // Meanwhile the first recording is saved to the folder and copied, both with the pointer drawn in.
            let waited = CACurrentMediaTime()
            try await wait("the first recording saved and copied with its pointer", seconds: 90) {
                guard !RecordingShareCache.isExporting, let keptSize = size(kept), keptSize > 0, let pasted = pasted() else { return false }
                return savedFiles().count == 1 && savedFiles().first.flatMap(size) == keptSize && size(pasted) == keptSize
            }
            handOffWait = CACurrentMediaTime() - waited
            // This recording is saved and copied too once it stops.
            firstSaved = savedFiles().first
            firstCopied = pasted()
            try await pause(0.3)
            try await rest()
        }
        stalls.watching = false
        await watcher.value
        let shareNotice = NoticeCenter.shared.lastNoticeForTesting?.key

        // 1: the video as captured has no pointer, and its events have the pointer's looks.
        report["pointerHandOffsStep"] = "finding the first recording's rests in its events"
        guard let events = store.recordingEvents(for: entry.id) else { throw failure("The recording has no events") }
        let times = try restingTimes(at: rests, in: events)
        report["pointerHandOffsStep"] = "decoding the first recording as captured"
        let masterAtRest = try await frame(of: video, at: times[0], "the first recording as captured, at the first rest")
        let masterAway = try await frame(of: video, at: times[1], "the first recording as captured, at the second rest")
        let masterChange = changed(masterAtRest, masterAway, around: rests[0], in: events)
        // 2 and 3: the copy saved at stop, and the one copied, have it drawn in.
        guard let saved = firstSaved, let copied = firstCopied else { throw failure("The recording wasn't saved and copied at stop") }
        report["pointerHandOffsStep"] = "decoding the first recording saved at stop"
        let savedAtRest = try await frame(of: saved, at: times[0], "the first recording saved at stop, at the first rest")
        let savedAway = try await frame(of: saved, at: times[1], "the first recording saved at stop, at the second rest")
        let drawnChange = changed(savedAtRest, savedAway, around: rests[0], in: events)
        let againstMaster = changed(savedAtRest, masterAtRest, around: rests[0], in: events)
        let otherwise = changed(savedAtRest, masterAtRest, around: elsewhere, in: events)
        let exportsAtStop = exports()
        report["pointerHandOffsStep"] = "handing off the first recording again"
        let again = CACurrentMediaTime()
        var reused: URL?
        RecordingActions.prepareFile(for: entry.id) { reused = try? $0.get().url }
        try await wait("a second hand-off", seconds: 30) { reused != nil }
        let reuseTime = CACurrentMediaTime() - again
        report["pointerHandOffs"] = [
            "shapes": events.cursorShapes.map { $0.kind?.rawValue ?? "custom" }, "restTimes": times, "masterChangeAtRest": masterChange,
            "savedChangeAtRest": drawnChange, "savedAgainstMaster": againstMaster, "savedAgainstMasterElsewhere": otherwise,
            "exportingAtStop": exportingAtStop, "shareNotice": shareNotice ?? "none", "handOffWait": handOffWait,
            "worstMainThreadStall": stalls.worst, "nextRecordingStartup": nextStartup, "exportingAsNextStarted": exportingAsNextStarted,
            "exportsAtStop": exportsAtStop, "reuseSeconds": reuseTime, "savedFile": saved.lastPathComponent, "decodeRetries": decodeRetries,
        ]
        try verify(!events.inVideo.cursor && events.shows?.cursor == true && masterChange < 0.005,
                   "the recorded MP4 has no pointer in it: where the pointer rested, the picture is the same once it left")
        try verify(!events.cursorShapes.isEmpty && events.cursorShape(at: times[0]) != nil, "the recording's events have the pointer's looks")
        try verify(drawnChange > 0.03 && againstMaster > 0.03 && otherwise < 0.01,
                   "the file saved to the folder at stop has the pointer drawn where it rested, and is the same picture elsewhere")
        try verify(FileManager.default.contentsEqual(atPath: copied.path, andPath: saved.path) && copied != kept,
                   "Copy right after stop puts the recording with its pointer on the clipboard")
        try verify(exportsAtStop == 1, "saving and copying at stop share one export")
        try verify(stalls.worst < 0.25, "the export at stop never holds up the main thread")
        try verify(nextStartup < 5, "the next recording starts while the last one is still being prepared")
        try verify(reused?.standardizedFileURL == kept.standardizedFileURL && exports() == exportsAtStop && reuseTime < 0.5, "a second hand-off reuses the kept copy at once")

        // 5: drawn into the file, the pointer is in the video as captured, and it is handed out as it is.
        let burnedTimes = try restingTimes(at: rests, in: burned.events)
        report["pointerHandOffsStep"] = "decoding the recording with the pointer drawn in"
        let burnedChange = changed(try await frame(of: burned.video, at: burnedTimes[0], "the recording with the pointer drawn in, at the first rest"),
                                   try await frame(of: burned.video, at: burnedTimes[1], "the recording with the pointer drawn in, at the second rest"),
                                   around: rests[0], in: burned.events)
        var burnedFile: URL?
        RecordingActions.prepareFile(for: burned.entry.id) { burnedFile = try? $0.get().url }
        report["pointerInPicture"] = ["changeAtRest": burnedChange, "edit": burned.entry.videoEdit.map { $0.isIdentity ? "identity" : "edited" } ?? "none"]
        try verify(burned.events.inVideo.cursor && burnedChange > 0.03, "with \"Draw it into the recording file\" the pointer is in the recorded MP4")
        func same(_ a: URL?, _ b: URL) -> Bool { a?.standardizedFileURL.resolvingSymlinksInPath() == b.standardizedFileURL.resolvingSymlinksInPath() }
        try verify(same(burnedFile, burned.video) && exports() == exportsAtStop, "a recording with the pointer drawn in is handed out as it is, at once")

        // 6: with the pointer off there's none anywhere, and it is handed out as it is.
        var hiddenOptions = options
        hiddenOptions.showsCursor = false
        report["pointerHandOffsStep"] = "recording without the pointer"
        let hidden = try await record(hiddenOptions, "a recording without the pointer") { try await pause(0.3); try await rest() }
        let hiddenTimes = try restingTimes(at: rests, in: hidden.events)
        report["pointerHandOffsStep"] = "decoding the recording without the pointer"
        let hiddenChange = changed(try await frame(of: hidden.video, at: hiddenTimes[0], "the recording without the pointer, at the first rest"),
                                   try await frame(of: hidden.video, at: hiddenTimes[1], "the recording without the pointer, at the second rest"),
                                   around: rests[0], in: hidden.events)
        var hiddenFile: URL?
        RecordingActions.prepareFile(for: hidden.entry.id) { hiddenFile = try? $0.get().url }
        report["pointerOff"] = ["changeAtRest": hiddenChange, "edit": hidden.entry.videoEdit.map { $0.isIdentity ? "identity" : "edited" } ?? "none"]
        try verify(!hidden.events.inVideo.cursor && hidden.events.shows?.cursor == false && hiddenChange < 0.005,
                   "with \"Show the pointer\" off the recorded MP4 has no pointer")
        try verify(same(hiddenFile, hidden.video) && exports() == exportsAtStop, "a recording without the pointer is handed out as it is, at once")

        // 9: MCP's stop returns the file with the pointer drawn in, and the video as captured.
        report["pointerHandOffsStep"] = "recording through MCP"
        AppSettings.shared.recordingOptions = options
        AppSettings.shared.allowMCP = true
        AppSettings.shared.allowMCPRecording = true
        let toolbox = MCPToolbox()
        func call(_ name: String, _ arguments: [String: Any]) async -> [String: Any]? {
            let result = await withCheckedContinuation { continuation in
                toolbox.call(name, arguments: arguments, client: "RuntimeE2E") { continuation.resume(returning: $0) }
            }
            guard !result.isError, let text = result.content.first?["text"] as? String else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let started = await call("start_screen_recording", ["target": "region", "x": region.minX, "y": top - region.maxY, "width": region.width,
                                                             "height": region.height, "max_duration_seconds": 60])
        try verify(started?["recording"] as? Bool == true, "MCP starts a screen recording")
        try await pause(0.3)
        try await rest()
        let stopped = await call("stop_screen_recording", [:])
        withExtendedLifetime(toolbox) {}
        QuickCapturePanel.shared.window?.orderOut(nil)
        let path = stopped?["path"] as? String, masterPath = stopped?["master_path"] as? String
        let mcpID = (stopped?["capture_id"] as? String).flatMap(UUID.init(uuidString:))
        report["mcpStop"] = ["path": path ?? "none", "masterPath": masterPath ?? "none"]
        report["decodeRetries"] = decodeRetries
        try verify(path.map { FileManager.default.fileExists(atPath: $0) } == true && masterPath != nil && path != masterPath
                   && masterPath == mcpID.flatMap { store.mediaURL($0)?.path } && path == mcpID.map { store.folder($0).appendingPathComponent(RecordingShareCache.fileName).path },
                   "MCP's stop returns the video with the pointer drawn in as path, and the video as captured as master_path")
    }

    /// Times the real capture shortcut, from the key event to an overlay showing the frozen screen and taking keys
    /// (see `CaptureLatency`): the first press after launch, presses that reuse the overlay window, and one after the
    /// kept window expired.
    private static func runShortcutLatency(in directory: URL) async {
        var report: [String: Any] = ["host": ProcessInfo.processInfo.hostName, "scope": "latency"]
        var runs: [[String: Any]] = []
        let coordinator = ScreenshotCoordinator.shared
        let lifetime = ScreenshotCoordinator.spareLifetime
        defer {
            ScreenshotCoordinator.spareLifetime = lifetime
            coordinator.closeOverlay()
            report["runs"] = runs
            report["completedAt"] = ISO8601DateFormatter().string(from: Date())
            RecognitionHelper.writeReadingTrace(to: directory.appendingPathComponent("recognition-trace.json"))
            do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"), options: .atomic) }
            catch { NSLog("Shortcut latency report: %@", error.localizedDescription) }
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess() else { throw failure("Screen capture and event posting must be permitted") }
            guard let shortcut = HotKeyManager.shared.shortcut(for: .captureArea) else { throw failure("Area shortcut is not configured") }
            report["screens"] = NSScreen.screens.map { "\($0.frame.size) @\($0.backingScaleFactor)x" }
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.lionheart.enshort.fixture").first?.activate(options: [])
            // A user's first press comes after launch has settled.
            try await pause(3)
            let presses = 12
            for press in 0..<presses {
                postKey(CGKeyCode(shortcut.keyCode), flags: CGEventFlags(rawValue: UInt64(shortcut.modifierFlags.rawValue)))
                try await wait("overlay opened by the shortcut") {
                    coordinator.canvasForDiagnostics?.isAwaitingScreenImage == false && coordinator.canvasForDiagnostics?.window?.isKeyWindow == true
                }
                try await pause(0.4)
                var run: [String: Any] = ["press": press == 0 ? "cold" : press == presses - 1 ? "expired" : "warm"]
                for step in CaptureLatency.lastRun { run[step.name] = (step.ms * 10).rounded() / 10 }
                runs.append(run)
                // The last press comes after the kept overlay window's lifetime ended.
                if press == presses - 2 { ScreenshotCoordinator.spareLifetime = 0.2; report["footprintWithSpareMB"] = footprintMB() }
                postKey(53)
                do { try await wait("overlay closed", seconds: 3) { !coordinator.isShowingOverlay } }
                catch { report["escapeMissed"] = (report["escapeMissed"] as? Int ?? 0) + 1; coordinator.closeOverlay() }
                try await pause(1)
                if press == presses - 2 { report["footprintAfterLifetimeMB"] = footprintMB() }
            }
            var medians: [String: [String: Double]] = [:]
            for kind in ["cold", "warm", "expired"] {
                let kindRuns = runs.filter { $0["press"] as? String == kind }
                for step in ["ordered", "draw.early", "grab.done", "usable"] {
                    let values = kindRuns.compactMap { $0[step] as? Double }.sorted()
                    if !values.isEmpty { medians[kind, default: [:]][step] = values[values.count / 2] }
                }
            }
            report["medians"] = medians
            // A 1080p display: ScreenCaptureKit alone takes 20–50 ms. Generous bounds, to catch a step that came back.
            for (kind, bound) in [("cold", 150.0), ("warm", 100.0), ("expired", 120.0)] {
                guard let usable = medians[kind]?["usable"], usable < bound else { throw failure("\(kind) shortcut to usable overlay over \(Int(bound)) ms") }
                guard let ordered = medians[kind]?["ordered"], ordered < 40 else { throw failure("\(kind) shortcut to overlay ordered on screen over 40 ms") }
            }
            report["delivery"] = try await timeDeliveries(in: directory)
            report["status"] = "passed"
        } catch {
            report["status"] = "failed"; report["error"] = error.localizedDescription
        }
        // A screen recording's start, stop and opening in the editor, after the shortcut's cold press.
        if let screen = NSScreen.screens.first {
            let fixture = NSRunningApplication.runningApplications(withBundleIdentifier: "com.lionheart.enshort.fixture").first
            let window = fixture.flatMap(flowFixtureWindow)?.frame.intersection(screen.frame)
            let area = window.flatMap { $0.width >= 200 && $0.height >= 200 ? $0 : nil } ?? screen.frame.insetBy(dx: screen.frame.width / 4, dy: screen.frame.height / 4)
            report["recording"] = await RuntimeRecordingLatency.run(screen: screen, area: area)
        }
    }

    /// Done on an area, a click in window mode, and Done on a window clicked in area mode, each with real input, to the
    /// capture in the quick overlay (`DeliveryLatency`). Window captures go both ways, four times each: reading the
    /// window list and measuring the shadow every time, as they used to, then with the kept list and the remembered
    /// shadow (forgotten first, so the first of those measures it). Medians per input and way, from the input's event.
    private static func timeDeliveries(in directory: URL) async throws -> [String: Any] {
        guard let fixture = NSRunningApplication.runningApplications(withBundleIdentifier: "com.lionheart.enshort.fixture").first,
              let window = flowFixtureWindow(fixture),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: window.frame.midX, y: window.frame.midY)) }) else {
            throw failure("The fixture's window isn't on screen")
        }
        let scene = FlowScene(fixture: fixture, frame: window.frame, screen: screen, directory: directory)
        let settings = AppSettings.shared, coordinator = ScreenshotCoordinator.shared, existing = flowEntries()
        let saved = (shadow: settings.windowCaptureShadow, onRelease: settings.captureOnRelease, quick: settings.showQuickOverlay,
                     save: settings.saveAfterCapture, editor: settings.openEditorAfterCapture, ask: settings.asksForFileName)
        defer {
            settings.windowCaptureShadow = saved.shadow; settings.captureOnRelease = saved.onRelease; settings.showQuickOverlay = saved.quick
            settings.saveAfterCapture = saved.save; settings.openEditorAfterCapture = saved.editor; settings.asksForFileName = saved.ask
            ShareableContentCache.servesWindowCaptures = true
            WindowShadowMemory.guesses = true
            QuickCapturePanel.shared.closeAll()
        }
        settings.windowCaptureShadow = true; settings.captureOnRelease = false; settings.showQuickOverlay = true
        settings.saveAfterCapture = false; settings.openEditorAfterCapture = false; settings.asksForFileName = false
        fixture.activate(options: []); try await pause(0.5)

        var runs: [[String: Any]] = []
        /// One capture: the overlay in `mode`, `input` given with real events, until the quick overlay shows it. `name`
        /// is the run DeliveryLatency should time ("done", "window" or "window.done").
        func time(_ name: String, way: String, _ mode: CaptureMode, _ input: () async throws -> Void) async throws {
            postMouse(.mouseMoved, at: scene.center)
            try await wait("ready for " + name) { !coordinator.isCapturing && !coordinator.isShowingOverlay && CaptureWork.pendingCount == 0 }
            coordinator.start(mode)
            try await wait(name + " overlay") { coordinator.canvasForDiagnostics?.isAwaitingScreenImage == false }
            // The window list is read again just after the screen capture; then the window server publishes the overlay.
            try await pause(0.4)
            // The last run's steps stay until the next one starts, and a posted key is handled later: only a run that
            // started after this input counts.
            let started = DeliveryLatency.runsStarted
            try await input()
            try await wait(name + " in the quick overlay", seconds: 5) {
                DeliveryLatency.runsStarted > started && DeliveryLatency.lastRun.contains { $0.name == "quick" }
            }
            let steps = DeliveryLatency.lastRun
            guard steps.first?.name == name else { throw failure(name + " was timed as " + (steps.first?.name ?? "nothing")) }
            var run: [String: Any] = ["input": name, "way": way]
            for step in steps { run[step.name] = (step.ms * 10).rounded() / 10 }
            runs.append(run)
            QuickCapturePanel.shared.closeAll()
            try await pause(0.3)
        }
        func area() async throws {
            try await flowDrag(flowRegion(scene))
            try await wait("the area is selected") { coordinator.canvasForDiagnostics?.isSelectionLocked == true }
            try await pause(0.2)
            postKey(36)
        }
        func windowMode() async throws { try await flowClick(scene.center) }
        func windowInArea() async throws {
            try await flowClick(scene.center)
            try await wait("the clicked window is selected") { coordinator.canvasForDiagnostics?.isSelectionLocked == true }
            try await pause(0.2)
            postKey(36)
        }
        // Not counted: the first capture after the shortcut checks warms up the encoders.
        try await time("done", way: "warm-up", .area, area)
        runs.removeAll()
        for way in ["before", "after"] {
            ShareableContentCache.servesWindowCaptures = way == "after"
            WindowShadowMemory.guesses = way == "after"
            WindowShadowMemory.forget()
            for _ in 0..<4 {
                try await time("window", way: way, .window, windowMode)
                try await time("window.done", way: way, .area, windowInArea)
                if way == "after" { try await time("done", way: way, .area, area) }
            }
        }
        try? await wait("the last capture saved", seconds: 5) { CaptureWork.pendingCount == 0 }
        for id in flowEntries().subtracting(existing) { try? CaptureStore.shared.delete(id) }

        var medians: [String: [String: Double]] = [:]
        for input in ["done", "window", "window.done"] {
            for way in ["before", "after"] {
                let these = runs.filter { $0["input"] as? String == input && $0["way"] as? String == way }
                guard !these.isEmpty else { continue }
                for step in ["list.read", "list.kept", "grab.measured", "guess.held", "grabbed", "document", "prepared", "quick"] {
                    let values = these.compactMap { $0[step] as? Double }.sorted()
                    if !values.isEmpty { medians[input + " " + way, default: [:]][step] = values[values.count / 2] }
                }
            }
        }
        return ["runs": runs, "medians": medians]
    }

    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? (Double(info.phys_footprint) / 1_048_576 * 10).rounded() / 10 : 0
    }

    /// Checks the entire real scroll surface, including the page end, rather than only a few new rows.
    private static func runScrolling(in directory: URL) async {
        var report: [String: Any] = ["host": ProcessInfo.processInfo.hostName, "scope": "scrolling"]
        var checks: [String] = []
        let controller = ScrollCaptureController.shared
        func verify(_ condition: Bool, _ label: String) throws {
            guard condition else { throw failure(label) }; checks.append(label)
        }
        defer {
            let state = controller.stateForDiagnostics
            if report["frames"] == nil {
                report["frames"] = state.frames; report["height"] = state.height
                report["warning"] = controller.warningForDiagnostics ?? ""
            }
            report["checks"] = checks; report["completedAt"] = ISO8601DateFormatter().string(from: Date())
            RecognitionHelper.writeReadingTrace(to: directory.appendingPathComponent("recognition-trace.json"))
            controller.capturedFrameForDiagnostics = nil
            controller.cancelForDiagnostics()
            do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"), options: .atomic) }
            catch { NSLog("Scroll verification report: %@", error.localizedDescription) }
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try verify(CGPreflightScreenCaptureAccess() && CGPreflightPostEventAccess(), "real screen capture and event delivery are permitted")
            guard let fixture = NSRunningApplication.runningApplications(withBundleIdentifier: "com.lionheart.enshort.fixture").first,
                  let info = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]])?.first(where: { ($0[kCGWindowOwnerPID as String] as? pid_t) == fixture.processIdentifier }),
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"],
                  let primary = NSScreen.screens.first else { throw failure("Acceptance fixture is not running") }
            let frame = NSRect(x: x, y: primary.frame.maxY - y - height, width: width, height: height)
            try await wait("fixture layout metrics") { FileManager.default.fileExists(atPath: directory.appendingPathComponent("fixture.json").path) }
            let fixtureMetrics = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("fixture.json"))) as? [String: Any]
            let selection = fixtureMetrics?["captureRegion"] as? [String: NSNumber]
            let region = selection.map { NSRect(x: $0["x"]?.doubleValue ?? 0, y: $0["y"]?.doubleValue ?? 0,
                                                width: $0["width"]?.doubleValue ?? 0, height: $0["height"]?.doubleValue ?? 0) }
                ?? NSRect(x: frame.minX + 24, y: frame.minY + 24, width: min(660, width - 48), height: min(620, height - 100))
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: region.midX, y: region.midY)) }) else {
                throw failure("Fixture selection is outside connected displays")
            }
            fixture.activate(options: []); try await pause(0.3)
            let full = try await capture(screen), scale = CGFloat(full.width) / screen.frame.width
            let crop = CGRect(x: (region.minX - screen.frame.minX) * scale, y: (screen.frame.maxY - region.maxY) * scale,
                              width: region.width * scale, height: region.height * scale)
            guard let first = full.cropping(to: crop) else { throw failure("Invalid scroll crop") }
            try CaptureDocument.png(from: first).write(to: directory.appendingPathComponent("reference-first.png"))
            var captureNumber = 0
            controller.capturedFrameForDiagnostics = { image in
                captureNumber += 1
                try? CaptureDocument.png(from: image).write(to: directory.appendingPathComponent(String(format: "frame-%03d.png", captureNumber)))
            }
            guard let shortcut = HotKeyManager.shared.shortcut(for: .captureScrolling) else { throw failure("Scrolling shortcut is not configured") }
            postMouse(.mouseMoved, at: NSPoint(x: region.midX, y: region.midY)); try await pause(0.1)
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
            guard let initial = controller.imageForDiagnostics else { throw failure("Scrolling selection has no first frame") }
            try CaptureDocument.png(from: initial).write(to: directory.appendingPathComponent("first.png"))
            try verify(initial.width == first.width && initial.height == first.height, "native shortcut and selection preserve the requested capture dimensions")
            try await click("scroll.auto", in: controller.window)
            try await wait("automatic scrolling reaches the page end", seconds: 80) {
                let state = controller.stateForDiagnostics
                return !state.automatic && !state.busy
            }
            let state = controller.stateForDiagnostics
            report["frames"] = state.frames; report["height"] = state.height
            report["warning"] = controller.warningForDiagnostics ?? ""
            let before = Set(try CaptureStore.shared.entries().map(\.id))
            try await click("scroll.finish", in: controller.window)
            try await wait("complete long image saved") { (try? CaptureStore.shared.entries().contains { !before.contains($0.id) }) == true }
            guard let entry = try CaptureStore.shared.entries().first(where: { !before.contains($0.id) }) else { throw failure("No saved long capture") }
            let document = try CaptureStore.shared.load(entry.id)
            try document.renderedPNG().write(to: directory.appendingPathComponent("scroll.png"))
            let text = try CaptureRecognition.recognize(document.baseCGImage!).text.lowercased()
            try text.write(to: directory.appendingPathComponent("scroll-ocr.txt"), atomically: true, encoding: .utf8)
            let pattern = try NSRegularExpression(pattern: #"row\s+(\d{3})"#)
            let rows = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> Int? in
                guard let range = Range(match.range(at: 1), in: text) else { return nil }
                return Int(text[range])
            }
            report["rows"] = rows
            let metrics = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("fixture.json"))) as? [String: Any]
            let documentHeight = (metrics?["documentHeight"] as? NSNumber)?.doubleValue ?? 0
            let viewportHeight = (metrics?["viewportHeight"] as? NSNumber)?.doubleValue ?? 0
            let expectedHeight = first.height + Int((documentHeight - viewportHeight) * scale)
            report["expectedHeight"] = expectedHeight
            try verify(state.frames > 1 && state.height > first.height, "automatic scrolling appends real captured frames")
            // OCR is diagnostic only: long-image recognition can omit otherwise intact text.
            report["oracle"] = try RuntimeScrollOracle.verify(image: document.baseCGImage!, metricsURL: directory.appendingPathComponent("fixture.json"))
            try verify(true, "all 60 fixture rows occur exactly once and in order")
            try verify(abs(document.baseCGImage!.height - expectedHeight) <= 4, "long image height matches the complete scroll distance")
            try verify((report["warning"] as? String)?.isEmpty == true, "automatic scrolling reaches the page end without a match warning")
            report["status"] = "passed"
        } catch {
            report["status"] = "incomplete"; report["error"] = error.localizedDescription
        }
    }

    private static func run(in directory: URL) async {
        var checks: [String] = []
        let originalCaptureHints = AppSettings.shared.showCaptureHints
        // The quick overlay stays until the drag below: reading the capture's text and saving it can outlast its
        // usual six seconds, and the drag needs it on screen.
        let originalAutoHide = AppSettings.shared.overlayAutoHide
        AppSettings.shared.overlayAutoHide = 0
        var report: [String: Any] = ["host": ProcessInfo.processInfo.hostName, "screenRecording": CGPreflightScreenCaptureAccess(), "accessibility": AXIsProcessTrusted(), "postEvents": CGPreflightPostEventAccess(), "listenEvents": CGPreflightListenEventAccess()]
        func verify(_ condition: Bool, _ label: String) throws {
            guard condition else { throw failure(label) }; checks.append(label)
        }
        defer {
            ScreenshotCoordinator.shared.closeOverlay()
            AppSettings.shared.showCaptureHints = originalCaptureHints
            AppSettings.shared.overlayAutoHide = originalAutoHide
            ScrollCaptureController.shared.cancelForDiagnostics()
            if StepRecorder.shared.isRecording { StepRecorder.shared.stop() }
            RecordingCoordinator.shared.resetForTesting()
            report["checks"] = checks
            report["completedAt"] = ISO8601DateFormatter().string(from: Date())
            RecognitionHelper.writeReadingTrace(to: directory.appendingPathComponent("recognition-trace.json"))
            do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"), options: .atomic) }
            catch { NSLog("Runtime verification report: %@", error.localizedDescription) }
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard CGPreflightScreenCaptureAccess() else { throw failure("Screen recording permission is required") }
            guard let fixture = NSRunningApplication.runningApplications(withBundleIdentifier: "com.lionheart.enshort.fixture").first,
                  let info = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]])?.first(where: { ($0[kCGWindowOwnerPID as String] as? pid_t) == fixture.processIdentifier }),
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"],
                  let screen = NSScreen.screens.first else { throw failure("Acceptance fixture is not running on the test desktop") }
            let frame = NSRect(x: x, y: screen.frame.height - y - height, width: width, height: height)
            fixture.activate(options: []); try await pause()

            // Actual ScreenCaptureKit -> overlay -> annotation -> history -> clipboard -> quick panel.
            let existing = Set(try CaptureStore.shared.entries().map(\.id))
            AppSettings.shared.showCaptureHints = true
            ScreenshotCoordinator.shared.startScreenshot()
            try await wait("capture overlay") { ScreenshotCoordinator.shared.canvasForDiagnostics != nil }
            // The overlay shows before its frozen image; the steps below check the captured pixels.
            try await wait("frozen screen image") { ScreenshotCoordinator.shared.canvasForDiagnostics?.isAwaitingScreenImage == false }
            guard let canvas = ScreenshotCoordinator.shared.canvasForDiagnostics, let panel = canvas.window else { throw failure("Missing canvas") }
            try verify(!canvas.hintBar.isHidden, "capture hints are visible before dismissal")
            report["hintClick"] = windowsUnder("overlay.hintBar.close", in: panel)
            try await click("overlay.hintBar.close", in: panel)
            try verify(canvas.hintBar.isHidden && !AppSettings.shared.showCaptureHints,
                       "a native click closes the capture hints and saves the preference")
            try verify(ScreenshotCoordinator.shared.canvasForDiagnostics === canvas && panel.isVisible
                       && !canvas.isSelectionLocked && canvas.selectionRect == .zero,
                       "closing capture hints leaves the screenshot ready for selection")
            let region = NSRect(x: frame.minX + 24, y: frame.minY + 24, width: min(660, width - 48), height: min(620, height - 100))
            func event(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            canvas.mouseDown(with: event(.leftMouseDown, region.origin))
            canvas.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: region.maxX, y: region.maxY)))
            canvas.mouseUp(with: event(.leftMouseUp, NSPoint(x: region.maxX, y: region.maxY)))
            canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15)!)
            canvas.mouseDown(with: event(.leftMouseDown, NSPoint(x: region.minX + 30, y: region.minY + 30)))
            canvas.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: region.minX + 150, y: region.minY + 110)))
            canvas.mouseUp(with: event(.leftMouseUp, NSPoint(x: region.minX + 150, y: region.minY + 110)))
            canvas.toolbarDidClickDone()
            // Done makes and saves the document in the background.
            try await wait("capture saved") { CaptureWork.pendingCount == 0 && ((try? CaptureStore.shared.entries())?.contains { !existing.contains($0.id) } ?? false) }
            guard let entry = try CaptureStore.shared.entries().first(where: { !existing.contains($0.id) }) else { throw failure("Capture was not persisted") }
            let document = try CaptureStore.shared.load(entry.id)
            let text = try CaptureRecognition.recognize(document.baseCGImage!).text.lowercased()
            try verify(text.contains("enshot") && text.contains("row"), "screen capture contains the real acceptance fixture")
            try verify(document.annotations.first?.tool == .rectangle, "real capture retains editable R rectangle")
            try verify(isRendered(NSPasteboard.general.data(forType: .png), try document.renderedPNG()), "real capture copies its rendered PNG")
            try verify(QuickCapturePanel.shared.window?.isVisible == true, "real capture presents the quick panel")
            let quickShownAt = Date()
            try document.write(to: directory.appendingPathComponent("capture.enshot"))
            try document.renderedPNG().write(to: directory.appendingPathComponent("capture.png"))
            try verify(try CaptureDocument.read(from: directory.appendingPathComponent("capture.enshot")).annotations.count == 1, "real capture project can be reopened")

            if !CGPreflightPostEventAccess() {
                _ = CGRequestPostEventAccess()
                try await wait("system event-control permission", seconds: 45) { CGPreflightPostEventAccess() }
            }
            report["postEvents"] = CGPreflightPostEventAccess()

            // Real AppKit drag source and a file destination in the fixture application.
            guard let quick = QuickCapturePanel.shared.window,
                  let drag = quick.contentView?.descendant("quick.drag", as: CaptureDragView.self) else { throw failure("Missing drag source") }
            // The card stack animates into place; drag only once it has settled.
            var lastFrame = NSRect.zero
            var samples: [String] = []
            report["quickPanel"] = ["secondsSinceShown": Date().timeIntervalSince(quickShownAt), "autoHide": AppSettings.shared.overlayAutoHide]
            do {
                try await wait("quick panel settles") {
                    defer { lastFrame = quick.frame }
                    if samples.count < 40 {
                        let remaining = QuickCapturePanel.shared.autoHideRemainingForDiagnostics.map { String(format: "%.1f", $0) } ?? "none"
                        samples.append("visible \(quick.isVisible) alpha \(quick.alphaValue) frame \(quick.frame) hides in \(remaining) items \(QuickCapturePanel.shared.itemIDsForTesting.count)")
                    }
                    return quick.isVisible && quick.frame == lastFrame
                }
            } catch {
                report["quickPanel"] = ["secondsSinceShown": Date().timeIntervalSince(quickShownAt), "autoHide": AppSettings.shared.overlayAutoHide, "samples": samples]
                throw error
            }
            let source = quick.convertToScreen(drag.convert(NSRect(x: drag.bounds.midX, y: drag.bounds.midY, width: 1, height: 1), to: nil)).origin
            let destination = NSPoint(x: frame.minX + 260, y: frame.minY + 690)
            // Let WindowServer publish the newly ordered nonactivating panel before input.
            try await pause(0.3)
            let hit = quick.contentView?.hitTest(quick.contentView!.convert(quick.convertPoint(fromScreen: source), from: nil))
            report["dragSource"] = ["point": "\(source)", "panelFrame": "\(quick.frame)", "panelVisible": quick.isVisible,
                                    "hit": hit.map { String(describing: type(of: $0)) + " " + ($0.identifier?.rawValue ?? "") } ?? "none"]
            postMouse(.mouseMoved, at: source); postMouse(.leftMouseDown, at: source)
            for i in 1...30 {
                let f = CGFloat(i) / 30
                postMouse(.leftMouseDragged, at: NSPoint(x: source.x + (destination.x - source.x) * f, y: source.y + (destination.y - source.y) * f))
                try await pause(0.025)
            }
            postMouse(.leftMouseUp, at: destination)
            let delivered = directory.appendingPathComponent("delivered.png")
            try await wait("PNG delivered by native drag") { FileManager.default.fileExists(atPath: delivered.path) }
            try verify(isRendered(try Data(contentsOf: delivered), try document.renderedPNG()), "native drag delivers the exact PNG to another app")
            quick.orderOut(nil)

            // Actual automatically posted wheel events, ScreenCaptureKit frames, and the stitcher.
            fixture.activate(options: []); try await pause()
            let full = try await capture(screen)
            let scale = CGFloat(full.width) / screen.frame.width
            let crop = CGRect(x: region.minX * scale, y: (screen.frame.height - region.maxY) * scale, width: region.width * scale, height: region.height * scale)
            guard let first = full.cropping(to: crop) else { throw failure("Invalid scroll region") }
            ScrollCaptureController.shared.start(screen: screen, region: region, first: first)
            try press("scroll.auto", in: ScrollCaptureController.shared.window)
            try await wait("complete automatic scroll", seconds: 80) {
                let state = ScrollCaptureController.shared.stateForDiagnostics
                return !state.automatic && !state.busy
            }
            try await wait("last scroll frame") { !ScrollCaptureController.shared.stateForDiagnostics.busy }
            let longHeight = ScrollCaptureController.shared.stateForDiagnostics.height
            let scrollWarning = ScrollCaptureController.shared.warningForDiagnostics
            let beforeScroll = Set(try CaptureStore.shared.entries().map(\.id))
            try press("scroll.finish", in: ScrollCaptureController.shared.window)
            // Long captures are encoded and saved in the background.
            try await wait("long capture saved") { (try? CaptureStore.shared.entries().contains { !beforeScroll.contains($0.id) }) == true }
            guard let longEntry = try CaptureStore.shared.entries().first(where: { !beforeScroll.contains($0.id) }) else { throw failure("Long capture not saved") }
            let long = try CaptureStore.shared.load(longEntry.id)
            try verify(long.baseCGImage!.height == longHeight && longHeight > first.height, "automatic scrolling captures and saves a real long image")
            try long.renderedPNG().write(to: directory.appendingPathComponent("scroll.png"))
            let scrollText = try CaptureRecognition.recognize(long.baseCGImage!).text.lowercased()
            try scrollText.write(to: directory.appendingPathComponent("scroll-ocr.txt"), atomically: true, encoding: .utf8)
            let rowPattern = try NSRegularExpression(pattern: #"row\s+(\d{3})"#)
            let rows = rowPattern.matches(in: scrollText, range: NSRange(scrollText.startIndex..., in: scrollText)).compactMap { match -> Int? in
                guard let range = Range(match.range(at: 1), in: scrollText) else { return nil }
                return Int(scrollText[range])
            }
            report["recognizedScrollRows"] = rows
            report["scrolling"] = try RuntimeScrollOracle.verify(image: long.baseCGImage!, metricsURL: directory.appendingPathComponent("fixture.json"))
            try verify(true, "real long image contains all 60 fixture rows exactly once and in order")
            try verify(scrollWarning == nil, "complete scrolling capture finishes without a match warning")
            QuickCapturePanel.shared.window?.orderOut(nil)

            // Real global mouse-up monitoring while the fixture handles its own button clicks.
            fixture.activate(options: []); try await pause()
            StepRecorder.shared.start()
            try verify(StepRecorder.shared.isRecording, "global operation recorder starts")
            let click = NSPoint(x: frame.minX + 645, y: frame.minY + 688)
            for _ in 0..<2 {
                postMouse(.mouseMoved, at: click); postMouse(.leftMouseDown, at: click)
                try await pause(0.04); postMouse(.leftMouseUp, at: click); try await pause(0.6)
            }
            try await wait("two recorded fixture clicks") { StepRecorder.shared.guide.steps.count >= 2 && StepRecorder.shared.stateForDiagnostics.pending == 0 }
            StepRecorder.shared.stop()
            let guide = StepRecorder.shared.guide
            try verify(guide.steps.map(\.sequence) == [0, 1] && guide.steps.allSatisfy({ $0.appName == "ENShotFixture" }), "global clicks produce two ordered fixture screenshots")
            for (index, step) in guide.steps.enumerated() {
                guard let image = NSBitmapImageRep(data: step.imagePNG)?.cgImage else { throw failure("Recorded screenshot is unreadable") }
                let text = try CaptureRecognition.recognize(image).text.lowercased()
                try text.write(to: directory.appendingPathComponent("step-\(index + 1)-ocr.txt"), atomically: true, encoding: .utf8)
                // Vision may omit the space between the counter and its label.
                let pattern = #"\b"# + String(index + 1) + #"\s*clicks?\b"#
                try verify(text.range(of: pattern, options: .regularExpression) != nil, "recorded step \(index + 1) shows the matching completed click")
            }
            try JSONEncoder().encode(guide).write(to: directory.appendingPathComponent("tutorial.enshotguide"), options: .atomic)
            try guide.html().write(to: directory.appendingPathComponent("tutorial.html"), atomically: true, encoding: .utf8)
            try guide.exportMarkdown(to: directory.appendingPathComponent("tutorial-markdown"))
            try guide.exportPDF(to: directory.appendingPathComponent("tutorial.pdf"))
            try verify(CGPDFDocument(directory.appendingPathComponent("tutorial.pdf") as CFURL)?.numberOfPages == 2, "recorded actions export a two-page tutorial")
            guard let guideEditor = TutorialEditorWindow.open(guide),
                  let guideCanvas = guideEditor.window?.contentView?.descendant("tutorial.canvas", as: TutorialStepCanvas.self) else {
                throw failure("Recorded guide editor is unavailable")
            }
            guideEditor.window?.center()
            guideEditor.window?.makeKeyAndOrderFront(nil)
            try await pause(0.3)
            guideEditor.select(0)
            try await Self.click("tutorial.next", in: guideEditor.window)
            report["guideNext"] = ["selected": guideEditor.selected, "steps": guideEditor.guide.steps.count,
                                   "previewReady": guideCanvas.isPreviewReadyForDiagnostics,
                                   "windowFrame": "\(guideEditor.window?.frame ?? .zero)", "appActive": NSApp.isActive]
            try await wait("next guide screenshot") { guideEditor.selected == 1 && guideCanvas.isPreviewReadyForDiagnostics }
            try verify(guideCanvas.step?.id == guide.steps[1].id, "native Next shows the matching guide screenshot")
            try await Self.click("tutorial.previous", in: guideEditor.window)
            try await wait("previous guide screenshot") { guideEditor.selected == 0 && guideCanvas.isPreviewReadyForDiagnostics }
            try verify(guideCanvas.step?.id == guide.steps[0].id, "native Previous restores the matching guide screenshot")
            guideEditor.window?.orderOut(nil)
            await checkCaptureFlow(fixture: fixture, frame: frame, screen: screen, in: directory, report: &report, verify: verify)
            await checkAnnotationTools(fixture: fixture, frame: frame, screen: screen, in: directory, report: &report, verify: verify)
            // Real ScreenCaptureKit screen recording of an area -> history entry with a playable video. The pointer is
            // kept beside the video and drawn into what is handed out. Every setting changed here is put back.
            let savedOptions = AppSettings.shared.recordingOptions
            defer { AppSettings.shared.recordingOptions = savedOptions }
            let defaults = AppSettings.shared.defaults
            let savedDefaults = ["ENShot.RecordingFolder", "ENShot.RecordingSavesToFolder", "ENShot.RecordingCopiesToClipboard", "ENShot.RecordingOpensEditor",
                                 "ENShot.AllowMCP", "ENShot.AllowMCPRecording", "ENShot.MCPKnownClients"].map { (key: $0, value: defaults.object(forKey: $0)) }
            defer {
                for saved in savedDefaults {
                    if let value = saved.value { defaults.set(value, forKey: saved.key) } else { defaults.removeObject(forKey: saved.key) }
                }
            }
            // Counts the hand-offs that draw a recording's pointer in.
            final class Exports { var count = 0 }
            let exports = Exports()
            let originalExport = RecordingHooks.exportEdited
            RecordingHooks.exportEdited = originalExport.map { export -> RecordingHooks.Export in
                { source, edit, done in exports.count += 1; export(source, edit, done) }
            }
            defer { RecordingHooks.exportEdited = originalExport }
            let savedRecordings = directory.appendingPathComponent("recordings", isDirectory: true)
            AppSettings.shared.recordingFolder = savedRecordings
            AppSettings.shared.recordingSavesToFolder = true
            AppSettings.shared.recordingCopiesToClipboard = true
            AppSettings.shared.recordingOpensEditor = false
            var recordingOptions = savedOptions
            recordingOptions.format = .video
            recordingOptions.countdown = 0
            recordingOptions.microphoneID = nil
            recordingOptions.showsCamera = false
            recordingOptions.showsKeystrokes = false
            recordingOptions.showsCursor = true
            recordingOptions.pointerInPicture = false
            AppSettings.shared.recordingOptions = recordingOptions
            NSPasteboard.general.clearContents()
            fixture.activate(options: []); try await pause()
            let beforeRecording = Set(try CaptureStore.shared.entries().map(\.id))
            let recorder = RecordingCoordinator.shared
            recorder.presentSelection(on: screen, windows: [])
            guard let selectionView = recorder.overlayView else { throw failure("Recording overlay did not open") }
            selectionView.select(region.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY))
            selectionView.start()
            try await wait("screen recording starts") { recorder.state == .recording }
            // With another app in front the controls' window is never key, so its cursor rects don't apply: moved onto
            // the controls, the pointer must still turn into an arrow.
            guard let pill = recorder.pill, let pillWindow = recorder.pillWindow else { throw failure("Recording controls did not show") }
            try await pause(0.3)
            let controls = pillWindow.convertToScreen(pill.convert(pill.controlsFrame, to: nil))
            func isArrow(_ cursor: NSCursor?) -> Bool { cursor.map { $0.hotSpot == NSCursor.arrow.hotSpot && $0.image.size == NSCursor.arrow.image.size } ?? false }
            func describe(_ cursor: NSCursor?) -> String { cursor.map { "\($0.hotSpot) \($0.image.size)" } ?? "none" }
            // Onto the controls, then a pointer left over from what was under it before (an I-beam), then a move.
            postMouse(.mouseMoved, at: NSPoint(x: controls.minX + 24, y: controls.midY))
            try await pause(0.3)
            NSCursor.iBeam.set()
            try await pause(0.2)
            let cursorBefore = NSCursor.currentSystem
            postMouse(.mouseMoved, at: NSPoint(x: controls.minX + 30, y: controls.midY))
            try? await wait("the arrow over the recording controls", seconds: 2) { isArrow(NSCursor.currentSystem) }
            report["recordingControlsCursor"] = ["active": NSApp.isActive, "before": describe(cursorBefore), "after": describe(NSCursor.currentSystem),
                                                 "arrow": describe(NSCursor.arrow), "iBeam": describe(NSCursor.iBeam)]
            try verify(!isArrow(cursorBefore), "another pointer can show over the recording controls (the check's starting point)")
            try verify(isArrow(NSCursor.currentSystem), "the pointer is an arrow over the recording controls while another app is in front")
            try await pause(3.2)
            try verify(recorder.elapsed >= 2.5, "screen recording counts its time")
            // The pointer rests at one spot, then at another, over the fixture's rows, which don't change under it.
            let rests = [NSPoint(x: region.minX + region.width * 0.3, y: region.minY + region.height * 0.55),
                         NSPoint(x: region.minX + region.width * 0.7, y: region.minY + region.height * 0.3)]
            let elsewhere = NSPoint(x: region.minX + region.width * 0.5, y: region.minY + region.height * 0.85)
            for point in rests { postMouse(.mouseMoved, at: point); try await pause(1.4) }
            recorder.stop()
            try await wait("screen recording saved", seconds: 30) {
                recorder.state == .idle && (try? CaptureStore.shared.entries().contains { !beforeRecording.contains($0.id) && $0.isRecording }) == true
            }
            guard let recordingEntry = try CaptureStore.shared.entries().first(where: { !beforeRecording.contains($0.id) && $0.isRecording }),
                  let videoURL = RecordingServices.library.videoURL(for: recordingEntry.id) else { throw failure("Recording not in history") }
            let asset = AVURLAsset(url: videoURL)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let duration = try await asset.load(.duration).seconds
            report["recording"] = ["file": videoURL.lastPathComponent, "duration": duration, "videoTracks": videoTracks.count]
            try verify(!videoTracks.isEmpty && duration >= 2, "screen recording saves a video of the recorded seconds to history")
            QuickCapturePanel.shared.window?.orderOut(nil)
            do {
                try await checkPointerHandOffs(entry: recordingEntry, video: videoURL, rests: rests, elsewhere: elsewhere, region: region, screen: screen,
                                               options: recordingOptions, savedRecordings: savedRecordings, exports: { exports.count },
                                               report: &report, verify: verify)
                report["pointerHandOffsStep"] = "done"
            } catch {
                throw failure("Pointer hand-offs, " + ((report["pointerHandOffsStep"] as? String) ?? "starting") + ": " + Self.describe(error))
            }
            await checkVideoEditor(fixture: fixture, region: region, screen: screen, plain: recordingEntry.id, in: directory, report: &report, verify: verify)

            // Record Screen from the screenshot overlay with real input: the window server must route the click and
            // keys to the recording overlay, including a click in the clear hole around the highlighted window.
            QuickCapturePanel.shared.window?.orderOut(nil)
            fixture.activate(options: []); try await pause()
            ScreenshotCoordinator.shared.startScreenshot()
            try await wait("capture overlay for Record Screen") { ScreenshotCoordinator.shared.canvasForDiagnostics?.isAwaitingScreenImage == false }
            guard let shotPanel = ScreenshotCoordinator.shared.canvasForDiagnostics?.window else { throw failure("Missing capture overlay") }
            try await Self.click("overlay.mode.recordScreen", in: shotPanel)
            let handOff = RecordingCoordinator.shared
            try await wait("recording overlay after Record Screen") { handOff.state == .selecting && handOff.overlayView != nil }
            guard let recordView = handOff.overlayView, let recordPanel = recordView.window else { throw failure("Missing recording overlay") }
            try await pause(0.3)
            try verify(!shotPanel.isVisible && recordPanel.isVisible && !recordView.setupBar.isHidden,
                       "Record Screen replaces the capture overlay with the recording overlay and its setup bar")
            let inside = NSPoint(x: frame.midX, y: frame.midY)
            postMouse(.mouseMoved, at: inside); try await pause(0.15)
            postMouse(.leftMouseDown, at: inside); try await pause(0.04); postMouse(.leftMouseUp, at: inside)
            try await wait("a native click selects the fixture window") { recordView.selection != nil && recordView.target?.windowID != nil }
            try verify(recordView.target.map { NSRect(x: $0.rect.minX, y: $0.rect.minY, width: $0.rect.width, height: $0.rect.height).contains(inside) } == true,
                       "a native click after Record Screen selects the window under the pointer")
            try verify(!recordView.startBadge.isHidden && recordView.selection.map { $0.contains(NSPoint(x: recordView.startBadge.frame.midX, y: recordView.startBadge.frame.midY)) } == true,
                       "Start Recording shows on the selected window")
            try await Self.click("rec.setup.target.area", in: recordPanel)
            try await wait("a native click on Area chooses Area") { recordView.targetKind == .area }
            try verify(recordView.selection != nil && recordView.target?.windowID == nil, "Area keeps the picked window's frame as an area to adjust")
            try await Self.click("rec.setup.options", in: recordPanel)
            try await wait("a native click opens the recording options") { recordView.setupBar.optionsPopover != nil }
            postKey(53)
            try await wait("Esc closes the recording options first") { recordView.setupBar.optionsPopover == nil }
            try verify(handOff.state == .selecting, "Esc with the options open keeps the recording selection")
            postKey(3)
            try await wait("F chooses Full Screen") { recordView.targetKind == .fullScreen }
            try verify(recordView.selection == recordView.bounds, "a native F after Record Screen selects the whole display")
            postKey(53)
            try await wait("Esc cancels the recording selection") { handOff.state == .idle }
            try verify(handOff.overlayView == nil, "a native Esc after Record Screen closes the recording overlay")
            do {
                try await checkWindowOnly(fixture: fixture, screen: screen, report: &report, verify: verify)
            } catch {
                throw failure("Window-only recording, " + ((report["windowOnlyStep"] as? String) ?? "starting") + ": " + Self.describe(error))
            }
            do {
                try await checkSpeakerNotes(fixture: fixture, screen: screen, report: &report, verify: verify)
            } catch {
                throw failure("Speaker notes, " + ((report["speakerNotesStep"] as? String) ?? "starting") + ": " + Self.describe(error))
            }

            let main = MainWindowController.shared
            main.show(.home)
            main.window?.setContentSize(NSSize(width: 1080, height: 700))
            main.window?.center()
            try await pause(0.3)
            for page in [MainPage.library, .tutorials, .pins, .home] {
                try await Self.click(page.identifier, in: main.window)
                try await wait("native main navigation " + page.identifier) { main.page == page }
                if page == .tutorials, let first = main.tutorials.summaries.first {
                    for identifier in ["tutorials.row." + first.id.uuidString, "tutorials.row.open"] {
                        if let window = main.window { report["tutorialClick"] = windowsUnder(identifier, in: window) }
                        try await Self.click(identifier, in: main.window)
                        do {
                            try await wait("native tutorial open " + identifier) {
                                NSApp.keyWindow?.contentView?.descendant("tutorial.canvas") != nil
                            }
                        } catch {
                            // Which window took the click, and where the guide's window went.
                            report["tutorialOpen"] = ["active": NSApp.isActive, "key": NSApp.keyWindow.map { "\(type(of: $0)) \($0.title)" } ?? "none",
                                                      "windows": NSApp.windows.filter(\.isVisible).map { "\(type(of: $0)) \($0.title) key \($0.isKeyWindow) level \($0.level.rawValue)" },
                                                      "canvas": NSApp.windows.contains { $0.contentView?.descendant("tutorial.canvas") != nil }]
                            throw error
                        }
                        try verify(true, "native click opens the tutorial from " + identifier)
                        main.window?.makeKeyAndOrderFront(nil)
                        try await pause(0.1)
                    }
                }
            }
            try verify(main.page == .home && main.window?.isVisible == true, "main pages accept native sidebar navigation")
            try await Self.click("main.sidebar.settings", in: main.window)
            let preferences = SettingsWindowController.shared
            preferences.window?.center()
            try await pause(0.2)
            try await Self.click("settings.section.recording", in: preferences.window)
            try await wait("native recording settings and device menus") {
                preferences.section == .recording && preferences.window?.contentView?
                    .descendant("settings.recording.microphone", as: NSPopUpButton.self)?.isEnabled == true
            }
            try await Self.click("settings.section.capture", in: preferences.window)
            try verify(preferences.section == .capture && preferences.window?.contentView?
                .descendant("settings.showCaptureHints", as: NSSwitch.self)?.state == .off,
                "native settings navigation preserves the dismissed capture hints")
            preferences.window?.orderOut(nil)
            main.window?.orderOut(nil)

            report["status"] = "passed"
            if !RuntimeReport.succeeded(report, requiring: ["captureFlowStatus", "annotationStatus", "videoEditorStatus"]) {
                report["status"] = "failed"
            }
        } catch {
            report["status"] = "incomplete"
            report["error"] = error.localizedDescription
        }
    }

    // MARK: Capture flow

    /// `checkCaptureFlow` on its own (`--runtime-capture-flow-only`).
    private static func runCaptureFlowOnly(in directory: URL) async {
        var report: [String: Any] = ["host": ProcessInfo.processInfo.hostName, "scope": "captureFlow"]
        var checks: [String] = []
        func verify(_ condition: Bool, _ label: String) throws {
            guard condition else { throw failure(label) }; checks.append(label)
        }
        defer {
            report["checks"] = checks; report["completedAt"] = ISO8601DateFormatter().string(from: Date())
            RecognitionHelper.writeReadingTrace(to: directory.appendingPathComponent("recognition-trace.json"))
            do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"), options: .atomic) }
            catch { NSLog("Capture flow report: %@", error.localizedDescription) }
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try verify(CGPreflightScreenCaptureAccess() && CGPreflightPostEventAccess(), "real screen capture and event delivery are permitted")
            guard let fixture = NSRunningApplication.runningApplications(withBundleIdentifier: "com.lionheart.enshort.fixture").first,
                  let screen = NSScreen.screens.first else { throw failure("Acceptance fixture is not running on the test desktop") }
            // As in the full run: the fixture in front, with its metrics written. Right after launch its window may still
            // be moving, so its frame is read once it has stayed put.
            fixture.activate(options: []); try await pause()
            try? await wait("fixture layout metrics", seconds: 5) { FileManager.default.fileExists(atPath: directory.appendingPathComponent("fixture.json").path) }
            let frame = try await flowSettledFrame(of: fixture)
            await checkCaptureFlow(fixture: fixture, frame: frame, screen: screen, in: directory, report: &report, verify: verify)
            report["status"] = report["captureFlowStatus"] as? String == "passed" ? "passed" : "incomplete"
        } catch {
            report["status"] = "incomplete"; report["error"] = error.localizedDescription
        }
    }
}

// MARK: - Capture flow (shot-flow)

/// shot-flow's items with real windows and input: window captures with their shadow, from window mode and from a window
/// clicked in area mode with an annotation; capture on release, and ⌥ to keep the selection; Previous Area; instant
/// text; the quick overlay's hover keys; and desktop icons left out of a full-screen capture.
extension RuntimeE2E {
    /// The fixture's window, `frame`, on `screen`, the primary display.
    fileprivate struct FlowScene {
        let fixture: NSRunningApplication
        let frame: NSRect
        let screen: NSScreen
        let directory: URL
        var scale: CGFloat { screen.backingScaleFactor }
        var center: NSPoint { NSPoint(x: frame.midX, y: frame.midY) }
        /// In the window's title bar, away from everything captured.
        var aside: NSPoint { NSPoint(x: frame.maxX - 16, y: frame.maxY - 12) }
    }

    /// Each check stands alone and puts back what it changed (settings, overlays, the quick overlay, the Desktop, the
    /// captures it made) even when it fails. A failure is listed in `report["captureFlowFailures"]` and the run goes on;
    /// `report["captureFlowStatus"]` sums them up.
    private static func checkCaptureFlow(fixture: NSRunningApplication, frame: NSRect, screen: NSScreen, in directory: URL,
                                 report: inout [String: Any], verify: (Bool, String) throws -> Void) async {
        // The fixture's main window by its title, not whichever of its windows the window server lists first.
        let scene = FlowScene(fixture: fixture, frame: flowFixtureWindow(fixture)?.frame ?? frame, screen: screen, directory: directory)
        let existing = flowEntries()
        var flow: [String: Any] = [:], failures: [String] = [], windowsOnFailure: [String: [String]] = [:]
        func attempt(_ name: String, _ check: () async throws -> Void) async {
            do { try await check() } catch {
                // Another app's window over the fixture (a privacy prompt, say) is named in the failure.
                let covering = flowWindowsCovering(scene)
                failures.append(name + ": " + error.localizedDescription + (covering.isEmpty ? "" : " (covered by " + covering.joined(separator: "; ") + ")"))
                windowsOnFailure[name] = flowWindowList()
            }
            ScreenshotCoordinator.shared.closeOverlay()
        }
        await attempt("window frames") { try await checkCaptureFlowWindowFrames(scene, &flow, verify) }
        await attempt("window shadow") { try await checkCaptureFlowWindowShadow(scene, &flow, verify) }
        await attempt("clicked window") { try await checkCaptureFlowClickedWindow(scene, &flow, verify) }
        await attempt("capture on release") { try await checkCaptureFlowRelease(scene, &flow, verify) }
        await attempt("previous area") { try await checkCaptureFlowPreviousArea(scene, &flow, verify) }
        await attempt("instant text") { try await checkCaptureFlowInstantText(scene, &flow, verify) }
        await attempt("hover keys") { try await checkCaptureFlowHoverKeys(scene, &flow, verify) }
        await attempt("overlay keys") { try await checkCaptureFlowOverlayKeys(scene, &flow, verify) }
        await attempt("shift at Done") { try await checkCaptureFlowShiftDone(scene, &flow, verify) }
        await attempt("ask for a name") { try await checkCaptureFlowAskName(scene, &flow, verify) }
        await attempt("size presets") { try await checkCaptureFlowSizePresets(scene, &flow, verify) }
        await attempt("history keys") { try await checkCaptureFlowHistoryKeys(scene, &flow, verify) }
        await attempt("pins") { try await checkCaptureFlowPins(scene, &flow, verify) }
        await attempt("overlay swipe") { try await checkCaptureFlowSwipe(scene, &flow, verify) }
        await attempt("live overlay") { try await checkCaptureFlowLiveOverlay(scene, &flow, verify) }
        await attempt("desktop icons") { try await checkCaptureFlowDesktopIcons(scene, &flow, verify) }
        // The captures made here leave history again.
        try? await wait("the last capture saved", seconds: 5) { CaptureWork.pendingCount == 0 }
        for id in flowEntries().subtracting(existing) { try? CaptureStore.shared.delete(id) }
        if !windowsOnFailure.isEmpty { flow["windowsOnFailure"] = windowsOnFailure }
        report["captureFlow"] = flow
        report["captureFlowFailures"] = failures
        report["captureFlowStatus"] = failures.isEmpty ? "passed" : "failed"
    }

    // MARK: The checks

    /// The fixture window's frame as the window server, ScreenCaptureKit, Accessibility and the window itself give it.
    /// The window highlight, a window clicked in area mode and window captures go by the window server's bounds, which
    /// must be the window without its shadow.
    private static func checkCaptureFlowWindowFrames(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        guard let window = flowFixtureWindow(scene.fixture) else { throw failure("The fixture's window isn't on screen") }
        let top = scene.screen.frame.height
        // In the window server's coordinates: points from the top left of the primary display.
        func quartz(_ rect: NSRect) -> CGRect { CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height) }
        let server = quartz(window.frame)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let captureKit = content.windows.first { $0.windowID == window.number }?.frame
        let accessibility = AXIsProcessTrusted() ? flowAccessibilityFrame(of: scene.fixture) : nil
        var own: CGRect?
        if let data = try? Data(contentsOf: scene.directory.appendingPathComponent("fixture.json")),
           let metrics = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let rect = metrics["windowFrame"] as? [String: NSNumber],
           let x = rect["x"]?.doubleValue, let y = rect["y"]?.doubleValue, let width = rect["width"]?.doubleValue, let height = rect["height"]?.doubleValue {
            own = quartz(NSRect(x: x, y: y, width: width, height: height))
        }
        func text(_ rect: CGRect?, missing: String = "none") -> String { rect.map { "\($0)" } ?? missing }
        let frames: [String: String] = ["windowServer": text(server), "screenCaptureKit": text(captureKit),
                                        "accessibility": text(accessibility, missing: AXIsProcessTrusted() ? "none" : "not trusted"), "fixture": text(own)]
        flow["windowFrames"] = frames
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 1 }
        func sameSize(_ rect: CGRect?) -> Bool { rect.map { near($0.width, server.width) && near($0.height, server.height) } ?? true }
        func same(_ rect: CGRect?) -> Bool { sameSize(rect) && (rect.map { near($0.minX, server.minX) && near($0.minY, server.minY) } ?? true) }
        try verify(captureKit != nil && sameSize(captureKit) && same(accessibility) && same(own),
                   "the window server's bounds are the window without its shadow, as ScreenCaptureKit, Accessibility and the window give it")
    }

    /// (a) Window mode: the live window with its shadow on transparency, the window itself at its true size and with
    /// transparent rounded corners; without the shadow, the window alone. G30: the shadow turned off afterwards gives the
    /// window alone too, its corners as clear as a capture made without the shadow.
    private static func checkCaptureFlowWindowShadow(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared, saved = settings.windowCaptureShadow
        defer { settings.windowCaptureShadow = saved }
        let frame = scene.frame, scale = scene.scale
        settings.windowCaptureShadow = true
        scene.fixture.activate(options: []); try await pause()
        var before = flowEntries()
        _ = try await flowOverlay(.window, "window mode", scene)
        try await flowClick(scene.center)
        let shadowed = try await flowNewCapture(after: before, "window capture")
        guard let image = shadowed.baseCGImage else { throw failure("Window capture has no image") }
        try? CaptureDocument.png(from: image).write(to: scene.directory.appendingPathComponent("flow-window-shadow.png"))
        let body = WindowCapture.opaqueBody(of: image)
        flow["windowShadow"] = ["image": "\(image.width)×\(image.height)", "window": "\(frame.size) @\(scale)x", "body": "\(body ?? .zero)"]

        // Both captures are made, and written out, before either is judged.
        settings.windowCaptureShadow = false
        before = flowEntries()
        _ = try await flowOverlay(.window, "window mode without shadow", scene)
        try await flowClick(scene.center)
        let plain = try await flowNewCapture(after: before, "window capture without shadow")
        guard let plainImage = plain.baseCGImage else { throw failure("Window capture has no image") }
        try? CaptureDocument.png(from: plainImage).write(to: scene.directory.appendingPathComponent("flow-window-plain.png"))
        flow["windowPlain"] = "\(plainImage.width)×\(plainImage.height)"

        try verify(shadowed.kind == .window && image.width > Int(frame.width * scale) + 8 && image.height > Int(frame.height * scale) + 8,
                   "a window capture keeps its shadow around the window")
        guard let body else { throw failure("The window isn't opaque inside its shadow") }
        try verify(abs(body.width - frame.width * scale) <= 2 && abs(body.height - frame.height * scale) <= 2,
                   "the window inside its shadow keeps its true size")
        let left = Int(body.minX), right = Int(body.maxX) - 1, top = Int(body.minY), bottom = Int(body.maxY) - 1
        let corners: [(Int, Int)] = [(left, top), (right, top), (left, bottom), (right, bottom)]
        flow["windowCornerAlpha"] = corners.map { flowPixel(image, $0.0, $0.1)[3] }
        try verify(corners.allSatisfy { flowPixel(image, $0.0, $0.1)[3] < 240 } && flowPixel(image, 0, 0)[3] < 16,
                   "its rounded corners and the shadow's edge are transparent")
        try verify(abs(CGFloat(plainImage.width) - frame.width * scale) <= 2 && abs(CGFloat(plainImage.height) - frame.height * scale) <= 2
                   && flowPixel(plainImage, 0, 0)[3] < 240, "without the shadow, the window alone with transparent corners")

        var turnedOff = shadowed
        turnedOff.windowShadow?.shown = false
        let alone = try turnedOff.renderedCGImage()
        try? CaptureDocument.png(from: alone).write(to: scene.directory.appendingPathComponent("flow-window-alone.png"))
        // Opacity over each image's top-left corner: the shadow left in it would add some, a corner cut too round take some.
        func cornerOpacity(_ image: CGImage) -> Int {
            var sum = 0
            for y in 0..<32 { for x in 0..<32 { sum += flowPixel(image, x, y)[3] } }
            return sum / 255
        }
        let aloneOpacity = cornerOpacity(alone), capturedOpacity = cornerOpacity(plainImage)
        let radius: CGFloat = shadowed.windowShadow?.radius ?? -1
        flow["windowAlone"] = ["image": "\(alone.width)×\(alone.height)", "radius": radius, "cornerOpacity": aloneOpacity, "capturedCornerOpacity": capturedOpacity]
        // Typed one at a time: one mixed expression made the type checker slow.
        let kept: Bool = shadowed.windowShadow != nil && plain.windowShadow == nil
        let sized: Bool = abs(alone.width - plainImage.width) <= 2 && abs(alone.height - plainImage.height) <= 2
        let clear: Bool = flowPixel(alone, 1, 1)[3] < 16 && aloneOpacity <= capturedOpacity + 8 && aloneOpacity * 10 >= capturedOpacity * 9
        try verify(kept && sized && clear, "the shadow turned off after capture leaves the window alone, its corners as clear as one captured without it")
    }

    /// (a) A window clicked in area mode, with a rectangle drawn on it: captured live with its shadow, the rectangle over
    /// the same window pixels.
    private static func checkCaptureFlowClickedWindow(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared, saved = (shadow: settings.windowCaptureShadow, onRelease: settings.captureOnRelease)
        defer { settings.windowCaptureShadow = saved.shadow; settings.captureOnRelease = saved.onRelease }
        settings.windowCaptureShadow = true
        settings.captureOnRelease = false
        let frame = scene.frame, scale = scene.scale, screen = scene.screen
        scene.fixture.activate(options: []); try await pause()
        // The pointer, if the setting draws it, stays clear of the pixels compared below.
        postMouse(.mouseMoved, at: scene.aside); try await pause(0.1)
        let reference = try await capture(screen)
        let before = flowEntries()
        let canvas = try await flowOverlay(.area, "area mode window click", scene)
        try await flowClick(scene.center)
        try await wait("the clicked window is selected") { canvas.isSelectionLocked }
        try verify(canvas.selectionRect.size == frame.size, "a click in area mode selects the whole window")
        guard let panel = canvas.window else { throw failure("Missing overlay window") }
        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let from = NSPoint(x: frame.minX + 120, y: frame.minY + 260), to = NSPoint(x: frame.minX + 360, y: frame.minY + 420)
        canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                              characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15)!)
        canvas.mouseDown(with: event(.leftMouseDown, from))
        canvas.mouseDragged(with: event(.leftMouseDragged, to))
        canvas.mouseUp(with: event(.leftMouseUp, to))
        canvas.toolbarDidClickDone()
        let clicked = try await flowNewCapture(after: before, "clicked window capture")
        guard let image = clicked.baseCGImage, let body = WindowCapture.opaqueBody(of: image),
              let rectangle = clicked.annotations.first(where: { $0.tool == .rectangle }) else { throw failure("The clicked window capture lost its window or rectangle") }
        try? clicked.renderedPNG().write(to: scene.directory.appendingPathComponent("flow-clicked-window.png"))
        try verify(clicked.kind == .window && image.width > Int(frame.width * scale) + 8 && abs(body.width - frame.width * scale) <= 2,
                   "a window clicked in area mode is captured live with its shadow")
        // Annotations are in points from the bottom left; the window starts where its shadow ends.
        let offset = NSPoint(x: body.minX / scale, y: (CGFloat(image.height) - body.maxY) / scale)
        let start = NSPoint(x: rectangle.startPoint.x - offset.x, y: rectangle.startPoint.y - offset.y)
        let end = NSPoint(x: rectangle.endPoint.x - offset.x, y: rectangle.endPoint.y - offset.y)
        flow["clickedWindow"] = ["offset": "\(offset)", "rectangle": "\(start) – \(end)", "drawn": "\(NSPoint(x: from.x - frame.minX, y: from.y - frame.minY))"]
        try verify(abs(start.x - (from.x - frame.minX)) <= 1 && abs(start.y - (from.y - frame.minY)) <= 1
                   && abs(end.x - (to.x - frame.minX)) <= 1 && abs(end.y - (to.y - frame.minY)) <= 1,
                   "the rectangle moves with the window inside its shadow")
        let inside = NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
        let onScreen = flowPixel(reference, Int((inside.x - screen.frame.minX) * scale), Int((screen.frame.maxY - inside.y) * scale))
        let inCapture = flowPixel(image, Int((inside.x - frame.minX + offset.x) * scale), image.height - Int((inside.y - frame.minY + offset.y) * scale))
        flow["underRectangle"] = ["screen": onScreen, "capture": inCapture]
        try verify(flowClose(onScreen, inCapture, within: 20), "the rectangle covers the same window pixels as on screen")
    }

    /// (d) Capture on release: a drag captures without Return; ⌥ held at release keeps the selection.
    private static func checkCaptureFlowRelease(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared, coordinator = ScreenshotCoordinator.shared
        let saved = (onRelease: settings.captureOnRelease, area: settings.lastCaptureArea)
        defer { settings.captureOnRelease = saved.onRelease; settings.lastCaptureArea = saved.area }
        settings.captureOnRelease = true
        let region = flowRegion(scene)
        scene.fixture.activate(options: []); try await pause()
        var before = flowEntries()
        _ = try await flowOverlay(.area, "capture on release", scene)
        try await flowDrag(region)
        let released = try await flowNewCapture(after: before, "capture on release")
        guard let image = released.baseCGImage else { throw failure("Capture on release has no image") }
        flow["released"] = "\(image.width)×\(image.height)"
        try verify(!coordinator.isShowingOverlay && image.width == Int(region.width * scene.scale) && image.height == Int(region.height * scene.scale),
                   "with capture on release, releasing the mouse captures the area without Return")

        let canvas = try await flowOverlay(.area, "⌥ at release", scene)
        before = flowEntries()
        try await flowDrag(region, flags: .maskAlternate)
        try await pause(0.8)
        try verify(coordinator.canvasForDiagnostics === canvas && canvas.isSelectionLocked && flowEntries().subtracting(before).isEmpty,
                   "⌥ held at release keeps the selection to annotate")
        postKey(53)
        do { try await wait("Esc closes the held selection", seconds: 3) { !coordinator.isShowingOverlay } }
        catch { flow["escapeMissed"] = true; coordinator.closeOverlay() }
    }

    /// (e) Previous Area: an area captured, then captured again with no overlay: the same pixel rect.
    private static func checkCaptureFlowPreviousArea(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared, coordinator = ScreenshotCoordinator.shared
        let saved = (onRelease: settings.captureOnRelease, area: settings.lastCaptureArea)
        defer { settings.captureOnRelease = saved.onRelease; settings.lastCaptureArea = saved.area }
        settings.captureOnRelease = false
        let region = flowRegion(scene)
        scene.fixture.activate(options: []); try await pause()
        let first = try await flowCaptureArea(region, scene)
        guard let firstImage = first.baseCGImage else { throw failure("The area capture has no image") }
        let remembered = settings.lastCaptureArea
        flow["lastCaptureArea"] = remembered.map { NSStringFromRect($0) } ?? "none"
        try verify(remembered.map { abs($0.minX - region.minX) <= 0.5 && abs($0.minY - region.minY) <= 0.5 && abs($0.width - region.width) <= 0.5
                                    && abs($0.height - region.height) <= 0.5 } == true, "the area captured is remembered for Capture Previous Area")
        postMouse(.mouseMoved, at: scene.aside); try await pause(0.2)
        let before = flowEntries()
        coordinator.startPreviousArea(then: .copy)
        try await pause(0.1)
        try verify(!coordinator.isShowingOverlay, "Capture Previous Area opens no overlay")
        let again = try await flowNewCapture(after: before, "previous area")
        guard let image = again.baseCGImage else { throw failure("Previous area has no image") }
        try? CaptureDocument.png(from: image).write(to: scene.directory.appendingPathComponent("flow-previous-area.png"))
        let same = flowAgreement(image, firstImage)
        flow["previousArea"] = ["image": "\(image.width)×\(image.height)", "first": "\(firstImage.width)×\(firstImage.height)", "agreement": same]
        try verify(image.width == firstImage.width && image.height == firstImage.height && same >= 0.97,
                   "Capture Previous Area captures the same pixel rect again")
    }

    /// (f) Instant text: the rows' text is copied, with a notice, and the fixture stays in front.
    private static func checkCaptureFlowInstantText(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared, saved = settings.copiesTextAtOnce
        defer { settings.copiesTextAtOnce = saved }
        settings.copiesTextAtOnce = true
        let frame = scene.frame, fixture = scene.fixture
        NSPasteboard.general.clearContents()
        fixture.activate(options: []); try await pause()
        _ = try await flowOverlay(.text, "instant text", scene)
        try await flowDrag(NSRect(x: frame.minX + 30, y: frame.minY + 360, width: 640, height: 290))
        try await wait("recognized text copied", seconds: 15) { NSPasteboard.general.string(forType: .string) != nil }
        let text = NSPasteboard.general.string(forType: .string)?.lowercased() ?? ""
        let rows = (try NSRegularExpression(pattern: #"row\s*\d{3}"#)).numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
        try? await wait("the fixture in front", seconds: 2) { NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier }
        flow["instantText"] = ["text": text, "rows": rows, "frontmost": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none",
                               "toast": Toast.lastMessageForTesting ?? "none"]
        try verify(rows >= 2 && text.contains("token"), "instant text copies the fixture rows' text")
        try verify(Toast.lastMessageForTesting == L("Text Copied") && OCRWindowController.shared.window?.isVisible != true,
                   "instant text says so in a notice, without the Recognized Text window")
        try verify(NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier, "the app in front stays in front")
    }

    /// (c) Hover keys: ⌘C over a quick overlay card copies that card; once the pointer leaves, ⌘C isn't the overlay's.
    private static func checkCaptureFlowHoverKeys(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared, saved = (onRelease: settings.captureOnRelease, autoHide: settings.overlayAutoHide, area: settings.lastCaptureArea)
        let quickUI = QuickCapturePanel.shared
        var shownID: UUID?
        defer {
            if let shownID { quickUI.dismiss(shownID) }
            settings.captureOnRelease = saved.onRelease; settings.overlayAutoHide = saved.autoHide; settings.lastCaptureArea = saved.area
        }
        settings.captureOnRelease = false
        settings.overlayAutoHide = 0
        scene.fixture.activate(options: []); try await pause()
        let document = try await flowCaptureArea(flowRegion(scene), scene)
        quickUI.present(document, copied: false)
        shownID = document.id
        guard let quick = quickUI.window, let card = quick.contentView?.descendant("quick.drag") else { throw failure("Missing quick overlay card") }
        var lastFrame = NSRect.zero
        try await wait("quick overlay settles") { defer { lastFrame = quick.frame }; return quick.isVisible && quick.frame == lastFrame }
        try await pause(0.3)
        let onCard = quick.convertToScreen(card.convert(NSRect(x: card.bounds.midX, y: card.bounds.midY, width: 1, height: 1), to: nil)).origin
        postMouse(.mouseMoved, at: onCard)
        try await wait("hover keys while the pointer is over the card", seconds: 3) { !quickUI.hoverKeysForTesting.isEmpty }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString("marker", forType: .string)
        postKey(8, flags: .maskCommand)
        let rendered = try document.renderedPNG()
        try await wait("⌘C over the card copies it", seconds: 5) { isRendered(board.data(forType: .png), rendered) }
        try verify(true, "⌘C over a quick overlay card copies that capture")
        postMouse(.mouseMoved, at: scene.center)
        try await wait("hover keys off once the pointer leaves", seconds: 3) { quickUI.hoverKeysForTesting.isEmpty }
        board.clearContents()
        board.setString("marker", forType: .string)
        postKey(8, flags: .maskCommand)
        try await pause(0.8)
        flow["hoverKeysAfterLeaving"] = ["string": board.string(forType: .string) ?? "none", "png": board.data(forType: .png) != nil]
        try verify(board.string(forType: .string) == "marker" && board.data(forType: .png) == nil,
                   "after the pointer leaves, ⌘C goes to the app in front, not the overlay")
    }

    /// G2 extras: over a quick overlay card a real ⌘T shows its recognized text and a real ⌘B opens it at Beautify. A real
    /// ⌘⌫ asks first: Escape keeps the capture, Return deletes it, and either way the keyboard goes back to the app in front.
    private static func checkCaptureFlowOverlayKeys(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared, saved = (onRelease: settings.captureOnRelease, autoHide: settings.overlayAutoHide, area: settings.lastCaptureArea)
        let quickUI = QuickCapturePanel.shared, ocr = OCRWindowController.shared
        var shownID: UUID?
        func editors() -> [ProjectEditorController] { NSApp.windows.compactMap { $0.windowController as? ProjectEditorController } }
        let editorsBefore = editors()
        defer {
            // A card left on the stack goes, and the question on it with it.
            if let shownID, quickUI.itemIDsForTesting.contains(shownID) { quickUI.dismiss(shownID) }
            if ocr.window?.isVisible == true { ocr.close() }
            for editor in editors() where !editorsBefore.contains(where: { $0 === editor }) { editor.close() }
            settings.captureOnRelease = saved.onRelease; settings.overlayAutoHide = saved.autoHide; settings.lastCaptureArea = saved.area
        }
        settings.captureOnRelease = false
        settings.overlayAutoHide = 0
        scene.fixture.activate(options: []); try await pause()
        let document = try await flowCaptureArea(flowRegion(scene), scene)
        func showCard(_ shown: CaptureDocument? = nil) async throws {
            let shown = shown ?? document
            quickUI.present(shown, copied: false)
            shownID = shown.id
            scene.fixture.activate(options: [])
            guard let quick = quickUI.window, let card = quick.contentView?.descendant("quick.drag") else { throw failure("Missing quick overlay card") }
            var lastFrame = NSRect.zero
            try await wait("quick overlay settles") { defer { lastFrame = quick.frame }; return quick.isVisible && quick.frame == lastFrame }
            try await pause(0.3)
            let onCard = quick.convertToScreen(card.convert(NSRect(x: card.bounds.midX, y: card.bounds.midY, width: 1, height: 1), to: nil)).origin
            postMouse(.mouseMoved, at: onCard)
            do {
                try await wait("the fixture in front and the hover keys on", seconds: 3) {
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == scene.fixture.processIdentifier && !quickUI.hoverKeysForTesting.isEmpty
                }
            } catch {
                // Which half failed: the app in front, a NeatShot window keeping the keys, or the hover.
                flow["overlayKeysHover"] = ["fixtureInFront": NSWorkspace.shared.frontmostApplication?.processIdentifier == scene.fixture.processIdentifier,
                                            "active": NSApp.isActive, "keyWindow": NSApp.keyWindow.map { "\(type(of: $0)) \($0.title)" } ?? "",
                                            "hovered": quickUI.isHoveredForTesting, "pointerOnStack": quick.frame.contains(NSEvent.mouseLocation)]
                throw error
            }
        }
        func fixtureInFront() -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == scene.fixture.processIdentifier }

        try await showCard()
        postKey(17, flags: .maskCommand)
        try await wait("⌘T shows the recognized text", seconds: 10) { ocr.window?.isVisible == true && [.done, .empty].contains(ocr.state) }
        flow["overlayKeysOCR"] = ocr.window?.title ?? ""
        try verify(ocr.window?.title == L("Recognized Text · %@", document.title) && quickUI.itemIDsForTesting.contains(document.id),
                   "a real ⌘T over a quick overlay card shows that capture's recognized text, and the card stays")
        ocr.close()

        try await showCard()
        postKey(11, flags: .maskCommand)
        try await wait("⌘B opens the editor", seconds: 8) { editors().contains { $0.canvas.document.id == document.id } }
        let editor = editors().first { $0.canvas.document.id == document.id }
        try verify(editor?.inspectorTab == .beautify && !quickUI.itemIDsForTesting.contains(document.id),
                   "a real ⌘B over a quick overlay card opens it in the editor at Beautify, and the card leaves")
        editor?.close()
        try await wait("the editor closes") { editor?.window?.isVisible != true }

        // The card comes back under the pointer that pressed ⌘B, which doesn't move: hovered again all the same.
        try await showCard()
        // ⌘⌫ asks on the card: nothing modal, and the app in front keeps the keyboard.
        func ask(_ label: String) async throws {
            postKey(51, flags: .maskCommand)
            try await wait(label, seconds: 5) { quickUI.deleteQuestionForTesting?.id == document.id }
            try await pause(0.2)
        }
        try await ask("⌘⌫ asks on the card")
        try verify(NSApp.modalWindow == nil && fixtureInFront() && quickUI.deleteQuestionForTesting?.title == L("Delete this screenshot?"),
                   "a real ⌘⌫ over a quick overlay card asks on the card, with nothing modal and the app in front still in front")
        postKey(53)
        try await wait("Escape keeps it", seconds: 5) { quickUI.deleteQuestionForTesting == nil }
        try verify(CaptureStore.shared.entry(document.id) != nil && quickUI.itemIDsForTesting.contains(document.id) && fixtureInFront(),
                   "a real Esc keeps the capture")
        try await ask("⌘⌫ asks again")
        guard let quick = quickUI.window, let cancel = quick.contentView?.descendant("quick.deleteQuestion.cancel") else { throw failure("Missing the question's Cancel") }
        let onCancel = quick.convertToScreen(cancel.convert(NSRect(x: cancel.bounds.midX, y: cancel.bounds.midY, width: 1, height: 1), to: nil)).origin
        postMouse(.mouseMoved, at: onCancel); try await pause(0.1)
        postMouse(.leftMouseDown, at: onCancel); try await pause(0.05)
        postMouse(.leftMouseUp, at: onCancel)
        try await wait("Cancel keeps it", seconds: 5) { quickUI.deleteQuestionForTesting == nil }
        try verify(CaptureStore.shared.entry(document.id) != nil && fixtureInFront(), "a real click on Cancel keeps it, and doesn't bring NeatShot forward")
        try await ask("⌘⌫ asks a third time")
        postKey(36)
        do {
            try await wait("Return deletes the capture", seconds: 5) { CaptureStore.shared.entry(document.id) == nil && !quickUI.itemIDsForTesting.contains(document.id) }
        } catch {
            flow["overlayKeysDelete"] = ["question": quickUI.deleteQuestionForTesting != nil, "entry": CaptureStore.shared.entry(document.id) != nil,
                                         "hoverKeys": quickUI.hoverKeysForTesting.map(\.displayString)]
            throw error
        }
        try verify(fixtureInFront(), "and a real Return deletes it from the stack and history, with the app in front still in front")

        // Another capture: ⌘⌫ a second time deletes too.
        let second = try await flowCaptureArea(flowRegion(scene), scene)
        try await showCard(second)
        postKey(51, flags: .maskCommand)
        try await wait("⌘⌫ asks about the second capture", seconds: 5) { quickUI.deleteQuestionForTesting?.id == second.id }
        try await pause(0.2)
        postKey(51, flags: .maskCommand)
        do {
            try await wait("⌘⌫ again deletes the capture", seconds: 5) { CaptureStore.shared.entry(second.id) == nil && !quickUI.itemIDsForTesting.contains(second.id) }
        } catch {
            flow["overlayKeysDeleteAgain"] = ["question": quickUI.deleteQuestionForTesting != nil, "entry": CaptureStore.shared.entry(second.id) != nil]
            throw error
        }
        try verify(fixtureInFront(), "a real ⌘⌫ a second time deletes another capture too, with the app in front still in front")
    }

    /// G23: with Ask for a name on and {counter} in the template, a real ⌘S in the overlay asks in a panel that takes the
    /// keyboard without NeatShot coming forward, the template's name selected. A name typed with real keys is the file's
    /// and keeps the number; Return on the suggestion uses it up; Escape saves no file and keeps the capture in history;
    /// ⌘D discards it, from history and the quick overlay. The keyboard goes back to the app in front each time.
    private static func checkCaptureFlowAskName(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared, defaults = settings.defaults
        let saved = (ask: settings.asksForFileName, template: defaults.object(forKey: "ENShot.FilenameTemplate"), folder: defaults.object(forKey: "ENShot.SaveFolder"),
                     counter: defaults.object(forKey: "ENShot.FileCounter"), onRelease: settings.captureOnRelease, area: settings.lastCaptureArea)
        let folder = scene.directory.appendingPathComponent("ask-name-" + UUID().uuidString, isDirectory: true)
        let prompt = FileNamePrompt.shared
        defer {
            // A question left open is answered Cancel.
            prompt.panelForTesting?.cancelOperation(nil)
            settings.asksForFileName = saved.ask
            for (key, value) in [("ENShot.FilenameTemplate", saved.template), ("ENShot.SaveFolder", saved.folder), ("ENShot.FileCounter", saved.counter)] {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
            settings.captureOnRelease = saved.onRelease; settings.lastCaptureArea = saved.area
            try? FileManager.default.removeItem(at: folder)
        }
        settings.saveFolder = folder
        settings.filenameTemplate = "Runtime {counter}"
        settings.nextFileCounter = 41
        settings.asksForFileName = true
        settings.captureOnRelease = false
        scene.fixture.activate(options: []); try await pause()
        func files() -> Set<String> { Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }) }
        func fixtureInFront() -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == scene.fixture.processIdentifier }
        /// ⌘S on an area selected with real input; the field of the question it asks.
        func save(_ label: String) async throws -> NSTextField? {
            let before = flowEntries()
            let canvas = try await flowOverlay(.area, label, scene)
            try await flowDrag(flowRegion(scene))
            try await wait("the area is selected for " + label) { canvas.isSelectionLocked }
            try await pause(0.2)
            postKey(1, flags: .maskCommand)
            do {
                try await wait(label + " asks for a name", seconds: 8) { prompt.panelForTesting?.isKeyWindow == true }
            } catch {
                // Before the cleanup cancels it: whether ⌘S saved the capture, and where the question is.
                // Typed one at a time: one mixed expression made the type checker slow.
                let panel = prompt.panelForTesting
                let captured: Bool = !flowEntries().subtracting(before).isEmpty
                let visible: Bool = panel?.isVisible ?? false, key: Bool = panel?.isKeyWindow ?? false
                let onScreen: Bool = panel?.occlusionState.contains(.visible) ?? false
                let frame: String = panel.map { NSStringFromRect($0.frame) } ?? "none"
                let keyWindow: String = NSApp.keyWindow?.title ?? "none"
                let front: String = NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"
                let overlay: Bool = ScreenshotCoordinator.shared.isShowingOverlay
                flow["askNamePrompt"] = "\(label): captured \(captured), panel \(panel != nil), visible \(visible), key \(key), on screen \(onScreen), "
                    + "frame \(frame), active \(NSApp.isActive), key window \(keyWindow), front \(front), overlay \(overlay)"
                throw error
            }
            try await pause(0.3)
            return prompt.fieldForTesting
        }

        let typed = try await save("a typed name")
        let editor = typed?.currentEditor()
        try verify(typed?.stringValue == "Runtime 41" && editor?.selectedRange == NSRange(location: 0, length: 10) && NSApp.modalWindow == nil
                   && fixtureInFront(), "a real ⌘S asks for the name, \"Runtime 41\" selected, with nothing modal and the app in front still in front")
        for key: CGKeyCode in [0, 1, 40] { postKey(key); try await pause(0.05) }
        postKey(36)
        try await wait("the typed name saved") { files().contains("ask.png") }
        try await wait("the keyboard goes back to the fixture", seconds: 3) { fixtureInFront() }
        try verify(settings.nextFileCounter == 41, "a name typed with real keys and Return is the file's, and the number stays for the next one")

        _ = try await save("the suggested name")
        postKey(36)
        try await wait("the suggested name saved") { files().contains("Runtime 41.png") }
        try verify(settings.nextFileCounter == 42, "Return on the suggestion saves \"Runtime 41\" and uses the number up")

        let before = flowEntries(), savedFiles = files()
        _ = try await save("a cancelled save")
        postKey(53)
        try await wait("Escape answers Cancel", seconds: 5) { prompt.panelForTesting == nil }
        let kept = try await flowNewCapture(after: before, "a cancelled save")
        try await wait("the keyboard goes back to the fixture", seconds: 3) { fixtureInFront() }
        flow["askName"] = ["files": files().sorted(), "counter": settings.nextFileCounter]
        try verify(files() == savedFiles && settings.nextFileCounter == 42 && CaptureStore.shared.entry(kept.id) != nil,
                   "Escape saves no file and keeps the capture in history, and the number")

        let beforeDiscard = flowEntries()
        _ = try await save("a discarded capture")
        let offered = prompt.discardForTesting != nil
        let discarded = try await flowNewCapture(after: beforeDiscard, "a discarded capture")
        postKey(2, flags: .maskCommand)
        try await wait("⌘D answers Discard", seconds: 5) { prompt.panelForTesting == nil }
        try await wait("the discarded capture leaves History and the quick overlay", seconds: 5) {
            CaptureStore.shared.entry(discarded.id) == nil && !QuickCapturePanel.shared.itemIDsForTesting.contains(discarded.id)
        }
        try await wait("the keyboard goes back to the fixture", seconds: 3) { fixtureInFront() }
        try verify(offered && files() == savedFiles && settings.nextFileCounter == 42,
                   "a real ⌘D answers Discard: no file, the capture leaves History and the quick overlay, and the number stays")
    }

    /// G9: with Settings' automatic Beautify on, a real ⇧Return and a real ⇧-click on Done deliver the capture without
    /// it, and a plain Return still applies it.
    private static func checkCaptureFlowShiftDone(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared
        let saved = (auto: settings.autoApplyBeautify, onRelease: settings.captureOnRelease, area: settings.lastCaptureArea)
        defer { settings.autoApplyBeautify = saved.auto; settings.captureOnRelease = saved.onRelease; settings.lastCaptureArea = saved.area }
        settings.autoApplyBeautify = true
        settings.captureOnRelease = false
        scene.fixture.activate(options: []); try await pause()
        func capture(_ label: String, finish: (ScreenshotCanvasView) async throws -> Void) async throws -> CaptureDocument {
            let before = flowEntries()
            let canvas = try await flowOverlay(.area, label, scene)
            try await flowDrag(flowRegion(scene))
            try await wait("the area is selected for " + label) { canvas.isSelectionLocked }
            try await pause(0.2)
            try await finish(canvas)
            return try await flowNewCapture(after: before, label)
        }
        let shiftReturn = try await capture("⇧Return") { _ in postKey(36, flags: .maskShift) }
        let shiftClick = try await capture("a ⇧-click on Done") { canvas in
            guard let done = canvas.toolbar.allSubviews.first(where: { $0.identifier?.rawValue == "overlay.done" }), let window = canvas.window else {
                throw failure("Missing the overlay's Done")
            }
            let point = window.convertPoint(toScreen: done.convert(NSPoint(x: done.bounds.midX, y: done.bounds.midY), to: nil))
            postMouse(.mouseMoved, at: point); try await pause(0.15)
            postMouse(.leftMouseDown, at: point, flags: .maskShift); try await pause(0.05)
            postMouse(.leftMouseUp, at: point, flags: .maskShift)
        }
        let plain = try await capture("Return") { _ in postKey(36) }
        flow["shiftDone"] = ["shiftReturn": shiftReturn.beautify != nil, "shiftClick": shiftClick.beautify != nil, "plain": plain.beautify != nil]
        try verify(shiftReturn.beautify == nil && shiftClick.beautify == nil && plain.beautify != nil,
                   "with automatic Beautify on, a real ⇧Return and ⇧-click on Done leave it out of that capture; plain Return applies it")
    }

    /// G15: the mode bar's Size list takes a real click, the ratio picked there shapes a real drag, and with an exact size a
    /// real click puts it around the pointer (over a window, which it doesn't pick) and Return captures it.
    private static func checkCaptureFlowSizePresets(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared
        let saved = (preset: settings.selectionPreset, custom: settings.customSelectionSizes, onRelease: settings.captureOnRelease, area: settings.lastCaptureArea)
        defer {
            settings.selectionPreset = saved.preset; settings.customSelectionSizes = saved.custom
            settings.captureOnRelease = saved.onRelease; settings.lastCaptureArea = saved.area
        }
        settings.selectionPreset = .free
        settings.captureOnRelease = false
        scene.fixture.activate(options: []); try await pause()
        let canvas = try await flowOverlay(.area, "size presets", scene)
        try await click("overlay.size", in: canvas.window)
        try await wait("the size list opens", seconds: 3) { canvas.descendant("overlay.sizeMenu") != nil }
        try await click("overlay.size.ratio.wide", in: canvas.window)
        try await wait("16:9 is chosen", seconds: 3) { canvas.selectionPreset == .ratio(.wide) }
        try verify(settings.selectionPreset == .ratio(.wide) && canvas.descendant("overlay.sizeMenu") == nil, "a real click in the Size list chooses 16:9")
        try await flowDrag(flowRegion(scene))
        try await wait("the 16:9 area is selected") { canvas.isSelectionLocked }
        let shaped = canvas.selectionRect
        flow["sizePresetRatio"] = "\(shaped.size)"
        try verify(abs(shaped.width / shaped.height - 16.0 / 9) < 0.02, "a real drag takes the chosen 16:9 shape")
        ScreenshotCoordinator.shared.closeOverlay()

        settings.selectionPreset = .size(width: 320, height: 200)
        let before = flowEntries()
        let exact = try await flowOverlay(.area, "exact size", scene)
        try await flowClick(scene.center)
        try await wait("the exact size is placed") { exact.isSelectionLocked }
        let placed = exact.selectionRect, center = NSPoint(x: scene.center.x - scene.screen.frame.minX, y: scene.center.y - scene.screen.frame.minY)
        flow["sizePresetPlaced"] = NSStringFromRect(placed)
        try verify(placed.size == NSSize(width: 320, height: 200) && abs(placed.midX - center.x) <= 1 && abs(placed.midY - center.y) <= 1,
                   "a real click puts the exact size around the pointer instead of picking the window")
        postKey(36)
        let captured = try await flowNewCapture(after: before, "exact size capture")
        guard let image = captured.baseCGImage else { throw failure("The exact size capture has no image") }
        flow["sizePresetExact"] = "\(image.width)×\(image.height)"
        try verify(image.width == Int(320 * scene.scale) && image.height == Int(200 * scene.scale) && captured.kind == .area,
                   "Return captures the exact size, in the display's pixels")
    }

    /// G27: History with real keys. Space shows the selected capture in Quick Look, → moves History's selection under it
    /// and Quick Look follows, Space closes it, and ⌘C copies the selection.
    private static func checkCaptureFlowHistoryKeys(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared, saved = (onRelease: settings.captureOnRelease, area: settings.lastCaptureArea)
        settings.captureOnRelease = false
        scene.fixture.activate(options: []); try await pause()
        _ = try await flowCaptureArea(flowRegion(scene), scene)
        let newest = try await flowCaptureArea(NSRect(x: scene.frame.minX + 60, y: scene.frame.minY + 80, width: 300, height: 200), scene)
        settings.captureOnRelease = saved.onRelease; settings.lastCaptureArea = saved.area
        let main = MainWindowController.shared, library = main.library, store = CaptureStore.shared
        let mode = library.viewMode
        defer {
            QLPreviewPanel.shared()?.orderOut(nil)
            library.setViewMode(mode)
            main.window?.orderOut(nil)
        }
        main.show(.library)
        main.window?.setContentSize(NSSize(width: 1080, height: 700))
        main.window?.center()
        NSApp.activate(ignoringOtherApps: true)
        main.window?.makeKeyAndOrderFront(nil)
        library.setViewMode(.grid)
        try await wait("History lists the new capture") { library.visibleEntries.first?.id == newest.id }
        let order = library.visibleEntries.map(\.id)
        guard order.count >= 2 else { throw failure("History shows fewer than two captures") }
        library.setSelection([newest.id])
        main.window?.makeFirstResponder(library.collectionView)
        try await pause(0.3)

        postKey(49)
        guard let panel = QLPreviewPanel.shared() else { throw failure("Quick Look is unavailable") }
        try await wait("Space opens Quick Look", seconds: 5) { panel.isVisible && panel.currentPreviewItem?.previewItemURL == store.fileURL(newest.id) }
        try verify((panel.currentController as AnyObject?) === library, "a real Space in History shows the selected capture in Quick Look")
        try await pause(0.3)
        postKey(124)
        do {
            try await wait("→ moves the selection under Quick Look", seconds: 3) {
                library.selectedIDs == [order[1]] && panel.currentPreviewItem?.previewItemURL == store.fileURL(order[1])
            }
        } catch {
            flow["historyKeys"] = ["selected": library.selectedIDs.map(\.uuidString), "shown": panel.currentPreviewItem?.previewItemURL?.lastPathComponent ?? "none"]
            throw error
        }
        try verify(true, "→ under Quick Look moves History's selection, and Quick Look shows it")
        postKey(49)
        try await wait("Space closes Quick Look", seconds: 5) { !panel.isVisible }
        try verify(!library.isShowingQuickLook, "a real Space closes Quick Look again")

        main.window?.makeKeyAndOrderFront(nil)
        main.window?.makeFirstResponder(library.collectionView)
        let board = NSPasteboard.general
        board.clearContents()
        board.setString("marker", forType: .string)
        try await pause(0.2)
        postKey(8, flags: .maskCommand)
        func pixels(_ data: Data?) -> NSSize? { data.flatMap(NSBitmapImageRep.init(data:)).map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) } }
        let expected = pixels(try? Data(contentsOf: store.fileURL(order[1])))
        try await wait("⌘C copies the selection", seconds: 5) { expected != nil && pixels(board.data(forType: .png)) == expected }
        try verify(true, "a real ⌘C in History copies the selected capture")
    }

    /// G26: with Freeze the screen while selecting off, the overlay opens live and takes the keyboard; a real drag and
    /// Return capture the fixture's corner after the overlay steps aside. Its window is drawn active there, as in a
    /// frozen capture of the same corner: the close button's red is in both.
    private static func checkCaptureFlowLiveOverlay(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared, coordinator = ScreenshotCoordinator.shared
        let saved = (freeze: settings.freezesScreenWhileSelecting, onRelease: settings.captureOnRelease, area: settings.lastCaptureArea)
        defer {
            settings.freezesScreenWhileSelecting = saved.freeze; settings.captureOnRelease = saved.onRelease; settings.lastCaptureArea = saved.area
        }
        settings.captureOnRelease = false
        // The fixture window's top left corner, with its title bar.
        let corner = NSRect(x: scene.frame.minX, y: scene.frame.maxY - 160, width: 240, height: 160)
        /// Strongly red pixels in the top 40 points: the close button of a window drawn active.
        func redPixels(_ image: CGImage?) -> Int {
            guard let image else { return 0 }
            let width = image.width, height = min(image.height, Int(40 * scene.scale))
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(image, in: CGRect(x: 0, y: height - image.height, width: width, height: image.height))
            }
            return stride(from: 0, to: bytes.count, by: 4).filter { bytes[$0] > 190 && bytes[$0 + 1] < 120 && bytes[$0 + 2] < 120 }.count
        }
        settings.freezesScreenWhileSelecting = true
        scene.fixture.activate(options: []); try await pause()
        let frozen = try await flowCaptureArea(corner, scene)

        settings.freezesScreenWhileSelecting = false
        scene.fixture.activate(options: []); try await pause()
        let before = flowEntries()
        postMouse(.mouseMoved, at: scene.center)
        try await wait("ready for the live overlay") { !coordinator.isCapturing && !coordinator.isShowingOverlay }
        let covering = flowWindowsCovering(scene)
        guard covering.isEmpty else { throw failure("Another app's window covers the fixture: " + covering.joined(separator: "; ")) }
        coordinator.start(.area, then: .copy)
        try await wait("the live overlay takes the keyboard", seconds: 5) {
            coordinator.canvasForDiagnostics.map { $0.isLive && $0.isAwaitingScreenImage && $0.window?.isKeyWindow == true } == true
        }
        try await pause(0.3)
        try await flowDrag(corner)
        try await wait("the area is selected") { coordinator.canvasForDiagnostics?.isSelectionLocked == true }
        try verify(coordinator.canvasForDiagnostics?.isAwaitingScreenImage == true, "a live overlay takes a selection without freezing the screen")
        postKey(36)
        let live = try await flowNewCapture(after: before, "live capture")
        let red = (live: redPixels(live.baseCGImage), frozen: redPixels(frozen.baseCGImage))
        flow["liveOverlay"] = ["redLive": red.live, "redFrozen": red.frozen, "size": [live.logicalSize.width, live.logicalSize.height]]
        try verify(live.logicalSize == frozen.logicalSize && abs(live.logicalSize.width - corner.width) < 1,
                   "Return in a live overlay captures the selected area of the screen as it is then")
        // No red to compare when the fixture's buttons aren't in the corner; the size check above still holds.
        if red.frozen > 0 {
            try verify(Double(red.live) >= Double(red.frozen) * 0.5, "the window under a live overlay is captured drawn active, as in a frozen capture")
        }
    }

    /// G19: a two-finger swipe toward the screen edge, as a trackpad sends it (scroll phases, then momentum), closes a
    /// quick overlay card; a short slow one first springs it back.
    private static func checkCaptureFlowSwipe(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared, saved = (onRelease: settings.captureOnRelease, autoHide: settings.overlayAutoHide, area: settings.lastCaptureArea)
        let quickUI = QuickCapturePanel.shared
        var shownID: UUID?
        defer {
            if let shownID, quickUI.itemIDsForTesting.contains(shownID) { quickUI.dismiss(shownID) }
            settings.captureOnRelease = saved.onRelease; settings.overlayAutoHide = saved.autoHide; settings.lastCaptureArea = saved.area
        }
        settings.captureOnRelease = false
        settings.overlayAutoHide = 0
        scene.fixture.activate(options: []); try await pause()
        let document = try await flowCaptureArea(flowRegion(scene), scene)
        quickUI.present(document, copied: false)
        shownID = document.id
        guard let quick = quickUI.window, let card = quick.contentView?.descendant("quick.drag") else { throw failure("Missing quick overlay card") }
        var lastFrame = NSRect.zero
        try await wait("quick overlay settles") { defer { lastFrame = quick.frame }; return quick.isVisible && quick.frame == lastFrame }
        try await pause(0.3)
        let onCard = quick.convertToScreen(card.convert(NSRect(x: card.bounds.midX, y: card.bounds.midY, width: 1, height: 1), to: nil)).origin
        postMouse(.mouseMoved, at: onCard)
        try await pause(0.2)
        // Without natural scrolling a finger moving toward the right edge scrolls left: a negative delta.
        let toward: CGFloat = settings.overlayCorner.isRight ? -1 : 1
        func scroll(_ phase: Int64, _ delta: CGFloat = 0, momentum: Int64 = 0) {
            let top = NSScreen.screens.first!.frame.height
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: Int32(delta * toward), wheel3: 0)
            event?.location = CGPoint(x: onCard.x, y: top - onCard.y)
            event?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event?.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            event?.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            event?.post(tap: .cghidEventTap)
        }
        var offsets: [CGFloat] = []
        scroll(1, 4)
        for _ in 0..<3 { try await pause(0.12); scroll(2, 12); try await pause(0.02); offsets.append(quickUI.swipeOffsetForTesting ?? 0) }
        try await pause(0.15); scroll(4)
        do {
            try await wait("a slow, short swipe moves the card and springs it back", seconds: 3) {
                (offsets.last ?? 0) * -toward > 0 && quickUI.swipeOffsetForTesting == nil && quickUI.itemIDsForTesting.first == document.id
            }
        } catch {
            flow["swipe"] = ["offsets": offsets.map { Double($0) }]
            throw error
        }
        try verify(true, "a real slow swipe moves the quick overlay card with the fingers and springs it back")

        try await pause(0.4)
        scroll(1, 4)
        for _ in 0..<3 { try await pause(0.012); scroll(2, 30) }
        try await pause(0.012); scroll(4)
        for step in [Int64(1), 2, 2, 3] { try await pause(0.016); scroll(0, step == 3 ? 0 : 20, momentum: step) }
        do {
            try await wait("a flick closes the card", seconds: 3) { !quickUI.itemIDsForTesting.contains(document.id) }
        } catch {
            flow["swipe"] = ["offsets": offsets.map { Double($0) }, "items": quickUI.itemIDsForTesting.count]
            throw error
        }
        try verify(quickUI.canRestore, "a real flick toward the screen edge closes the quick overlay card, and it can be restored")
    }

    /// G28: Hide All Pins takes a pin off the screen (the window server lists it no more) and Show All Pins puts it
    /// back; then a real middle click on the pin closes it. Pins that were hidden before are hidden again.
    private static func checkCaptureFlowPins(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let manager = PinManager.shared, wasHidden = manager.pinsHidden
        let image = NSImage(size: NSSize(width: 240, height: 160), flipped: false) { rect in
            NSColor.systemTeal.setFill(); rect.fill(); return true
        }
        let pin = manager.pin(image: image, screenRect: NSRect(x: scene.center.x - 120, y: scene.center.y - 80, width: 240, height: 160))
        defer {
            if manager.controllers.contains(where: { $0 === pin }) { pin.closePin() }
            if wasHidden { manager.setHidden(true) }
        }
        let number = pin.window?.windowNumber ?? 0
        func onScreen() -> Bool {
            ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []).contains { ($0[kCGWindowNumber as String] as? Int) == number }
        }
        try await wait("the pin is on screen", seconds: 3) { onScreen() }
        manager.setHidden(true)
        try await wait("Hide All Pins takes the pin off screen", seconds: 3) { !onScreen() }
        manager.setHidden(false)
        try await wait("Show All Pins puts it back", seconds: 3) { onScreen() }
        try verify(true, "Hide All Pins takes pins off the screen and Show All Pins brings them back")

        func middle(_ type: CGEventType, at point: NSPoint) {
            let top = NSScreen.screens.first!.frame.height
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: point.x, y: top - point.y), mouseButton: .center)?
                .post(tap: .cghidEventTap)
        }
        try await pause(0.3)
        postMouse(.mouseMoved, at: scene.center); try await pause(0.15)
        middle(.otherMouseDown, at: scene.center); try await pause(0.04); middle(.otherMouseUp, at: scene.center)
        do {
            try await wait("a middle click closes the pin", seconds: 3) { !manager.controllers.contains { $0 === pin } }
        } catch {
            flow["pins"] = ["windowsUnderPointer": flowWindowList()]
            throw error
        }
        try verify(true, "a real middle click closes a pin")
    }

    /// Item 6: desktop icons left out of a full-screen capture, with a file put on the Desktop for it and removed again.
    /// G11: desktop widgets go with them.
    private static func checkCaptureFlowDesktopIcons(_ scene: FlowScene, _ flow: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared, coordinator = ScreenshotCoordinator.shared, saved = settings.hidesDesktopIconsInScreenshots
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        let iconFile = desktop.appendingPathComponent("Desktop Icon Check.txt")
        defer {
            settings.hidesDesktopIconsInScreenshots = saved
            try? FileManager.default.removeItem(at: iconFile)
        }
        try "NeatShot runtime check".write(to: iconFile, atomically: true, encoding: .utf8)
        try await pause(2)
        func fullScreen(_ label: String) async throws -> (text: String, image: CGImage) {
            postMouse(.mouseMoved, at: scene.aside)
            try await wait("ready for " + label) { !coordinator.isCapturing && !coordinator.isShowingOverlay }
            let before = flowEntries()
            coordinator.start(.fullscreen, then: .copy)
            let document = try await flowNewCapture(after: before, label)
            guard let image = document.baseCGImage else { throw failure(label + " has no image") }
            let started = Date()
            do {
                let text = try CaptureRecognition.recognize(image).text.lowercased()
                flow["desktopIconsReading"] = (flow["desktopIconsReading"] as? [String] ?? []) + [String(format: "%@: %.0f ms", label, Date().timeIntervalSince(started) * 1000)]
                return (text, image)
            } catch {
                // Kept to read again by hand: what couldn't be read, and how long it took to give up.
                try? CaptureDocument.png(from: image).write(to: scene.directory.appendingPathComponent("flow-desktop-unread.png"))
                flow["desktopIconsUnread"] = String(format: "%@: %d × %d, %.0f ms", label, image.width, image.height, Date().timeIntervalSince(started) * 1000)
                throw error
            }
        }
        settings.hidesDesktopIconsInScreenshots = false
        let shownCapture = try await fullScreen("full screen with desktop icons")
        settings.hidesDesktopIconsInScreenshots = true
        let hiddenCapture = try await fullScreen("full screen without desktop icons")
        let withIcons = shownCapture.text, withoutIcons = hiddenCapture.text
        // Finder may wrap the label after "Icon".
        func showsIcon(_ text: String) -> Bool { text.range(of: #"icon\s+check"#, options: .regularExpression) != nil }
        let shown = showsIcon(withIcons)
        flow["desktopIcons"] = ["iconVisible": shown, "hiddenStillShows": showsIcon(withoutIcons), "fixtureKept": withoutIcons.contains("row")]
        if shown {
            try verify(!showsIcon(withoutIcons) && withoutIcons.contains("row"),
                       "hiding desktop icons leaves them out of a full-screen capture and keeps the windows")
        } else {
            // Finder doesn't show desktop items here (turned off, or covered): nothing to compare.
            flow["desktopIconsSkipped"] = "the new file's icon wasn't in the full-screen capture"
        }

        // Widgets: Notification Center's windows below the normal ones. Each is listed as hidden, and where one isn't
        // under a window, the capture without it shows something else there.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let widgets = content.windows.filter { $0.owningApplication?.bundleIdentifier == "com.apple.notificationcenterui" && $0.windowLayer < 0 }
        let hidden = Set(ScreenCaptureSource.excludedWindows(content.windows, ids: [], hidesDesktopIcons: true).map(\.windowID))
        let screenTop = ScreenGeometry.flipped(scene.screen.frame, primaryHeight: ScreenGeometry.primaryHeight)
        let windowsAbove = content.windows.filter { $0.windowLayer >= 0 && $0.isOnScreen && $0.owningApplication?.bundleIdentifier != "com.apple.notificationcenterui" }
        /// The mean change of each color, 0…255, over a grid in `frame` (global points, from the top left) between the captures.
        func change(in frame: CGRect) -> Int {
            let scale = CGFloat(shownCapture.image.width) / max(1, scene.screen.frame.width)
            let local = frame.offsetBy(dx: -screenTop.minX, dy: -screenTop.minY)
            var total = 0
            for i in 0..<12 {
                for j in 0..<12 {
                    let x = Int((local.minX + local.width * (CGFloat(i) + 0.5) / 12) * scale)
                    let y = Int((local.minY + local.height * (CGFloat(j) + 0.5) / 12) * scale)
                    let a = flowPixel(shownCapture.image, x, y), b = flowPixel(hiddenCapture.image, x, y)
                    total += abs(a[0] - b[0]) + abs(a[1] - b[1]) + abs(a[2] - b[2])
                }
            }
            return total / (12 * 12 * 3)
        }
        let clear = widgets.filter { widget in screenTop.contains(widget.frame) && !windowsAbove.contains { $0.frame.intersects(widget.frame) } }
        let changes = clear.map { change(in: $0.frame) }
        let hiddenCount = widgets.filter { hidden.contains($0.windowID) }.count
        flow["desktopWidgets"] = ["listed": widgets.count, "hidden": hiddenCount, "uncovered": clear.count, "change": changes]
        try verify(hiddenCount == widgets.count && changes.allSatisfy { $0 >= 6 },
                   "desktop widgets are left out of a full-screen capture along with the icons")
    }

    // MARK: Helpers

    private static let flowFixtureTitle = "ENShot Acceptance Fixture"

    /// A window as the window server lists it, its bounds with a top-left origin.
    private typealias FlowWindow = (pid: pid_t, number: CGWindowID, layer: Int, alpha: Double, owner: String, name: String, bounds: CGRect)

    /// The window server's on-screen windows, front to back, with their bounds in its coordinates (top-left origin).
    private static func flowWindows() -> [FlowWindow] {
        ((CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []).compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let dictionary = info[kCGWindowBounds as String] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: dictionary) else { return nil }
            return (pid, number, info[kCGWindowLayer as String] as? Int ?? 0, info[kCGWindowAlpha as String] as? Double ?? 1,
                    info[kCGWindowOwnerName as String] as? String ?? "?", info[kCGWindowName as String] as? String ?? "", bounds)
        }
    }

    /// The fixture's main window (`frame` with a bottom-left origin): its normal window with the fixture's title, or its
    /// largest normal window when titles can't be read.
    private static func flowFixtureWindow(_ fixture: NSRunningApplication) -> (number: CGWindowID, frame: NSRect)? {
        let windows = flowWindows().filter { $0.pid == fixture.processIdentifier && $0.layer == 0 }
        guard let main = windows.first(where: { $0.name == flowFixtureTitle }) ?? windows.max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height })
        else { return nil }
        let top = NSScreen.screens.first?.frame.height ?? 0
        return (main.number, NSRect(x: main.bounds.minX, y: top - main.bounds.maxY, width: main.bounds.width, height: main.bounds.height))
    }

    /// The fixture's window frame once it has stayed put for half a second.
    private static func flowSettledFrame(of fixture: NSRunningApplication) async throws -> NSRect {
        var last: NSRect?, steady = 0
        try await wait("the fixture's window settles", seconds: 10) {
            let frame = flowFixtureWindow(fixture)?.frame
            steady = frame != nil && frame == last ? steady + 1 : 0
            last = frame
            return steady >= 10
        }
        guard let last else { throw failure("The fixture's window isn't on screen") }
        return last
    }

    /// The fixture's main window as Accessibility gives it, in the window server's coordinates.
    private static func flowAccessibilityFrame(of fixture: NSRunningApplication) -> CGRect? {
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        guard let windows = attribute(AXUIElementCreateApplication(fixture.processIdentifier), kAXWindowsAttribute) as? [AXUIElement],
              let window = windows.first(where: { attribute($0, kAXTitleAttribute) as? String == flowFixtureTitle }),
              let position = attribute(window, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(window, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    private static func flowDescribe(_ window: FlowWindow) -> String {
        let bounds = window.bounds
        return "\(window.owner)" + (window.name.isEmpty ? "" : " “\(window.name)”")
            + " layer \(window.layer) at \(Int(bounds.minX)),\(Int(bounds.minY)) \(Int(bounds.width))×\(Int(bounds.height))"
    }

    /// Other apps' windows in front of the fixture's and over it, front to back: a privacy prompt, say. The menu bar,
    /// the Dock and anything above them are left out.
    private static func flowWindowsCovering(_ scene: FlowScene) -> [String] {
        let top = NSScreen.screens.first?.frame.height ?? 0
        let target = CGRect(x: scene.frame.minX, y: top - scene.frame.maxY, width: scene.frame.width, height: scene.frame.height)
        var covering: [String] = []
        for window in flowWindows() {
            if window.pid == scene.fixture.processIdentifier && window.layer == 0 { break }
            let overlap = window.bounds.intersection(target)
            guard window.pid != ProcessInfo.processInfo.processIdentifier, window.pid != scene.fixture.processIdentifier, (0..<20).contains(window.layer),
                  window.alpha > 0.05, !overlap.isNull, overlap.width * overlap.height >= 400 else { continue }
            covering.append(flowDescribe(window))
        }
        return covering
    }

    /// The frontmost windows on screen, for a failure's report.
    private static func flowWindowList() -> [String] { flowWindows().filter { $0.layer >= 0 }.prefix(15).map(flowDescribe) }

    /// Inside the fixture's scrolling rows.
    private static func flowRegion(_ scene: FlowScene) -> NSRect {
        NSRect(x: scene.frame.minX + 40, y: scene.frame.minY + 60, width: 400, height: 300)
    }

    /// One pixel of `image` (rows top down), in sRGB.
    private static func flowPixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard x >= 0, y >= 0, x < image.width, y < image.height, let crop = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return [0, 0, 0, 0] }
        pixel.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return pixel.map(Int.init)
    }

    private static func flowClose(_ a: [Int], _ b: [Int], within tolerance: Int) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= tolerance } }

    /// The share of a 40 × 40 grid of pixels that two same-sized images agree on.
    private static func flowAgreement(_ a: CGImage, _ b: CGImage) -> Double {
        guard a.width == b.width, a.height == b.height else { return 0 }
        var same = 0
        for row in 0..<40 {
            for column in 0..<40 {
                let x = (column * 2 + 1) * a.width / 80, y = (row * 2 + 1) * a.height / 80
                if flowClose(flowPixel(a, x, y), flowPixel(b, x, y), within: 10) { same += 1 }
            }
        }
        return Double(same) / 1600
    }

    private static func flowEntries() -> Set<UUID> { Set(((try? CaptureStore.shared.entries()) ?? []).map(\.id)) }

    /// The capture saved to history since `before`.
    private static func flowNewCapture(after before: Set<UUID>, _ label: String) async throws -> CaptureDocument {
        let coordinator = ScreenshotCoordinator.shared
        try await wait(label + " saved") { CaptureWork.pendingCount == 0 && !coordinator.isCapturing && !flowEntries().subtracting(before).isEmpty }
        guard let entry = try CaptureStore.shared.entries().first(where: { !before.contains($0.id) }) else { throw failure(label + " isn't in history") }
        return try CaptureStore.shared.load(entry.id)
    }

    /// The capture overlay in `mode`, with the frozen screen, copying what it captures.
    private static func flowOverlay(_ mode: CaptureMode, _ label: String, _ scene: FlowScene) async throws -> ScreenshotCanvasView {
        let coordinator = ScreenshotCoordinator.shared
        postMouse(.mouseMoved, at: scene.center)
        try await wait("ready for " + label) { !coordinator.isCapturing && !coordinator.isShowingOverlay }
        let covering = flowWindowsCovering(scene)
        guard covering.isEmpty else { throw failure("Another app's window covers the fixture: " + covering.joined(separator: "; ")) }
        coordinator.start(mode, then: .copy)
        try await wait(label + " overlay") { coordinator.canvasForDiagnostics?.isAwaitingScreenImage == false }
        guard let canvas = coordinator.canvasForDiagnostics else { throw failure("Missing canvas for " + label) }
        // Let WindowServer publish the overlay before input.
        try await pause(0.3)
        return canvas
    }

    /// `rect` selected in the area overlay with real input, then Done.
    private static func flowCaptureArea(_ rect: NSRect, _ scene: FlowScene) async throws -> CaptureDocument {
        let before = flowEntries()
        let canvas = try await flowOverlay(.area, "area capture", scene)
        try await flowDrag(rect)
        try await wait("the area is selected") { canvas.isSelectionLocked }
        canvas.toolbarDidClickDone()
        return try await flowNewCapture(after: before, "area capture")
    }

    /// A real drag from the top left of `rect` to its bottom right, with `flags` held.
    private static func flowDrag(_ rect: NSRect, flags: CGEventFlags = []) async throws {
        let start = NSPoint(x: rect.minX, y: rect.maxY), end = NSPoint(x: rect.maxX, y: rect.minY)
        postMouse(.mouseMoved, at: start); postMouse(.leftMouseDown, at: start); try await pause(0.05)
        for index in 1...12 {
            let fraction = CGFloat(index) / 12
            postMouse(.leftMouseDragged, at: NSPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction), flags: flags)
            try await pause(0.01)
        }
        postMouse(.leftMouseUp, at: end, flags: flags)
    }

    private static func flowClick(_ point: NSPoint) async throws {
        postMouse(.mouseMoved, at: point); try await pause(0.15)
        postMouse(.leftMouseDown, at: point); try await pause(0.04); postMouse(.leftMouseUp, at: point)
    }
}

// MARK: - Video editor (rec-editor)

/// rec-editor's items with a recording made here, real windows and real input: a click and typed keys kept beside the
/// video, not in it; the editor opening with the lanes there is data for, a zoom from the click and 60 fps suggested; a
/// key card left out with a click on its lane; Speed Up Typing; an export at 60 fps drawing the pointer (hidden where
/// asked), the click's ring and the keys, with the click's sound; Share exporting only once asked, and stopping on
/// cancel; a recording without keys opening without the Keys lane; and captions made by hearing a recording `say`
/// speaks on.
extension RuntimeE2E {
    /// The recording the editor's checks open: where on screen the pointer rested and clicked, where it then rested while
    /// the keys were typed, and a spot away from both; a moment of each rest, and one while the key card shows.
    fileprivate struct EditorScene {
        let entry: UUID
        let video: URL
        let events: RecordingEvents
        let clicked: NSPoint, typing: NSPoint, elsewhere: NSPoint
        let atClick: Double, atTyping: Double, keysShowing: Double
        let screen: NSScreen
        let directory: URL
    }

    /// The letters typed while recording, HELLONEATSHOTKEY.
    private static let editorKeyCodes: [CGKeyCode] = [4, 14, 37, 37, 31, 45, 14, 0, 17, 1, 4, 31, 17, 40, 14, 16]

    /// Each check stands alone; a failure is listed in `report["videoEditorFailures"]` and the run goes on, and
    /// `report["videoEditorStatus"]` sums them up. The recording made here leaves history again, and the settings
    /// changed are put back. `plain` is a recording with a pointer and no keys.
    private static func checkVideoEditor(fixture: NSRunningApplication, region: NSRect, screen: NSScreen, plain: UUID, in directory: URL,
                                         report: inout [String: Any], verify: (Bool, String) throws -> Void) async {
        let settings = AppSettings.shared
        let options = settings.recordingOptions, savesToFolder = settings.recordingSavesToFolder, copies = settings.recordingCopiesToClipboard
        var details: [String: Any] = [:], failures: [String] = []
        func attempt(_ name: String, _ check: () async throws -> Void) async {
            do { try await check() } catch { failures.append(name + ": " + error.localizedDescription) }
        }
        var scene: EditorScene?
        await attempt("recording") { scene = try await recordForEditor(fixture: fixture, region: region, screen: screen, in: directory) }
        settings.recordingOptions = options
        settings.recordingSavesToFolder = savesToFolder
        settings.recordingCopiesToClipboard = copies
        if let scene {
            await attempt("recorded events") { try await checkEditorEvents(scene, &details, verify) }
            var editor: VideoEditorWindowController?
            await attempt("opening the editor") { editor = try await openEditor(scene.entry, "the recording") }
            if let editor {
                await attempt("opening") { try await checkEditorOpening(editor, scene, &details, verify) }
                await attempt("key card click") { try await checkEditorKeyCard(editor, &details, verify) }
                await attempt("typing speed-up") { try await checkEditorTyping(editor, &details, verify) }
                await attempt("export") { try await checkEditorExport(editor, scene, &details, verify) }
                await attempt("share") { try await checkEditorShare(editor, scene, &details, verify) }
                editor.close()
            }
            try? CaptureStore.shared.delete(scene.entry)
        }
        await attempt("lanes without keys") { try await checkEditorPlainLanes(plain, &details, verify) }
        await attempt("sound and camera") { try await checkEditorSoundAndCamera(in: directory, &details, verify) }
        await attempt("captions") { try await checkEditorCaptions(in: directory, &details, verify) }
        report["videoEditor"] = details
        report["videoEditorFailures"] = failures
        report["videoEditorStatus"] = failures.isEmpty ? "passed" : "failed"
    }

    /// Records the fixture with click rings and every key shown, and without sound: the pointer rests at `clicked`, clicks
    /// there and rests on, then rests at `typing` while the letters are typed, a little under a fifth of a second apart.
    /// Neither saved to the folder nor copied at stop, so no export runs beside the checks' own.
    private static func recordForEditor(fixture: NSRunningApplication, region: NSRect, screen: NSScreen, in directory: URL) async throws -> EditorScene {
        let store = CaptureStore.shared, recorder = RecordingCoordinator.shared, settings = AppSettings.shared
        var options = settings.recordingOptions
        options.format = .video
        options.framesPerSecond = 30
        options.countdown = 0
        options.microphoneID = nil
        options.recordsSystemAudio = false
        options.showsCamera = false
        options.showsCursor = true
        options.pointerInPicture = false
        options.showsClicks = true
        options.showsKeystrokes = true
        options.keystrokeScope = .all
        settings.recordingOptions = options
        settings.recordingSavesToFolder = false
        settings.recordingCopiesToClipboard = false
        let clicked = NSPoint(x: region.minX + region.width * 0.3, y: region.minY + region.height * 0.55)
        let typing = NSPoint(x: region.minX + region.width * 0.75, y: region.minY + region.height * 0.7)
        let elsewhere = NSPoint(x: region.minX + region.width * 0.5, y: region.minY + region.height * 0.85)
        let before = Set(try store.entries().map(\.id))
        fixture.activate(options: [])
        // Already where it rests, so the drawn pointer doesn't glide in from elsewhere.
        postMouse(.mouseMoved, at: clicked)
        try await pause()
        recorder.presentSelection(on: screen, windows: [])
        guard let view = recorder.overlayView else { throw failure("The recording overlay did not open") }
        view.select(region.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY))
        view.start()
        do {
            try await wait("the recording starts") { recorder.state == .recording }
            // The letters go to the fixture, which has nothing to type into.
            fixture.activate(options: [])
            postMouse(.mouseMoved, at: clicked); try await pause(1.6)
            postMouse(.leftMouseDown, at: clicked); try await pause(0.06); postMouse(.leftMouseUp, at: clicked)
            try await pause(1.4)
            postMouse(.mouseMoved, at: typing); try await pause(0.5)
            for code in editorKeyCodes { postKey(code); try await pause(0.18) }
            try await pause(0.8)
            recorder.stop()
            try await wait("the recording saved", seconds: 30) {
                recorder.state == .idle && (try? store.entries().contains { !before.contains($0.id) && $0.isRecording }) == true
            }
        } catch {
            recorder.resetForTesting()
            throw error
        }
        QuickCapturePanel.shared.window?.orderOut(nil)
        guard let entry = try store.entries().first(where: { !before.contains($0.id) && $0.isRecording }),
              let video = RecordingServices.library.videoURL(for: entry.id), let events = store.recordingEvents(for: entry.id) else {
            throw failure("The recording isn't in history with its events")
        }
        let rests = try restingTimes(at: [clicked, typing], in: events)
        let keys = events.keys
        return EditorScene(entry: entry.id, video: video, events: events, clicked: clicked, typing: typing, elsewhere: elsewhere,
                           atClick: rests[0], atTyping: rests[1], keysShowing: keys.count > 10 ? keys[10].t + 0.05 : rests[1],
                           screen: screen, directory: directory)
    }

    /// The click and keys are kept beside the video and left out of it, and the recording starts in history drawing them.
    private static func checkEditorEvents(_ scene: EditorScene, _ details: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let events = scene.events, spot = local(scene.clicked, in: events)
        let typed = events.keys.map(\.text).joined()
        let stretch = events.typing.max { $0.end - $0.t < $1.end - $1.t }
        details["events"] = ["clicks": events.clicks.map { [$0.t, $0.x, $0.y] }, "keys": typed, "typing": events.typing.map { [$0.t, $0.end, Double($0.keys)] },
                             "shapes": events.cursorShapes.map { $0.kind?.rawValue ?? "custom" }, "framesPerSecond": events.framesPerSecond,
                             "inputMonitoring": CGPreflightListenEventAccess(), "moments": [scene.atClick, scene.atTyping, scene.keysShowing]]
        try verify(events.clicks.count == 1 && events.clicks.first.map { abs($0.x - spot.x) < 2 && abs($0.y - spot.y) < 2 } == true,
                   "a click while recording is kept beside the video, where it was")
        try verify(typed == "HELLONEATSHOTKEY", "with every key shown, the letters typed while recording are kept beside the video")
        try verify(stretch.map { $0.keys == editorKeyCodes.count && $0.end - $0.t > VideoSpeed.typingLength } == true,
                   "the letters are kept as one stretch of typing")
        try verify(!events.inVideo.clicks && !events.inVideo.keys && events.shows?.clicks == true && events.shows?.keys == true,
                   "the rings and keys chosen to show are kept as data, not recorded into the MP4")
        let edit = CaptureStore.shared.videoEdit(for: scene.entry)
        try verify(edit.cursor != nil && edit.clicks != nil && edit.keys != nil, "the recording starts in history drawing its pointer, rings and keys")
        // Where the card would show, the recording is the same while the keys are typed as before.
        let quiet = try await frame(of: scene.video, at: scene.atClick, "the recording, before the keys")
        let typing = try await frame(of: scene.video, at: scene.keysShowing, "the recording, while the keys are typed")
        let card = editorChange(quiet, typing, in: keyCardPatch(events), events: events)
        details["recordedCardChange"] = card
        try verify(card < 0.01, "the recorded MP4 has no key card in it")
    }

    /// Opens a recording in the editor as history does, and waits for its filmstrip, sound and first picture.
    private static func openEditor(_ entry: UUID, _ label: String) async throws -> VideoEditorWindowController {
        guard let editor = VideoEditorWindowController.show(entryID: entry) else { throw failure(label + " doesn't open in the editor") }
        try await wait(label + " loads in the editor", seconds: 20) {
            editor.loadError != nil || (editor.info != nil && editor.hasTimelineMediaForTesting && editor.hasPosterForTesting)
        }
        if let error = editor.loadError { editor.close(); throw failure(label + " doesn't load in the editor: " + describe(error)) }
        return editor
    }

    /// The lanes there is data for, the pointer, rings and keys drawn, a zoom fully in by the click, and 60 fps; the
    /// editor as it shows is saved as video-editor.png.
    private static func checkEditorOpening(_ editor: VideoEditorWindowController, _ scene: EditorScene, _ details: inout [String: Any],
                                           _ verify: (Bool, String) throws -> Void) async throws {
        guard let info = editor.info, let window = editor.window else { throw failure("The editor has no window") }
        let edit = editor.edit, lanes = editor.timeline.hiddenLanes
        let click = scene.events.clicks.first?.t ?? 0
        let zoom = edit.zooms?.first { $0.start < click && click < $0.end }
        let reached = zoom.map { editor.renderer.camera.state(at: click).scale / $0.scale } ?? 0
        details["opening"] = ["hiddenLanes": lanes.map { "\($0)" }.sorted(), "keyCards": editor.timeline.keyCards.map(\.text),
                              "zooms": edit.zooms?.map { [$0.start, $0.end, $0.scale] } ?? [], "zoomReachedAtClick": reached,
                              "suggestedFrameRate": editor.suggestedFrameRate, "exportFrameRate": editor.exportSettings.framesPerSecond,
                              "microphone": info.hasMicrophone, "systemAudio": info.hasSystemAudio, "pixelSize": "\(info.pixelSize)",
                              "windowFrame": "\(window.frame)", "key": window.isKeyWindow]
        try verify(edit.cursor != nil && edit.clicks != nil && edit.keys != nil, "the editor draws the recorded pointer, rings and keys")
        try verify(!lanes.contains(.pointer) && !lanes.contains(.keys) && editor.timeline.keyCards.map(\.text) == ["HELLONEATSHOTKEY"],
                   "a recording with a pointer and keys opens with the Pointer and Keys lanes, the letters in one card")
        try verify(lanes.contains(.microphone) == !info.hasMicrophone && lanes.contains(.system) == !info.hasSystemAudio && !info.hasMicrophone,
                   "the sound lanes show only for the sound recorded")
        try verify(reached > 0.98, "the click becomes a zoom, fully in by the time of the click")
        try verify(editor.suggestedFrameRate == 60 && editor.exportSettings.framesPerSecond == 60, "with a zoom and a drawn pointer, the export is suggested at 60 fps")
        try await wait("the editor's window is key", seconds: 5) { window.isKeyWindow }
        try await pause(0.3)
        saveSnapshot(of: window, to: scene.directory.appendingPathComponent("video-editor.png"))
    }

    /// A real click on the key card in the Keys lane leaves it out of the video, and another puts it back.
    private static func checkEditorKeyCard(_ editor: VideoEditorWindowController, _ details: inout [String: Any],
                                           _ verify: (Bool, String) throws -> Void) async throws {
        let timeline = editor.timeline
        guard let window = editor.window, let card = timeline.keyCards.first else { throw failure("The Keys lane has no card") }
        let rect = timeline.rect(of: card)
        let point = window.convertPoint(toScreen: timeline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil))
        func clickCard() async throws {
            postMouse(.mouseMoved, at: point); try await pause(0.1)
            postMouse(.leftMouseDown, at: point); try await pause(0.04); postMouse(.leftMouseUp, at: point)
        }
        details["keyCardClick"] = ["point": "\(point)", "card": "\(rect)"]
        try await clickCard()
        try await wait("a real click on the key card", seconds: 3) {
            timeline.isHidden(card) && CaptureStore.shared.videoEdit(for: editor.entryID).hiddenKeys.count == 1
        }
        try verify(editor.edit.hiddenKeys.count == 1, "a real click on a key card leaves it out of the video, and that is saved")
        try await clickCard()
        try await wait("another real click on the key card", seconds: 3) { !timeline.isHidden(card) }
        try verify(editor.edit.hiddenKeys.isEmpty, "another click on the key card puts it back")
    }

    /// A real click on the Speed tab's Speed Up Typing plays the typed stretch at 2×.
    private static func checkEditorTyping(_ editor: VideoEditorWindowController, _ details: inout [String: Any],
                                          _ verify: (Bool, String) throws -> Void) async throws {
        guard let window = editor.window else { throw failure("The editor has no window") }
        editor.show(.speed)
        defer { editor.show(.look) }
        try await pause(0.3)
        let offered = editor.typingSpeeds
        details["typingOffered"] = offered.map { [$0.start, $0.end] }
        guard let button = window.contentView?.descendant("video.speed.typing", as: ENButton.self), !button.isHiddenOrHasHiddenAncestor else {
            throw failure("Speed Up Typing isn't offered (\(offered.count) stretches)")
        }
        _ = button.scrollToVisible(button.bounds)
        try await pause(0.1)
        try await click("video.speed.typing", in: window)
        try await wait("Speed Up Typing", seconds: 3) { !editor.edit.speeds.isEmpty }
        let speeds = editor.edit.speeds
        details["typingSpeeds"] = speeds.map { [$0.start, $0.end, $0.rate] }
        try verify(offered.count == 1 && speeds.count == 1 && speeds[0].rate == 2 && abs(speeds[0].start - offered[0].start) < 0.01
                   && abs(speeds[0].end - offered[0].end) < 0.01 && editor.typingSpeeds.isEmpty,
                   "a real click on Speed Up Typing plays the typed stretch at 2×")
    }

    /// With nothing around the recording and no zoom, the export's frames line up with the recording's: the pointer,
    /// the ring and the key card are drawn on it, the pointer is left out where hidden, and it runs at 60 fps, as long
    /// as the edit, with the click's sound.
    private static func checkEditorExport(_ editor: VideoEditorWindowController, _ scene: EditorScene, _ details: inout [String: Any],
                                          _ verify: (Bool, String) throws -> Void) async throws {
        let events = scene.events
        guard let click = events.clicks.first, let info = editor.info else { throw failure("The recording has no click") }
        editor.removeAllZooms()
        editor.setLook(VideoLook())
        editor.setClickSounds(true)
        editor.setPointerHides([VideoPointerHide(start: scene.atTyping - 0.5, end: info.duration)], finished: true)
        let settings = editor.exportSettings
        try verify(settings.framesPerSecond == 60 && settings.format == .video && settings.resolution == .original,
                   "with a drawn pointer, rings and keys and no zoom, the export is still suggested at 60 fps")
        let url = scene.directory.appendingPathComponent("editor-export.mp4")
        try? FileManager.default.removeItem(at: url)
        var result: Result<URL, Error>?
        let started = CACurrentMediaTime()
        editor.export(to: url, done: { result = .success($0) }, failed: { result = .failure($0) })
        try await wait("the export", seconds: 90) { result != nil }
        let seconds = CACurrentMediaTime() - started
        if case .failure(let error)? = result { throw failure("The export failed: " + describe(error)) }
        let asset = AVURLAsset(url: url)
        let rate = try await asset.loadTracks(withMediaType: .video).first?.load(.nominalFrameRate) ?? 0
        let duration = try await asset.load(.duration).seconds
        let sound = try await asset.loadTracks(withMediaType: .audio)
        let map = editor.timeMap
        func frames(at t: Double, _ label: String) async throws -> (exported: CGImage, recorded: CGImage) {
            (try await frame(of: url, at: map.outputTime(at: t), "the export, " + label), try await frame(of: scene.video, at: t, "the recording, " + label))
        }
        let rest = try await frames(at: scene.atClick, "with the pointer resting")
        let ring = try await frames(at: click.t + 0.2, "as the ring grows")
        let keys = try await frames(at: scene.keysShowing, "while the key card shows")
        let pointer = changed(rest.exported, rest.recorded, around: scene.clicked, in: events)
        let elsewhere = changed(rest.exported, rest.recorded, around: scene.elsewhere, in: events)
        // Above and left of the pointer's tip, clear of the pointer: the ring passes through it.
        let spot = local(scene.clicked, in: events)
        let ringPatch = CGRect(x: spot.x - 39, y: spot.y - 51, width: 33, height: 45)
        let ringChange = editorChange(ring.exported, ring.recorded, in: ringPatch, events: events)
        let ringBefore = editorChange(rest.exported, rest.recorded, in: ringPatch, events: events)
        let card = editorChange(keys.exported, keys.recorded, in: keyCardPatch(events), events: events)
        let hidden = changed(keys.exported, keys.recorded, around: scene.typing, in: events)
        details["export"] = ["seconds": seconds, "frameRate": rate, "duration": duration, "editDuration": map.duration, "audioTracks": sound.count,
                             "size": "\(rest.exported.width)x\(rest.exported.height)", "recordedSize": "\(rest.recorded.width)x\(rest.recorded.height)",
                             "pointerChange": pointer, "elsewhereChange": elsewhere, "ringChange": ringChange, "ringChangeBefore": ringBefore,
                             "cardChange": card, "hiddenPointerChange": hidden]
        try verify(rest.exported.width == rest.recorded.width && rest.exported.height == rest.recorded.height,
                   "with no look and the original size, the export is the recording's size")
        try verify(abs(rate - 60) < 1.5, "the export runs at 60 fps")
        try verify(abs(duration - map.duration) < 0.15 && map.duration < info.duration - 1, "the export is as long as the edit, with the typing sped up")
        try verify(!sound.isEmpty, "with click sounds on, the export of a recording without sound has the click's sound")
        try verify(pointer > 0.03 && elsewhere < 0.01, "the export draws the recorded pointer where it rested, and leaves the rest of the picture as recorded")
        try verify(ringChange > 0.03 && ringBefore < 0.01, "the export draws a ring at the click")
        try verify(card > 0.25, "the export draws the card of the typed keys")
        try verify(hidden < 0.01, "the export leaves the pointer out where it is hidden")
    }

    /// A real click on Share offers the edited video, exported only once the share asks; a cancelled export tells it.
    private static func checkEditorShare(_ editor: VideoEditorWindowController, _ scene: EditorScene, _ details: inout [String: Any],
                                         _ verify: (Bool, String) throws -> Void) async throws {
        guard let window = editor.window, let button = window.contentView?.descendant("video.header.share", as: ENButton.self) else {
            throw failure("The editor has no Share button")
        }
        var offered: [ShareItem] = []
        let presentShare = VideoEditorWindowController.presentShare
        VideoEditorWindowController.presentShare = { items, _ in offered = items }
        defer { VideoEditorWindowController.presentShare = presentShare }
        // The export before leaves its sheet sliding away: the header is under it until it's gone.
        try? await wait("the export's sheet to go", seconds: 3) { window.attachedSheet == nil && window.sheets.isEmpty }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try await pause(0.3)
        // Where a real click goes astray, the report says what took it, and the rest is checked from the button itself.
        var clicks: [[String: Any]] = []
        for _ in 0..<2 where offered.isEmpty {
            clicks.append(windowsUnder("video.header.share", in: window).merging(["enabled": button.isEnabled, "key": window.isKeyWindow,
                                                                                    "exporting": editor.exportTask != nil]) { $1 })
            try await click("video.header.share", in: window)
            try? await wait("Share offers the editor's export", seconds: 3) { !offered.isEmpty }
        }
        let clicked = !offered.isEmpty
        if !clicked {
            details["shareClick"] = clicks
            editor.share(from: button)
        }
        guard case .exported(_, let captureID, let make)? = offered.first else { throw failure("Share offers no export, even from the button itself") }
        try verify(captureID == scene.entry && editor.exportTask == nil, "Share offers the edited video, exported only once a way to share is chosen")
        var made: Result<URL, Error>?
        make { made = $0 }
        try await wait("the share's export", seconds: 90) { made != nil }
        guard case .success(let file)? = made else { throw failure("The share's export failed") }
        defer { try? FileManager.default.removeItem(at: file) }
        let seconds = try await AVURLAsset(url: file).load(.duration).seconds
        details["share"] = ["file": file.lastPathComponent, "duration": seconds]
        try verify(file.pathExtension == "mp4" && abs(seconds - editor.timeMap.duration) < 0.15, "the share gets the edited video")
        var stopped: Result<URL, Error>?
        make { stopped = $0 }
        editor.exportTask?.cancel()
        try await wait("the cancelled share export", seconds: 10) { stopped != nil }
        let cancelled: Bool
        if case .failure? = stopped { cancelled = true } else { cancelled = false }
        try verify(cancelled && editor.exportTask == nil && button.isEnabled, "a cancelled share export tells the share, and Share works again")
        try verify(clicked, "a real click on Share offers it")
    }

    /// A recording with a pointer and no keys opens without the Keys lane, and with sound lanes only for its sound.
    private static func checkEditorPlainLanes(_ entry: UUID, _ details: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let editor = try await openEditor(entry, "the first recording")
        defer { editor.close() }
        let lanes = editor.timeline.hiddenLanes, info = editor.info
        details["plainLanes"] = ["hiddenLanes": lanes.map { "\($0)" }.sorted(), "keys": editor.events?.keys.count ?? -1,
                                 "microphone": info?.hasMicrophone ?? false, "systemAudio": info?.hasSystemAudio ?? false]
        try verify(editor.events?.keys.isEmpty == true && lanes.contains(.keys) && !lanes.contains(.pointer),
                   "a recording with a pointer and no keys opens without the Keys lane")
        try verify(lanes.contains(.microphone) == !(info?.hasMicrophone ?? false) && lanes.contains(.system) == !(info?.hasSystemAudio ?? false),
                   "its sound lanes show only for the sound recorded")
    }

    /// The editor's sound and camera, on a recording with both that the mini can't make (`RuntimeEditorMedia`): Even
    /// Out Voice says by how many dB it changes the voice; once a real click on Reduce Noise has made the voice without
    /// noise, the preview's mix plays it; an MP4 plays each track at the volume set; and its bubble shows the camera
    /// where it was recorded.
    private static func checkEditorSoundAndCamera(in directory: URL, _ details: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let entry = try RuntimeEditorMedia.add(in: directory)
        defer { try? CaptureStore.shared.delete(entry) }
        let editor = try await openEditor(entry, "the recording with a microphone and a camera")
        defer { editor.close() }
        guard let window = editor.window, let video = RecordingServices.library.videoURL(for: entry) else { throw failure("The editor has no window") }
        var found: [String: Any] = [:]
        defer { details["soundAndCamera"] = found }
        func settled() -> Bool {
            switch editor.voiceStateForTesting {
            case .evened, .silent, .failed: true
            case .idle, .measuring, .reducing: false
            }
        }
        // A real click on a switch of the Sound tab, scrolled into view; where it goes astray, the switch itself.
        var astray: [String] = []
        func toggle(_ identifier: String, until done: () -> Bool) async throws {
            guard let control = window.contentView?.descendant(identifier, as: NSSwitch.self) else { throw failure("Missing control: " + identifier) }
            _ = control.scrollToVisible(control.bounds)
            try await pause(0.2)
            try await click(identifier, in: window)
            if (try? await wait(identifier, seconds: 3, until: done)) == nil {
                astray.append(identifier)
                control.performClick(nil)
                try await wait(identifier, seconds: 3, until: done)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        editor.show(.sound)
        try await wait("the voice measured", seconds: 20) { settled() }

        // As the recorder writes them: the microphone first, then the system audio.
        let recording = AVURLAsset(url: video)
        let tracks = try await recording.loadTracks(withMediaType: .audio)
        guard tracks.count == 2 else { throw failure("The recording has \(tracks.count) sound tracks, not 2") }
        let microphone = try await VideoVoice.measure(tracks[0], in: recording).integrated
        let system = try await VideoVoice.measure(tracks[1], in: recording).integrated
        let note = window.contentView?.descendant("video.sound.evenOutNote", as: NSTextField.self)?.stringValue ?? ""
        found["evenOut"] = ["state": "\(editor.voiceStateForTesting)", "note": note, "microphone": microphone ?? -99, "systemAudio": system ?? -99]
        guard case .evened(let change) = editor.voiceStateForTesting, let microphone, let system else {
            throw failure("Even Out Voice doesn't measure the voice (\(editor.voiceStateForTesting))")
        }
        let said = change > 0 ? L("Raised by %@ dB.", String(format: "%.1f", change)) : L("Lowered by %@ dB.", String(format: "%.1f", -change))
        try verify(editor.edit.evensOutVoice && note.hasSuffix(said) && abs(change - (VideoVoice.target - microphone)) < 1.5,
                   "Even Out Voice says by how many dB it changes the voice")
        try verify(editor.edit.bubble?.shows == true, "a recording with the camera beside it opens with its bubble")

        // The microphone alone, as it plays: with its hum, then without.
        try await toggle("video.sound.evenOut") { !editor.edit.evensOutVoice }
        editor.setMuted(.systemAudio, true)
        let hummed = try await previewLevel(editor)
        try await toggle("video.sound.reduceNoise") { editor.edit.reducesNoise }
        try await wait("the voice without noise", seconds: 60) { editor.playsDenoisedVoiceForTesting && editor.noiseStateForTesting == .idle }
        let copy = VideoVoice.denoisedURL(source: video)
        func played() -> [URL] {
            (editor.playerItemForTesting?.asset as? AVComposition)?.tracks(withMediaType: .audio).flatMap(\.segments).compactMap(\.sourceURL) ?? []
        }
        try? await wait("the preview to play the voice without noise", seconds: 5) { played().contains(copy) }
        let cleaned = try await previewLevel(editor)
        found["reduceNoise"] = ["played": played().map(\.lastPathComponent), "previewLevel": hummed, "previewLevelWithoutNoise": cleaned]
        try verify(played().contains(copy), "once Reduce Noise has made the voice without noise, the preview's mix plays it")
        try verify(cleaned < hummed - 15, "and the preview no longer plays the hum")
        try await toggle("video.sound.reduceNoise") { !editor.edit.reducesNoise }
        found["clickedAstray"] = astray
        try verify(astray.isEmpty, "real clicks on Even Out Voice and Reduce Noise work")

        // Each track at its volume: both, then each alone.
        func export(_ name: String) async throws -> URL {
            let url = directory.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: url)
            var result: Result<URL, Error>?
            editor.export(to: url, done: { result = .success($0) }, failed: { result = .failure($0) })
            try await wait("the export " + name, seconds: 60) { result != nil }
            if case .failure(let error)? = result { throw failure("The export \(name) failed: " + describe(error)) }
            try? await wait("the export's sheet to go", seconds: 3) { window.attachedSheet == nil && window.sheets.isEmpty }
            return url
        }
        func loudness(_ url: URL) async throws -> (tracks: Int, integrated: Double?) {
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard let track = tracks.first else { return (0, nil) }
            return (tracks.count, try await VideoVoice.measure(track, in: asset).integrated)
        }
        editor.setVolume(.microphone, 0.5)
        editor.setVolume(.systemAudio, 1.5)
        editor.setMuted(.systemAudio, false)
        let both = try await export("sound-and-camera.mp4")
        editor.setMuted(.systemAudio, true)
        let voice = try await export("sound-microphone.mp4")
        editor.setMuted(.systemAudio, false)
        editor.setMuted(.microphone, true)
        let sound = try await export("sound-system.mp4")
        editor.setMuted(.microphone, false)
        let levels = (both: try await loudness(both), voice: try await loudness(voice), sound: try await loudness(sound))
        let expected = (voice: microphone + 20 * log10(0.5), sound: system + 20 * log10(1.5))
        found["export"] = ["tracks": levels.both.tracks, "both": levels.both.integrated ?? -99, "microphone": levels.voice.integrated ?? -99,
                           "microphoneExpected": expected.voice, "systemAudio": levels.sound.integrated ?? -99, "systemAudioExpected": expected.sound]
        try verify(levels.both.tracks == 1 && (levels.both.integrated ?? -99) > -40, "the MP4 has the recording's sound")
        try verify(levels.voice.integrated.map { abs($0 - expected.voice) < 1 } == true, "the microphone plays in the MP4 at the volume set, 50%")
        try verify(levels.sound.integrated.map { abs($0 - expected.sound) < 1 } == true, "the system audio plays in the MP4 at the volume set, 150%")

        // The bubble near the bottom right corner, where the live one was, mirrored as it showed; none before the camera.
        let filmed = try await frame(of: both, at: 2, "the export, with the camera on")
        let early = try await frame(of: both, at: 0.5, "the export, before the camera came on")
        let scale = CGFloat(filmed.width) / RuntimeEditorMedia.size.width, bubble = RuntimeEditorMedia.bubble
        let middle = CGPoint(x: bubble.midX * scale, y: bubble.midY * scale), reach = bubble.width / 4 * scale
        let shades = (left: shade(filmed, CGPoint(x: middle.x - reach, y: middle.y)), right: shade(filmed, CGPoint(x: middle.x + reach, y: middle.y)),
                      corner: shade(filmed, CGPoint(x: CGFloat(filmed.width) * 0.2, y: CGFloat(filmed.height) * 0.2)), before: shade(early, middle))
        found["bubble"] = ["size": "\(filmed.width)x\(filmed.height)", "left": shades.left, "right": shades.right, "corner": shades.corner, "before": shades.before]
        try verify(shades.left == "green" && shades.right == "red" && shades.corner == "blue",
                   "the MP4's bubble shows the camera, mirrored, where it was recorded near the bottom right corner")
        try verify(shades.before == "blue", "and no bubble before the camera came on")
    }

    /// Captions from a real click on Make Captions, on a recording `say` speaks on (`RuntimeEditorMedia.addSpeech`), heard
    /// on this Mac as the app hears them: the microphone's words and not the system audio's, each phrase in lines of its
    /// own, timed where it's said; shown over the preview and in the Captions lane; a real drag there moves a line, a
    /// real ⌘Z puts it back, and a real double-click opens its words to change; and an MP4 with them drawn in, SRT and
    /// WebVTT files beside it. The editor with its captions is saved as video-editor-captions.png.
    private static func checkEditorCaptions(in directory: URL, _ details: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let speech = try RuntimeEditorMedia.addSpeech(in: directory)
        defer { try? CaptureStore.shared.delete(speech.entry) }
        let editor = try await openEditor(speech.entry, "the recording with speech")
        defer { editor.close() }
        guard let window = editor.window, let events = CaptureStore.shared.recordingEvents(for: speech.entry) else { throw failure("The editor has no window") }
        var found: [String: Any] = ["phrases": speech.phrases.map { [$0.onset, $0.offset] }, "decoy": [speech.decoy.lowerBound, speech.decoy.upperBound]]
        defer { details["captions"] = found }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        editor.show(.sound)
        guard let pane = editor.captionsPaneForTesting else { throw failure("The Sound tab has no captions section") }
        func checked() -> Bool { if case .ready = editor.captionStateForTesting { true } else { false } }
        try await wait("the languages captions can be made in", seconds: 30) { checked() }
        // English, whatever the Mac's own language.
        let languages = pane.languagesForTesting.map { Locale(identifier: $0) }
        func english(_ locale: Locale) -> Bool { locale.language.languageCode == .english }
        if pane.chosenLanguageForTesting.map({ english(Locale(identifier: $0)) }) != true {
            guard let index = languages.firstIndex(where: { english($0) && $0.region == .unitedStates }) ?? languages.firstIndex(where: english) else {
                throw failure("Captions can't be made in English here (\(pane.languagesForTesting))")
            }
            pane.chooseLanguageForTesting(index)
            try await wait("English to be checked", seconds: 30) { checked() }
        }
        found["language"] = pane.chosenLanguageForTesting ?? "none"
        found["availability"] = "\(editor.captionStateForTesting)"
        guard editor.captionStateForTesting == .ready(.ready) || editor.captionStateForTesting == .ready(.needsModel) else {
            throw failure("Captions can't be made here: \(editor.captionStateForTesting)")
        }

        // Made with a real click; the first time on a Mac, the language's speech model comes down first.
        guard let make = window.contentView?.descendant("video.captions.make", as: NSButton.self) else { throw failure("Missing control: video.captions.make") }
        _ = make.scrollToVisible(make.bounds)
        try await pause(0.3)
        let started = Date()
        try await click("video.captions.make", in: window)
        let astray = (try? await wait("Make Captions to start", seconds: 3) { editor.isMakingCaptionsForTesting || editor.captions != nil }) == nil
        if astray { make.performClick(nil) }
        try await wait("the captions to be made", seconds: 300) { !editor.isMakingCaptionsForTesting }
        guard let captions = editor.captions else { throw failure("Making captions failed: \(editor.captionStateForTesting)") }
        let words = captions.words, heard = words.flatMap { spokenWords($0.text) }, script = speech.phrases.flatMap(\.words)
        let accuracy = Double(commonWords(heard, script)) / Double(script.count)
        found["made"] = ["seconds": Date().timeIntervalSince(started), "engine": captions.engine ?? "none", "language": captions.language, "accuracy": accuracy,
                         "lines": captions.lines.map { String(format: "%.2f–%.2f ", $0.start, $0.end) + $0.text },
                         "words": words.map { String(format: "%@ %.2f–%.2f", $0.text, $0.start, $0.end) }, "clickedAstray": astray]
        try verify(!astray, "a real click on Make Captions makes them")
        try verify(accuracy >= 0.8 && !heard.contains { $0.hasPrefix("banana") }, "the words said on the microphone are heard, and none of the system audio's")
        let middle = (speech.phrases[0].offset + speech.phrases[1].onset) / 2
        let sides = captions.lines.map { $0.end <= middle ? 0 : $0.start >= middle ? 1 : -1 }
        try verify(sides.contains(0) && sides.contains(1) && !sides.contains(-1), "each phrase has captions of its own, none across the pause")
        let first = words.filter { $0.start < middle }, second = words.filter { $0.start >= middle }
        func near(_ time: TimeInterval?, _ expected: TimeInterval, _ tolerance: TimeInterval) -> Bool { time.map { abs($0 - expected) <= tolerance } ?? false }
        try verify(near(first.first?.start, speech.phrases[0].onset, 0.35) && near(second.first?.start, speech.phrases[1].onset, 0.35)
                   && near(first.last?.end, speech.phrases[0].offset, 0.45) && near(second.last?.end, speech.phrases[1].offset, 0.45),
                   "the words are timed where they're said")
        try verify(CaptureStore.shared.captions(for: speech.entry) == captions && editor.edit.captions?.shows == true && captions.engine != nil,
                   "they're kept beside the recording and shown")

        // Over the preview, and on the timeline.
        let saying = (speech.phrases[0].onset + speech.phrases[0].offset) / 2, overlay = editor.captionOverlayForTesting
        editor.seek(to: saying)
        let shown = overlay.isHidden ? "" : overlay.accessibilityValue() as? String ?? ""
        let line = RecordingCaptions.lineIndex(in: captions.lines, at: saying).map { captions.lines[$0].text }
        editor.seek(to: middle)
        let pauseShows = overlay.accessibilityValue() as? String ?? "?"
        found["preview"] = ["saying": shown, "pause": pauseShows]
        try verify(!shown.isEmpty && shown == line && pauseShows.isEmpty, "the preview shows the line being said, and none in the pause")
        let timeline = editor.timeline
        try verify(!timeline.hiddenLanes.contains(.captions) && timeline.captionLines == captions.lines, "the timeline has a Captions lane, a block for each line")
        editor.seek(to: saying)
        try await pause(0.3)
        saveSnapshot(of: window, to: directory.appendingPathComponent("video-editor-captions.png"))

        // A real drag on the first phrase's last line moves it into the pause; a real ⌘Z puts it back.
        func onScreen(_ time: TimeInterval) -> NSPoint {
            window.convertPoint(toScreen: timeline.convert(NSPoint(x: timeline.x(for: time), y: timeline.captionsLane.midY), to: nil))
        }
        guard let index = sides.lastIndex(of: 0), captions.lines.indices.contains(index + 1) else { throw failure("No line to drag") }
        let dragged = captions.lines[index], room = captions.lines[index + 1].start - dragged.end
        let shift = min(0.5, room / 2), grab = (dragged.start + dragged.end) / 2
        let from = onScreen(grab), to = onScreen(grab + shift)
        postMouse(.mouseMoved, at: from); try await pause(0.1)
        postMouse(.leftMouseDown, at: from); try await pause(0.05)
        for step in 1...8 { postMouse(.leftMouseDragged, at: NSPoint(x: from.x + (to.x - from.x) * CGFloat(step) / 8, y: from.y)); try await pause(0.02) }
        postMouse(.leftMouseUp, at: to)
        try? await wait("the line to be moved", seconds: 3) { editor.captions != captions }
        let moved = editor.captions?.lines[index]
        found["drag"] = ["line": index, "from": [dragged.start, dragged.end], "to": moved.map { [$0.start, $0.end] } ?? [], "shift": shift]
        try verify(moved.map { abs($0.start - (dragged.start + shift)) < 0.05 && abs(($0.end - $0.start) - (dragged.end - dragged.start)) < 0.01 } == true
                   && CaptureStore.shared.captions(for: speech.entry) == editor.captions && editor.captions?.edited == true,
                   "a real drag on the Captions lane moves a line, keeping its length, and saves it")
        postKey(6, flags: .maskCommand)
        try? await wait("⌘Z", seconds: 3) { editor.captions == captions }
        try verify(editor.captions == captions && CaptureStore.shared.captions(for: speech.entry) == captions, "⌘Z puts it back")

        // A real double-click on the last line, from another tab, opens its words in the Sound tab.
        editor.show(.look)
        guard let last = captions.lines.last else { throw failure("No line to double-click") }
        try await postDoubleClick(at: onScreen((last.start + last.end) / 2))
        try? await wait("the line's words to open", seconds: 3) { window.firstResponder is NSTextView }
        let editing = ((window.firstResponder as? NSTextView)?.delegate as? NSTextField)?.stringValue
        found["doubleClick"] = ["tab": "\(editor.tab)", "editing": editing ?? "none"]
        try verify(editor.tab == .sound && editing == last.text, "a real double-click on a caption in the lane opens its words to change")
        window.makeFirstResponder(nil)
        try verify(editor.captions == captions, "leaving them as they were changes nothing")

        // Drawn into an MP4 while they're said, and written beside it as SRT and WebVTT.
        editor.show(.export)
        let boxes = editor.captionExportForTesting
        if boxes.files.state != .on { boxes.files.performClick(nil) }
        try verify(boxes.shown && boxes.burns.state == .on && editor.edit.captions?.drawsInExports == true && editor.edit.captions?.writesFiles == true,
                   "the Export tab draws them in, and saves SRT and WebVTT beside the video once asked")
        let url = directory.appendingPathComponent("captions.mp4")
        let files = CaptionFormat.allCases.map { url.deletingPathExtension().appendingPathExtension($0.fileExtension) }
        for file in [url] + files { try? FileManager.default.removeItem(at: file) }
        var result: Result<URL, Error>?
        editor.export(to: url, captionFiles: true, done: { result = .success($0) }, failed: { result = .failure($0) })
        try await wait("the export with captions", seconds: 90) { result != nil }
        if case .failure(let error)? = result { throw failure("The export with captions failed: " + describe(error)) }
        try? await wait("the export's sheet to go", seconds: 3) { window.attachedSheet == nil && window.sheets.isEmpty }
        let said = try await frame(of: url, at: saying, "the export, while the first phrase is said")
        let quiet = try await frame(of: url, at: middle, "the export, in the pause")
        let height = events.source.frame.height, width = events.source.frame.width
        let lower = editorChange(said, quiet, in: CGRect(x: width * 0.1, y: height * 0.6, width: width * 0.8, height: height * 0.38), events: events)
        let upper = editorChange(said, quiet, in: CGRect(x: 0, y: 0, width: width, height: height * 0.5), events: events)
        let texts = files.map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }
        let written = texts.map { Double(commonWords(spokenWords($0), script)) / Double(script.count) }
        found["export"] = ["captionChange": lower, "elsewhereChange": upper, "files": files.map(\.lastPathComponent), "filesHeard": written]
        try verify(lower > 0.03 && upper < 0.005, "the MP4 has the caption drawn in while it's said, and none in the pause")
        try verify(texts[0].contains(" --> ") && texts[1].hasPrefix("WEBVTT") && written.allSatisfy { $0 >= 0.8 },
                   "SRT and WebVTT files with the words are saved beside it")
    }

    /// A PNG of `window` as it draws itself. A screen capture would show what's behind it, since NeatShot keeps its own
    /// windows out of screen captures. The video playing in the preview is a layer this doesn't draw; what's over it is.
    private static func saveSnapshot(of window: NSWindow, to url: URL) {
        guard let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        guard let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// A real double-click at `point`, as the window server sends one.
    private static func postDoubleClick(at point: NSPoint) async throws {
        let top = NSScreen.screens.first!.frame.height
        postMouse(.mouseMoved, at: point)
        try await pause(0.1)
        for count in 1...2 {
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: point.x, y: top - point.y), mouseButton: .left)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                event?.post(tap: .cghidEventTap)
                try await pause(0.04)
            }
        }
    }

    /// `text`'s words, lowercased and without punctuation.
    private static func spokenWords(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).map { String($0.filter { $0.isLetter || $0.isNumber }) }.filter { !$0.isEmpty }
    }

    /// How many words `a` and `b` have in the same order (their longest common run, gaps allowed).
    private static func commonWords(_ a: [String], _ b: [String]) -> Int {
        var previous = [Int](repeating: 0, count: b.count + 1)
        for word in a {
            var current = [Int](repeating: 0, count: b.count + 1)
            for (index, other) in b.enumerated() { current[index + 1] = word == other ? previous[index] + 1 : max(previous[index + 1], current[index]) }
            previous = current
        }
        return previous[b.count]
    }

    /// How loud the editor's preview plays from 0.5 s to 3.5 s, as its audio mix has it: RMS, in dB under full scale.
    private static func previewLevel(_ editor: VideoEditorWindowController) async throws -> Double {
        guard let item = editor.playerItemForTesting else { throw failure("The editor has no preview") }
        let tracks = try await item.asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw failure("The preview has no sound") }
        let reader = try AVAssetReader(asset: item.asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: 0.5, preferredTimescale: 600), end: CMTime(seconds: 3.5, preferredTimescale: 600))
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        output.audioMix = item.audioMix
        reader.add(output)
        guard reader.startReading() else { throw failure("The preview's sound can't be read: " + (reader.error.map(describe) ?? "no reason")) }
        var sum = 0.0, count = 0
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var values = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            values.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            sum += values.reduce(0) { $0 + Double($1 * $1) }
            count += values.count
        }
        guard reader.status == .completed, count > 0 else { throw failure("The preview's sound can't be read: " + (reader.error.map(describe) ?? "nothing came")) }
        return 10 * log10(max(sum / Double(count), 1e-12))
    }

    /// Which of the fixture's colors `image` shows at `point` (top-left pixels): red, green, blue or other.
    private static func shade(_ image: CGImage, _ point: CGPoint) -> String {
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: -point.x.rounded(.down), y: -(CGFloat(image.height) - 1 - point.y.rounded(.down)),
                                            width: CGFloat(image.width), height: CGFloat(image.height)))
        }
        let (r, g, b) = (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
        if r > 150 && g < 110 && b < 110 { return "red" }
        if g > 150 && r < 110 && b < 110 { return "green" }
        if b > 150 && r < 110 && g < 130 { return "blue" }
        return "other \(r),\(g),\(b)"
    }

    // MARK: Helpers

    /// The middle of the key card shown at the bottom, in top-left points of the recorded area.
    private static func keyCardPatch(_ events: RecordingEvents) -> CGRect {
        let width = events.source.frame.width, height = events.source.frame.height
        return CGRect(x: width / 2 - 24, y: height - VideoKeysStyle.margin - VideoKeysStyle.height + 10, width: 48, height: VideoKeysStyle.height - 20)
    }

    /// The share of pixels in `rect` (top-left points of the recorded area) where a channel differs by more than a
    /// quarter between two frames; 1 when their sizes differ.
    private static func editorChange(_ a: CGImage, _ b: CGImage, in rect: CGRect, events: RecordingEvents) -> Double {
        let scale = CGFloat(a.width) / events.source.frame.width
        let area = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale).integral
        func pixels(_ image: CGImage) -> [UInt8]? {
            let width = Int(area.width), height = Int(area.height)
            guard let crop = image.cropping(to: area),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let data = context.data else { return nil }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
        }
        guard a.width == b.width, a.height == b.height, let first = pixels(a), let second = pixels(b), !first.isEmpty else { return 1 }
        var differing = 0
        for index in stride(from: 0, to: first.count, by: 4)
        where (0..<3).contains(where: { abs(Int(first[index + $0]) - Int(second[index + $0])) > 64 }) { differing += 1 }
        return Double(differing) / Double(first.count / 4)
    }
}

// MARK: - Annotation (shot-edit)

/// shot-edit's items with real windows and input: in the capture overlay, L drawing a line, the mosaic's and the
/// spotlight's style bars, and an ellipse spotlight in the capture; a text box typed past its width and widened by its
/// right edge; in the editor, ⌘R and ⌘L, both flips, a crop ratio and Image Size, checked by what Copy hands out;
/// Beautify's wallpapers, a preset saved, applied and deleted, Auto Balance and the desktop picture; Resize… and the
/// crop's guides; the eyedropper and favorite colors in the editor and the overlay; the font size stepper and Mono; and
/// the editor's keys: ⌘D, the color and size keys, and a tool keeping the color it was given.
extension RuntimeE2E {
    /// Each check stands alone; a failure is listed in `report["annotationFailures"]` and the run goes on, and
    /// `report["annotationStatus"]` sums them up. The settings changed are put back and the captures made leave history.
    private static func checkAnnotationTools(fixture: NSRunningApplication, frame: NSRect, screen: NSScreen, in directory: URL,
                                             report: inout [String: Any], verify: (Bool, String) throws -> Void) async {
        let settings = AppSettings.shared, defaults = settings.defaults
        // The style an overlay starts with, Beautify's presets and default, and what follows a capture.
        let saved = ["AnnotationColor", "AnnotationSize", "AnnotationToolStyles", "RecentColors", "FavoriteColors", "Beautify", "BeautifyImageFile", "BeautifyPresets", "AutoApplyBeautify",
                     "CaptureOnRelease", "LastCaptureArea", "ShowCaptureHints", "ShowQuickOverlay", "OpenEditorAfterCapture", "SaveAfterCapture"]
            .map { (key: "ENShot." + $0, value: defaults.object(forKey: "ENShot." + $0)) }
        defer {
            for (key, value) in saved { defaults.set(value, forKey: key) }
            NotificationCenter.default.post(name: .settingsChanged, object: settings)
        }
        settings.captureOnRelease = false; settings.showCaptureHints = false; settings.showQuickOverlay = false
        settings.openEditorAfterCapture = false; settings.saveAfterCapture = false; settings.autoApplyBeautify = false
        let existing = annotationEntries()
        var details: [String: Any] = [:], failures: [String] = []
        func attempt(_ name: String, _ check: () async throws -> Void) async {
            do { try await check() } catch { failures.append(name + ": " + error.localizedDescription) }
            ScreenshotCoordinator.shared.closeOverlay()
        }
        let region = NSRect(x: frame.minX + 40, y: frame.minY + 60, width: min(560, frame.width - 80), height: min(400, frame.height - 120))
        // The parts that capture or click the fixture stop at once, naming it, when another app's window (a privacy
        // prompt, say) is over it.
        let scene = FlowScene(fixture: fixture, frame: flowFixtureWindow(fixture)?.frame ?? frame, screen: screen, directory: directory)
        func uncovered() throws {
            let covering = flowWindowsCovering(scene)
            guard covering.isEmpty else { throw failure("the fixture is covered by " + covering.joined(separator: "; ")) }
        }
        await attempt("overlay tools") { try uncovered(); try await checkAnnotationOverlay(fixture, region, directory, &details, verify) }
        await attempt("text box") { try uncovered(); try await checkAnnotationTextBox(fixture, region, &details, verify) }
        await attempt("overlay eyedropper") { try uncovered(); try await checkAnnotationOverlayEyedropper(fixture, region, &details, verify) }
        var editor: ProjectEditorController?
        await attempt("opening the editor") { try uncovered(); editor = try await annotationEditor(region, screen) }
        if let editor {
            await attempt("insert screenshot") { try await checkAnnotationInsertion(editor, scene: scene, verify: verify) }
            await attempt("turns and crop") { try await checkAnnotationEditorGeometry(editor, &details, verify) }
            await attempt("beautify") { try await checkAnnotationBeautify(editor, &details, verify) }
            await attempt("desktop picture") { try await checkAnnotationDesktopPicture(editor, &details, verify) }
            await attempt("resize") { try await checkAnnotationResize(editor, &details, verify) }
            await attempt("eyedropper") { try await checkAnnotationEyedropper(editor, &details, verify) }
            await attempt("text size") { try await checkAnnotationTextSize(editor, &details, verify) }
            await attempt("duplicate drag") { try await checkAnnotationDuplicateDrag(editor, &details, verify) }
            await attempt("keys") { try await checkAnnotationKeys(editor, &details, verify) }
            await attempt("drag out") { try uncovered(); try await checkAnnotationDragOut(editor, scene.frame, directory, &details, verify) }
            editor.close()
        }
        try? await wait("the last capture saved", seconds: 5) { CaptureWork.pendingCount == 0 }
        for id in annotationEntries().subtracting(existing) { try? CaptureStore.shared.delete(id) }
        report["annotation"] = details
        report["annotationFailures"] = failures
        report["annotationStatus"] = failures.isEmpty ? "passed" : "failed"
    }

    private static func checkAnnotationInsertion(_ editor: ProjectEditorController, scene: FlowScene,
                                                  verify: (Bool, String) throws -> Void) async throws {
        guard let window = editor.window else { throw failure("No editor for screenshot insertion") }
        defer { ScreenshotCoordinator.shared.closeOverlay() }
        let before = editor.canvas.document.annotations.map(\.id), existing = annotationEntries()
        let clipboard = NSPasteboard.general.changeCount
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        try await wait("insertion editor owns keyboard focus") {
            window.isKeyWindow && NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        }
        postKey(34, flags: [.maskCommand, .maskShift])
        try await wait("insert screenshot overlay") {
            ScreenshotCoordinator.shared.canvasForDiagnostics?.insertsImage == true
                && ScreenshotCoordinator.shared.canvasForDiagnostics?.isAwaitingScreenImage == false
                && ScreenshotCoordinator.shared.canvasForDiagnostics?.window?.isKeyWindow == true
        }
        try verify(!window.isVisible, "⌘⇧I hides the editor while its screenshot is selected")
        try verify(NSApp.activationPolicy() == .regular, "the temporarily hidden insertion editor keeps its Dock policy steady")
        let start = NSPoint(x: scene.frame.minX + 60, y: scene.frame.minY + 120)
        let end = NSPoint(x: start.x + 180, y: start.y + 100)
        postMouse(.mouseMoved, at: start); postMouse(.leftMouseDown, at: start)
        try await pause(0.05)
        postMouse(.leftMouseDragged, at: end); try await pause(0.05)
        postMouse(.leftMouseUp, at: end); try await pause(0.1)
        postKey(36)
        try await wait("screenshot inserted in its original editor") {
            window.isVisible && editor.canvas.document.annotations.count == before.count + 1
        }
        try verify(editor.canvas.document.annotations.last?.tool == .image && annotationEntries() == existing
                   && NSPasteboard.general.changeCount == clipboard,
                   "a real selection inserts an image layer without a new History entry or clipboard change")
        postKey(6, flags: .maskCommand)
        try await wait("undo screenshot insertion") { editor.canvas.document.annotations.map(\.id) == before }
        var escapeTarget = "not received"
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                escapeTarget = "window \(event.windowNumber), responder \(String(describing: event.window?.firstResponder))"
            }
            return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        func state() -> String {
            let canvas = ScreenshotCoordinator.shared.canvasForDiagnostics
            return "policy \(NSApp.activationPolicy().rawValue), active \(NSApp.isActive), editor visible \(window.isVisible), "
                + "overlay \(canvas?.window?.windowNumber ?? 0), key \(canvas?.window?.isKeyWindow ?? false), "
                + "responder \(String(describing: canvas?.window?.firstResponder)), waiting \(canvas?.isAwaitingScreenImage ?? true)"
        }
        for _ in 0..<3 {
            escapeTarget = "not received"
            postKey(34, flags: [.maskCommand, .maskShift])
            try await wait("second insertion overlay accepts keyboard input") {
                ScreenshotCoordinator.shared.canvasForDiagnostics?.insertsImage == true
                    && ScreenshotCoordinator.shared.canvasForDiagnostics?.isAwaitingScreenImage == false
                    && ScreenshotCoordinator.shared.canvasForDiagnostics?.window?.isKeyWindow == true
            }
            let beforeEscape = state()
            postKey(53)
            do { try await wait("cancel returns to the original editor") { window.isVisible && !ScreenshotCoordinator.shared.isShowingOverlay } }
            catch { throw failure("Insertion cancel: before [\(beforeEscape)], after [\(state())], Escape \(escapeTarget)") }
            try verify(editor.canvas.document.annotations.map(\.id) == before, "Esc cancels a real insertion and restores the unchanged editor")
        }
    }

    private static func runEditorFeatures(in directory: URL) async {
        var report: [String: Any] = ["scope": "editorFeatures", "host": ProcessInfo.processInfo.hostName]
        var checks: [String] = []
        func verify(_ passed: Bool, _ label: String) throws {
            guard passed else { throw failure(label) }
            checks.append(label)
        }
        defer {
            ScreenshotCoordinator.shared.closeOverlay()
            report["checks"] = checks
            report["completedAt"] = ISO8601DateFormatter().string(from: Date())
            RecognitionHelper.writeReadingTrace(to: directory.appendingPathComponent("recognition-trace.json"))
            try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("report.json"), options: .atomic)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try verify(CGPreflightScreenCaptureAccess() && AXIsProcessTrusted(), "screen capture and Accessibility are allowed for native editor checks")
            guard let fixture = NSRunningApplication.runningApplications(withBundleIdentifier: "com.lionheart.enshort.fixture").first,
                  let screen = NSScreen.screens.first else { throw failure("No editor acceptance fixture") }
            try CaptureDocument.png(from: await capture(screen)).write(to: directory.appendingPathComponent("environment.png"))
            fixture.activate(options: []); try await pause()
            let frame = try await flowSettledFrame(of: fixture)
            let editor = try await annotationEditor(frame.insetBy(dx: 60, dy: 60), screen)
            defer { editor.close() }
            try await wait("editor registered in Dock") { NSApp.activationPolicy() == .regular }
            try verify(true, "opening an editor directly gives it a Dock icon and application-switcher entry")
            let settings = SettingsWindowController.shared
            settings.show()
            settings.close()
            try await pause()
            try verify(NSApp.activationPolicy() == .regular, "closing Settings leaves an open editor in the Dock")
            editor.window?.miniaturize(nil)
            try await wait("editor minimized") { editor.window?.isMiniaturized == true }
            try verify(NSApp.activationPolicy() == .regular, "a minimized editor keeps its Dock presence")

            fixture.activate(options: []); try await pause()
            guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { throw failure("No Dock") }
            func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
                var result: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
                return result
            }
            func dockItem(_ element: AXUIElement, depth: Int = 0) -> AXUIElement? {
                if value(element, kAXRoleAttribute) as? String == "AXDockItem",
                   value(element, kAXTitleAttribute) as? String == NSRunningApplication.current.localizedName { return element }
                guard depth < 5 else { return nil }
                return (value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).lazy.compactMap { dockItem($0, depth: depth + 1) }.first
            }
            guard let icon = dockItem(AXUIElementCreateApplication(dock.processIdentifier)),
                  AXUIElementPerformAction(icon, kAXPressAction as CFString) == .success else { throw failure("NeatShot's Dock icon could not be pressed") }
            try await wait("Dock restores minimized editor") { editor.window?.isKeyWindow == true && editor.window?.isMiniaturized == false }
            try verify(true, "pressing the actual Dock icon restores the minimized editor as the key window")
            fixture.activate(options: []); try await pause()
            // The system app switcher needs a real modifier press and release, not just Command flags on Tab.
            let commandDown = CGEvent(keyboardEventSource: nil, virtualKey: 55, keyDown: true)
            commandDown?.flags = .maskCommand; commandDown?.post(tap: .cghidEventTap)
            try await pause(0.05)
            for down in [true, false] {
                let tab = CGEvent(keyboardEventSource: nil, virtualKey: 48, keyDown: down)
                tab?.flags = .maskCommand; tab?.post(tap: .cghidEventTap)
            }
            try await pause(0.15)
            let commandUp = CGEvent(keyboardEventSource: nil, virtualKey: 55, keyDown: false)
            commandUp?.flags = []; commandUp?.post(tap: .cghidEventTap)
            try await wait("Command-Tab returns to editor") { NSApp.isActive && editor.window?.isKeyWindow == true }
            try verify(true, "a real Command-Tab returns from the fixture to the open editor")

            var failures: [String] = []
            do { try await checkAnnotationInsertion(editor, scene: FlowScene(fixture: fixture, frame: frame, screen: screen, directory: directory), verify: verify) }
            catch { failures.append("Screenshot insertion: " + error.localizedDescription) }
            do { try await checkAppearanceFiles(editor, in: directory, verify: verify) }
            catch { failures.append("Appearance files: " + error.localizedDescription) }
            do { try await checkFileServices(in: directory, verify: verify) }
            catch { failures.append("Finder Services: " + error.localizedDescription) }
            do {
                let entry = try RuntimeEditorMedia.add(in: directory)
                defer { try? CaptureStore.shared.delete(entry) }
                guard let video = VideoEditorWindowController.show(entryID: entry) else { throw failure("No video editor") }
                defer { video.close() }
                try await wait("video editor loaded") { video.info != nil && video.hasPosterForTesting }
                video.show(.look)
                func chooseFraming(_ mode: VideoFraming) async throws {
                    guard let popup = video.window?.contentView?.descendant("video.look.framing", as: NSPopUpButton.self),
                          let item = popup.menu?.items.first(where: { $0.title == mode.title }) else { throw failure("Missing framing menu item") }
                    var dismissed = false
                    let end = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in dismissed = true }
                    defer { NotificationCenter.default.removeObserver(end) }
                    try await click("video.look.framing", in: video.window)
                    try await wait("framing menu item is on screen") { item.accessibilityFrame().width > 0 && item.accessibilityFrame().height > 0 }
                    let frame = item.accessibilityFrame(), point = NSPoint(x: frame.midX, y: frame.midY)
                    postMouse(.mouseMoved, at: point); try await pause(0.1)
                    postMouse(.leftMouseDown, at: point); try await pause(0.04); postMouse(.leftMouseUp, at: point)
                    try await wait(mode.title + " selected in inspector") { video.edit.look?.framing == mode }
                    try await wait("framing menu dismisses") { dismissed }
                    try await pause(0.25)
                }
                try await chooseFraming(.fill)
                try verify(true, "real clicks choose Fill Canvas from its visible native menu item")
                try await chooseFraming(.followPointer)
                try verify(true, "real clicks choose Follow Pointer from its visible native menu item")
                try await click("video.play", in: video.window)
                try await wait("follow-pointer preview plays") { video.isPlaying && video.currentTime > 0.15 }
                try await click("video.play", in: video.window)
                try await wait("follow-pointer preview pauses") { !video.isPlaying && video.hasPosterForTesting }
                try verify(video.edit.look?.framing == .followPointer, "Follow Pointer plays and pauses in the native preview without losing its setting")
            } catch { failures.append("Video framing: " + error.localizedDescription) }
            report["editorFeaturesFailures"] = failures
            report["status"] = failures.isEmpty ? "passed" : "failed"
            if !failures.isEmpty { report["error"] = failures.joined(separator: "; ") }
        } catch {
            report["status"] = "failed"; report["error"] = error.localizedDescription
            report["frontmostApplication"] = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
            report["applicationActive"] = NSApp.isActive
        }
    }

    private static func checkFileServices(in directory: URL, verify: (Bool, String) throws -> Void) async throws {
        let context = CGContext(data: nil, width: 800, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(.white); context.fill(CGRect(x: 0, y: 0, width: 800, height: 180))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("NEATSHOT SERVICE 42" as NSString).draw(at: NSPoint(x: 35, y: 70),
            withAttributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        let url = directory.appendingPathComponent("service-acceptance.png")
        try CaptureDocument.png(from: context.makeImage()!).write(to: url)
        let board = NSPasteboard(name: NSPasteboard.Name("NeatShot-Service-Acceptance-" + UUID().uuidString))
        defer { board.releaseGlobally() }
        board.writeObjects([url as NSURL])
        func perform(_ title: String) throws {
            let localized = Bundle.main.localizedString(forKey: title, value: title, table: "ServicesMenu")
            guard NSPerformService(localized, board) || (localized != title && NSPerformService(title, board)) else {
                throw failure("The registered Service could not be invoked: " + localized)
            }
        }
        let existing = annotationEntries()
        try perform("Annotate with NeatShot")
        var made: UUID?
        defer { if let made { ProjectEditorController.showOpenEditor(made)?.close(); try? CaptureStore.shared.delete(made) } }
        try await wait("Service opens its selected image in the editor") {
            made = annotationEntries().subtracting(existing).first
            return made.flatMap { ProjectEditorController.showOpenEditor($0) } != nil
        }
        try verify(made.flatMap { CaptureStore.shared.entry($0) }?.kind == .imported,
                   "the installed Annotate Service opens its selected image as an editable History capture")
        let pins = Set(PinManager.shared.controllers.map { ObjectIdentifier($0) })
        try perform("Pin with NeatShot")
        try await wait("Service pins selected image") { PinManager.shared.controllers.contains { !pins.contains(ObjectIdentifier($0)) } }
        let added = PinManager.shared.controllers.filter { !pins.contains(ObjectIdentifier($0)) }
        try verify(!added.isEmpty, "the installed Pin Service displays its selected image as a floating pin")
        added.forEach { $0.close() }
        let clipboard = NSPasteboard.general.changeCount
        try perform("Copy Text with NeatShot")
        try await wait("Service copies selected image text", seconds: 30) {
            NSPasteboard.general.changeCount != clipboard && NSPasteboard.general.string(forType: .string)?.contains("NEATSHOT SERVICE 42") == true
        }
        try verify(true, "the installed Copy Text Service recognizes its selected image and copies its text")
    }

    private static func checkAppearanceFiles(_ editor: ProjectEditorController, in directory: URL,
                                             verify: (Bool, String) throws -> Void) async throws {
        guard let window = editor.window else { throw failure("No appearance editor") }
        let settings = AppSettings.shared, saved = settings.beautifyPresets
        settings.beautifyPresets = []
        defer { settings.beautifyPresets = saved; window.attachedSheet?.cancelOperation(nil) }
        func type(_ text: String) {
            let characters = Array(text.utf16)
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)
            characters.withUnsafeBufferPointer { event?.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
            event?.post(tap: .cghidEventTap)
        }
        func choose(_ path: String) async throws {
            try await wait("appearance file chooser") { window.attachedSheet != nil }
            try await pause(0.4)
            postKey(5, flags: [.maskCommand, .maskShift])
            try await pause(0.4)
            type(path); try await pause(0.2); postKey(36)
            try await pause(0.6); postKey(36)
        }
        try await annotationClick("editor.tab.beautify", in: window)
        try await annotationClick("editor.beautify.wallpaper.0", in: window)
        let expected = editor.canvas.document.beautify
        let url = directory.appendingPathComponent("native-look.neatshotpreset")
        try await annotationClick("editor.beautify.exportPreset", in: window)
        try await choose(url.path)
        try await wait("appearance preset written", seconds: 12) { FileManager.default.fileExists(atPath: url.path) && window.attachedSheet == nil }
        let portable = try AppearancePreset.read(url)
        try verify(portable.screenshot == expected, "the native Export Preset chooser writes the editor's complete appearance")
        try await annotationClick("editor.beautify.wallpaper.1", in: window)
        try await annotationClick("editor.beautify.importPreset", in: window)
        try await choose(url.path)
        try await wait("appearance preset imported", seconds: 12) {
            settings.beautifyPresets.count == 1 && editor.canvas.document.beautify == expected && window.attachedSheet == nil
        }
        try verify(true, "the native Import Preset chooser saves and applies the portable appearance")
        try verify(NSWorkspace.shared.open(url), "macOS opens the registered appearance-preset document type")
        try await wait("opened preset delivered to installed app", seconds: 12) { settings.beautifyPresets.count == 2 }
        try verify(settings.beautifyPresets[0].name != settings.beautifyPresets[1].name,
                   "opening a preset file reaches the installed app and keeps both same-name presets")
        try await annotationClick("editor.beautify.importPreset", in: window)
        try await wait("cancelled appearance chooser") { window.attachedSheet != nil }
        // The remote file panel attaches before its opening animation accepts keys, as in choose(_:).
        try await pause(0.5)
        postKey(53)
        try await wait("appearance chooser cancelled") { window.attachedSheet == nil }
        try verify(settings.beautifyPresets.count == 2 && editor.canvas.document.beautify == expected,
                   "Escape cancels preset import without changing the saved styles or editor")
    }

    // MARK: The checks

    /// L draws a line; the mosaic starts as a rectangle, without stroke sizes; the spotlight's style bar holds only its
    /// shapes, and the ellipse picked there with a real click keeps the light inside an ellipse in the capture.
    private static func checkAnnotationOverlay(_ fixture: NSRunningApplication, _ region: NSRect, _ directory: URL, _ details: inout [String: Any],
                                               _ verify: (Bool, String) throws -> Void) async throws {
        let (canvas, panel) = try await annotationOverlay(fixture, region)
        func shown() -> [String] { canvas.toolbar.styleBar.subviews.compactMap { $0.identifier?.rawValue }.filter { $0.hasPrefix("overlay.style.") } }
        postKey(37)
        try await wait("L chooses the line tool", seconds: 3) { canvas.toolbar.selectedTool == .line }
        try await annotationDrag(NSPoint(x: region.minX + 30, y: region.maxY - 30), NSPoint(x: region.minX + 200, y: region.maxY - 80))
        try await wait("the line is drawn", seconds: 3) { canvas.annotations.last?.tool == .line }
        try verify(true, "in the overlay, L and a real drag draw a line")

        postKey(46)
        try await wait("M chooses the mosaic", seconds: 3) { canvas.toolbar.selectedTool == .mosaic }
        details["mosaicStyleBar"] = shown()
        try verify(canvas.toolbar.mosaicShape == .rectangle && shown().contains("overlay.style.mosaic.\(MosaicShape.rectangle.rawValue)")
                   && !shown().contains { $0.hasPrefix("overlay.style.size.") }, "the mosaic starts as a rectangle, without stroke sizes")

        postKey(3)
        try await wait("F chooses the spotlight", seconds: 3) { canvas.toolbar.selectedTool == .spotlight }
        details["spotlightStyleBar"] = shown()
        try verify(shown() == SpotlightShape.allCases.map { "overlay.style.spotlight.\($0.rawValue)" }, "the spotlight's style bar shows only its shapes")
        try await click("overlay.style.spotlight.\(SpotlightShape.ellipse.rawValue)", in: panel)
        try await wait("a real click picks the ellipse", seconds: 3) { canvas.toolbar.spotlightShape == .ellipse }
        let light = NSRect(x: region.midX + 20, y: region.maxY - 200, width: region.width / 2 - 50, height: 160)
        try await annotationDrag(NSPoint(x: light.minX, y: light.maxY), NSPoint(x: light.maxX, y: light.minY))
        try await wait("the spotlight is drawn", seconds: 3) { canvas.annotations.last?.tool == .spotlight }
        try verify(canvas.annotations.last?.spotlightShape == .ellipse, "a spotlight drawn after picking the ellipse is an ellipse")

        // Done saves the capture: the middle of the ellipse is as captured, the corners of its box are dimmed with the rest.
        let before = annotationEntries()
        try await click("overlay.done", in: panel)
        let document = try await annotationNewCapture(after: before)
        guard let spot = document.annotations.first(where: { $0.tool == .spotlight }), let base = document.baseCGImage else {
            throw failure("The capture lost its spotlight")
        }
        let rendered = try document.renderedCGImage()
        try? document.renderedPNG().write(to: directory.appendingPathComponent("annotation-overlay.png"))
        let scale = CGFloat(base.width) / document.logicalSize.width, box = spot.boundingRect
        // Points from the bottom left, as annotations are, to pixels from the top left.
        func pixel(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * scale, y: (document.logicalSize.height - y) * scale) }
        let points = [pixel(box.midX, box.midY), pixel(box.minX + 6, box.maxY - 6)]
        let captured = annotationPixels(base, points), shownPixels = annotationPixels(rendered, points)
        details["spotlight"] = ["tools": document.annotations.map(\.tool.title), "box": "\(box)", "captured": captured, "rendered": shownPixels]
        try verify(document.annotations.map(\.tool) == [.line, .spotlight] && spot.spotlightShape == .ellipse, "the capture keeps the line and the ellipse spotlight")
        try verify(annotationClose(captured[0], shownPixels[0], within: 6) && annotationLuma(shownPixels[1]) < annotationLuma(captured[1]) - 20,
                   "an ellipse spotlight lights an ellipse: its box's corners are dimmed")
    }

    /// A text box dragged out wraps what's typed past its width; its right edge, dragged with a real mouse, widens it and
    /// the text rewraps into fewer lines, and Esc keeps it at that width.
    private static func checkAnnotationTextBox(_ fixture: NSRunningApplication, _ region: NSRect, _ details: inout [String: Any],
                                               _ verify: (Bool, String) throws -> Void) async throws {
        let (canvas, panel) = try await annotationOverlay(fixture, region)
        postKey(17)
        try await wait("T chooses the text tool", seconds: 3) { canvas.toolbar.selectedTool == .text }
        let top = NSPoint(x: region.minX + 30, y: region.minY + 160)
        try await annotationDrag(top, NSPoint(x: top.x + 120, y: top.y - 36))
        var editor: OverlayTextEditor? { canvas.descendant("overlay.textEditor", as: OverlayTextEditor.self) }
        try await wait("a text box opens", seconds: 3) { editor.map { panel.firstResponder === $0 } == true }
        guard let box = editor, let width = box.wrapWidth else { throw failure("The text box has no width") }
        let typed = "the box wraps the text inside"
        for character in typed { postKey(annotationKeyCodes[character]!); try await pause(0.03) }
        try await wait("the typed text", seconds: 5) { box.string.count == typed.count }
        let line = box.layoutManager?.defaultLineHeight(for: box.font ?? .systemFont(ofSize: 14)) ?? 20, wrapped = box.frame.height
        details["textBox"] = ["text": box.string, "width": width, "height": wrapped, "line": line]
        try verify(abs(width - 120) <= 2 && box.string.lowercased() == typed && wrapped >= line * 2,
                   "text typed past the width of the box dragged out wraps inside it")
        // The right edge, as a person drags it.
        let edge = panel.convertPoint(toScreen: box.convert(NSPoint(x: box.bounds.maxX - 2, y: box.bounds.midY), to: nil))
        try await annotationDrag(edge, NSPoint(x: edge.x + 280, y: edge.y))
        try await wait("the box widens", seconds: 3) { (box.wrapWidth ?? 0) > width + 200 }
        details["textBoxWidened"] = ["width": box.wrapWidth ?? 0, "height": box.frame.height]
        try verify(box.frame.height < wrapped, "dragging the text box's right edge widens it, and the text rewraps into fewer lines")
        postKey(53)
        try await wait("Esc keeps the text", seconds: 3) { canvas.annotations.last?.tool == .text }
        try verify(canvas.annotations.last?.textWidth == box.wrapWidth, "the text keeps the width it was given")
    }

    /// ⌘R and ⌘L typed, then both flips, 1:1 and Image Size 50% in crop mode; Copy hands out the square at half its pixels.
    private static func checkAnnotationEditorGeometry(_ editor: ProjectEditorController, _ details: inout [String: Any],
                                                      _ verify: (Bool, String) throws -> Void) async throws {
        let canvas = editor.canvas
        guard let window = editor.window, let original = canvas.document.basePixels else { throw failure("The editor has no image") }
        let size = canvas.document.logicalSize, width = CGFloat(original.width), height = CGFloat(original.height)
        // Pixels across the image now, each compared with where `source` says it was in the original (from the top left).
        func moved(_ label: String, _ source: (CGPoint) -> CGPoint) throws -> Bool {
            guard let image = canvas.document.basePixels else { throw failure(label + ": the image is gone") }
            let points = (1...5).flatMap { i in (1...5).map { j in CGPoint(x: image.width * i / 6, y: image.height * j / 6) } }
            return zip(annotationPixels(image, points), annotationPixels(original, points.map(source))).allSatisfy { annotationClose($0, $1, within: 2) }
        }
        postKey(15, flags: .maskCommand)
        try await wait("⌘R turns the image") { canvas.document.logicalSize == NSSize(width: size.height, height: size.width) && !canvas.isTurning }
        try verify(try moved("⌘R") { CGPoint(x: $0.y, y: height - 1 - $0.x) }, "a real ⌘R turns the editor's image right, pixel for pixel")
        postKey(37, flags: .maskCommand)
        try await wait("⌘L turns it back") { canvas.document.logicalSize == size && !canvas.isTurning }
        try verify(try moved("⌘L") { $0 }, "a real ⌘L turns it back left")

        try await annotationClick("editor.tool.crop", in: window)
        try await wait("crop mode", seconds: 3) { canvas.isCropping }
        try await annotationClick("editor.crop.flipHorizontal", in: window)
        try await wait("Flip Horizontal") { canvas.undoManager?.undoActionName == ImageTurn.horizontal.title && !canvas.isTurning }
        try verify(try moved("Flip Horizontal") { CGPoint(x: width - 1 - $0.x, y: $0.y) }, "a real click on Flip Horizontal mirrors the image")
        try await annotationClick("editor.crop.flipVertical", in: window)
        try await wait("Flip Vertical") { canvas.undoManager?.undoActionName == ImageTurn.vertical.title && !canvas.isTurning }
        try verify(try moved("Flip Vertical") { CGPoint(x: width - 1 - $0.x, y: height - 1 - $0.y) }, "and Flip Vertical turns it upside down")

        guard let content = window.contentView, let ratio = content.descendant("editor.crop.ratio", as: NSPopUpButton.self),
              let square = CropRatio.allCases.firstIndex(of: .square), let sizes = content.descendant("editor.crop.size", as: NSPopUpButton.self),
              let half = sizes.itemArray.firstIndex(where: { $0.title == "50%" }) else { throw failure("Crop mode lacks its ratio or size menu") }
        // Each menu's item is chosen as AppKit does once a person picks it.
        ratio.selectItem(at: square); ratio.sendAction(ratio.action, to: ratio.target)
        let side = min(size.width, size.height)
        try verify(canvas.document.crop.map { abs($0.width - side) < 1 && abs($0.height - side) < 1 && abs($0.midX - size.width / 2) < 1
                       && abs($0.midY - size.height / 2) < 1 } == true, "1:1 crops to the largest centered square")
        sizes.selectItem(at: half); sizes.sendAction(sizes.action, to: sizes.target)
        try verify(canvas.document.outputScale == 0.5, "Image Size 50% halves the export")
        try await annotationClick("editor.tool.crop", in: window)
        try await wait("crop mode ends", seconds: 3) { !canvas.isCropping }

        let board = NSPasteboard.general
        board.clearContents()
        try await annotationClick("editor.copy", in: window)
        func copied() -> NSSize? { board.data(forType: .png).flatMap(NSBitmapImageRep.init(data:)).map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) } }
        try await wait("Copy puts the image on the clipboard") { copied() != nil }
        let expected = canvas.document.exportPixelSize, pixels = (side * width / size.width * 0.5).rounded()
        details["editorCopy"] = ["copied": "\(copied() ?? .zero)", "expected": "\(expected)", "side": side]
        try verify(copied() == expected && abs(expected.width - pixels) <= 1 && abs(expected.height - pixels) <= 1,
                   "Copy hands out the square crop at half its pixels")
    }

    /// A wallpaper picked with a real click; Save Preset with a typed name; the preset applied with a click and deleted
    /// from its menu, leaving the presets and the default background as they were; Auto Balance centering the capture.
    private static func checkAnnotationBeautify(_ editor: ProjectEditorController, _ details: inout [String: Any],
                                                _ verify: (Bool, String) throws -> Void) async throws {
        let canvas = editor.canvas, settings = AppSettings.shared, wallpapers = BeautifyWallpaper.allCases
        guard let window = editor.window else { throw failure("The editor has no window") }
        let presets = settings.beautifyPresets, standard = settings.defaultBeautify
        var beautify: BeautifyStyle? { canvas.document.beautify }
        try await annotationClick("editor.tab.beautify", in: window)
        try await wait("the Beautify pane", seconds: 3) { window.contentView?.descendant("editor.beautify.wallpaper.0")?.isHiddenOrHasHiddenAncestor == false }
        try await annotationClick("editor.beautify.wallpaper.0", in: window)
        try await wait("a wallpaper", seconds: 3) { beautify?.wallpaper == wallpapers[0] && beautify?.enabled == true }
        try await annotationClick("editor.beautify.align.0", in: window)
        try await wait("top-left alignment", seconds: 3) { beautify?.alignment == 0 }
        try verify(true, "a real click picks a wallpaper and turns the background on")

        // Save Preset asks for the name, typed here.
        try await annotationClick("editor.beautify.savePreset", in: window)
        try await wait("the preset's name is asked", seconds: 3) { window.attachedSheet != nil }
        try await pause(0.3)
        let name = "e2e preset"
        for character in name { postKey(annotationKeyCodes[character]!); try await pause(0.03) }
        postKey(36)
        try await wait("the preset is saved", seconds: 5) { window.attachedSheet == nil && settings.beautifyPresets.count == presets.count + 1 }
        let added = settings.beautifyPresets.last
        details["savedPreset"] = added?.name ?? "none"
        try verify(added?.name.lowercased().hasSuffix(name) == true && added?.style.wallpaper == wallpapers[0] && added?.style.alignment == 0,
                   "Save Preset keeps the background under the name typed")

        try await annotationClick("editor.beautify.wallpaper.1", in: window)
        try await wait("another wallpaper", seconds: 3) { beautify?.wallpaper == wallpapers[1] }
        let pill = "editor.beautify.saved.\(presets.count)"
        try await annotationClick(pill, in: window)
        try await wait("the preset is applied", seconds: 3) { beautify?.wallpaper == wallpapers[0] && beautify?.alignment == 0 }
        try verify(true, "a real click on the saved preset applies it")

        // Delete Preset from the pill's menu: the menu opens on a real right click, and its item is chosen with the keys.
        guard let button = window.contentView?.descendant(pill) else { throw failure("The saved preset has no button") }
        let point = try annotationVisiblePoint(button, in: window)
        postMouse(.mouseMoved, at: point); try await pause(0.1)
        annotationRightClick(at: point); try await pause(0.4)
        // Export Preset precedes Delete Preset in the menu.
        postKey(125); postKey(125); try await pause(0.1); postKey(36)
        do { try await wait("Delete Preset", seconds: 3) { settings.beautifyPresets == presets } } catch { postKey(53); throw error }
        try verify(settings.defaultBeautify == standard, "Delete Preset leaves the presets and the default background as they were")

        let balanced = beautify, crop = canvas.document.crop
        try await annotationClick("editor.beautify.balance", in: window)
        try await wait("Auto Balance", seconds: 3) { beautify != balanced || canvas.document.crop != crop }
        details["autoBalance"] = ["alignment": beautify?.alignment ?? -1, "crop": "\(crop.map { "\($0)" } ?? "none") → \(canvas.document.crop.map { "\($0)" } ?? "none")"]
        try verify(beautify?.alignment == 4, "Auto Balance centers the capture")
    }

    /// Resize… with a real click, 50 typed and Return: the image's pixels halve; ⌘Z gives them back.
    private static func checkAnnotationResize(_ editor: ProjectEditorController, _ details: inout [String: Any],
                                              _ verify: (Bool, String) throws -> Void) async throws {
        let canvas = editor.canvas
        guard let window = editor.window else { throw failure("The editor has no window") }
        editor.selectInspector(.annotate)
        if !canvas.isCropping { try await annotationClick("editor.tool.crop", in: window) }
        try await wait("crop mode", seconds: 3) { canvas.isCropping }
        let pixels = canvas.pixelSize, size = canvas.document.logicalSize, png = canvas.document.basePNG
        let expected = CGSize(width: (pixels.width / 2).rounded(), height: (pixels.height / 2).rounded())
        try await annotationClick("editor.crop.resize", in: window)
        var fields: NSView? { window.attachedSheet?.contentView }
        try await wait("the Resize sheet", seconds: 3) { fields?.descendant("editor.resize.percent") != nil }
        try await pause(0.3)
        // ⌘A, then "50".
        postKey(0, flags: .maskCommand); try await pause(0.05)
        for code: CGKeyCode in [23, 29] { postKey(code); try await pause(0.05) }
        try await wait("the width follows", seconds: 3) { fields?.descendant("editor.resize.width", as: NSTextField.self)?.stringValue == "\(Int(expected.width))" }
        postKey(36)
        try await wait("the image is resized") { window.attachedSheet == nil && canvas.pixelSize == expected && !canvas.isTurning }
        details["resize"] = ["from": "\(pixels)", "to": "\(canvas.pixelSize)", "points": "\(canvas.document.logicalSize)"]
        try verify(abs(canvas.document.logicalSize.width - size.width / 2) < 1 && canvas.undoManager?.undoActionName == L("Resize"),
                   "a real Resize… to 50% halves the image's pixels and points, in one undo step")
        postKey(6, flags: .maskCommand)
        try await wait("⌘Z", seconds: 5) { canvas.document.basePNG == png }
        try verify(canvas.document.logicalSize == size && canvas.pixelSize == pixels, "a real ⌘Z gives the image back at its own size")

        // A new crop dragged to two screen points from the image's center line ends on it; twelve points off, it
        // doesn't (the guides reach six). Free, as "turns and crop" left 1:1 chosen.
        let ratio = canvas.cropRatio
        canvas.cropRatio = .free
        defer { canvas.cropRatio = ratio }
        let magnification = canvas.enclosingScrollView?.magnification ?? 1
        func onScreen(_ point: NSPoint) -> NSPoint {
            window.convertPoint(toScreen: canvas.convert(canvas.viewRect(forDocument: NSRect(origin: point, size: .zero)).origin, to: nil))
        }
        let start = NSPoint(x: size.width * 0.15, y: size.height * 0.2)
        var corners: [String] = []
        for (screenPoints, catches) in [(CGFloat(2), true), (12, false)] {
            canvas.setCrop(nil)
            let end = NSPoint(x: size.width / 2 + screenPoints / magnification, y: size.height * 0.8)
            try await annotationSettle(window, showing: canvas)
            let under = annotationUnder(onScreen(start), in: window)
            try await annotationDrag(onScreen(start), onScreen(end))
            try await annotationWait("the crop", under: under) { canvas.document.crop != nil }
            corners.append(canvas.document.crop.map { "\($0)" } ?? "none")
            let edge = canvas.document.crop?.maxX ?? 0
            details["cropGuide"] = ["crops": corners, "center": size.width / 2, "magnification": magnification]
            try verify(catches ? abs(edge - size.width / 2) <= 1 : abs(edge - end.x) <= 1.5,
                       catches ? "a crop corner dragged with a real mouse 2 screen points from the image's center line catches on it"
                               : "and one dragged 12 screen points past it stays where it's dropped")
        }
        canvas.setCrop(nil)
    }

    /// The Desktop Picture swatch with a real click: the export shows the mini's desktop picture behind the screenshot.
    /// A desktop picture that can't be read (a dynamic or aerial one, a folder) leaves the background as it was, with
    /// the note saying so; the report says which it was.
    private static func checkAnnotationDesktopPicture(_ editor: ProjectEditorController, _ details: inout [String: Any],
                                                      _ verify: (Bool, String) throws -> Void) async throws {
        let canvas = editor.canvas
        guard let window = editor.window, let screen = window.screen ?? NSScreen.main else { throw failure("The editor has no window") }
        editor.selectInspector(.beautify)
        try await wait("the Beautify pane", seconds: 3) { window.contentView?.descendant("editor.beautify.desktop")?.isHiddenOrHasHiddenAncestor == false }
        let before = canvas.document.beautify
        let url = DesktopPicture.url(screen)
        let picture = url.flatMap { DesktopPicture.image(at: $0, side: 2400) }
        Toast.lastMessageForTesting = nil
        try await annotationClick("editor.beautify.desktop", in: window)
        guard let picture else {
            try await pause(1)
            details["desktopPicture"] = ["url": url?.path ?? "none", "readable": false, "toast": Toast.lastMessageForTesting ?? "none"]
            try verify(canvas.document.beautify == before && Toast.lastMessageForTesting == L("The desktop picture can't be used as a background"),
                       "a desktop picture that can't be read leaves the background as it was, and says so")
            return
        }
        try await wait("the desktop picture") { canvas.document.beautify?.image != nil && canvas.document.beautify?.image != before?.image }
        guard let style = canvas.document.beautify else { throw failure("The background is gone") }
        let rendered = try canvas.document.renderedCGImage()
        // The background fills the export, cropped evenly on its longer side: where each corner of it comes from.
        let width = CGFloat(rendered.width), height = CGFloat(rendered.height)
        let scale = max(width / CGFloat(picture.width), height / CGFloat(picture.height))
        let corners = [CGPoint(x: 4, y: 4), CGPoint(x: width - 5, y: 4), CGPoint(x: 4, y: height - 5), CGPoint(x: width - 5, y: height - 5)]
        let sources = corners.map { CGPoint(x: ($0.x - (width - CGFloat(picture.width) * scale) / 2) / scale, y: ($0.y - (height - CGFloat(picture.height) * scale) / 2) / scale) }
        let shown = annotationPixels(rendered, corners), expected = annotationPixels(picture, sources)
        details["desktopPicture"] = ["url": url?.path ?? "none", "readable": true, "padding": style.padding, "shown": shown, "expected": expected]
        try verify(style.padding >= 8 && zip(shown, expected).allSatisfy { annotationClose($0, $1, within: 24) },
                   "a real click on Desktop Picture puts the mini's desktop picture behind the screenshot in the export")
        postKey(6, flags: .maskCommand)
        try await wait("⌘Z", seconds: 3) { canvas.document.beautify?.image == before?.image }
    }

    /// The eyedropper with real clicks, on its button and then on the palette's blue swatch: the system's loupe picks
    /// the blue, which becomes the annotation color and a recent one (a click that reached the swatch itself would
    /// choose the blue but not remember it). The star pins it, and unpins it.
    private static func checkAnnotationEyedropper(_ editor: ProjectEditorController, _ details: inout [String: Any],
                                                  _ verify: (Bool, String) throws -> Void) async throws {
        let canvas = editor.canvas, settings = AppSettings.shared
        guard let window = editor.window else { throw failure("The editor has no window") }
        editor.selectInspector(.annotate)
        if canvas.isCropping { try await annotationClick("editor.tool.crop", in: window) }
        try await wait("crop mode ends", seconds: 3) { !canvas.isCropping }
        canvas.select(nil)
        settings.recentColors = []
        settings.favoriteColors = []
        let blue = Theme.palette[3].color
        guard let swatch = window.contentView?.descendant("editor.style.color.3", as: SwatchButton.self) else { throw failure("Missing the palette") }
        let target = try annotationVisiblePoint(swatch, in: window)
        try await annotationSample(at: "editor.style.color.sample", in: window, then: target) { settings.recentColors.first != nil }
        let picked = settings.recentColors.first.flatMap(NSColor.init(hexString:))
        details["eyedropper"] = ["picked": settings.recentColors.first ?? "", "palette": blue.hexString, "color": canvas.color.hexString]
        try verify(picked.map { OverlayToolbarView.same($0, blue) } == true && OverlayToolbarView.same(canvas.color, blue),
                   "a real eyedropper click on the blue swatch picks its blue, as the annotation color and a recent one")
        let hex = canvas.color.hexString
        if Theme.palette.contains(where: { $0.color.hexString == hex }) { return }
        try await annotationClick("editor.style.color.favorite", in: window)
        try await wait("the star pins it", seconds: 3) { settings.favoriteColors == [hex] }
        try verify(window.contentView?.descendant("editor.style.favorite.0", as: SwatchButton.self)?.isChosen == true, "a real click on the star pins the color")
        try await annotationClick("editor.style.color.favorite", in: window)
        try await wait("the star unpins it", seconds: 3) { settings.favoriteColors.isEmpty }
    }

    /// Text added to the editor, selected: a real click on the font size stepper's upper half makes it 21 pt, and one on
    /// the last text style makes it Mono.
    private static func checkAnnotationTextSize(_ editor: ProjectEditorController, _ details: inout [String: Any],
                                                _ verify: (Bool, String) throws -> Void) async throws {
        let canvas = editor.canvas
        guard let window = editor.window else { throw failure("The editor has no window") }
        editor.selectInspector(.annotate)
        if canvas.isCropping { try await annotationClick("editor.tool.crop", in: window) }
        try await wait("crop mode ends", seconds: 3) { !canvas.isCropping }
        let text = AnnotationItem(tool: .text, color: Theme.palette[0].color, size: .medium, startPoint: NSPoint(x: 20, y: 20), text: "Sized")
        canvas.addAnnotation(text, actionName: L("Text"))
        canvas.select(text.id)
        var item: AnnotationItem? { canvas.document.annotations.first { $0.id == text.id } }
        var stepper: NSStepper? { window.contentView?.descendant("editor.style.fontSizeStepper", as: NSStepper.self) }
        try await wait("the font size stepper", seconds: 3) { stepper?.isHiddenOrHasHiddenAncestor == false }
        guard let stepper, let styles = window.contentView?.descendant("editor.style.textStyle", as: NSSegmentedControl.self) else {
            throw failure("Missing the font size or the text styles")
        }
        // Scrolled into view first, then still, then clicked where it is.
        _ = try annotationVisiblePoint(stepper, in: window)
        try await annotationSettle(window, showing: stepper)
        let middle = try annotationVisiblePoint(stepper, in: window)
        let up = NSPoint(x: middle.x, y: middle.y + stepper.bounds.height / 4)
        postMouse(.mouseMoved, at: up); try await pause(0.15)
        let under = annotationUnder(up, in: window)
        postMouse(.leftMouseDown, at: up); try await pause(0.04); postMouse(.leftMouseUp, at: up)
        try await annotationWait("the stepper", under: under.merging(["fontSize": item?.fontSize ?? 0]) { $1 }) { item?.fontSize == 21 }
        try verify(window.contentView?.descendant("editor.style.fontSize", as: NSTextField.self)?.stringValue == "21",
                   "a real click on the font size stepper makes the text 21 pt")
        // The segments are of equal width; Mono is the last.
        let styleMiddle = try annotationVisiblePoint(styles, in: window)
        let segment = styles.bounds.width / CGFloat(styles.segmentCount)
        let mono = NSPoint(x: styleMiddle.x - styles.bounds.width / 2 + segment * (CGFloat(TextStyle.mono.rawValue) + 0.5), y: styleMiddle.y)
        postMouse(.mouseMoved, at: mono); try await pause(0.15)
        let underMono = annotationUnder(mono, in: window)
        postMouse(.leftMouseDown, at: mono); try await pause(0.04); postMouse(.leftMouseUp, at: mono)
        try await annotationWait("Mono", under: underMono) { item?.textStyle == .mono }
        details["textSize"] = ["fontSize": item?.fontSize ?? 0, "style": item?.textStyle.title ?? ""]
        try verify(item?.textFont.fontDescriptor.symbolicTraits.contains(.monoSpace) == true, "a real click on Mono makes the text monospaced")
    }

    /// Drag, beside Copy, dragged with a real mouse onto the fixture's drop strip: the fixture gets the image, red box
    /// included, under the file-name template's name.
    private static func checkAnnotationDragOut(_ editor: ProjectEditorController, _ fixtureFrame: NSRect, _ directory: URL,
                                               _ details: inout [String: Any], _ verify: (Bool, String) throws -> Void) async throws {
        let canvas = editor.canvas, settings = AppSettings.shared
        guard let window = editor.window else { throw failure("The editor has no window") }
        editor.selectInspector(.annotate)
        if canvas.isCropping { try await annotationClick("editor.tool.crop", in: window) }
        try await wait("crop mode ends", seconds: 3) { !canvas.isCropping }
        canvas.tool = nil
        canvas.previewsBeautify = true
        let content = canvas.document.contentRect
        let box = AnnotationItem(tool: .rectangle, color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), size: .medium,
                                 startPoint: NSPoint(x: content.midX - 20, y: content.midY - 20), endPoint: NSPoint(x: content.midX + 20, y: content.midY + 20),
                                 fill: .solid)
        canvas.addAnnotation(box, actionName: L("Rectangle"))
        defer { canvas.undo() }
        // The editor below the fixture's drop strip, which is along the top of its window.
        let previous = window.frame
        defer { window.setFrame(previous, display: true) }
        window.setFrame(NSRect(x: fixtureFrame.minX - 130, y: fixtureFrame.minY + 650 - 560, width: 1000, height: 560), display: true)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let delivered = directory.appendingPathComponent("delivered.png")
        try? FileManager.default.removeItem(at: delivered)
        // The handle takes the mouse for the button inside it.
        let handle = editor.dragHandle
        try await annotationSettle(window, showing: handle)
        let source = try annotationVisiblePoint(handle, in: window)
        let destination = NSPoint(x: fixtureFrame.minX + 260, y: fixtureFrame.minY + 690)
        postMouse(.mouseMoved, at: source); try await pause(0.15)
        var under = annotationUnder(source, in: window)
        under["dropWindowsUnder"] = annotationUnder(destination, in: window)["windowsUnder"]
        postMouse(.leftMouseDown, at: source); try await pause(0.05)
        for step in 1...30 {
            let fraction = CGFloat(step) / 30
            postMouse(.leftMouseDragged, at: NSPoint(x: source.x + (destination.x - source.x) * fraction, y: source.y + (destination.y - source.y) * fraction))
            try await pause(0.025)
        }
        postMouse(.leftMouseUp, at: destination)
        try await annotationWait("the fixture gets the dragged image", under: under, seconds: 12) { FileManager.default.fileExists(atPath: delivered.path) }
        try await pause(0.2)
        let document = canvas.document
        let dropped = NSBitmapImageRep(data: (try? Data(contentsOf: delivered)) ?? Data())
        // The box's center, in the export's pixels: the canvas shows the export (background included) at its points.
        let center = canvas.viewRect(forDocument: box.boundingRect)
        let scale = CGFloat(dropped?.pixelsWide ?? 0) / max(1, canvas.bounds.width)
        let pixel = NSPoint(x: center.midX * scale, y: (canvas.bounds.height - center.midY) * scale)
        let color = dropped?.colorAt(x: Int(pixel.x), y: Int(pixel.y))?.usingColorSpace(.sRGB)
        let name = editor.dragHandle.file?.url(waiting: 5)?.lastPathComponent
        let expected = FileNaming.name(template: settings.filenameTemplate, date: document.createdAt, app: document.sourceApp ?? "",
                                       title: document.title, size: document.exportPixelSize) + "." + settings.imageFormat.fileExtension
        details["dragOut"] = ["pixels": "\(dropped?.pixelsWide ?? 0)x\(dropped?.pixelsHigh ?? 0)", "expected": "\(document.exportPixelSize)",
                              "color": color.map { $0.hexString } ?? "none", "name": name ?? "none"]
        try verify(dropped.map { CGFloat($0.pixelsWide) == document.exportPixelSize.width && CGFloat($0.pixelsHigh) == document.exportPixelSize.height } == true,
                   "a real drag of Drag onto another app gives it the image at its export size")
        try verify(color.map { $0.redComponent > 0.8 && $0.greenComponent < 0.2 && $0.blueComponent < 0.2 } == true,
                   "the dragged image has the annotations")
        try verify(name == expected, "the dragged file is named with the file-name template, without {counter}")
    }

    /// A real ⌥-drag moves a copy of a rectangle, ⌘Z takes it away, and a real ⌥-click makes none.
    private static func checkAnnotationDuplicateDrag(_ editor: ProjectEditorController, _ details: inout [String: Any],
                                                     _ verify: (Bool, String) throws -> Void) async throws {
        let canvas = editor.canvas
        guard let window = editor.window else { throw failure("The editor has no window") }
        editor.selectInspector(.annotate)
        if canvas.isCropping { try await annotationClick("editor.tool.crop", in: window) }
        try await wait("crop mode ends", seconds: 3) { !canvas.isCropping }
        canvas.tool = nil
        let size = canvas.document.logicalSize
        let box = AnnotationItem(tool: .rectangle, color: Theme.palette[0].color, size: .medium,
                                 startPoint: NSPoint(x: size.width * 0.2, y: size.height * 0.3), endPoint: NSPoint(x: size.width * 0.5, y: size.height * 0.6))
        canvas.addAnnotation(box, actionName: L("Rectangle"))
        let count = canvas.document.annotations.count
        // Document points to the screen: with a background shown, the canvas has the image inset in it.
        func onScreen(_ point: NSPoint) -> NSPoint {
            window.convertPoint(toScreen: canvas.convert(canvas.viewRect(forDocument: NSRect(origin: point, size: .zero)).origin, to: nil))
        }
        // Inside the rectangle, clear of its handles.
        let grip = onScreen(NSPoint(x: size.width * 0.28, y: size.height * 0.4))
        try await annotationSettle(window, showing: canvas)
        postMouse(.mouseMoved, at: grip); try await pause(0.15)
        let under = annotationUnder(grip, in: window)
        try await annotationDrag(grip, NSPoint(x: grip.x + 40, y: grip.y - 30), flags: .maskAlternate)
        try await annotationWait("the copy", under: under) { canvas.document.annotations.count == count + 1 }
        let items = canvas.document.annotations
        let original = items.first { $0.id == box.id }, copy = items.first { $0.id == canvas.selectedID }
        details["duplicateDrag"] = ["copy": copy.map { "\($0.startPoint)" } ?? "none", "original": original.map { "\($0.startPoint)" } ?? "none"]
        try verify(original?.startPoint == box.startPoint && copy != nil && copy?.id != box.id && copy?.tool == .rectangle
                   && (copy?.startPoint.x ?? 0) > box.startPoint.x + 10 && canvas.undoManager?.undoActionName == L("Duplicate"),
                   "a real ⌥-drag moves a chosen copy and leaves the rectangle where it was, as one Duplicate step")
        postKey(6, flags: .maskCommand)
        try await annotationWait("⌘Z", under: annotationUnder(grip, in: window)) { canvas.document.annotations.count == count }
        postMouse(.mouseMoved, at: grip); try await pause(0.05)
        postMouse(.leftMouseDown, at: grip, flags: .maskAlternate); try await pause(0.04)
        postMouse(.leftMouseUp, at: grip, flags: .maskAlternate); try await pause(0.2)
        try verify(canvas.document.annotations.count == count && canvas.selectedID == box.id,
                   "a real ⌘Z takes the copy away, and a real ⌥-click makes none")
    }

    /// Real keys in the editor: ⌘D copies the selection beside it, 4 makes the copy the palette's blue and ] a size
    /// larger; and R, 2, A, R: the rectangle tool keeps the yellow it was given while the arrow was used.
    private static func checkAnnotationKeys(_ editor: ProjectEditorController, _ details: inout [String: Any],
                                            _ verify: (Bool, String) throws -> Void) async throws {
        let canvas = editor.canvas
        guard let window = editor.window else { throw failure("The editor has no window") }
        editor.selectInspector(.annotate)
        if canvas.isCropping { try await annotationClick("editor.tool.crop", in: window) }
        try await wait("crop mode ends", seconds: 3) { !canvas.isCropping }
        canvas.tool = nil
        let size = canvas.document.logicalSize
        let box = AnnotationItem(tool: .rectangle, color: Theme.palette[0].color, size: .medium,
                                 startPoint: NSPoint(x: size.width * 0.3, y: size.height * 0.35), endPoint: NSPoint(x: size.width * 0.5, y: size.height * 0.55))
        canvas.addAnnotation(box, actionName: L("Rectangle"))
        canvas.select(box.id)
        try await annotationSettle(window, showing: canvas)
        window.makeFirstResponder(canvas)
        let shown = canvas.viewRect(forDocument: box.boundingRect)
        let middle = window.convertPoint(toScreen: canvas.convert(NSPoint(x: shown.midX, y: shown.midY), to: nil))
        let count = canvas.document.annotations.count
        postKey(2, flags: .maskCommand)
        try await annotationWait("⌘D", under: annotationUnder(middle, in: window)) { canvas.document.annotations.count == count + 1 }
        postKey(21)
        try await annotationWait("4", under: annotationUnder(middle, in: window)) { canvas.selectedItem?.color.hexString == Theme.palette[3].color.hexString }
        postKey(30)
        try await annotationWait("]", under: annotationUnder(middle, in: window)) { canvas.selectedItem?.size == .large }
        let copy = canvas.selectedItem
        let offset = copy.map { NSPoint(x: $0.startPoint.x - box.startPoint.x, y: $0.startPoint.y - box.startPoint.y) }
        try verify(copy?.id != box.id && copy?.tool == .rectangle && offset.map { abs(abs($0.x) - 16) < 0.01 && abs(abs($0.y) - 16) < 0.01 } == true
                   && canvas.document.annotations.first { $0.id == box.id }?.color.hexString == Theme.palette[0].color.hexString,
                   "a real ⌘D copies the selection beside it, and real 4 and ] keys make the copy blue and thick, not the rectangle it copies")

        postKey(15)
        try await annotationWait("R", under: annotationUnder(middle, in: window)) { canvas.tool == .rectangle }
        postKey(19)
        try await annotationWait("2", under: annotationUnder(middle, in: window)) { canvas.color.hexString == Theme.palette[1].color.hexString }
        postKey(0)
        try await annotationWait("A", under: annotationUnder(middle, in: window)) { canvas.tool == .arrow }
        let arrowColor = canvas.color.hexString
        postKey(15)
        try await annotationWait("R again", under: annotationUnder(middle, in: window)) { canvas.tool == .rectangle }
        details["keys"] = ["copy": copy.map { "\($0.startPoint)" } ?? "none", "copyColor": copy?.color.hexString ?? "none",
                           "arrowColor": arrowColor, "rectangleColor": canvas.color.hexString]
        try verify(canvas.color.hexString == Theme.palette[1].color.hexString
                   && AppSettings.shared.annotationToolStyles[AnnotationTool.rectangle.rawValue]?.color == Theme.palette[1].color.hexString,
                   "real R, 2, A and R keys: the rectangle tool keeps the yellow it was given while the arrow was used")

        // A blur has no size: ] makes it hide more.
        let blur = AnnotationItem(tool: .blur, color: .gray, size: .medium,
                                  startPoint: NSPoint(x: size.width * 0.6, y: size.height * 0.35), endPoint: NSPoint(x: size.width * 0.8, y: size.height * 0.55))
        canvas.addAnnotation(blur, actionName: AnnotationTool.blur.title)
        canvas.select(blur.id)
        try await annotationSettle(window, showing: canvas)
        window.makeFirstResponder(canvas)
        let blurShown = canvas.viewRect(forDocument: blur.boundingRect)
        let blurMiddle = window.convertPoint(toScreen: canvas.convert(NSPoint(x: blurShown.midX, y: blurShown.midY), to: nil))
        postKey(30)
        try await annotationWait("] on a blur", under: annotationUnder(blurMiddle, in: window)) { canvas.selectedItem?.strength == .strong }
        details["keys.blurStrength"] = canvas.selectedItem?.strength.title ?? "none"
        try verify(window.contentView?.descendant("editor.style.strength", as: NSSegmentedControl.self)
                    .map { !$0.isHiddenOrHasHiddenAncestor && $0.selectedSegment == RedactionStrength.strong.rawValue } == true,
                   "a real ] makes the selected blur Strong, and the inspector's Strength shows it")
        canvas.tool = nil
    }

    /// In the overlay, the style bar offers the colors pinned in the editor; the eyedropper's loupe shows over the
    /// overlay, and picks the green swatch's green with real clicks.
    private static func checkAnnotationOverlayEyedropper(_ fixture: NSRunningApplication, _ region: NSRect, _ details: inout [String: Any],
                                                         _ verify: (Bool, String) throws -> Void) async throws {
        let settings = AppSettings.shared
        settings.recentColors = []
        settings.favoriteColors = ["#336699"]
        let (canvas, panel) = try await annotationOverlay(fixture, region)
        let toolbar = canvas.toolbar
        postKey(0)
        try await wait("A chooses the arrow", seconds: 3) { toolbar.selectedTool == .arrow }
        try verify(canvas.descendant("overlay.style.favorite.0", as: OverlayHUDButton.self)?.swatchColor.hexString == "#336699",
                   "the overlay's style bar offers the color pinned in the editor")
        try await click("overlay.style.favorite.0", in: panel)
        try await wait("a real click chooses the favorite", seconds: 3) { OverlayToolbarView.same(toolbar.selectedColor, NSColor(hex: 0x336699)) }
        let green = Theme.palette[2].color
        guard let swatch = canvas.descendant("overlay.style.color.2") else { throw failure("Missing the overlay's palette") }
        let target = try annotationVisiblePoint(swatch, in: panel)
        try await annotationSample(at: "overlay.style.color.sample", in: panel, then: target) { settings.recentColors.first != nil }
        let picked = settings.recentColors.first.flatMap(NSColor.init(hexString:))
        details["overlayEyedropper"] = ["picked": settings.recentColors.first ?? "", "palette": green.hexString, "color": toolbar.selectedColor.hexString]
        try verify(picked.map { OverlayToolbarView.same($0, green) } == true && OverlayToolbarView.same(toolbar.selectedColor, green),
                   "over the overlay, a real eyedropper click on the green swatch picks its green")
    }

    // MARK: Helpers

    /// A real click on the eyedropper `identifier`, then one at `target` once its loupe shows, until `picked`. Esc
    /// dismisses a loupe still showing.
    private static func annotationSample(at identifier: String, in window: NSWindow, then target: NSPoint, picked: () -> Bool) async throws {
        try await annotationClick(identifier, in: window)
        try await pause(0.6)
        postMouse(.mouseMoved, at: target); try await pause(0.3)
        postMouse(.leftMouseDown, at: target); try await pause(0.04); postMouse(.leftMouseUp, at: target)
        do {
            try await wait("the eyedropper's color", seconds: 3, until: picked)
        } catch {
            // The system's loupe showed after the click (a busy Mac): once more, now that it's there.
            postMouse(.mouseMoved, at: target); try await pause(0.3)
            postMouse(.leftMouseDown, at: target); try await pause(0.04); postMouse(.leftMouseUp, at: target)
            do {
                try await wait("the eyedropper's color", seconds: 3, until: picked)
            } catch {
                postKey(53)
                throw error
            }
        }
    }

    /// US key codes of the letters typed here.
    private static let annotationKeyCodes: [Character: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "h": 4, "x": 7, "b": 11, "w": 13, "e": 14, "r": 15, "t": 17, "2": 19, "o": 31, "i": 34, "p": 35, "n": 45, " ": 49
    ]

    private static func annotationEntries() -> Set<UUID> { Set(((try? CaptureStore.shared.entries()) ?? []).map(\.id)) }

    private static func annotationNewCapture(after before: Set<UUID>) async throws -> CaptureDocument {
        try await wait("the capture saved") { CaptureWork.pendingCount == 0 && !ScreenshotCoordinator.shared.isCapturing && !annotationEntries().subtracting(before).isEmpty }
        guard let id = annotationEntries().subtracting(before).first else { throw failure("The capture isn't in history") }
        return try CaptureStore.shared.load(id)
    }

    /// The area overlay over the fixture, with `region` selected by a real drag.
    private static func annotationOverlay(_ fixture: NSRunningApplication, _ region: NSRect) async throws -> (ScreenshotCanvasView, NSWindow) {
        let coordinator = ScreenshotCoordinator.shared
        fixture.activate(options: []); try await pause()
        try await wait("ready for the overlay") { !coordinator.isCapturing && !coordinator.isShowingOverlay }
        coordinator.start(.area, then: .copy)
        try await wait("the overlay") { coordinator.canvasForDiagnostics?.isAwaitingScreenImage == false }
        guard let canvas = coordinator.canvasForDiagnostics, let panel = canvas.window else { throw failure("Missing overlay canvas") }
        // Let WindowServer publish the overlay before input.
        try await pause(0.3)
        try await annotationDrag(NSPoint(x: region.minX, y: region.maxY), NSPoint(x: region.maxX, y: region.minY))
        try await wait("the area is selected", seconds: 3) { canvas.isSelectionLocked }
        return (canvas, panel)
    }

    /// An editor, in front and key, on a capture of `region` made here.
    private static func annotationEditor(_ region: NSRect, _ screen: NSScreen) async throws -> ProjectEditorController {
        let full = try await capture(screen)
        let scale = CGFloat(full.width) / screen.frame.width
        let rect = CGRect(x: (region.minX - screen.frame.minX) * scale, y: (screen.frame.maxY - region.maxY) * scale,
                          width: region.width * scale, height: region.height * scale).integral
        guard let image = full.cropping(to: rect) else { throw failure("The editor's region is off the screen") }
        let document = try CaptureDocument(image: image, logicalSize: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale),
                                           title: "Annotation check")
        let editor = ProjectEditorController(document: document)
        editor.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        editor.window?.makeKeyAndOrderFront(nil)
        editor.window?.makeFirstResponder(editor.canvas)
        try await wait("the editor is key", seconds: 5) { editor.window?.isKeyWindow == true }
        try await pause(0.3)
        return editor
    }

    /// Waits for the editor to be in front and still: the app active, `window` key, its frame unchanged for 0.3 s and
    /// `view` shown on a screen. Real input sent before that can land on another app's window.
    private static func annotationSettle(_ window: NSWindow, showing view: NSView) async throws {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        var frame = NSRect.zero, still = Date()
        try await wait("the editor to settle", seconds: 8) {
            if window.frame != frame { frame = window.frame; still = Date() }
            guard NSApp.isActive, window.isVisible, window.isKeyWindow, Date().timeIntervalSince(still) >= 0.3,
                  !view.isHiddenOrHasHiddenAncestor else { return false }
            let rect = window.convertToScreen(view.convert(view.visibleRect, to: nil))
            return !rect.isEmpty && NSScreen.screens.contains { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) }
        }
    }

    /// What was under `point` (screen points), front to back, and the view of `window` AppKit hits there: a miss's report.
    private static func annotationUnder(_ point: NSPoint, in window: NSWindow) -> [String: Any] {
        let top = NSScreen.screens.first?.frame.height ?? 0
        let quartz = CGPoint(x: point.x, y: top - point.y)
        let windows = ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []).compactMap { info -> String? in
            guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0).contains(quartz) else { return nil }
            let number = info[kCGWindowNumber as String] as? Int ?? 0
            return "\(number) \(info[kCGWindowOwnerName as String] ?? "?") layer \(info[kCGWindowLayer as String] ?? 0) alpha \(info[kCGWindowAlpha as String] ?? 0)"
                + (NSApp.window(withWindowNumber: number).map { " \(type(of: $0)) key \($0.isKeyWindow)" } ?? "")
        }
        // hitTest takes the content view's superview coordinates, which are the window's.
        let hit = window.contentView?.hitTest(window.convertPoint(fromScreen: point))
        return ["point": "\(point)", "target": window.windowNumber, "windowsUnder": windows, "active": NSApp.isActive,
                "hit": hit.map { String(describing: type(of: $0)) + " " + ($0.identifier?.rawValue ?? "") } ?? "none",
                "keyWindow": NSApp.keyWindow?.windowNumber ?? 0, "frame": NSStringFromRect(window.frame)]
    }

    /// `wait`, whose timeout says what was under the pointer (`annotationUnder`).
    private static func annotationWait(_ description: String, under: [String: Any], seconds: Double = 3, until condition: () -> Bool) async throws {
        do { try await wait(description, seconds: seconds, until: condition) } catch {
            let detail = (try? JSONSerialization.data(withJSONObject: under, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
            throw failure("Timed out: " + description + ": " + detail)
        }
    }

    /// A real drag from `from` to `to`, with the modifier keys `flags` held.
    private static func annotationDrag(_ from: NSPoint, _ to: NSPoint, flags: CGEventFlags = []) async throws {
        postMouse(.mouseMoved, at: from); try await pause(0.05)
        postMouse(.leftMouseDown, at: from, flags: flags); try await pause(0.05)
        for step in 1...12 {
            let fraction = CGFloat(step) / 12
            postMouse(.leftMouseDragged, at: NSPoint(x: from.x + (to.x - from.x) * fraction, y: from.y + (to.y - from.y) * fraction), flags: flags)
            try await pause(0.01)
        }
        postMouse(.leftMouseUp, at: to, flags: flags); try await pause(0.15)
    }

    /// A real click on the control `identifier` in `window`, scrolled into view first.
    private static func annotationClick(_ identifier: String, in window: NSWindow) async throws {
        guard let view = window.contentView?.descendant(identifier) else { throw failure("Missing control: " + identifier) }
        let point = try annotationVisiblePoint(view, in: window)
        postMouse(.mouseMoved, at: point); try await pause(0.05)
        postMouse(.leftMouseDown, at: point); try await pause(0.04); postMouse(.leftMouseUp, at: point)
        try await pause(0.15)
    }

    /// The middle of `view` on screen, scrolled into view; it must be what a click there reaches.
    private static func annotationVisiblePoint(_ view: NSView, in window: NSWindow) throws -> NSPoint {
        view.scrollToVisible(view.bounds)
        window.contentView?.layoutSubtreeIfNeeded()
        let local = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        guard let content = window.contentView, let hit = content.hitTest(content.superview?.convert(local, from: nil) ?? local),
              hit === view || hit.isDescendant(of: view) else { throw failure((view.identifier?.rawValue ?? "A control") + " is covered") }
        return window.convertPoint(toScreen: local)
    }

    private static func annotationRightClick(at point: NSPoint) {
        let top = NSScreen.screens.first!.frame.height
        for type in [CGEventType.rightMouseDown, .rightMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: point.x, y: top - point.y), mouseButton: .right)?.post(tap: .cghidEventTap)
        }
    }

    /// sRGB values of `image` at `points`, in pixels from the top left.
    private static func annotationPixels(_ image: CGImage, _ points: [CGPoint]) -> [[Int]] {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return points.map { point in
            guard drawn else { return [] }
            let index = (min(max(Int(point.y), 0), height - 1) * width + min(max(Int(point.x), 0), width - 1)) * 4
            return [Int(bytes[index]), Int(bytes[index + 1]), Int(bytes[index + 2])]
        }
    }

    private static func annotationClose(_ a: [Int], _ b: [Int], within tolerance: Int) -> Bool {
        a.count == 3 && b.count == 3 && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
    }

    private static func annotationLuma(_ rgb: [Int]) -> Double {
        rgb.count == 3 ? 0.2126 * Double(rgb[0]) + 0.7152 * Double(rgb[1]) + 0.0722 * Double(rgb[2]) : 0
    }
}
#endif
