#if DEBUG
import Cocoa

/// How long a screen recording takes to start, stop and open, with real capture (see `RecordingLatency`), in ms:
/// - Record Screen (the menu or the shortcut) to its selection overlay on screen;
/// - Start to the first frame in the file, without a countdown (an area and the whole display, three times each) and
///   from the end of a countdown;
/// - Stop to the quick card;
/// - Edit to the editor on screen, loaded, and showing the recording, the first time after launch and again (-1 for a
///   step it didn't reach in 30 s).
/// The settings it changes are put back, and the recordings it makes leave history again.
@MainActor
enum RuntimeRecordingLatency {
    static func run(screen: NSScreen, area: NSRect) async -> [String: Any] {
        var report: [String: Any] = [:]
        let settings = AppSettings.shared, recorder = RecordingCoordinator.shared, store = CaptureStore.shared
        let saved = (options: settings.recordingOptions, toFolder: settings.recordingSavesToFolder, copies: settings.recordingCopiesToClipboard,
                     editor: settings.recordingOpensEditor, card: settings.recordingShowsQuickOverlay, notes: settings.recordingNotes,
                     last: settings.recordingLastSource)
        var made: [UUID] = []
        defer {
            for id in made { try? store.delete(id) }
            settings.recordingOptions = saved.options
            settings.recordingSavesToFolder = saved.toFolder
            settings.recordingCopiesToClipboard = saved.copies
            settings.recordingOpensEditor = saved.editor
            settings.recordingShowsQuickOverlay = saved.card
            settings.recordingNotes = saved.notes
            settings.recordingLastSource = saved.last
        }
        do {
            settings.recordingSavesToFolder = false
            settings.recordingCopiesToClipboard = false
            settings.recordingOpensEditor = false
            settings.recordingShowsQuickOverlay = true
            var notes = saved.notes
            notes.isShown = false
            settings.recordingNotes = notes
            var options = saved.options
            options.format = .video
            options.microphoneID = nil
            options.showsCamera = false
            options.showsKeystrokes = false
            // As set up by default.
            options.recordsSystemAudio = true
            report["options"] = ["fps": options.framesPerSecond, "codec": options.codec.rawValue, "systemAudio": options.recordsSystemAudio,
                                 "pointer": options.showsCursor, "clicks": options.showsClicks]
            let local = area.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
            report["area"] = [area.minX, area.minY, area.width, area.height]

            // Record Screen to its overlay.
            var overlays: [Double] = []
            for _ in 0..<3 {
                let began = CFAbsoluteTimeGetCurrent()
                recorder.begin(on: screen)
                guard let panel = recorder.overlayView?.window else { throw failure("The recording overlay didn't open") }
                try await wait("the recording overlay on screen") { panel.occlusionState.contains(.visible) }
                overlays.append(ms(since: began))
                recorder.cancelSelection()
                try await pause(0.3)
            }
            report["overlay"] = overlays

            func record(_ kind: String, countdown: Int, fullScreen: Bool = false) async throws -> [String: Any] {
                options.countdown = countdown
                settings.recordingOptions = options
                let before = Set(try store.entries().map(\.id))
                recorder.presentSelection(on: screen, windows: [], restoringLastSource: false)
                guard let view = recorder.overlayView else { throw failure("The recording overlay didn't open for " + kind) }
                if fullScreen { view.choose(.fullScreen) } else { view.select(local) }
                try await pause(0.3)
                view.start()
                try await wait(kind + " starts", seconds: Double(countdown) + 10) {
                    recorder.state == .recording && RecordingLatency.ms(.start, "frame") != nil
                }
                let start = steps(.start)
                try await pause(1.2)
                recorder.stop()
                try await wait(kind + " is saved", seconds: 30) { recorder.state == .idle && RecordingLatency.ms(.stop, "delivered") != nil }
                let stop = steps(.stop)
                if let entry = try store.entries().first(where: { !before.contains($0.id) && $0.isRecording }) { made.append(entry.id) }
                let card = QuickCapturePanel.shared.window?.isVisible == true
                QuickCapturePanel.shared.window?.orderOut(nil)
                try await pause(0.5)
                return ["kind": kind, "countdown": countdown, "start": start, "stop": stop, "card": card]
            }
            var runs: [[String: Any]] = []
            for _ in 0..<3 { runs.append(try await record("area", countdown: 0)) }
            for _ in 0..<3 { runs.append(try await record("display", countdown: 0, fullScreen: true)) }
            runs.append(try await record("area after a countdown", countdown: 1))
            report["runs"] = runs

            // The latest recording in the editor: the first open after launch, then again.
            guard let id = made.last else { throw failure("No recording was made") }
            var opens: [[String: Any]] = []
            for label in ["first", "again"] {
                let began = CFAbsoluteTimeGetCurrent()
                guard let editor = VideoEditorWindowController.show(entryID: id) else { throw failure("The editor didn't open") }
                var open: [String: Any] = ["open": label, "shown": ms(since: began)]
                var loaded = false
                let previous = editor.onLoad
                editor.onLoad = { previous?(); loaded = true }
                // A loaded Mac can take long: each step waits up to 30 s, and one that doesn't come is -1, so the
                // report says how far the editor got.
                for (step, done) in [("loaded", { loaded || editor.loadError != nil }), ("picture", { editor.hasPosterForTesting }),
                                     ("timeline", { editor.hasTimelineMediaForTesting })] as [(String, () -> Bool)] {
                    let reached = (try? await wait("the editor's " + step, seconds: 30, until: done)) != nil
                    open[step] = reached ? ms(since: began) : -1
                }
                if editor.loadError != nil { open["error"] = editor.loadError?.localizedDescription }
                opens.append(open)
                editor.onLoad = previous
                editor.close()
                try await pause(0.5)
            }
            report["editor"] = opens

            func median(_ values: [Double]) -> Double { values.isEmpty ? -1 : values.sorted()[values.count / 2] }
            func step(_ run: [String: Any], _ part: String, _ name: String) -> Double? { (run[part] as? [String: Double])?[name] }
            let areas = runs.filter { $0["kind"] as? String == "area" }, display = runs.filter { $0["kind"] as? String == "display" }
            let counted = runs.filter { ($0["countdown"] as? Int ?? 0) > 0 }
            report["summary"] = [
                "overlay": median(overlays),
                // The first after launch: before the overlay loaded the encoder, it waited for it.
                "firstStartToFrame": runs.first.flatMap { step($0, "start", "frame") } ?? -1,
                "startToFrame": median(areas.compactMap { step($0, "start", "frame") }),
                "displayStartToFrame": median(display.compactMap { step($0, "start", "frame") }),
                "countdownEndToFrame": median(counted.compactMap { run in step(run, "start", "frame").flatMap { frame in step(run, "start", "go").map { frame - $0 } } }),
                "stopToCard": median(areas.compactMap { step($0, "stop", "card") }),
                "displayStopToCard": median(display.compactMap { step($0, "stop", "card") }),
                "editorPicture": opens.first?["picture"] as? Double ?? -1,
                "editorPictureAgain": opens.last?["picture"] as? Double ?? -1
            ]
            report["status"] = "passed"
        } catch {
            recorder.resetForTesting()
            report["status"] = "failed"
            report["error"] = error.localizedDescription
        }
        return report
    }

    private static func steps(_ run: RecordingLatency.Run) -> [String: Double] {
        Dictionary(RecordingLatency.lastRun(run).map { ($0.name, ($0.ms * 10).rounded() / 10) }, uniquingKeysWith: { first, _ in first })
    }
    private static func ms(since start: CFAbsoluteTime) -> Double { ((CFAbsoluteTimeGetCurrent() - start) * 10_000).rounded() / 10 }
    private static func wait(_ description: String, seconds: Double = 12, until condition: () -> Bool) async throws {
        let end = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            guard Date() < end else { throw failure("Timed out: " + description) }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
    private static func pause(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private static func failure(_ message: String) -> Error {
        NSError(domain: "ENShot.RuntimeRecordingLatency", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
#endif
