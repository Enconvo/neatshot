#if DEBUG
import Cocoa
import AVFoundation

/// Opt-in runtime check of spoken labels in the real editor and capture overlay (`--runtime-spoken-labels-only`, or
/// `check(into:)` inside a larger run). Arrows and rectangles are drawn with the real mouse; the check covers the
/// capsule they bring up, the next shape moving on, Esc, a label landing, the tip that offers the microphone, and a
/// label in a delivered capture. The microphone, the key and the stream are stand-ins: nobody can allow the
/// microphone on the mini, and no key is minted. A click or drag that misses says what was under the pointer.
@MainActor
enum RuntimeSpokenLabels {
    static func run(in directory: URL) async {
        var report: [String: Any] = ["host": ProcessInfo.processInfo.hostName, "scope": "spoken-labels"]
        var checks: [String] = []
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await check(into: &checks)
            report["status"] = "passed"
        } catch {
            report["status"] = "incomplete"; report["error"] = error.localizedDescription
            if let missed = (error as NSError).userInfo["missed"] { report["missed"] = missed }
        }
        report["checks"] = checks; report["completedAt"] = ISO8601DateFormatter().string(from: Date())
        do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"), options: .atomic) }
        catch { NSLog("Spoken labels verification report: %@", error.localizedDescription) }
    }

    /// Appends each check that passed to `checks`; throws at the first that doesn't. Leaves the settings as it found them.
    static func check(into checks: inout [String]) async throws {
        func verify(_ condition: Bool, _ label: String) throws {
            guard condition else { throw failure(label) }; checks.append(label)
        }
        let stub = RuntimeSpokenLabelStub(), settings = AppSettings.shared
        let services = SpokenLabelController.services, setting = settings.speaksAfterEachShape
        let restoreTips = settings.resetSpokenLabelTipsForTesting()
        SpokenLabelController.services = stub.services
        settings.speaksAfterEachShape = true
        var window: NSWindow?
        defer {
            // Closing the window doesn't ask to save: nothing here is kept.
            window?.close()
            SpokenLabelController.services = services
            settings.speaksAfterEachShape = setting
            restoreTips()
        }
        try verify(CGPreflightPostEventAccess(), "event delivery is permitted")
        let document = try CaptureDocument(image: picture(), logicalSize: NSSize(width: 640, height: 420), title: "Spoken labels check")
        let editor = ProjectEditorController.open(document, saveTitle: "Spoken labels check", writeBack: { _, _ in })
        window = editor.window
        guard let window else { throw failure("The editor didn't open") }
        NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
        try await settle(window, showing: "editor.tool.arrow")
        let canvas = editor.canvas
        let mic = window.contentView?.descendant("editor.tool.speak", as: SymbolButton.self)
        try verify(mic?.symbolName == "mic.fill", "the tool strip's mic shows labels on")

        func onScreen(_ point: NSPoint) -> NSPoint {
            window.convertPoint(toScreen: canvas.convert(canvas.viewRect(forDocument: NSRect(origin: point, size: .zero)).origin, to: nil))
        }
        /// A real drag between document points, which must leave `count` annotations.
        func drag(_ from: NSPoint, _ to: NSPoint, leaving count: Int) async throws {
            try await realDrag(onScreen(from), onScreen(to), in: window, "a drag on the editor's canvas") { canvas.document.annotations.count >= count }
        }
        func overlay() -> SpokenLabelOverlayView? { window.contentView?.descendant("spokenLabels.overlay", as: SpokenLabelOverlayView.self) }
        /// The capsule, where it shows: inside the canvas's scroll view.
        func capsuleShows() -> Bool {
            guard let capsule = overlay()?.descendant("spokenLabels.capsule", as: NSView.self), !capsule.isHiddenOrHasHiddenAncestor,
                  let scroll = canvas.enclosingScrollView else { return false }
            return scroll.convert(scroll.bounds, to: nil).contains(capsule.convert(capsule.bounds, to: nil))
        }

        // An arrow, said aloud: the capsule while listening, then the label beside it.
        try await click("editor.tool.arrow", in: window) { canvas.tool == .arrow }
        try verify(canvas.tool == .arrow, "a click on the arrow tool chooses it")
        stub.words = "Spoken label check"
        try await drag(NSPoint(x: 80, y: 360), NSPoint(x: 240, y: 300), leaving: 1)
        try verify(canvas.document.annotations.map(\.tool) == [.arrow], "an arrow drawn with the real mouse is kept")
        try await wait("the listening capsule") { capsuleShows() }
        try verify(stub.streams == 1, "the arrow shows the listening capsule, and its stream opens at once")
        try await wait("the label", seconds: 8) { canvas.document.annotations.contains { $0.tool == .text && $0.text == "Spoken label check" } }
        try await wait("the capsule to go") { overlay() == nil }
        try verify(canvas.undoManager?.undoActionName == L("Spoken Label") && canvas.document.annotations.count == 2,
                   "what was said lands as a label of its own, one undo step, and the capsule goes")

        // Drawing on moves on; Esc drops the label and keeps the drawing.
        stub.words = nil
        try await click("editor.tool.rectangle", in: window) { canvas.tool == .rectangle }
        try await drag(NSPoint(x: 400, y: 380), NSPoint(x: 580, y: 300), leaving: 3)
        try await wait("the rectangle's capsule") { capsuleShows() }
        try await drag(NSPoint(x: 400, y: 240), NSPoint(x: 580, y: 160), leaving: 4)
        try verify(canvas.document.annotations.filter { $0.tool == .rectangle }.count == 2 && overlay()?.capsules.count == 1,
                   "the next rectangle draws while the first listens, and takes the capsule")
        postKey(53)
        try await wait("Esc to drop the label") { overlay() == nil }
        try verify(window.isVisible && canvas.document.annotations.map(\.tool) == [.arrow, .text, .rectangle, .rectangle],
                   "Esc drops the label in progress and keeps every shape")

        // Before macOS has asked: the tip, once, and no prompt without a click.
        stub.status = .notDetermined
        try await click("editor.tool.arrow", in: window) { canvas.tool == .arrow }
        try await drag(NSPoint(x: 80, y: 140), NSPoint(x: 240, y: 80), leaving: 5)
        try await wait("the tip") { overlay()?.descendant("spokenLabels.tip", as: NSView.self) != nil }
        try verify(stub.asked == 0 && canvas.document.annotations.last?.tool == .arrow, "the first arrow before macOS has asked offers labels, without asking")
        try await click("spokenLabels.tip.notNow", in: window) { overlay() == nil }
        try await drag(NSPoint(x: 80, y: 240), NSPoint(x: 240, y: 180), leaving: 6)
        try await pause(0.3)
        try verify(overlay() == nil && stub.asked == 0 && canvas.document.annotations.filter { $0.tool == .arrow }.count == 3,
                   "after Not Now, arrows draw without a tip or a prompt")
        window.close()

        // The capture overlay: an arrow said aloud there is text in the capture it delivers.
        stub.status = .authorized
        stub.words = "Overlay label check"
        try await checkCaptureOverlay(settings: settings, verify: verify)
    }

    /// An area selected on the capture overlay, an arrow drawn there with the real mouse and said aloud, and Return:
    /// the capture in history has the arrow and its label as text. The capture is deleted afterwards.
    private static func checkCaptureOverlay(settings: AppSettings, verify: (Bool, String) throws -> Void) async throws {
        let coordinator = ScreenshotCoordinator.shared
        let saved = (onRelease: settings.captureOnRelease, beautify: settings.autoApplyBeautify, area: settings.lastCaptureArea)
        settings.captureOnRelease = false
        settings.autoApplyBeautify = false
        var delivered: UUID?
        defer {
            if coordinator.isShowingOverlay { coordinator.closeOverlay() }
            if let delivered { try? CaptureStore.shared.delete(delivered) }
            settings.captureOnRelease = saved.onRelease; settings.autoApplyBeautify = saved.beautify; settings.lastCaptureArea = saved.area
        }
        guard let screen = NSScreen.screens.first else { throw failure("No screen") }
        let area = NSRect(x: screen.frame.midX - 260, y: screen.frame.midY - 180, width: 520, height: 360)
        func captures() -> Set<UUID> { Set(((try? CaptureStore.shared.entries()) ?? []).map(\.id)) }
        let before = captures()
        try await wait("ready for a capture") { !coordinator.isCapturing && !coordinator.isShowingOverlay }
        coordinator.start(.area, then: .copy)
        try await wait("the capture overlay") { coordinator.canvasForDiagnostics?.isAwaitingScreenImage == false }
        guard let canvas = coordinator.canvasForDiagnostics, let panel = canvas.window else { throw failure("Missing the capture overlay") }
        // Let WindowServer publish the overlay before input.
        try await pause(0.3)
        try await realDrag(NSPoint(x: area.minX, y: area.maxY), NSPoint(x: area.maxX, y: area.minY), in: panel, "the area drag") { canvas.isSelectionLocked }
        try await wait("the overlay's toolbar") { !canvas.toolbar.isHidden }
        try verify(canvas.toolbar.spokenLabels == .on && canvas.toolbar.descendant("overlay.spokenLabels", as: NSView.self) != nil,
                   "the overlay's toolbar shows the mic once an area is selected")
        try await click("overlay.tool.arrow", in: panel) { canvas.toolbar.selectedTool == .arrow }
        try await realDrag(NSPoint(x: area.minX + 80, y: area.maxY - 80), NSPoint(x: area.minX + 260, y: area.maxY - 150), in: panel,
                           "the arrow drag on the overlay") { !canvas.annotations.isEmpty }
        try await wait("the overlay's capsule") { canvas.descendant("spokenLabels.capsule", as: NSView.self) != nil }
        try verify(canvas.annotations.map(\.tool) == [.arrow], "an arrow drawn on the overlay with the real mouse listens for its label")
        try await wait("the overlay's label", seconds: 8) { canvas.annotations.contains { $0.tool == .text && $0.text == "Overlay label check" } }
        try await wait("the overlay's capsule to go") { canvas.descendant("spokenLabels.overlay", as: NSView.self) == nil }
        postKey(36)
        try await wait("the capture in history", seconds: 10) {
            CaptureWork.pendingCount == 0 && !coordinator.isCapturing && !captures().subtracting(before).isEmpty
        }
        guard let entry = try CaptureStore.shared.entries().first(where: { !before.contains($0.id) }) else { throw failure("The capture isn't in history") }
        delivered = entry.id
        let captured = try CaptureStore.shared.load(entry.id)
        try verify(captured.annotations.map(\.tool) == [.arrow, .text] && captured.annotations.last?.text == "Overlay label check",
                   "Return delivers the capture with the arrow and its spoken label as text")
    }

    /// Waits for `window` to be in front and still: the app active, the window key, its frame the same for 0.3 s, and
    /// `identifier` on screen with a size.
    private static func settle(_ window: NSWindow, showing identifier: String) async throws {
        var frame = NSRect.zero, still = Date()
        try await wait("the window to settle", seconds: 8) {
            if window.frame != frame { frame = window.frame; still = Date() }
            guard NSApp.isActive, window.isVisible, window.isKeyWindow, Date().timeIntervalSince(still) >= 0.3,
                  let view = window.contentView?.descendant(identifier, as: NSView.self), !view.isHiddenOrHasHiddenAncestor else { return false }
            let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
            return !rect.isEmpty && NSScreen.screens.contains { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) }
        }
    }
    /// A light page with a few bars, 1280 × 840 pixels.
    private static func picture() throws -> CGImage {
        guard let context = CGContext(data: nil, width: 1280, height: 840, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Can't draw the picture") }
        context.setFillColor(CGColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1280, height: 840))
        context.setFillColor(CGColor(red: 0.82, green: 0.85, blue: 0.9, alpha: 1))
        for row in 0..<6 { context.fill(CGRect(x: 120, y: 120 + row * 110, width: 1040 - row * 90, height: 40)) }
        guard let image = context.makeImage() else { throw failure("Can't draw the picture") }
        return image
    }

    private static func failure(_ message: String) -> Error { NSError(domain: "ENShot.RuntimeSpokenLabels", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    private static func pause(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private static func wait(_ description: String, seconds: Double = 5, until condition: () -> Bool) async throws {
        let end = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            guard Date() < end else { throw failure("Timed out: " + description) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    /// A real click on `identifier`'s middle, then up to 2 s for `done`. A miss throws with what was under the pointer.
    private static func click(_ identifier: String, in window: NSWindow, until done: () -> Bool) async throws {
        guard let view = window.contentView?.descendant(identifier, as: NSView.self) else { throw failure("Missing control: " + identifier) }
        let point = window.convertPoint(toScreen: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
        postMouse(.mouseMoved, at: point); try await pause(0.15)
        let under = windows(under: point, in: window)
        postMouse(.leftMouseDown, at: point)
        try await pause(0.04); postMouse(.leftMouseUp, at: point)
        do { try await wait("a click on " + identifier, seconds: 2, until: done) }
        catch { throw missed("A click on " + identifier + " didn't take", under) }
    }

    /// A real drag from `start` to `end` (screen points), then up to 2 s for `done`. A miss throws with what was under
    /// the pointer at the start.
    private static func realDrag(_ start: NSPoint, _ end: NSPoint, in window: NSWindow, _ description: String, until done: () -> Bool) async throws {
        postMouse(.mouseMoved, at: start); try await pause(0.15)
        let under = windows(under: start, in: window)
        postMouse(.leftMouseDown, at: start); try await pause(0.05)
        for step in 1...12 {
            let f = CGFloat(step) / 12
            postMouse(.leftMouseDragged, at: NSPoint(x: start.x + (end.x - start.x) * f, y: start.y + (end.y - start.y) * f))
            try await pause(0.015)
        }
        postMouse(.leftMouseUp, at: end)
        do { try await wait(description, seconds: 2, until: done) }
        catch { throw missed(description.prefix(1).uppercased() + description.dropFirst() + " didn't take", under) }
    }

    /// What was under `point` (screen points): the windows there, front to back, and the view of `window` AppKit hits.
    private static func windows(under point: NSPoint, in window: NSWindow) -> [String: Any] {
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
        return ["point": "\(point)", "target": window.windowNumber, "windows": windows, "active": NSApp.isActive,
                "hit": hit.map { String(describing: type(of: $0)) + " " + ($0.identifier?.rawValue ?? "") } ?? "none",
                "keyWindow": NSApp.keyWindow?.windowNumber ?? 0, "frame": NSStringFromRect(window.frame)]
    }

    private static func missed(_ message: String, _ under: [String: Any]) -> Error {
        let detail = (try? JSONSerialization.data(withJSONObject: under, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return NSError(domain: "ENShot.RuntimeSpokenLabels", code: 2, userInfo: [NSLocalizedDescriptionKey: message + ": " + detail, "missed": under])
    }
    private static func postMouse(_ type: CGEventType, at point: NSPoint) {
        let top = NSScreen.screens.first!.frame.height
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: point.x, y: top - point.y), mouseButton: .left)
        event?.setIntegerValueField(.mouseEventClickState, value: 1)
        event?.post(tap: .cghidEventTap)
    }
    private static func postKey(_ code: CGKeyCode) {
        CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)?.post(tap: .cghidEventTap)
    }
}

/// What the editor's labels listen with here: a microphone that says `words` (silence when nil), and a fake cloud
/// speech provider that opens a stream returning `words` without touching Keychain or the network.
private final class RuntimeSpokenLabelStub: CloudSpeechProvider {
    var status = AVAuthorizationStatus.authorized
    var words: String?
    private(set) var asked = 0
    private(set) var streams = 0

    var generation: Int { 0 }
    var state: CloudSpeechState { .ready }
    func prepare(_ completion: (() -> Void)?) { completion?() }
    func makeStream(languages: [String], generation: Int) -> SpeechStream? {
        streams += 1
        return RuntimeSpeechStream(words: words)
    }
    func recordFailure(_ failure: SonioxFailure, for generation: Int) {}
    func retry() {}

    var services: SpokenLabelServices {
        SpokenLabelServices(
            microphoneStatus: { [weak self] in self?.status ?? .denied },
            requestMicrophone: { [weak self] answer in
                self?.asked += 1
                answer(false)
            },
            makeMicrophone: { [weak self] in RuntimeMicrophone(speaks: self?.words != nil) },
            cloud: self, languages: { ["en"] }, script: { $0 })
    }
}

/// A tenth of a second at a time: speech for 0.8 s when it speaks, then quiet.
private final class RuntimeMicrophone: SpeechMicrophone {
    private let speaks: Bool
    private var timer: Timer?
    init(speaks: Bool) { self.speaks = speaks }
    func start(onAudio: @escaping (Data, Double, TimeInterval) -> Void) throws {
        var elapsed: TimeInterval = 0
        let timer = Timer(timeInterval: 0.1, repeats: true) { [speaks] _ in
            elapsed += 0.1
            onAudio(Data(count: SonioxConfig.sampleRate / 10 * 2), speaks && elapsed <= 0.8 ? 0.8 : 0.05, 0.1)
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    func stop() { timer?.invalidate(); timer = nil }
}

/// Hears `words` shortly after it opens, and says them again once the audio ends.
private final class RuntimeSpeechStream: SpeechStream {
    var onEvent: ((SpeechStreamEvent) -> Void)?
    private let words: String?
    private var cancelled = false
    init(words: String?) { self.words = words }
    func open(config: Data) {
        guard let words else { return }
        later(0.3) { .words(words) }
    }
    func send(_ audio: Data) {}
    func finish() { later(0.2) { [words] in .finished(words ?? "") } }
    func cancel() { cancelled = true }
    private func later(_ seconds: TimeInterval, _ event: @escaping () -> SpeechStreamEvent) {
        RunLoop.main.add(Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self, !self.cancelled else { return }
            self.onEvent?(event())
        }, forMode: .common)
    }
}
#endif
