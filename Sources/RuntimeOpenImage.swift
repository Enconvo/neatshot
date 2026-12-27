#if DEBUG
import Cocoa

/// Opt-in runtime check of opening pictures in the real app (`--runtime-open-image-only`). Two pictures each become an
/// imported capture at @2x in History and open in the editor:
/// - a 144 dpi PNG opened with NeatShot through Launch Services, as Open With and a drop on the Dock icon do;
/// - one dragged from the acceptance fixture (`--drag-file`, Tests/DragSourceFixture.swift) onto the menu bar icon.
@MainActor
enum RuntimeOpenImage {
    static func run(in directory: URL) async {
        var report: [String: Any] = ["host": ProcessInfo.processInfo.hostName, "scope": "open-image"]
        var checks: [String] = [], added: [UUID] = []
        func verify(_ condition: Bool, _ label: String) throws {
            guard condition else { throw failure(label) }; checks.append(label)
        }
        defer {
            // The captures this added leave History again.
            for id in added { editor(for: id)?.close(); try? CaptureStore.shared.delete(id) }
            report["checks"] = checks; report["completedAt"] = ISO8601DateFormatter().string(from: Date())
            do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"), options: .atomic) }
            catch { NSLog("Open image verification report: %@", error.localizedDescription) }
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            // Open With: Launch Services hands the file to the running app (`application(_:open:)`).
            let opened = directory.appendingPathComponent("Opened with NeatShot.png")
            try writePicture(to: opened)
            var before = Set(try CaptureStore.shared.entries().map(\.id))
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            _ = try await NSWorkspace.shared.open([opened], withApplicationAt: Bundle.main.bundleURL, configuration: configuration)
            let first = try await newEntry(titled: "Opened with NeatShot", since: before, "the picture opened with NeatShot")
            added.append(first.id)
            try verify(try isImportedAtRetina(first), "a picture opened with NeatShot is an imported capture at @2x in History")
            try await wait("its editor") { editor(for: first.id) != nil }
            try verify(true, "the picture opened with NeatShot opens in the editor")
            editor(for: first.id)?.close()

            // A real file drag from another app onto the menu bar icon.
            try verify(CGPreflightPostEventAccess(), "event delivery is permitted")
            let metricsURL = directory.appendingPathComponent("drag-source.json")
            try await wait("the fixture's drag source") { FileManager.default.fileExists(atPath: metricsURL.path) }
            guard let metrics = try JSONSerialization.jsonObject(with: Data(contentsOf: metricsURL)) as? [String: Any],
                  let file = metrics["file"] as? String, let rect = metrics["rect"] as? [String: Double],
                  let x = rect["x"], let y = rect["y"], let width = rect["width"], let height = rect["height"] else {
                throw failure("The fixture's drag source metrics can't be read")
            }
            guard let icon = NSApp.windows.first(where: { $0.delegate is StatusItemDropTarget }) else { throw failure("The menu bar icon doesn't take drops") }
            let source = NSPoint(x: x + width / 2, y: y + height / 2), destination = NSPoint(x: icon.frame.midX, y: icon.frame.midY)
            report["drag"] = ["source": "\(source)", "icon": "\(icon.frame)"]
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.lionheart.enshort.fixture").first?.activate(options: [])
            try await pause(0.5)
            before = Set(try CaptureStore.shared.entries().map(\.id))
            postMouse(.mouseMoved, at: source); postMouse(.leftMouseDown, at: source)
            for step in 1...30 {
                let f = CGFloat(step) / 30
                postMouse(.leftMouseDragged, at: NSPoint(x: source.x + (destination.x - source.x) * f, y: source.y + (destination.y - source.y) * f))
                try await pause(0.025)
            }
            try await pause(0.2)
            postMouse(.leftMouseUp, at: destination)
            let name = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
            let dropped = try await newEntry(titled: name, since: before, "the picture dropped on the menu bar icon")
            added.append(dropped.id)
            try verify(try isImportedAtRetina(dropped), "a picture dropped on the menu bar icon is an imported capture at @2x in History")
            try await wait("its editor") { editor(for: dropped.id) != nil }
            try verify(true, "the picture dropped on the menu bar icon opens in the editor")
            editor(for: dropped.id)?.close()
            report["status"] = "passed"
        } catch {
            report["status"] = "incomplete"; report["error"] = error.localizedDescription
        }
    }

    private static func newEntry(titled title: String, since before: Set<UUID>, _ description: String) async throws -> CaptureEntry {
        var found: CaptureEntry?
        try await wait(description + " in History", seconds: 15) {
            found = (try? CaptureStore.shared.entries())?.first { !before.contains($0.id) && $0.title == title }
            return found != nil
        }
        return found!
    }

    /// The visible editor window of capture `id`.
    private static func editor(for id: UUID) -> NSWindow? {
        NSApp.windows.first { $0.isVisible && ($0.windowController as? ProjectEditorController)?.canvas.document.id == id }
    }

    /// Half its pixels in points, with the file's quadrants.
    private static func isImportedAtRetina(_ entry: CaptureEntry) throws -> Bool {
        let document = try CaptureStore.shared.load(entry.id)
        return document.kind == .imported && document.basePixelSize == NSSize(width: 400, height: 300) && document.logicalSize == NSSize(width: 200, height: 150)
    }

    /// A 144 dpi PNG, 400 × 300 pixels.
    private static func writePicture(to url: URL) throws {
        guard let context = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Can't draw the picture") }
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); context.fill(CGRect(x: 200, y: 0, width: 200, height: 300))
        guard let image = context.makeImage(), let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw failure("Can't write the picture")
        }
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw failure("Can't write the picture") }
    }

    private static func failure(_ message: String) -> Error { NSError(domain: "ENShot.RuntimeOpenImage", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    private static func pause(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private static func wait(_ description: String, seconds: Double = 12, until condition: () -> Bool) async throws {
        let end = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            guard Date() < end else { throw failure("Timed out: " + description) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    private static func postMouse(_ type: CGEventType, at point: NSPoint) {
        let top = NSScreen.screens.first!.frame.height
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: point.x, y: top - point.y), mouseButton: .left)
        event?.setIntegerValueField(.mouseEventClickState, value: 1)
        event?.post(tap: .cghidEventTap)
    }
}
#endif
