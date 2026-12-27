import Cocoa

final class FixtureDocumentView: NSView { override var isFlipped: Bool { true } }
final class FixtureDropView: NSView {
    var destination: URL?
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect); registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let destination,
              let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL], let source = urls.first else { return false }
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contentsOf: source).write(to: destination, options: .atomic)
            return true
        } catch { return false }
    }
}
final class FixtureDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    let label = NSTextField(labelWithString: "ENShot fixture · 0 clicks")
    var clicks = 0
    func applicationDidFinishLaunching(_ notification: Notification) {
        let edgeText = CommandLine.arguments.contains("--edge-fixture")
        let windowWidth: CGFloat = edgeText ? 1680 : 740
        window = NSWindow(contentRect: NSRect(x: 180, y: 180, width: windowWidth, height: 720), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "ENShot Acceptance Fixture"
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            window.setFrameOrigin(NSPoint(x: screen.frame.midX - windowWidth / 2, y: screen.frame.midY - 360))
        }
        let drop = FixtureDropView(frame: NSRect(x: 16, y: 666, width: 530, height: 50))
        if let index = CommandLine.arguments.firstIndex(of: "--drop-output"), CommandLine.arguments.indices.contains(index + 1) {
            drop.destination = URL(fileURLWithPath: CommandLine.arguments[index + 1])
        }
        window.contentView!.addSubview(drop)
        label.frame = NSRect(x: 4, y: 10, width: 460, height: 28); label.font = .systemFont(ofSize: 20, weight: .bold)
        drop.addSubview(label)
        let button = NSButton(title: "Test click", target: self, action: #selector(clicked))
        button.frame = NSRect(x: 570, y: 672, width: 150, height: 32); window.contentView!.addSubview(button)
        let scroll = NSScrollView(frame: NSRect(x: 20, y: 20, width: windowWidth - 40, height: 640))
        scroll.hasVerticalScroller = true; scroll.autoresizingMask = [.width, .height]; scroll.borderType = .bezelBorder
        let document = FixtureDocumentView(frame: NSRect(x: 0, y: 0, width: 680, height: 6000))
        let article = CommandLine.arguments.contains("--article-fixture")
        if article {
            scroll.backgroundColor = .white
            document.wantsLayer = true; document.layer?.backgroundColor = NSColor.white.cgColor
        }
        var rowViews: [(box: NSBox, text: NSTextField, color: NSColor)] = []
        for i in 0..<60 {
            let box = NSBox(frame: NSRect(x: 8, y: i * 100 + 6, width: 660, height: 88))
            let color = article ? NSColor.white : NSColor(srgbRed: CGFloat((i * 37) % 100) / 150 + 0.1, green: CGFloat((i * 17) % 100) / 160 + 0.1, blue: CGFloat((i * 11) % 100) / 160 + 0.1, alpha: 1)
            box.boxType = .custom; box.fillColor = color
            box.borderWidth = 0
            let text = NSTextField(labelWithString: String(format: "ENShot row %03d · token %d", i + 1, i * i + 131))
            text.frame = NSRect(x: 20, y: 28, width: 600, height: 32); text.font = .monospacedSystemFont(ofSize: 22, weight: .medium); text.textColor = article ? .black : .white
            box.addSubview(text); document.addSubview(box)
            rowViews.append((box, text, color))
        }
        scroll.documentView = document; window.contentView!.addSubview(scroll)
        var usesWebFixture = false
        #if ACCEPTANCE_FIXTURE
        if CommandLine.arguments.contains("--web-fixture") {
            usesWebFixture = true
            scroll.removeFromSuperview()
            let selection = edgeText ? NSRect(x: 4, y: 24, width: 1600, height: 600) : nil
            let web = WebScrollFixtureView(frame: scroll.frame, stickyChrome: CommandLine.arguments.contains("--sticky-chrome"), edgeText: edgeText, captureRect: selection) { result in
                guard let destination = drop.destination else { return }
                do {
                    let metrics = try result.get()
                    try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys]).write(to: destination.deletingLastPathComponent().appendingPathComponent("fixture.json"), options: .atomic)
                } catch { NSLog("Browser fixture metrics: %@", error.localizedDescription) }
            }
            window.contentView!.addSubview(web)
        }
        if CommandLine.arguments.contains("--wide-fixture") {
            usesWebFixture = true
            scroll.removeFromSuperview()
            WideTableFixture.install(in: window, metrics: drop.destination?.deletingLastPathComponent().appendingPathComponent("fixture.json"))
        }
        FixtureFileDragSource.install(in: window)
        #endif
        let main = NSMenu(); let item = NSMenuItem(); let menu = NSMenu(); menu.addItem(withTitle: "Quit Fixture", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); item.submenu = menu; main.addItem(item); NSApp.mainMenu = main
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        if let destination = drop.destination, !usesWebFixture {
            window.contentView?.layoutSubtreeIfNeeded()
            document.scroll(.zero); scroll.reflectScrolledClipView(scroll.contentView)
            let frame = window.frame
            let capture = NSRect(x: frame.minX + 24, y: frame.minY + 24, width: min(660, frame.width - 48), height: min(620, frame.height - 100))
            func rectJSON(_ rect: NSRect) -> [String: CGFloat] {
                ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
            }
            // Convert actual laid-out view bounds, including NSBox's content inset and flipped document.
            // A long capture preserves these initial document coordinates below its first viewport.
            func longImageRect(_ view: NSView) -> NSRect {
                let screen = window.convertToScreen(view.convert(view.bounds, to: nil))
                return NSRect(x: screen.minX - capture.minX, y: capture.maxY - screen.maxY, width: screen.width, height: screen.height)
            }
            let rows: [[String: Any]] = rowViews.enumerated().map { index, row in
                let color = row.color.usingColorSpace(.sRGB)!
                return ["id": index + 1, "token": index * index + 131, "text": row.text.stringValue,
                        "fillColor": [color.redComponent, color.greenComponent, color.blueComponent],
                        "fillRect": rectJSON(longImageRect(row.box)), "labelRect": rectJSON(longImageRect(row.text))]
            }
            let metrics: [String: Any] = ["version": 1, "mode": article ? "article" : "color",
                "documentHeight": document.bounds.height, "viewportHeight": scroll.contentView.bounds.height,
                "captureRegion": rectJSON(capture), "expectedHeight": capture.height + document.bounds.height - scroll.contentView.bounds.height,
                "rowPitch": 100, "fillHeight": 88, "safeStrip": ["x": capture.width - 32, "width": 8], "rows": rows,
                // The window's own frame (bottom-left origin), to compare with what the window server and AX report.
                "windowFrame": rectJSON(frame)]
            do {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys]).write(to: destination.deletingLastPathComponent().appendingPathComponent("fixture.json"), options: .atomic)
            } catch { NSLog("Fixture metrics: %@", error.localizedDescription) }
        }
    }
    @objc func clicked() { clicks += 1; label.stringValue = "ENShot fixture · \(clicks) clicks" }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
@main
enum FixtureMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = FixtureDelegate()
        app.delegate = delegate; app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}
