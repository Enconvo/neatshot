#if ACCEPTANCE_FIXTURE
import Cocoa

/// A Finder-like drag source in the acceptance fixture (`--drag-file PATH --drag-metrics PATH`), for dropping a real
/// picture file on NeatShot's menu bar icon. It writes the picture (a 144 dpi PNG, quadrants red, green, blue and
/// white) and its own screen rect, then starts a file drag when the pointer drags from it.
final class FixtureFileDragSource: NSView, NSDraggingSource {
    let file: URL

    init(frame: NSRect, file: URL) {
        self.file = file
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Adds the source to `window` when the arguments ask for one.
    static func install(in window: NSWindow) {
        let arguments = CommandLine.arguments
        guard let fileIndex = arguments.firstIndex(of: "--drag-file"), arguments.indices.contains(fileIndex + 1),
              let metricsIndex = arguments.firstIndex(of: "--drag-metrics"), arguments.indices.contains(metricsIndex + 1),
              let content = window.contentView else { return }
        let file = URL(fileURLWithPath: arguments[fileIndex + 1]), metrics = URL(fileURLWithPath: arguments[metricsIndex + 1])
        writePicture(to: file)
        let source = FixtureFileDragSource(frame: NSRect(x: content.bounds.maxX - 140, y: content.bounds.maxY - 130, width: 120, height: 60), file: file)
        source.autoresizingMask = [.minXMargin, .minYMargin]
        content.addSubview(source)
        DispatchQueue.main.async {
            let rect = window.convertToScreen(source.convert(source.bounds, to: nil))
            let report: [String: Any] = ["file": file.path, "rect": ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]]
            try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]).write(to: metrics, options: .atomic)
        }
    }

    private static func writePicture(to url: URL) {
        let width = 400, height = 300
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        for (rect, color) in [(CGRect(x: 0, y: 150, width: 200, height: 150), CGColor(red: 1, green: 0, blue: 0, alpha: 1)),
                              (CGRect(x: 200, y: 150, width: 200, height: 150), CGColor(red: 0, green: 1, blue: 0, alpha: 1)),
                              (CGRect(x: 0, y: 0, width: 200, height: 150), CGColor(red: 0, green: 0, blue: 1, alpha: 1)),
                              (CGRect(x: 200, y: 0, width: 200, height: 150), CGColor(red: 1, green: 1, blue: 1, alpha: 1))] {
            context.setFillColor(color); context.fill(rect)
        }
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
        CGImageDestinationFinalize(destination)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        (file.lastPathComponent as NSString).draw(at: NSPoint(x: 10, y: bounds.midY - 8),
            withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white])
    }

    override func mouseDragged(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: file as NSURL)
        item.setDraggingFrame(bounds, contents: NSImage(contentsOf: file))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
}
#endif
