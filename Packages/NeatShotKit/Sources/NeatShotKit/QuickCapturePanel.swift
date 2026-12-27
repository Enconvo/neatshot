import Cocoa
import Carbon
import ImageIO
import Quartz

/// One capture shown in the quick overlay stack.
struct QuickCaptureItem {
    let id: UUID
    var title: String
    var pixelSize: NSSize
    var createdAt: Date
    var copied: Bool
    /// What automatic compression saved on its clipboard copy: "78% smaller".
    var saving: String? = nil
    var image: NSImage?
    /// When history last rewrote the image; a newer one means the preview is stale.
    var updatedAt: Date? = nil
    /// A scrolling capture or another page much taller than wide: shown as a page column with a "Long" badge.
    var isLong = false
    /// Viewports stitched into a scrolling capture.
    var frameCount: Int? = nil
    /// A screen recording, shown as a video card; `image` is its poster.
    var isRecording = false
    var duration: TimeInterval? = nil
    var byteCount: Int? = nil
    /// "MP4" or "GIF".
    var mediaBadge = "MP4"
    var isGIF: Bool { mediaBadge == "GIF" }

    static func recording(_ entry: CaptureEntry, image: NSImage?, copied: Bool = false) -> QuickCaptureItem {
        QuickCaptureItem(id: entry.id, title: entry.title, pixelSize: NSSize(width: entry.pixelWidth, height: entry.pixelHeight),
                         createdAt: entry.createdAt, copied: copied, image: image, updatedAt: entry.updatedAt,
                         isRecording: true, duration: entry.duration, byteCount: entry.byteCount, mediaBadge: entry.mediaBadge)
    }

    static func isLong(_ entry: CaptureEntry?) -> Bool {
        guard let entry else { return false }
        return entry.kind == .scrolling || entry.pixelHeight >= entry.pixelWidth * 3
    }

    /// "1200 × 12000 · 78% smaller · 14 frames · Just now", leaving out the time when it doesn't fit `width`.
    func meta(fitting width: CGFloat, font: NSFont) -> String {
        // A recording: "00:18 · 3.1 MB · 4 min. ago".
        var parts = isRecording ? [Format.duration(duration ?? 0)] + (byteCount.map { [Format.bytes($0)] } ?? [])
            : [Format.pixels(pixelSize)] + (saving.map { [$0] } ?? [])
        if let frameCount, frameCount > 1 { parts.append(L("%d frames", frameCount)) }
        let full = (parts + [Format.relative(createdAt)]).joined(separator: " · ")
        guard parts.count > 1, ceil((full as NSString).size(withAttributes: [.font: font]).width) + 4 > width else { return full }
        return parts.joined(separator: " · ")
    }
}

/// How the quick overlay draws a capture. A long one is a page column centered on a well, at least
/// `minColumn` of the width: whole when that fits, otherwise its top, fading out where the page continues.
enum QuickThumb {
    static func draw(_ image: NSImage?, in rect: NSRect, long: Bool, aspectFill: Bool, minColumn: CGFloat) {
        Theme.fill.setFill()
        rect.fill()
        guard let image, image.size.width > 0, image.size.height > 0, rect.width > 0, rect.height > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: rect).addClip()
        NSGraphicsContext.current?.imageInterpolation = .high
        guard long else {
            let fit = min(rect.width / image.size.width, rect.height / image.size.height)
            let scale = aspectFill ? max(rect.width / image.size.width, rect.height / image.size.height) : fit
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
            return
        }
        let fitWidth = image.size.width * rect.height / image.size.height
        let width = min(rect.width, max(fitWidth, rect.width * minColumn)).rounded()
        let height = image.size.height * width / image.size.width
        if height <= rect.height {
            image.draw(in: NSRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height))
            return
        }
        let column = NSRect(x: (rect.midX - width / 2).rounded(), y: rect.minY, width: width, height: rect.height)
        image.draw(in: NSRect(x: column.minX, y: column.maxY - height, width: width, height: height))
        let fadeHeight = (rect.height * 0.35).rounded()
        NSGradient(starting: Theme.fill, ending: Theme.fill.withAlphaComponent(0))?
            .draw(in: NSRect(x: column.minX, y: column.minY, width: width, height: fadeHeight), angle: 90)
    }

    /// The round play button on a recording's thumbnail.
    static func drawPlayButton(center: NSPoint, diameter: CGFloat) {
        Theme.ink.withAlphaComponent(0.62).setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)).fill()
        let side = diameter * 0.42
        let triangle = NSBezierPath()
        triangle.move(to: NSPoint(x: center.x - side * 0.36, y: center.y - side / 2))
        triangle.line(to: NSPoint(x: center.x - side * 0.36, y: center.y + side / 2))
        triangle.line(to: NSPoint(x: center.x + side * 0.56, y: center.y))
        triangle.close()
        NSColor.white.setFill()
        triangle.fill()
    }

    /// A small dark label on a poster: the format ("MP4") or a time.
    static func drawPosterBadge(_ text: String, at origin: NSPoint, mono: Bool, centered: Bool = false) -> NSRect {
        let attributes: [NSAttributedString.Key: Any] = [.font: mono ? Theme.mono(11) : Theme.font(11, .bold), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attributes)
        let width = ceil(size.width) + (mono ? 10 : 12)
        let badge = NSRect(x: (centered ? origin.x - width / 2 : origin.x).rounded(), y: origin.y, width: width, height: 18)
        Theme.ink.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 4, yRadius: 4).fill()
        (text as NSString).draw(at: NSPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2), withAttributes: attributes)
        return badge
    }

    /// The "Long" badge, centered at `x` with its bottom at `y`.
    static func drawLongBadge(centerX x: CGFloat, bottom y: CGFloat, size: CGFloat) {
        let text = L("Long") as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(size, .semibold), .foregroundColor: Theme.hudText]
        let textSize = text.size(withAttributes: attributes)
        let badge = NSRect(x: (x - textSize.width / 2 - 6).rounded(), y: y, width: ceil(textSize.width) + 12, height: ceil(textSize.height) + 4)
        Theme.hudSurface(0x212121, alpha: 0.86).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5).fill()
        text.draw(at: NSPoint(x: badge.minX + 6, y: badge.minY + 2), withAttributes: attributes)
    }
}

/// NeatShot forward while a share popover shows from one of its non-activating panels (the quick overlay, a pin), so
/// the popover takes clicks and keys; the app in front before gets activation back when nothing was shared.
final class ShareActivation {
    private var previous: NSRunningApplication?
    private var began = false

    func begin() {
        let front = NSWorkspace.shared.frontmostApplication
        previous = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        began = true
        NSApp.activate(ignoringOtherApps: true)
    }

    /// False when it hadn't begun: nothing was shown (a link copied).
    @discardableResult
    func end(_ service: NSSharingService?) -> Bool {
        guard began else { return false }
        began = false
        if service == nil, let previous, NSApp.isActive, !previous.isTerminated {
            NSApp.yieldActivation(to: previous)
            _ = previous.activate(options: [])
        }
        previous = nil
        return true
    }
}

/// Starts a file drag of a history PNG. Shared by the expanded card and the compact rows.
enum QuickDrag {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ENShot-Drag", isDirectory: true)
    /// Directory creation and cleanup share this lock; copying bytes never holds it.
    private static let directoryLock = NSLock()
    /// Drag copies are kept this long: the receiving app may read the file well after the
    /// drop (a browser upload, a mail draft), so they can't be deleted when the drag ends.
    static let copyLifetime: TimeInterval = 86_400

    /// A copy of the PNG named with the user's file name template, so the
    /// receiving app doesn't get "image.png".
    /// A recording delivers its video (APFS clones it, so even a long one is copied at once).
    /// For external drags use `pasteboardWriter`: an edited recording must be exported asynchronously first.
    static func deliverableURL(for id: UUID, store: CaptureStore, settings: AppSettings) -> URL {
        let source = store.fileURL(id)
        guard let entry = store.entry(id) else { return source }
        let base = entry.isRecording ? RecordingActions.baseName(entry, settings: settings)
            : FileNaming.name(template: settings.filenameTemplate, date: entry.createdAt, app: entry.sourceApp ?? "",
                              title: entry.title, size: NSSize(width: entry.pixelWidth, height: entry.pixelHeight))
        guard let copy = namedCopy(of: source, for: id, base: base, extension: source.pathExtension) else { return source }
        // The receiving app gets the copy at once; with Convert to sRGB or automatic compression on, the converted and
        // smaller file replaces it (atomically) shortly, in that order.
        if !entry.isRecording {
            let compression = settings.imageCompression, sRGB = settings.convertsToSRGB
            if sRGB, Thread.isMainThread {
                DispatchQueue.global(qos: .userInitiated).async {
                    ImageEncoder.convertWrittenToSRGB(copy)
                    ImageCompressor.compressWritten(copy, with: compression)
                }
            } else {
                if sRGB { ImageEncoder.convertWrittenToSRGB(copy) }
                ImageCompressor.compressWritten(copy, with: compression)
            }
        }
        return copy
    }

    /// Edited videos promise the exported file instead of exposing the untrimmed/unmuted original while it renders.
    /// Ordinary captures remain file URLs, so existing receivers keep their immediate PNG/GIF/video delivery.
    static func pasteboardWriter(for id: UUID, store: CaptureStore, settings: AppSettings) -> NSPasteboardWriting {
        if let entry = store.entry(id), entry.isRecording, !entry.isGIF, let edit = entry.videoEdit, !edit.isIdentity {
            return RecordingFilePromise(id: id, name: RecordingActions.baseName(entry, settings: settings) + ".mp4", store: store)
        }
        return deliverableURL(for: id, store: store, settings: settings) as NSURL
    }

    /// Every delivery owns an immutable path. Receivers may not read a dropped/copied file until much later:
    /// renaming, editing, exporting again or deleting its history capture must not invalidate that path.
    static func namedCopy(of source: URL, for id: UUID, base: String, extension ext: String) -> URL? {
        let copyFolder = Self.folder.appendingPathComponent(id.uuidString, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = copyFolder.appendingPathComponent(base).appendingPathExtension(ext)
        do {
            try directoryLock.withLock {
                try FileManager.default.createDirectory(at: copyFolder, withIntermediateDirectories: true)
            }
            try FileManager.default.copyItem(at: source, to: destination)
            return destination
        } catch {
            directoryLock.withLock { try? FileManager.default.removeItem(at: copyFolder) }
            return nil
        }
    }

    /// Expires each delivery independently, so exporting one capture again doesn't keep all its old versions forever.
    /// Old versions stored files directly under the capture folder; those expire with that folder's timestamp.
    static func removeStaleCopies(now: Date = Date()) {
        directoryLock.withLock {
            let manager = FileManager.default
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey]
            guard let copies = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) else { return }
            for copy in copies {
                guard let deliveries = try? manager.contentsOfDirectory(at: copy, includingPropertiesForKeys: Array(keys)) else { continue }
                let legacyModified = (try? copy.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                for delivery in deliveries {
                    let values = try? delivery.resourceValues(forKeys: keys)
                    let modified = values?.isDirectory == true ? (values?.contentModificationDate ?? .distantPast) : legacyModified
                    if now.timeIntervalSince(modified) > copyLifetime { try? manager.removeItem(at: delivery) }
                }
                if (try? manager.contentsOfDirectory(atPath: copy.path))?.isEmpty == true {
                    try? manager.removeItem(at: copy)
                }
            }
        }
    }

    static func begin(from view: NSView, event: NSEvent, writer: NSPasteboardWriting, image: NSImage?, source: NSDraggingSource) {
        let item = NSDraggingItem(pasteboardWriter: writer)
        let preview = image ?? NSImage(size: view.bounds.size)
        let size = preview.size.width > 0 ? preview.size : view.bounds.size
        let scale = min(1, 220 / max(size.width, size.height, 1))
        let frameSize = NSSize(width: max(24, size.width * scale), height: max(24, size.height * scale))
        let location = view.convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: location.x - frameSize.width / 2, y: location.y - frameSize.height / 2,
                                     width: frameSize.width, height: frameSize.height), contents: preview)
        let session = view.beginDraggingSession(with: [item], event: event, source: source)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    /// A downscaled image for previews; long captures can be 60 000 px tall.
    static func previewImage(at url: URL, maxPixels: Int = 900) -> NSImage? {
        previewCGImage(at: url, maxPixels: maxPixels).map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
    }

    /// Thread-safe. A PNG has no embedded thumbnail, so this decodes the whole image: off the main thread for large captures.
    static func previewCGImage(at url: URL, maxPixels: Int = 900) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }

    /// Thread-safe. `previewCGImage(at:)` for pixels already in memory: scaled, not decoded again.
    static func previewCGImage(from image: CGImage, maxPixels: Int = 900) -> CGImage? {
        let ratio = min(1, CGFloat(maxPixels) / CGFloat(max(image.width, image.height)))
        let width = max(1, Int((CGFloat(image.width) * ratio).rounded())), height = max(1, Int((CGFloat(image.height) * ratio).rounded()))
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Thread-safe. The full image of a PNG at its point size (its resolution says the capture's scale), decoded now.
    static func decodedImage(at url: URL) -> (image: CGImage, size: NSSize)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let dpi = (properties?[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let scale = dpi > 0 ? 72 / CGFloat(dpi) : 1
        return (cg, NSSize(width: CGFloat(cg.width) * scale, height: CGFloat(cg.height) * scale))
    }
}

/// The promise retains its own delegate until the receiving app has requested and received the edited recording.
private final class RecordingFilePromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    private let id: UUID
    private let name: String
    private let store: CaptureStore

    init(id: UUID, name: String, store: CaptureStore) {
        self.id = id; self.name = name; self.store = store
        super.init()
        fileType = "public.mpeg-4"
        delegate = self
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }
    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { .main }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        let finished = MediaWork.begin()
        // AppKit's delegate signature is nonisolated; prepareFile reads main-thread recording hooks/state.
        DispatchQueue.main.async { [self] in
            RecordingActions.prepareFile(for: id, store: store) { result in
                switch result {
                case .failure(let error): completionHandler(error); finished()
                case .success(let prepared):
                    DispatchQueue.global(qos: .userInitiated).async {
                        let failure: Error?
                        do { try FileManager.default.copyItem(at: prepared.url, to: url); failure = nil }
                        catch { failure = error }
                        if prepared.temporary { try? FileManager.default.removeItem(at: prepared.url) }
                        completionHandler(failure)
                        finished()
                    }
                }
            }
        }
    }
}

/// The big preview of the newest capture. Dragging anywhere on it, including
/// its hover buttons, delivers the PNG to another app.
final class CaptureDragView: NSView, NSDraggingSource {
    var fileURL: URL?
    var image: NSImage? { didSet { needsDisplay = true } }
    /// Draws a long capture as a page column with a "Long" badge.
    var isLong = false { didSet { needsDisplay = true } }
    /// Provides a nicely named copy right before a drag starts.
    var preparePasteboardWriter: (() -> NSPasteboardWriting?)?
    var onClick: (() -> Void)?
    var onDragEnded: ((Bool) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var onShowMenu: (() -> Void)?
    let overlay = NSView()
    private(set) var isHovered = false
    private var mouseDownEvent: NSEvent?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        identifier = NSUserInterfaceItemIdentifier("quick.drag")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Screenshot preview. Drag to deliver the PNG."))
        overlay.wantsLayer = true
        overlay.layer?.backgroundColor = NSColor(hex: 0x111111, alpha: 0.58).cgColor
        overlay.isHidden = true
        overlay.autoresizingMask = [.width, .height]
        overlay.frame = bounds
        addSubview(overlay)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        overlay.isHidden = !hovered
        onHoverChanged?(hovered)
    }
    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    override func draw(_ dirtyRect: NSRect) {
        QuickThumb.draw(image, in: bounds, long: isLong, aspectFill: false, minColumn: 0.34)
        // Bottom center, where the page fades out, like the compact rows; the hover buttons take the corners.
        if isLong, image != nil { QuickThumb.drawLongBadge(centerX: bounds.midX, bottom: bounds.minY + 10, size: 11) }
    }

    override func mouseDown(with event: NSEvent) { mouseDownEvent = event }
    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownEvent,
              hypot(event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y) > 3 else { return }
        mouseDownEvent = nil
        beginDrag(with: event)
    }
    override func mouseUp(with event: NSEvent) {
        if mouseDownEvent != nil { onClick?() }
        mouseDownEvent = nil
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let onShowMenu else { return false }
        onShowMenu()
        return true
    }

    func beginDrag(with event: NSEvent) {
        guard let writer = preparePasteboardWriter?() ?? fileURL.map({ $0 as NSURL }) else { return }
        QuickDrag.begin(from: self, event: event, writer: writer, image: image, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDragEnded?(operation != [])
    }
}

/// White button drawn on the dark hover overlay. A drag that starts on it
/// becomes a file drag, so the whole preview stays draggable.
private final class QuickCardButton: NSButton {
    enum Kind { case circle, square, primary, plain, darkCircle }
    private let kind: Kind
    private let symbol: String?
    weak var dragSource: CaptureDragView?
    /// On the video card, drags start there instead.
    weak var videoDragSource: QuickVideoCard?

    /// `shortcut`: the hover key that does the same ("⌘C"), shown in the tooltip.
    init(kind: Kind, title: String = "", symbol: String? = nil, label: String, shortcut: String? = nil, identifier: String,
         target: AnyObject, action: Selector) {
        self.kind = kind; self.symbol = symbol
        super.init(frame: .zero)
        self.title = title
        self.target = target; self.action = action
        isBordered = false; bezelStyle = .regularSquare
        toolTip = shortcut.map { label + "  " + $0 } ?? label
        setAccessibilityLabel(label)
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        let width: CGFloat
        switch kind {
        case .circle, .square: width = 28
        case .darkCircle: width = 24
        case .primary, .plain:
            width = ceil((title as NSString).size(withAttributes: [.font: Theme.font(13, .bold)]).width) + 36
        }
        frame.size = NSSize(width: width, height: kind == .circle || kind == .square ? 28 : (kind == .darkCircle ? 24 : 34))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let fill: NSColor
        let text: NSColor
        switch kind {
        case .primary: fill = isHighlighted ? Theme.brandPressed : Theme.brand; text = Theme.onBrand
        case .plain: fill = isHighlighted ? NSColor(white: 0.88, alpha: 1) : .white; text = Theme.ink
        case .circle, .square: fill = NSColor(white: 1, alpha: isHighlighted ? 0.75 : 0.92); text = Theme.ink
        case .darkCircle: fill = Theme.ink.withAlphaComponent(isHighlighted ? 0.9 : 0.72); text = .white
        }
        fill.setFill()
        let radius: CGFloat = kind == .circle || kind == .darkCircle ? bounds.height / 2 : (kind == .square ? 7 : 8)
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        if let symbol, let image = NSImage.symbol(symbol, size: kind == .darkCircle ? 11 : 13, weight: .semibold) {
            image.tinted(text).draw(in: NSRect(x: (bounds.width - image.size.width) / 2, y: (bounds.height - image.size.height) / 2,
                                               width: image.size.width, height: image.size.height))
        } else {
            let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(13, kind == .primary ? .bold : .semibold), .foregroundColor: text]
            let size = (title as NSString).size(withAttributes: attributes)
            (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        isHighlighted = true
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                isHighlighted = false
                if bounds.contains(convert(next.locationInWindow, from: nil)) { sendAction(action, to: target) }
                return
            }
            if hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) > 4, dragSource != nil || videoDragSource != nil {
                isHighlighted = false
                dragSource?.beginDrag(with: next)
                videoDragSource?.beginDrag(with: next)
                return
            }
            isHighlighted = bounds.contains(convert(next.locationInWindow, from: nil))
        }
    }
}

/// An older capture in the stack: thumbnail, title and size. Click to bring it forward, drag to deliver.
/// Highlighted while the pointer is over it: the hover keys act on it then.
private final class QuickCompactRow: CardView, NSDraggingSource {
    let id: UUID
    var onSelect: (() -> Void)?
    var onMenu: ((NSEvent) -> Void)?
    /// VoiceOver's Show Menu: the row's right-click menu.
    var onShowMenu: (() -> Void)?
    var preparePasteboardWriter: (() -> NSPasteboardWriting?)?
    var onDragEnded: ((Bool) -> Void)?
    private let thumbnail = QuickRowThumbnail()
    private let titleLabel = makeLabel("", size: 13, weight: .semibold)
    private let metaLabel = makeLabel("", size: 11, color: Theme.secondaryText)
    private var mouseDownEvent: NSEvent?
    private(set) var isHovered = false {
        didSet { fillColor = isHovered ? Theme.cardHover : Theme.card; borderColor = isHovered ? Theme.strongLine : Theme.line }
    }

    init(id: UUID) {
        self.id = id
        super.init(frame: .zero)
        fillColor = Theme.card; borderColor = Theme.line; cornerRadius = 10
        translatesAutoresizingMaskIntoConstraints = true
        shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.22); shadow.shadowBlurRadius = 12; shadow.shadowOffset = NSSize(width: 0, height: -4)
            return shadow
        }()
        metaLabel.font = Theme.mono(11)
        thumbnail.translatesAutoresizingMaskIntoConstraints = true
        titleLabel.translatesAutoresizingMaskIntoConstraints = true
        metaLabel.translatesAutoresizingMaskIntoConstraints = true
        [thumbnail, titleLabel, metaLabel].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        identifier = NSUserInterfaceItemIdentifier("quick.row")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// `size`: the row's, which the line of details is shortened to fit.
    func update(_ item: QuickCaptureItem, size: NSSize) {
        thumbnail.image = item.image
        thumbnail.isLong = item.isLong
        thumbnail.isVideo = item.isRecording
        titleLabel.stringValue = item.title
        metaLabel.stringValue = item.meta(fitting: size.width - Self.textInset(height: size.height) - 12, font: metaLabel.font ?? Theme.mono(11))
        setAccessibilityLabel(L("%@, %@. Click to show, drag to deliver.", item.title, metaLabel.stringValue))
    }

    /// Where the text starts: after a thumbnail up to 64 wide, narrower in a compact row.
    static func textInset(height: CGFloat) -> CGFloat { 6 + min(64, ((height - 12) * 1.6).rounded()) + 10 }

    override func layout() {
        super.layout()
        let inset = Self.textInset(height: bounds.height)
        thumbnail.frame = NSRect(x: 6, y: 6, width: inset - 16, height: bounds.height - 12)
        titleLabel.frame = NSRect(x: inset, y: bounds.midY + 1, width: bounds.width - inset - 12, height: 17)
        metaLabel.frame = NSRect(x: inset, y: bounds.midY - 16, width: bounds.width - inset - 12, height: 15)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) { mouseDownEvent = event }
    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownEvent,
              hypot(event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y) > 3,
              let writer = preparePasteboardWriter?() else { return }
        mouseDownEvent = nil
        QuickDrag.begin(from: self, event: event, writer: writer, image: thumbnail.image, source: self)
    }
    override func mouseUp(with event: NSEvent) {
        if mouseDownEvent != nil { onSelect?() }
        mouseDownEvent = nil
    }
    override func rightMouseDown(with event: NSEvent) { onMenu?(event) }
    override func accessibilityPerformPress() -> Bool { onSelect?(); return true }
    override func accessibilityPerformShowMenu() -> Bool {
        guard let onShowMenu else { return false }
        onShowMenu()
        return true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDragEnded?(operation != [])
    }
}

/// The thumbnail of a compact row, drawn in `draw(_:)`: aspect-filled, or a long capture's page column with its badge.
private final class QuickRowThumbnail: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var isLong = false { didSet { needsDisplay = true } }
    /// A recording: a play button over its poster.
    var isVideo = false { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        // 40% of the width, like the design's page column.
        QuickThumb.draw(image, in: bounds, long: isLong, aspectFill: true, minColumn: 0.4)
        NSGraphicsContext.restoreGraphicsState()
        if isLong, image != nil { QuickThumb.drawLongBadge(centerX: bounds.midX, bottom: bounds.minY + 3, size: 9) }
        if isVideo { QuickThumb.drawPlayButton(center: NSPoint(x: bounds.midX, y: bounds.midY), diameter: 22) }
        Theme.line.setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}

/// An action under the video card: an icon over its name. A drag that starts on it drags the card's video.
private final class QuickToolButton: NSButton {
    private let symbol: String?
    /// Drawn in a box instead of a symbol ("GIF").
    private let glyph: String?
    weak var dragSource: QuickVideoCard?
    private var hovering = false
    /// Off in the compact card: the icon only, its name in the tooltip and for VoiceOver.
    var showsTitle = true { didSet { needsDisplay = true } }

    init(title: String, symbol: String? = nil, glyph: String? = nil, label: String, shortcut: String? = nil, identifier: String,
         target: AnyObject, action: Selector) {
        self.symbol = symbol; self.glyph = glyph
        super.init(frame: .zero)
        self.title = title
        self.target = target; self.action = action
        isBordered = false; bezelStyle = .regularSquare
        toolTip = shortcut.map { label + "  " + $0 } ?? label
        setAccessibilityLabel(label)
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled, hovering || isHighlighted {
            (isHighlighted ? Theme.strongLine : Theme.fill).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        let color = isEnabled ? Theme.text : Theme.tertiaryText.withAlphaComponent(0.6)
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(12), .foregroundColor: color]
        let size = showsTitle ? (title as NSString).size(withAttributes: attributes) : .zero
        // A button is flipped: y grows downwards, the icon above the name.
        let iconHeight: CGFloat = 17, gap: CGFloat = showsTitle ? 3 : 0
        let top = ((bounds.height - iconHeight - gap - size.height) / 2).rounded()
        let iconRect = NSRect(x: bounds.midX - 12, y: top, width: 24, height: iconHeight)
        if let glyph {
            let glyphAttributes: [NSAttributedString.Key: Any] = [.font: Theme.font(9, .heavy), .foregroundColor: color]
            let glyphSize = (glyph as NSString).size(withAttributes: glyphAttributes)
            let box = NSRect(x: bounds.midX - ceil(glyphSize.width) / 2 - 3, y: iconRect.minY, width: ceil(glyphSize.width) + 6, height: iconHeight)
            let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.8, dy: 0.8), xRadius: 4, yRadius: 4)
            path.lineWidth = 1.6
            color.setStroke()
            path.stroke()
            (glyph as NSString).draw(at: NSPoint(x: box.midX - glyphSize.width / 2, y: box.midY - glyphSize.height / 2), withAttributes: glyphAttributes)
        } else if let symbol, let image = NSImage.symbol(symbol, size: 15, weight: .regular) {
            image.tinted(color).draw(in: NSRect(x: (bounds.width - image.size.width) / 2, y: iconRect.midY - image.size.height / 2,
                                                width: image.size.width, height: image.size.height),
                                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if showsTitle { (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: iconRect.maxY + gap), withAttributes: attributes) }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window, isEnabled else { return super.mouseDown(with: event) }
        isHighlighted = true
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                isHighlighted = false
                if bounds.contains(convert(next.locationInWindow, from: nil)) { sendAction(action, to: target) }
                return
            }
            if hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) > 4, let dragSource {
                isHighlighted = false
                dragSource.beginDrag(with: next)
                return
            }
            isHighlighted = bounds.contains(convert(next.locationInWindow, from: nil))
        }
    }
}

/// The poster of the video card. Moving the pointer across it shows the recording at that point, with the time.
private final class QuickVideoPreview: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    /// Frames spread evenly over the recording; nil until loaded.
    var frames: [NSImage?]? { didSet { needsDisplay = true } }
    var duration: TimeInterval = 0 { didSet { needsDisplay = true } }
    var badge = "MP4" { didSet { needsDisplay = true } }
    /// Where the pointer is, 0…1 across; nil when it isn't over the poster.
    private(set) var scrubFraction: CGFloat? { didSet { if scrubFraction != oldValue { needsDisplay = true } } }
    /// Asked once the pointer arrives, so frames are only made for a recording someone looks at.
    var onScrubStart: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        // The card's top corners; the card itself isn't clipped, so its shadow shows.
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    func scrub(to fraction: CGFloat?) {
        if fraction != nil, scrubFraction == nil { onScrubStart?() }
        scrubFraction = fraction.map { max(0, min(1, $0)) }
    }
    override func mouseEntered(with event: NSEvent) { scrub(to: convert(event.locationInWindow, from: nil).x / max(1, bounds.width)) }
    override func mouseMoved(with event: NSEvent) { scrub(to: convert(event.locationInWindow, from: nil).x / max(1, bounds.width)) }
    override func mouseExited(with event: NSEvent) { scrub(to: nil) }

    /// The frame shown for the pointer's position: the poster until the frames are loaded.
    var shownImage: NSImage? {
        guard let scrubFraction, let frames, !frames.isEmpty else { return image }
        return frames[min(frames.count - 1, Int(scrubFraction * CGFloat(frames.count)))] ?? image
    }

    override func draw(_ dirtyRect: NSRect) {
        QuickThumb.draw(shownImage, in: bounds, long: false, aspectFill: false, minColumn: 0)
        _ = QuickThumb.drawPosterBadge(badge, at: NSPoint(x: 8, y: bounds.maxY - 26), mono: false)
        guard let scrubFraction else {
            let text = Format.duration(duration) as NSString
            let width = ceil(text.size(withAttributes: [.font: Theme.mono(11)]).width) + 10
            _ = QuickThumb.drawPosterBadge(text as String, at: NSPoint(x: bounds.maxX - 8 - width, y: 8), mono: true)
            return
        }
        let x = (bounds.width * scrubFraction).rounded()
        Theme.ink.withAlphaComponent(0.18).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 4).fill()
        Theme.brand.setFill()
        NSRect(x: 0, y: 0, width: x, height: 4).fill()
        Theme.brand.withAlphaComponent(0.7).setFill()
        NSRect(x: min(bounds.width - 2, x), y: 0, width: 2, height: bounds.height).fill()
        let time = Format.duration(duration * Double(scrubFraction))
        let half = (ceil((time as NSString).size(withAttributes: [.font: Theme.mono(11)]).width) + 10) / 2
        _ = QuickThumb.drawPosterBadge(time, at: NSPoint(x: min(max(x, half + 4), bounds.width - half - 4), y: 12), mono: true, centered: true)
    }
}

/// The newest capture when it is a recording (board 21): its poster, scrubbed by hovering, with the format and
/// duration, Copy Link and Close on it, its name and details, and Copy, Save, Edit, To GIF and More below. Dragging
/// anywhere on the card, including its buttons, delivers the video file.
private final class QuickVideoCard: CardView, NSDraggingSource {
    static let infoHeight: CGFloat = 50
    static func previewHeight(compact: Bool) -> CGFloat { compact ? 140 : 180 }
    static func toolbarHeight(compact: Bool) -> CGFloat { compact ? 44 : 64 }
    static func height(compact: Bool) -> CGFloat { previewHeight(compact: compact) + infoHeight + toolbarHeight(compact: compact) }
    /// The compact overlay's card: a shorter poster, and the tools as icons.
    var compact = false {
        didSet {
            guard compact != oldValue else { return }
            tools.forEach { $0.showsTitle = !compact }
            needsLayout = true
        }
    }

    let preview = QuickVideoPreview()
    let titleLabel = makeLabel("", size: 13, weight: .semibold)
    let metaLabel = makeLabel("", size: 11, color: Theme.secondaryText)
    let copiedChip = Chip(L("Copied"), kind: .success, size: 12)
    private(set) var closeButton: QuickCardButton!
    private(set) var linkButton: QuickCardButton!
    /// How far the recording's link upload is, at the top of the poster.
    let uploadBadge = ShareUploadBadge()
    private(set) var tools: [QuickToolButton] = []
    var preparePasteboardWriter: (() -> NSPasteboardWriting?)?
    var onClick: (() -> Void)?
    var onDragEnded: ((Bool) -> Void)?
    var onShowMenu: (() -> Void)?
    private let isHosted: Bool
    private var mouseDownEvent: NSEvent?

    /// `host`: inside a host app (`EmbeddedCapture`), the RecordDone board's tools: Save, Edit, Export GIF, then the
    /// host's Save to Recordings and Ask (each only when the host set its hook); no link, Copy or More.
    init(target: AnyObject, close: Selector, copy: Selector, save: Selector, edit: Selector, gif: Selector, link: Selector, more: Selector,
         host: (recordings: Selector?, ask: Selector?)? = nil) {
        self.isHosted = host != nil
        super.init(frame: .zero)
        fillColor = Theme.card
        borderColor = NSColor(white: 0, alpha: 0.2)
        borderWidth = 0.5
        cornerRadius = 12
        translatesAutoresizingMaskIntoConstraints = true
        identifier = NSUserInterfaceItemIdentifier("quick.video")
        metaLabel.font = Theme.mono(11)
        for view in [preview, titleLabel, metaLabel, copiedChip] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        closeButton = QuickCardButton(kind: .darkCircle, symbol: "xmark", label: L("Close"), shortcut: QuickHoverKey.close.symbol,
                                      identifier: "quick.video.close", target: target, action: close)
        closeButton.videoDragSource = self
        addSubview(closeButton)
        linkButton = QuickCardButton(kind: .darkCircle, symbol: "link", label: L("Copy Link"), shortcut: QuickHoverKey.copyLink.symbol,
                                     identifier: "quick.video.link", target: target, action: link)
        linkButton.videoDragSource = self
        linkButton.isHidden = isHosted || !ShareHost.isLinkSharingAvailable()
        addSubview(linkButton)
        tools = [
            QuickToolButton(title: L("Copy"), symbol: "doc.on.doc", label: L("Copy Video"), shortcut: QuickHoverKey.copy.symbol,
                            identifier: "quick.video.copy", target: target, action: copy),
            QuickToolButton(title: L("Save"), symbol: "square.and.arrow.down", label: L("Save to Recordings Folder"), shortcut: QuickHoverKey.save.symbol,
                            identifier: "quick.video.save", target: target, action: save),
            QuickToolButton(title: L("Edit"), symbol: "scissors", label: L("Edit & Export…"), shortcut: QuickHoverKey.edit.symbol,
                            identifier: "quick.video.edit", target: target, action: edit),
            QuickToolButton(title: L("To GIF"), glyph: "GIF", label: L("Save as GIF"), identifier: "quick.video.gif", target: target, action: gif),
            QuickToolButton(title: L("More"), symbol: "ellipsis", label: L("More Actions"), identifier: "quick.video.more", target: target, action: more)
        ]
        if !RecordingActions.canEdit { tools.removeAll { $0.identifier?.rawValue == "quick.video.edit" } }
        if let host {
            linkButton.isHidden = true
            tools = tools.filter { ["quick.video.save", "quick.video.edit"].contains($0.identifier?.rawValue ?? "") }
            tools.append(QuickToolButton(title: L("Export GIF"), glyph: "GIF", label: L("Save as GIF"), identifier: "quick.video.gif",
                                         target: target, action: gif))
            if let recordings = host.recordings {
                tools.append(QuickToolButton(title: L("Save to Recordings"), symbol: "waveform", label: L("Save to Recordings"),
                                             identifier: "quick.video.host.recordings", target: target, action: recordings))
            }
            if let ask = host.ask {
                tools.append(QuickToolButton(title: EmbeddedCapture.askTitle, symbol: "paperplane.fill", label: EmbeddedCapture.askTitle,
                                             identifier: "quick.video.host.ask", target: target, action: ask))
            }
        }
        for tool in tools {
            tool.dragSource = self
            addSubview(tool)
        }
        uploadBadge.translatesAutoresizingMaskIntoConstraints = true
        addSubview(uploadBadge)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func tool(_ identifier: String) -> QuickToolButton? { tools.first { $0.identifier?.rawValue == identifier } }

    func update(_ item: QuickCaptureItem, frames: [NSImage?]?) {
        linkButton.isHidden = isHosted || !ShareHost.isLinkSharingAvailable()
        preview.image = item.image
        preview.frames = frames
        preview.duration = item.duration ?? 0
        preview.badge = item.mediaBadge
        uploadBadge.captureID = item.id
        titleLabel.stringValue = item.title
        var details = [Format.duration(item.duration ?? 0)]
        if item.pixelSize.width > 0, item.pixelSize.height > 0 { details.append(Format.pixels(item.pixelSize)) }
        if let bytes = item.byteCount { details.append(Format.bytes(bytes)) }
        metaLabel.stringValue = details.joined(separator: " · ")
        copiedChip.isHidden = !item.copied
        tool("quick.video.gif")?.isEnabled = RecordingActions.canMakeGIF && !item.isGIF
        setAccessibilityLabel(L("Recording %@, %@. Drag to deliver the video.", item.title, metaLabel.stringValue))
        toolTip = L("Move the pointer across to preview · Drag the card to deliver")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        linkButton.isHidden = isHosted || !ShareHost.isLinkSharingAvailable()
        let width = bounds.width, previewHeight = Self.previewHeight(compact: compact)
        preview.frame = NSRect(x: 0, y: bounds.height - previewHeight, width: width, height: previewHeight)
        closeButton.setFrameOrigin(NSPoint(x: width - 8 - closeButton.frame.width, y: bounds.height - 8 - closeButton.frame.height))
        linkButton.setFrameOrigin(NSPoint(x: closeButton.frame.minX - 6 - linkButton.frame.width, y: closeButton.frame.minY))
        uploadBadge.frame = ShareUploadBadge.frame(centeredAt: preview.frame.midX, top: preview.frame.maxY - 9)
        let infoTop = preview.frame.minY
        let chipWidth = copiedChip.isHidden ? 0 : copiedChip.intrinsicContentSize.width + 8
        titleLabel.frame = NSRect(x: 12, y: infoTop - 10 - 17, width: width - 24 - chipWidth, height: 17)
        metaLabel.frame = NSRect(x: 12, y: titleLabel.frame.minY - 2 - 15, width: width - 24 - chipWidth, height: 15)
        copiedChip.frame = NSRect(x: width - 12 - (chipWidth - 8), y: infoTop - 10 - 22, width: max(0, chipWidth - 8), height: 22)
        let spacing: CGFloat = 4, inset: CGFloat = 8
        let toolWidth = floor((width - inset * 2 - spacing * CGFloat(tools.count - 1)) / CGFloat(tools.count))
        let toolHeight = Self.toolbarHeight(compact: compact) - 16
        for (index, tool) in tools.enumerated() {
            tool.frame = NSRect(x: inset + CGFloat(index) * (toolWidth + spacing), y: 10, width: toolWidth, height: toolHeight)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { mouseDownEvent = event }
    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownEvent,
              hypot(event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y) > 3 else { return }
        mouseDownEvent = nil
        beginDrag(with: event)
    }
    override func mouseUp(with event: NSEvent) {
        if mouseDownEvent != nil, preview.frame.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
        mouseDownEvent = nil
    }
    override func rightMouseDown(with event: NSEvent) { onShowMenu?() }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let onShowMenu else { return false }
        onShowMenu()
        return true
    }

    func beginDrag(with event: NSEvent) {
        guard let writer = preparePasteboardWriter?() else { return }
        preview.scrub(to: nil)
        QuickDrag.begin(from: self, event: event, writer: writer, image: preview.image, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDragEnded?(operation != [])
    }
}

/// "+3 more in History", at the far end of the stack once the full stack pushed captures off it: a click opens History.
private final class QuickMoreRow: NSButton {
    static let height: CGFloat = 28
    private var isHovered = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        isBordered = false; bezelStyle = .regularSquare
        translatesAutoresizingMaskIntoConstraints = true
        identifier = NSUserInterfaceItemIdentifier("quick.overflow")
        toolTip = L("Open History")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var count = 0 {
        didSet {
            title = L("+%d more in History", count)
            setAccessibilityLabel(title)
            needsDisplay = true
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = isHighlighted ? 0.98 : (isHovered ? 0.94 : 0.86)
        Theme.hudSurface(isHovered || isHighlighted ? 0x2E2E2E : 0x212121, alpha: alpha).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(12, .semibold), .foregroundColor: Theme.hudText]
        let chevron = NSImage.symbol("chevron.right", size: 10, weight: .semibold)?.tinted(Theme.hudText.withAlphaComponent(0.7))
        let room = bounds.width - 24 - (chevron.map { $0.size.width + 8 } ?? 0)
        let text = NSAttributedString(string: title, attributes: attributes)
        let size = text.size()
        text.draw(with: NSRect(x: 12, y: (bounds.height - size.height) / 2, width: room, height: size.height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if let chevron {
            chevron.draw(in: NSRect(x: bounds.width - 12 - chevron.size.width, y: (bounds.height - chevron.size.height) / 2,
                                    width: chevron.size.width, height: chevron.size.height))
        }
    }
}

/// "Delete this screenshot?" over its card or row, asked without NeatShot coming forward or anything waiting for the
/// answer. The panel stays inactive, so its buttons take clicks and the hover keys answer (`QuickCapturePanel.delete`).
private final class QuickDeleteQuestion: NSView {
    let deleteButton: ENButton
    let cancelButton: ENButton
    private let label: NSTextField
    private let buttons: NSStackView
    private let content: NSStackView

    init(title: String, target: AnyObject, delete: Selector, cancel: Selector) {
        label = makeLabel(title, size: 13, weight: .semibold, color: Theme.hudText)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        deleteButton = ENButton(L("Delete"), style: .dangerFilled, size: .small, target: target, action: delete)
        deleteButton.shortcutHint = "↩"
        deleteButton.identifier = NSUserInterfaceItemIdentifier("quick.deleteQuestion.delete")
        cancelButton = ENButton(L("Cancel"), style: .hud, size: .small, target: target, action: cancel)
        cancelButton.shortcutHint = "esc"
        cancelButton.identifier = NSUserInterfaceItemIdentifier("quick.deleteQuestion.cancel")
        buttons = NSStackView.horizontal([cancelButton, deleteButton], spacing: 8)
        content = NSStackView.horizontal([label, buttons], spacing: 10)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = true
        identifier = NSUserInterfaceItemIdentifier("quick.deleteQuestion")
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = Theme.hudSurface(0x161616, alpha: 0.92).cgColor
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: centerXAnchor), content.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            content.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var title: String { label.stringValue }

    /// Over a card the question sits above its buttons; over a compact row, beside them.
    func place(_ frame: NSRect, beside: Bool, radius: CGFloat) {
        self.frame = frame
        layer?.cornerRadius = radius
        content.orientation = beside ? .horizontal : .vertical
        content.alignment = beside ? .centerY : .centerX
        content.spacing = beside ? 10 : 12
    }

    // Clicks between the buttons don't reach the card under it.
    override func mouseDown(with event: NSEvent) {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Never key, so the app being typed in keeps the keyboard; the hover keys are hot keys instead (`QuickHoverKey`).
/// Only while Quick Look shows one of its captures (it finds its controller through the key and main windows), or the
/// share picker is open for one.
private final class QuickPanelWindow: NSPanel {
    var takesKey = false
    override var canBecomeKey: Bool { takesKey }
    override var canBecomeMain: Bool { takesKey }
}

/// The keys the overlay answers while the pointer is over it, acting on the capture under the pointer. They are hot
/// keys registered only for that time: the app in front keeps the keyboard, and has these keys back once the pointer
/// leaves. NeatShot's own windows keep theirs: the keys are off while one of them is key.
enum QuickHoverKey: CaseIterable {
    case copy, copyText, save, saveAs, edit, pin, close, escape, quickLook, restore, recognize, beautify, copyLink, delete

    var combo: KeyCombo {
        switch self {
        case .copy: return KeyCombo(kVK_ANSI_C, [.command])
        case .copyText: return KeyCombo(kVK_ANSI_C, [.command, .shift])
        case .save: return KeyCombo(kVK_ANSI_S, [.command])
        case .saveAs: return KeyCombo(kVK_ANSI_S, [.command, .shift])
        case .edit: return KeyCombo(kVK_ANSI_E, [.command])
        case .pin: return KeyCombo(kVK_ANSI_P, [.command])
        case .close: return KeyCombo(kVK_ANSI_W, [.command])
        case .escape: return KeyCombo(kVK_Escape, [])
        case .quickLook: return KeyCombo(kVK_Space, [])
        case .restore: return KeyCombo(kVK_ANSI_Z, [.command])
        case .recognize: return KeyCombo(kVK_ANSI_T, [.command])
        case .beautify: return KeyCombo(kVK_ANSI_B, [.command])
        case .copyLink: return KeyCombo(kVK_ANSI_L, [.command])
        case .delete: return KeyCombo(kVK_Delete, [.command])
        }
    }

    /// "⌘C", for tooltips.
    var symbol: String { self == .quickLook ? L("Space") : combo.displayString }
}

/// A sideways swipe on a quick overlay card, as in CleanShot. The card follows the fingers toward the screen edge, and
/// a quarter as far the other way. Let go past a third of its width, or flicked toward the edge, it leaves and closes;
/// otherwise it springs back.
struct QuickSwipe {
    /// 1 toward the right edge of the screen, -1 toward the left.
    let edge: CGFloat
    /// The card's.
    let width: CGFloat
    /// How far the fingers have gone toward the edge (negative: away from it).
    private(set) var travel: CGFloat = 0
    private var samples: [(time: TimeInterval, travel: CGFloat)] = []

    /// Points the fingers move before the gesture counts as sideways or not.
    static let slop: CGFloat = 6
    static let dismissFraction: CGFloat = 1.0 / 3
    /// Points a second toward the edge, over the last tenth of a second, that close the card however far it went.
    static let flickSpeed: CGFloat = 500
    static let resistance: CGFloat = 0.25

    init(edge: CGFloat, width: CGFloat) {
        self.edge = edge
        self.width = width
    }

    mutating func move(fingers dx: CGFloat, at time: TimeInterval) {
        travel += dx * edge
        samples.append((time, travel))
        samples.removeAll { time - $0.time > 0.1 }
    }

    /// Where the card is drawn, from where it sits.
    var offset: CGFloat { (travel >= 0 ? travel : travel * Self.resistance) * edge }
    var opacity: CGFloat { 1 - min(0.6, abs(offset) / max(1, width) * 0.9) }
    /// Toward the edge, in points a second.
    var speed: CGFloat {
        guard let first = samples.first, let last = samples.last, last.time - first.time > 0.004 else { return 0 }
        return (last.travel - first.travel) / CGFloat(last.time - first.time)
    }
    var dismisses: Bool { travel > width * Self.dismissFraction || (travel > Self.slop && speed > Self.flickSpeed) }
}

/// What Quick Look shows: a capture's history file, under its title (the quick overlay's cards, History).
final class QuickLookItem: NSObject, QLPreviewItem {
    let previewItemURL: URL!
    let previewItemTitle: String!
    init(url: URL, title: String?) {
        previewItemURL = url
        previewItemTitle = title
    }
}

/// Root view: reports hover over the whole stack so the countdown pauses, and two-finger scrolling over its cards.
private final class QuickRootView: NSView {
    var onHover: ((Bool) -> Void)?
    /// A swipe on a card (`QuickCapturePanel.scroll`), at a point in this view; true when it used the event.
    var onScroll: ((NSEvent, NSPoint) -> Bool)?
    override func scrollWheel(with event: NSEvent) {
        if onScroll?(event, convert(event.locationInWindow, from: nil)) != true { super.scrollWheel(with: event) }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

/// The CleanShot-style overlay shown after a capture: newest capture as a
/// large card in the screen corner, older ones as compact rows above it.
final class QuickCapturePanel: NSWindowController, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickCapturePanel()
    /// Six fit the shortest common display (an 800 pt one). An older one leaving the stack can be restored.
    static let maxItems = 6
    /// Closings `restoreRecentlyClosed` can undo, newest last; Close All, or the overlay timing out, is one.
    static let maxClosings = 10
    private static let headerHeight: CGFloat = 30
    private static let gap: CGFloat = 8
    private static let margin: CGFloat = 20
    /// Around the stack in its window, for the card shadow.
    private static let shadowInset: CGFloat = 16

    /// The card sizes of Settings › Quick overlay size.
    struct Metrics: Equatable {
        let width, previewHeight, footerHeight, rowHeight: CGFloat
        let compact: Bool
        static let standard = Metrics(width: 320, previewHeight: 196, footerHeight: 52, rowHeight: 56, compact: false)
        static let compact = Metrics(width: 256, previewHeight: 152, footerHeight: 48, rowHeight: 46, compact: true)
        var cardHeight: CGFloat { previewHeight + 3 + footerHeight }
    }
    var metrics: Metrics {
        // Inside a host app the cards are the design's: 320 points for a screenshot, 340 for a recording.
        if EmbeddedCapture.isHosted {
            return Metrics(width: items.first?.isRecording == true ? EmbeddedQuickCard.videoWidth : EmbeddedQuickCard.imageWidth,
                           previewHeight: EmbeddedQuickCard.imagePreview, footerHeight: 52, rowHeight: 56, compact: false)
        }
        return settings.overlaySize == .compact ? .compact : .standard
    }
    /// Inside a host app the corner card collapses after 6 s (not while hovered), as the design says.
    static let hostedAutoHide: TimeInterval = 6
    private var autoHideDelay: TimeInterval { EmbeddedCapture.isHosted ? Self.hostedAutoHide : settings.overlayAutoHide }
    /// The card a host app shows for the newest capture (Quick and RecordDone boards); made the first time.
    private var hostCard: EmbeddedQuickCard?

    private let store: CaptureStore
    private let settings: AppSettings
    private(set) var items: [QuickCaptureItem] = []
    private var observers: [NSObjectProtocol] = []
    private let root = QuickRootView()
    private let header = CardView(fill: Theme.hudSurface(0x212121, alpha: 0.86), border: nil, radius: 9)
    private let headerLabel = makeLabel("", size: 12, color: Theme.hudText)
    private var closeAllButton: ENButton!
    private let card = CardView(fill: Theme.card, border: nil, radius: 12)
    private let preview = CaptureDragView()
    /// How far the newest screenshot's link upload is, at the top of the preview, between its hover buttons.
    private let previewUpload = ShareUploadBadge()
    private let progress = ProgressLine()
    private let titleLabel = makeLabel("", size: 13, weight: .semibold)
    private let metaLabel = makeLabel("", size: 11, color: Theme.secondaryText)
    private let copiedChip = Chip(L("Copied"), kind: .success, size: 12)
    private var rows: [QuickCompactRow] = []
    private var overlayButtons: [QuickCardButton] = []
    private var isHostedAskButton = false
    private var videoCard: QuickVideoCard!
    /// Frames for scrubbing each recording in the stack, made the first time the pointer is over its poster.
    private var scrubFrames: [UUID: [NSImage?]] = [:]
    private var loadingFrames: Set<UUID> = []
    /// Frames made per recording for scrubbing.
    static let scrubFrameCount = 16

    // Auto-hide countdown. `now` is injectable for tests.
    var now: () -> TimeInterval = { CACurrentMediaTime() }
    private var deadline: TimeInterval?
    private var countdownTimer: Timer?
    private var isHovered = false
    /// The stack closed with the pointer on it: AppKit sends no mouse-entered when it comes back under the same pointer.
    private var closedUnderPointer = false
    /// A menu has the keyboard.
    private var menuOpen = false
    /// The capture asked about before it's deleted, and the question on its card (`delete`).
    private var deleting: (id: UUID, question: QuickDeleteQuestion)?
    private var deleteTimer: Timer?
    /// How long the question waits for an answer before it keeps the capture.
    var deleteTimeout: TimeInterval = 5

    // Hover keys (`QuickHoverKey`). `pointer` is injectable for tests.
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    /// `RecordingHotKeys` registers shortcuts that exist only for a while.
    private let hoverKeys = RecordingHotKeys()
    private var hoverKeysOn = false
    /// Return and Enter are taken too, to answer the question before a delete.
    private var hoverKeysAnswer = false
    /// What each closing took off the stack, in stack order (newest first).
    private var closings: [[UUID]] = []
    /// What the full stack pushed off since the overlay appeared, newest first; "+N more" counts those not back.
    private var overflow: [UUID] = []
    private let moreRow = QuickMoreRow()
    /// The capture Quick Look shows, while it shows it, and the app that had the keyboard before.
    private var quickLookID: UUID?
    private var appBeforeQuickLook: NSRunningApplication?
    /// The capture the share picker is open for.
    private var sharingID: UUID?
    /// The clipboard's change count after each card's capture was copied, to show what compression saved on that copy.
    private var copyCounts: [UUID: Int] = [:]

    // What some actions open; checks look instead.
    var openEditor: (CaptureDocument, EditorInspectorTab?) -> Void = { document, inspector in
        if let inspector { ProjectEditorController.open(document, inspector: inspector) } else { ProjectEditorController.open(document) }
    }
    var showRecognizedText: (NSImage, String?) -> Void = { OCRWindowController.shared.recognizeAndShow(image: $0, title: $1) }
    var openHistory: () -> Void = { NeatShotHost.showHistory() }

    init(store: CaptureStore = .shared, settings: AppSettings = .shared) {
        self.store = store
        self.settings = settings
        let panel = QuickPanelWindow(contentRect: NSRect(x: 0, y: 0, width: Metrics.standard.width, height: 300),
                                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.title = L("Quick Overlay")
        super.init(window: panel)
        buildViews()
        panel.contentView = root
        observers.append(NotificationCenter.default.addObserver(forName: .captureStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.refreshFromStore()
        })
        observers.append(NotificationCenter.default.addObserver(forName: .settingsChanged, object: settings, queue: .main) { [weak self] _ in
            guard let self, self.window?.isVisible == true, !self.isSlidingOut else { return }
            self.layoutStack()
            if self.deadline != nil || self.settings.overlayAutoHide > 0 { self.restartCountdown() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .clipboardImageCompressed, object: nil, queue: .main) { [weak self] note in
            guard let done = note.object as? ImageCompressor.ClipboardCompression else { return }
            self?.showSaving(done.saving?.savingText, changeCount: done.changeCount)
        })
        // The hover keys are off while one of NeatShot's own windows is key (an editor, a Save panel, an alert).
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // NSApp.keyWindow can still name the window that is resigning; look once it has settled.
                DispatchQueue.main.async { self?.keyWindowChanged() }
            })
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        countdownTimer?.invalidate()
    }

    // MARK: Building

    private func buildViews() {
        root.wantsLayer = true
        root.onHover = { [weak self] hovering in self?.setHovered(hovering) }
        root.onScroll = { [weak self] event, point in self?.scroll(event, at: point) ?? false }

        header.translatesAutoresizingMaskIntoConstraints = true
        headerLabel.translatesAutoresizingMaskIntoConstraints = true
        header.addSubview(headerLabel)
        closeAllButton = ENButton(L("Close All"), style: .hud, size: .small, target: self, action: #selector(closeAll))
        closeAllButton.translatesAutoresizingMaskIntoConstraints = true
        closeAllButton.identifier = NSUserInterfaceItemIdentifier("quick.closeAll")
        header.addSubview(closeAllButton)
        header.appearance = NSAppearance(named: .darkAqua)
        root.addSubview(header)
        moreRow.target = self
        moreRow.action = #selector(showHistory)
        moreRow.isHidden = true
        root.addSubview(moreRow)

        card.translatesAutoresizingMaskIntoConstraints = true
        card.shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.32); shadow.shadowBlurRadius = 24; shadow.shadowOffset = NSSize(width: 0, height: -10)
            return shadow
        }()
        card.borderColor = NSColor(white: 0, alpha: 0.2)
        card.borderWidth = 0.5
        root.addSubview(card)

        progress.trackColor = Theme.line
        progress.barColor = Theme.brandMark
        metaLabel.font = Theme.mono(11)
        for view in [progress, titleLabel, metaLabel, copiedChip] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            card.addSubview(view)
        }

        // The preview is a direct subview of the root so automation can find it.
        preview.layer?.cornerRadius = 12
        preview.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        preview.preparePasteboardWriter = { [weak self] in
            guard let self, let id = self.items.first?.id else { return nil }
            return QuickDrag.pasteboardWriter(for: id, store: self.store, settings: self.settings)
        }
        preview.onClick = { [weak self] in self?.edit() }
        preview.onDragEnded = { [weak self] delivered in
            guard delivered, let self, let id = self.items.first?.id else { return }
            self.dismiss(id)
        }
        root.addSubview(preview)
        // "More Actions" is a hover button too: VoiceOver's Show Menu opens the same menu.
        preview.onShowMenu = { [weak self] in
            guard let self, let id = self.newestID else { return }
            self.popUpMenu(for: id, at: NSPoint(x: 12, y: self.preview.bounds.maxY - 12), in: self.preview)
        }

        previewUpload.translatesAutoresizingMaskIntoConstraints = true
        preview.addSubview(previewUpload)

        let overlay = preview.overlay
        func add(_ button: QuickCardButton) {
            button.dragSource = preview
            overlay.addSubview(button)
            overlayButtons.append(button)
        }
        add(QuickCardButton(kind: .circle, symbol: "xmark", label: L("Close"), shortcut: QuickHoverKey.close.symbol, identifier: "quick.close",
                            target: self, action: #selector(closeNewest)))
        add(QuickCardButton(kind: .circle, symbol: "pencil", label: L("Open Editor"), shortcut: QuickHoverKey.edit.symbol, identifier: "quick.edit",
                            target: self, action: #selector(edit)))
        add(QuickCardButton(kind: .circle, symbol: "ellipsis", label: L("More Actions"), identifier: "quick.more", target: self, action: #selector(showMoreMenu(_:))))
        add(QuickCardButton(kind: .primary, title: L("Copy"), label: L("Copy Image"), shortcut: QuickHoverKey.copy.symbol, identifier: "quick.copy",
                            target: self, action: #selector(copyImage)))
        add(QuickCardButton(kind: .plain, title: L("Save"), label: L("Save to Folder"), shortcut: QuickHoverKey.save.symbol, identifier: "quick.save",
                            target: self, action: #selector(saveToFolder)))
        add(QuickCardButton(kind: .square, symbol: "pin", label: L("Pin to Screen"), shortcut: QuickHoverKey.pin.symbol, identifier: "quick.pin",
                            target: self, action: #selector(pinNewest)))
        add(QuickCardButton(kind: .square, symbol: "text.viewfinder", label: L("Recognize Text & QR Codes"), shortcut: QuickHoverKey.recognize.symbol,
                            identifier: "quick.ocr", target: self, action: #selector(recognizeNewest)))
        add(QuickCardButton(kind: .square, symbol: "square.on.square", label: L("Beautify"), shortcut: QuickHoverKey.beautify.symbol,
                            identifier: "quick.beautify", target: self, action: #selector(beautify)))
        if EmbeddedCapture.isHosted, EmbeddedCapture.askHost != nil {
            // Inside a host: "Ask" sends the capture to the host's input box, in place of NeatShot's link.
            isHostedAskButton = true
            add(QuickCardButton(kind: .square, symbol: "paperplane.fill", label: EmbeddedCapture.askTitle,
                                identifier: "quick.link", target: self, action: #selector(askHostNewest)))
        } else {
            isHostedAskButton = false
            add(QuickCardButton(kind: .square, symbol: "link", label: L("Copy Link"), shortcut: QuickHoverKey.copyLink.symbol,
                                identifier: "quick.link", target: self, action: #selector(copyLinkNewest)))
        }
        let dragHint = makeLabel(L("Drag to deliver"), size: 12, weight: .semibold, color: .white)
        dragHint.translatesAutoresizingMaskIntoConstraints = true
        dragHint.identifier = NSUserInterfaceItemIdentifier("quick.dragHint")
        let hand = NSImageView(image: NSImage.symbol("hand.draw", size: 13, weight: .semibold) ?? NSImage())
        hand.contentTintColor = .white
        hand.identifier = NSUserInterfaceItemIdentifier("quick.dragIcon")
        overlay.addSubview(dragHint)
        overlay.addSubview(hand)

        videoCard = QuickVideoCard(target: self, close: #selector(closeNewest), copy: #selector(copyImage), save: #selector(saveToFolder),
                                   edit: #selector(edit), gif: #selector(saveGIF), link: #selector(copyLinkNewest),
                                   more: #selector(showMoreMenu(_:)),
                                   host: EmbeddedCapture.isHosted
                                       ? (EmbeddedCapture.saveRecordingToHost != nil ? #selector(saveRecordingToHostNewest) : nil,
                                          EmbeddedCapture.askHost != nil ? #selector(askHostNewest) : nil)
                                       : nil)
        videoCard.isHidden = true
        videoCard.shadow = card.shadow
        videoCard.preparePasteboardWriter = { [weak self] in
            guard let self, let id = self.items.first?.id else { return nil }
            return QuickDrag.pasteboardWriter(for: id, store: self.store, settings: self.settings)
        }
        videoCard.onClick = { [weak self] in self?.edit() }
        videoCard.onDragEnded = { [weak self] delivered in
            guard delivered, let self, let id = self.items.first?.id else { return }
            self.dismiss(id)
        }
        videoCard.onShowMenu = { [weak self] in
            guard let self, let id = self.newestID else { return }
            let card = self.videoCard!
            self.popUpMenu(for: id, at: NSPoint(x: 12, y: card.preview.frame.minY), in: card)
        }
        videoCard.preview.onScrubStart = { [weak self] in
            guard let self, let id = self.newestID else { return }
            self.loadScrubFrames(id)
        }
        updateAccessibilityActions()
        root.addSubview(videoCard)
    }

    private func updateAccessibilityActions() {
        let canCopyLink = ShareHost.isLinkSharingAvailable()
        var previewActions: [NSAccessibilityCustomAction] = [
            NSAccessibilityCustomAction(name: L("Copy Image")) { [weak self] in self?.copyImage(); return true },
            NSAccessibilityCustomAction(name: L("Save to Folder")) { [weak self] in self?.saveToFolder(); return true },
            NSAccessibilityCustomAction(name: L("Open Editor")) { [weak self] in self?.edit(); return true },
            NSAccessibilityCustomAction(name: L("Pin to Screen")) { [weak self] in self?.pinNewest(); return true },
            NSAccessibilityCustomAction(name: L("Recognize Text & QR Codes")) { [weak self] in self?.recognizeNewest(); return true },
            NSAccessibilityCustomAction(name: L("Beautify")) { [weak self] in self?.beautify(); return true },
            NSAccessibilityCustomAction(name: L("Quick Look")) { [weak self] in self?.quickLookNewest(); return true }
        ]
        if !isHostedAskButton && canCopyLink {
            previewActions.append(NSAccessibilityCustomAction(name: L("Copy Link")) { [weak self] in self?.copyLinkNewest(); return true })
        }
        previewActions.append(NSAccessibilityCustomAction(name: L("Share…")) { [weak self] in self?.shareNewest(); return true })
        previewActions.append(NSAccessibilityCustomAction(name: L("Close")) { [weak self] in self?.closeNewest(); return true })
        preview.setAccessibilityCustomActions(previewActions)

        var videoActions: [NSAccessibilityCustomAction] = [
            NSAccessibilityCustomAction(name: L("Copy Video")) { [weak self] in self?.copyImage(); return true },
            NSAccessibilityCustomAction(name: L("Save to Recordings Folder")) { [weak self] in self?.saveToFolder(); return true }
        ]
        if RecordingActions.canEdit {
            videoActions.append(NSAccessibilityCustomAction(name: L("Edit & Export…")) { [weak self] in self?.edit(); return true })
        }
        videoActions.append(NSAccessibilityCustomAction(name: L("Save as GIF")) { [weak self] in self?.saveGIF(); return true })
        videoActions.append(NSAccessibilityCustomAction(name: L("Quick Look")) { [weak self] in self?.quickLookNewest(); return true })
        if !EmbeddedCapture.isHosted && canCopyLink {
            videoActions.append(NSAccessibilityCustomAction(name: L("Copy Link")) { [weak self] in self?.copyLinkNewest(); return true })
        }
        videoActions.append(NSAccessibilityCustomAction(name: L("Share…")) { [weak self] in self?.shareNewest(); return true })
        videoActions.append(NSAccessibilityCustomAction(name: L("Close")) { [weak self] in self?.closeNewest(); return true })
        videoCard.setAccessibilityCustomActions(videoActions)
    }

    /// Makes the scrubbing frames of a recording in the background, once.
    private func loadScrubFrames(_ id: UUID) {
        guard scrubFrames[id] == nil, !loadingFrames.contains(id), let url = store.videoURL(for: id),
              let item = items.first(where: { $0.id == id }) else { return }
        loadingFrames.insert(id)
        RecordingMedia.frames(of: url, duration: item.duration ?? 0, count: Self.scrubFrameCount, maxSide: 480) { [weak self] frames in
            guard let self else { return }
            self.loadingFrames.remove(id)
            guard self.items.contains(where: { $0.id == id }) else { return }
            self.scrubFrames[id] = frames.map { $0.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) } }
            if self.newestID == id { self.videoCard.preview.frames = self.scrubFrames[id] }
        }
    }

    private func button(_ identifier: String) -> QuickCardButton? {
        overlayButtons.first { $0.identifier?.rawValue == identifier }
    }

    // MARK: Presenting

    /// The panel and a card drawn once, far off screen, at launch: the first capture's overlay otherwise builds its
    /// window and loads its layers and fonts as it appears. Skipped while the overlay shows.
    func prewarm() {
        guard let window, !window.isVisible, items.isEmpty else { return }
        items = [QuickCaptureItem(id: UUID(), title: L("Screenshot"), pixelSize: NSSize(width: 1600, height: 1000), createdAt: Date(), copied: true, image: nil)]
        layoutStack()
        let frame = window.frame
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFrontRegardless()
        window.displayIfNeeded()
        CATransaction.flush()
        window.orderOut(nil)
        window.setFrame(frame, display: false)
        items.removeAll()
    }

    /// Adds a capture to the top of the stack and shows the overlay. `preview`: its picture scaled down already
    /// (`QuickDrag.previewCGImage(from:)`), used instead of decoding the history image again.
    func present(_ document: CaptureDocument, copied: Bool, preview prepared: CGImage? = nil) {
        let appearing = isAppearing
        let entry = store.entry(document.id)
        let size = entry.map { NSSize(width: $0.pixelWidth, height: $0.pixelHeight) } ?? document.exportPixelSize
        let long = entry.map { QuickCaptureItem.isLong($0) } ?? (document.kind == .scrolling)
        show(QuickCaptureItem(id: document.id, title: entry?.title ?? document.title, pixelSize: size, createdAt: document.createdAt,
                              copied: copied, image: prepared.flatMap { long ? nil : NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
                                  ?? preview(of: document.id, version: entry?.updatedAt, long: long), updatedAt: entry?.updatedAt,
                              isLong: long, frameCount: entry?.frameCount ?? document.frameCount), appearing: appearing)
        if copied { noteCopied(document.id) }
        DeliveryLatency.finish()
    }

    /// `id`'s capture was just put on the clipboard: its card shows what compression saves on it, when that's known.
    private func noteCopied(_ id: UUID) {
        let count = NSPasteboard.general.changeCount
        copyCounts = copyCounts.filter { entry in items.contains { $0.id == entry.key } }
        copyCounts[id] = count
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].saving = nil }
        showSaving(ImageCompressor.clipboardSavingText, changeCount: count)
    }

    /// The copy made at `changeCount` was replaced by a smaller one: "78% smaller" on its card.
    private func showSaving(_ text: String?, changeCount: Int) {
        guard let text else { return }
        var changed = false
        for index in items.indices where copyCounts[items[index].id] == changeCount && items[index].saving != text {
            items[index].saving = text
            changed = true
        }
        if changed, window?.isVisible == true, !isSlidingOut { layoutStack() }
    }

    /// Adds a finished recording to the top of the stack and shows the overlay. `entry` is its history entry
    /// (`RecordingLibrary.addRecording`); the poster appears once it is made.
    func presentRecording(_ entry: CaptureEntry) {
        let appearing = isAppearing
        let current = store.entry(entry.id) ?? entry
        show(.recording(current, image: store.thumbnail(entry.id)), appearing: appearing)
    }

    /// A screenshot back from history, without reading its project.
    private func presentScreenshot(_ entry: CaptureEntry) {
        let appearing = isAppearing
        let long = QuickCaptureItem.isLong(entry)
        show(QuickCaptureItem(id: entry.id, title: entry.title, pixelSize: NSSize(width: entry.pixelWidth, height: entry.pixelHeight),
                              createdAt: entry.createdAt, copied: false, image: preview(of: entry.id, version: entry.updatedAt, long: long),
                              updatedAt: entry.updatedAt, isLong: long, frameCount: entry.frameCount), appearing: appearing)
    }

    /// Puts `item` on top of the stack and shows the overlay; `appearing` was read before `item` was made.
    private func show(_ item: QuickCaptureItem, appearing: Bool) {
        if window?.isVisible != true { items.removeAll(); scrubFrames.removeAll(); overflow.removeAll() }
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
        if items.count > Self.maxItems {
            let pushed = items[Self.maxItems...].map(\.id)
            rememberClosing(pushed)
            overflow.removeAll { pushed.contains($0) }
            overflow.insert(contentsOf: pushed, at: 0)
            items.removeLast(items.count - Self.maxItems)
        }
        pruneScrubFrames()
        layoutStack(followPointer: true)
        window?.orderFrontRegardless()
        if appearing {
            slideIn()
            // Back under a pointer that hasn't left it (⌘B or ⌘⌫ closed the last card, then a capture): hovered again.
            if closedUnderPointer, let window, window.frame.contains(pointer()) { setHovered(true) }
        }
        closedUnderPointer = false
        restartCountdown()
    }

    // MARK: Restoring

    private func rememberClosing(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        closings.append(ids)
        if closings.count > Self.maxClosings { closings.removeFirst(closings.count - Self.maxClosings) }
    }

    /// Something was closed that may come back (it may have been deleted since).
    var canRestore: Bool { !closings.isEmpty }

    /// Brings back what the last closing took off the stack, in the order it had, leaving out captures deleted since
    /// or already back. False when no closing had anything left.
    @discardableResult
    func restoreRecentlyClosed() -> Bool {
        while let ids = closings.popLast() {
            let entries = ids.compactMap { id -> CaptureEntry? in
                guard !items.contains(where: { $0.id == id }), let entry = store.entry(id) else { return nil }
                let exists = entry.isRecording ? store.mediaURL(id, entry: entry) != nil : FileManager.default.fileExists(atPath: store.imageURL(id).path)
                return exists ? entry : nil
            }
            guard !entries.isEmpty else { continue }
            // The oldest first: the newest ends on top.
            for entry in entries.reversed() { entry.isRecording ? presentRecording(entry) : presentScreenshot(entry) }
            return true
        }
        return false
    }

    // MARK: Motion

    /// Bumped by each slide out, and by a capture shown while one runs, which keeps the overlay on screen.
    private var slideOutGeneration = 0
    private var isSlidingOut = false
    private static let slideOutDuration: CFTimeInterval = 0.18

    /// Not on screen, or on its way out: the next capture slides it in again.
    private var isAppearing: Bool {
        let appearing = window?.isVisible != true || isSlidingOut
        if isSlidingOut { cancelSlideOut() }
        return appearing
    }

    /// The direction of the overlay's screen edge: it slides in from there and back out to it.
    private var edgeDirection: CGFloat { settings.overlayCorner.isRight ? 1 : -1 }

    /// Slides in from its screen edge with a short spring as it fades in, like the recording bar; Reduce Motion: the fade.
    private func slideIn() {
        guard let layer = root.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.18
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "quick.opacity")
        layer.removeAnimation(forKey: "quick.transform")
        guard !RecordingMotion.reduceMotion else { return }
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(28 * edgeDirection, 0, 0))
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.mass = 1
        spring.stiffness = 600
        spring.damping = 44
        spring.duration = 0.32
        layer.add(spring, forKey: "quick.transform")
    }

    /// Fades and slides back toward its screen edge, then leaves the screen.
    private func slideOut() {
        guard let window, window.isVisible, let layer = root.layer else { window?.orderOut(nil); return }
        slideOutGeneration += 1
        let generation = slideOutGeneration
        isSlidingOut = true
        updateHoverKeys()
        // Nothing left to click on the way out.
        window.ignoresMouseEvents = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? 1
        fade.toValue = 0
        let animations: [(String, CABasicAnimation)]
        if RecordingMotion.reduceMotion {
            animations = [("quick.opacity", fade)]
        } else {
            let slide = CABasicAnimation(keyPath: "transform")
            slide.fromValue = NSValue(caTransform3D: layer.presentation()?.transform ?? CATransform3DIdentity)
            slide.toValue = NSValue(caTransform3D: CATransform3DMakeTranslation(20 * edgeDirection, 0, 0))
            animations = [("quick.opacity", fade), ("quick.transform", slide)]
        }
        for (key, animation) in animations {
            animation.duration = Self.slideOutDuration
            animation.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: key)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.slideOutDuration) { [weak self] in
            guard let self, self.slideOutGeneration == generation, self.isSlidingOut else { return }
            self.isSlidingOut = false
            window.orderOut(nil)
            self.resetMotion()
        }
    }

    private func cancelSlideOut() {
        slideOutGeneration += 1
        isSlidingOut = false
        resetMotion()
    }

    private func resetMotion() {
        window?.ignoresMouseEvents = false
        root.layer?.removeAnimation(forKey: "quick.opacity")
        root.layer?.removeAnimation(forKey: "quick.transform")
    }

    #if DEBUG
    var isSlidingOutForTesting: Bool { isSlidingOut }
    #endif

    private func pruneScrubFrames() {
        let ids = Set(items.map(\.id))
        scrubFrames = scrubFrames.filter { ids.contains($0.key) }
    }

    private static let previewQueue = DispatchQueue(label: "com.lionheart.enshort.quick-preview", qos: .userInitiated)

    /// The preview of a history capture. A large or long one (a 60 MP scrolling capture takes seconds to decode)
    /// shows its small history thumbnail first; the sharp preview replaces it once decoded in the background.
    private func preview(of id: UUID, version: Date?, long: Bool) -> NSImage? {
        let url = store.imageURL(id)
        let entry = store.entry(id)
        let pixels = entry.map { Double($0.pixelWidth) * Double($0.pixelHeight) } ?? 0
        guard pixels > CaptureWork.backgroundPixelThreshold || long else { return QuickDrag.previewImage(at: url) }
        // A long page shows its top across a column up to ~110 pt wide: size its preview by width, not by its height.
        let aspect = entry.map { Double($0.pixelHeight) / Double(max(1, $0.pixelWidth)) } ?? 1
        let maxPixels = long ? Int(min(6_000, max(900, 240 * aspect))) : 900
        Self.previewQueue.async { [weak self] in
            let preview = QuickDrag.previewCGImage(at: url, maxPixels: maxPixels)
            DispatchQueue.main.async {
                guard let self, let preview,
                      let index = self.items.firstIndex(where: { $0.id == id && $0.updatedAt == version }) else { return }
                self.items[index].image = NSImage(cgImage: preview, size: NSSize(width: preview.width, height: preview.height))
                self.layoutStack()
            }
        }
        return store.thumbnail(id)
    }

    private func refreshFromStore() {
        guard !items.isEmpty else { return }
        var changed = false
        items = items.compactMap { item in
            guard let entry = store.entry(item.id),
                  entry.isRecording ? store.mediaURL(item.id, entry: entry) != nil : FileManager.default.fileExists(atPath: store.imageURL(item.id).path) else {
                changed = true
                return nil
            }
            if entry.isRecording {
                guard entry.title != item.title || entry.updatedAt != item.updatedAt || entry.duration != item.duration
                      || entry.byteCount != item.byteCount else { return item }
                changed = true
                return .recording(entry, image: store.thumbnail(item.id) ?? item.image, copied: item.copied)
            }
            var updated = item
            let size = NSSize(width: entry.pixelWidth, height: entry.pixelHeight)
            // Recognized text updates the metadata too; only a newer save changes the pixels.
            if entry.title != item.title || size != item.pixelSize || entry.updatedAt != item.updatedAt {
                updated.title = entry.title
                updated.pixelSize = size
                updated.updatedAt = entry.updatedAt
                updated.isLong = QuickCaptureItem.isLong(entry)
                updated.frameCount = entry.frameCount
                updated.image = preview(of: item.id, version: entry.updatedAt, long: updated.isLong)
                changed = true
            }
            return updated
        }
        // A capture pushed off the stack was deleted in History: "+N more" counts one less.
        if (moreRow.isHidden ? 0 : moreRow.count) != overflowCount { changed = true }
        guard changed else { return }
        pruneScrubFrames()
        if items.isEmpty { hide() } else { layoutStack() }
    }

    /// Lays out header, compact rows and the card, the card in the chosen corner: from the top down at a bottom corner,
    /// upside down at a top one. A new capture opens the stack on the screen with the pointer; later changes keep it where it is.
    private func layoutStack(followPointer: Bool = false) {
        guard let newest = items.first, let window else { return }
        // A card being swiped stays with the fingers.
        defer { applySwipe(); placeDeleteQuestion() }
        updateAccessibilityActions()
        let metrics = self.metrics, inset = Self.shadowInset, corner = settings.overlayCorner
        let older = Array(items.dropFirst())
        let showHeader = items.count > 1
        let hosted = EmbeddedCapture.isHosted ? makeHostCard(for: newest) : nil
        let cardHeight = hosted?.contentHeight ?? (newest.isRecording ? QuickVideoCard.height(compact: metrics.compact) : metrics.cardHeight)
        let more = overflowCount
        var height = cardHeight
        if showHeader { height += Self.headerHeight + Self.gap }
        if more > 0 { height += QuickMoreRow.height + Self.gap }
        height += CGFloat(older.count) * (metrics.rowHeight + Self.gap)
        let size = NSSize(width: metrics.width + inset * 2, height: height + inset * 2)

        let current = window.isVisible && !followPointer ? window.screen : nil
        let screen = current ?? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = corner.isRight ? visible.maxX - Self.margin - metrics.width - inset : visible.minX + Self.margin - inset
        let y = corner.isTop ? visible.maxY - Self.margin + inset - size.height : visible.minY + Self.margin - inset
        window.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: false)
        root.frame = NSRect(origin: .zero, size: size)
        // The newest capture is nearest the corner: at a top one, the card is on top and the header at the bottom.
        func place(_ view: NSView, _ frame: NSRect) {
            view.frame = corner.isTop ? NSRect(x: frame.minX, y: size.height - frame.maxY, width: frame.width, height: frame.height) : frame
        }

        var top = size.height - inset
        header.isHidden = !showHeader
        if showHeader {
            place(header, NSRect(x: inset, y: top - Self.headerHeight, width: metrics.width, height: Self.headerHeight))
            headerLabel.stringValue = Self.headerTitle(recordings: items.filter(\.isRecording).count, screenshots: items.filter { !$0.isRecording }.count)
            let buttonWidth = closeAllButton.intrinsicContentSize.width
            closeAllButton.frame = NSRect(x: metrics.width - 6 - buttonWidth, y: 4, width: buttonWidth, height: 22)
            // The title takes all the room left of the button, so "2 recordings · 3 screenshots" fits in ja/zh too.
            headerLabel.frame = NSRect(x: 12, y: 7, width: max(40, closeAllButton.frame.minX - 8 - 12), height: 16)
            headerLabel.toolTip = headerLabel.stringValue
            top -= Self.headerHeight + Self.gap
        }
        moreRow.isHidden = more == 0
        if more > 0 {
            moreRow.count = more
            place(moreRow, NSRect(x: inset, y: top - QuickMoreRow.height, width: metrics.width, height: QuickMoreRow.height))
            top -= QuickMoreRow.height + Self.gap
        }

        // Reuse rows by identity so a drag in progress keeps its source view.
        let previous = rows
        let rowSize = NSSize(width: metrics.width, height: metrics.rowHeight)
        rows = older.map { item in
            let row = previous.first { $0.id == item.id } ?? makeRow(for: item.id)
            row.update(item, size: rowSize)
            return row
        }
        for row in previous where !rows.contains(where: { $0 === row }) { row.removeFromSuperview() }
        for row in rows {
            if row.superview == nil { root.addSubview(row, positioned: .below, relativeTo: header) }
            place(row, NSRect(x: inset, y: top - metrics.rowHeight, width: metrics.width, height: metrics.rowHeight))
            row.needsLayout = true
            top -= metrics.rowHeight + Self.gap
        }

        hostCard?.isHidden = hosted == nil
        if let hosted {
            card.isHidden = true
            preview.isHidden = true
            videoCard.isHidden = true
            preview.setHovered(false)
            place(hosted, NSRect(x: inset, y: top - cardHeight, width: metrics.width, height: cardHeight))
            hosted.layoutSubtreeIfNeeded()
            root.needsDisplay = true
            return
        }
        card.isHidden = newest.isRecording
        preview.isHidden = newest.isRecording
        videoCard.isHidden = !newest.isRecording
        if newest.isRecording {
            preview.setHovered(false)
            videoCard.compact = metrics.compact
            place(videoCard, NSRect(x: inset, y: top - cardHeight, width: metrics.width, height: cardHeight))
            videoCard.update(newest, frames: scrubFrames[newest.id])
            // The countdown runs along the bottom edge, away from the scrubbing bar.
            if progress.superview !== videoCard { videoCard.addSubview(progress) }
            progress.frame = NSRect(x: 0, y: 0, width: metrics.width, height: 3)
            progress.isHidden = settings.overlayAutoHide <= 0
            videoCard.layoutSubtreeIfNeeded()
            root.needsDisplay = true
            return
        }
        if progress.superview !== card { card.addSubview(progress) }
        place(card, NSRect(x: inset, y: top - cardHeight, width: metrics.width, height: cardHeight))
        preview.frame = NSRect(x: inset, y: card.frame.maxY - metrics.previewHeight, width: metrics.width, height: metrics.previewHeight)
        preview.overlay.frame = preview.bounds
        preview.image = newest.image
        preview.isLong = newest.isLong
        preview.fileURL = store.imageURL(newest.id)
        previewUpload.captureID = newest.id
        preview.setAccessibilityLabel(L("%@, %@. Drag to deliver the PNG.", newest.title, Format.pixels(newest.pixelSize)))
        layoutOverlay()

        let footer = metrics.footerHeight, shift = ((footer - 52) / 2).rounded()
        progress.frame = NSRect(x: 0, y: footer, width: metrics.width, height: 3)
        progress.isHidden = settings.overlayAutoHide <= 0
        titleLabel.stringValue = newest.title
        copiedChip.isHidden = !newest.copied
        let chipWidth = newest.copied ? copiedChip.intrinsicContentSize.width : 0
        copiedChip.frame = NSRect(x: metrics.width - 12 - chipWidth, y: (footer - 22) / 2, width: chipWidth, height: 22)
        titleLabel.frame = NSRect(x: 12, y: 26 + shift, width: metrics.width - 32 - chipWidth, height: 17)
        metaLabel.frame = NSRect(x: 12, y: 9 + shift, width: metrics.width - 32 - chipWidth, height: 15)
        metaLabel.stringValue = newest.meta(fitting: metaLabel.frame.width, font: metaLabel.font ?? Theme.mono(11))
        root.needsDisplay = true
    }

    /// Captures the full stack pushed off that are still in history and not back on the stack.
    private var overflowCount: Int {
        overflow.filter { id in !items.contains { $0.id == id } && store.entry(id) != nil }.count
    }

    @objc private func showHistory() { openHistory() }

    /// The host's card for `item`, made and wired the first time.
    private func makeHostCard(for item: QuickCaptureItem) -> EmbeddedQuickCard {
        let hostCard = self.hostCard ?? {
            let made = EmbeddedQuickCard()
            made.drag.preparePasteboardWriter = { [weak self] in
                guard let self, let id = self.items.first?.id else { return nil }
                return QuickDrag.pasteboardWriter(for: id, store: self.store, settings: self.settings)
            }
            made.drag.onClick = { [weak self] in
                guard let self, let id = self.newestID else { return }
                // A recording's picture plays it; a screenshot's opens the editor.
                if self.isRecording(id) { self.quickLook(id) } else { self.edit() }
            }
            made.drag.onDragEnded = { [weak self] delivered in
                guard delivered, let self, let id = self.items.first?.id else { return }
                self.dismiss(id)
            }
            made.drag.onShowMenu = { [weak self, weak made] in
                guard let self, let made, let id = self.newestID else { return }
                self.popUpMenu(for: id, at: NSPoint(x: 12, y: made.drag.bounds.maxY - 12), in: made.drag)
            }
            made.onAction = { [weak self] action in
                guard let self else { return }
                switch action {
                case .close: self.closeNewest()
                case .save: self.saveToFolder()
                case .edit: self.edit()
                case .pin: self.pinNewest()
                case .recognize: self.recognizeNewest()
                case .ask: self.askHostNewest()
                case .gif: self.saveGIF()
                case .recordings: self.saveRecordingToHostNewest()
                }
            }
            root.addSubview(made, positioned: .below, relativeTo: header)
            self.hostCard = made
            return made
        }()
        hostCard.update(item, askTitle: EmbeddedCapture.askHost != nil ? EmbeddedCapture.askTitle : nil,
                        savesToRecordings: EmbeddedCapture.saveRecordingToHost != nil)
        return hostCard
    }

    #if DEBUG
    var hostCardForTesting: EmbeddedQuickCard? { hostCard?.isHidden == false ? hostCard : nil }
    #endif

    /// "3 screenshots", "2 recordings" or "2 recordings · 1 screenshot" above the stack.
    static func headerTitle(recordings: Int, screenshots: Int) -> String {
        var parts: [String] = []
        if recordings > 0 { parts.append(recordings == 1 ? L("1 recording") : L("%d recordings", recordings)) }
        if screenshots > 0 || recordings == 0 { parts.append(screenshots == 1 ? L("1 screenshot") : L("%d screenshots", screenshots)) }
        return parts.joined(separator: " · ")
    }

    private func layoutOverlay() {
        let bounds = preview.bounds
        let showsLinkButton = isHostedAskButton || ShareHost.isLinkSharingAvailable()
        button("quick.link")?.isHidden = !showsLinkButton
        func place(_ id: String, _ origin: NSPoint) {
            guard let button = button(id) else { return }
            button.setFrameOrigin(origin)
        }
        place("quick.close", NSPoint(x: 10, y: bounds.height - 38))
        place("quick.more", NSPoint(x: bounds.width - 38, y: bounds.height - 38))
        place("quick.edit", NSPoint(x: bounds.width - 72, y: bounds.height - 38))
        if let copy = button("quick.copy"), let save = button("quick.save") {
            let total = copy.frame.width + 10 + save.frame.width
            copy.setFrameOrigin(NSPoint(x: (bounds.width - total) / 2, y: bounds.midY - 17))
            save.setFrameOrigin(NSPoint(x: copy.frame.maxX + 10, y: bounds.midY - 17))
        }
        place("quick.pin", NSPoint(x: 10, y: 10))
        place("quick.ocr", NSPoint(x: 44, y: 10))
        place("quick.beautify", NSPoint(x: 78, y: 10))
        place("quick.link", NSPoint(x: 112, y: 10))
        previewUpload.frame = ShareUploadBadge.frame(centeredAt: bounds.midX, top: bounds.maxY - 13)
        // Where the words don't fit beside the buttons (the compact card), the hand says it alone, its tooltip the words.
        if let hint = preview.overlay.subviews.first(where: { $0.identifier?.rawValue == "quick.dragHint" }),
           let icon = preview.overlay.subviews.first(where: { $0.identifier?.rawValue == "quick.dragIcon" }) {
            let hintWidth = ceil(((hint as? NSTextField)?.attributedStringValue.size().width ?? 80) + 6)
            let buttonsEnd = (showsLinkButton ? button("quick.link")?.frame.maxX : button("quick.beautify")?.frame.maxX) ?? 0
            hint.isHidden = bounds.width - 10 - hintWidth - 20 < buttonsEnd + 8
            hint.frame = NSRect(x: bounds.width - 10 - hintWidth, y: 14, width: hintWidth, height: 16)
            icon.frame = NSRect(x: hint.isHidden ? bounds.width - 10 - 16 : hint.frame.minX - 20, y: 13, width: 16, height: 18)
            icon.toolTip = hint.isHidden ? L("Drag to deliver") : nil
        }
    }

    private func makeRow(for id: UUID) -> QuickCompactRow {
        let row = QuickCompactRow(id: id)
        row.onSelect = { [weak self] in self?.bringForward(id) }
        row.onMenu = { [weak self, weak row] event in
            guard let self, let row else { return }
            self.popUpMenu(for: id, at: row.convert(event.locationInWindow, from: nil), in: row)
        }
        row.onShowMenu = { [weak self, weak row] in
            guard let self, let row else { return }
            self.popUpMenu(for: id, at: NSPoint(x: 12, y: row.bounds.midY), in: row)
        }
        row.preparePasteboardWriter = { [weak self] in
            guard let self else { return nil }
            return QuickDrag.pasteboardWriter(for: id, store: self.store, settings: self.settings)
        }
        row.onDragEnded = { [weak self] delivered in if delivered { self?.dismiss(id) } }
        return row
    }

    private func bringForward(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), index > 0 else { return }
        let item = items.remove(at: index)
        items.insert(item, at: 0)
        layoutStack()
        restartCountdown()
    }

    // MARK: Auto-hide

    private func setHovered(_ hovered: Bool) {
        isHovered = hovered
        if !hovered { preview.setHovered(false); videoCard.preview.scrub(to: nil); cancelDelete() }
        if hovered { pauseCountdown() } else if !menuOpen { restartCountdown() }
        updateHoverKeys()
    }

    private func pauseCountdown() {
        deadline = nil
        countdownTimer?.invalidate(); countdownTimer = nil
        progress.stopDraining()
        progress.fraction = 1
    }

    /// Hides after the configured delay; hovering pauses, leaving starts over.
    private func restartCountdown() {
        countdownTimer?.invalidate(); countdownTimer = nil
        let delay = autoHideDelay
        progress.isHidden = delay <= 0 || EmbeddedCapture.isHosted
        progress.stopDraining()
        guard delay > 0, !isHovered, !menuOpen, deleting == nil, quickLookID == nil, sharingID == nil, !items.isEmpty else {
            deadline = nil; progress.fraction = 1; return
        }
        deadline = now() + delay
        progress.fraction = 1
        // Core Animation drains the line; the app wakes only to hide (redrawing it 30 times a second cost ~3% CPU).
        progress.drain(over: delay)
        scheduleTick(after: delay)
    }

    private func scheduleTick(after seconds: TimeInterval) {
        countdownTimer?.invalidate()
        let timer = Timer(timeInterval: max(0.01, seconds), repeats: false) { [weak self] _ in
            self?.countdownTimer = nil
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    private func tick() {
        guard let deadline else { return }
        let remaining = deadline - now()
        let delay = max(autoHideDelay, 0.001)
        progress.fraction = max(0, min(1, CGFloat(remaining / delay)))
        if remaining <= 0 { hide() } else if countdownTimer == nil { scheduleTick(after: remaining) }
    }

    // MARK: Actions

    private var newestID: UUID? { items.first?.id }

    @discardableResult
    private func withDocument(_ id: UUID? = nil, _ action: (CaptureDocument) throws -> Void) -> Bool {
        guard let id = id ?? newestID else { return false }
        do { try action(store.load(id)); return true } catch { CaptureUI.show(error); return false }
    }

    /// Removes one capture from the stack; hides the overlay when it was the last. It can be restored.
    func dismiss(_ id: UUID) {
        if items.contains(where: { $0.id == id }) { rememberClosing([id]) }
        items.removeAll { $0.id == id }
        scrubFrames[id] = nil
        if items.isEmpty { hide() } else { layoutStack(); restartCountdown() }
    }

    /// Closes the stack; Restore Recently Closed brings all of it back.
    func hide() {
        if deleting != nil { endDeleteQuestion() }
        swipe = nil
        swipeStart = nil
        countdownTimer?.invalidate(); countdownTimer = nil
        progress.stopDraining()
        deadline = nil
        rememberClosing(items.map(\.id))
        items.removeAll()
        overflow.removeAll()
        scrubFrames.removeAll()
        closedUnderPointer = isHovered
        isHovered = false
        preview.setHovered(false)
        videoCard.preview.scrub(to: nil)
        slideOut()
        updateHoverKeys()
    }

    @objc func closeAll() { hide() }
    @objc private func closeNewest() { if let id = newestID { dismiss(id) } }

    // MARK: Swiping

    /// The card being swiped, and how far.
    private var swipe: (id: UUID, model: QuickSwipe)?
    /// A gesture that began over a card, before it shows whether it goes sideways.
    private var swipeStart: (id: UUID, dx: CGFloat, dy: CGFloat)?
    /// After letting go: the rest of the gesture's momentum belongs to that swipe and moves nothing.
    private var swipeMomentum = false
    /// The card on its way out after a swipe.
    private var swipeLeavingID: UUID?

    /// Two-finger scrolling over the stack, on a trackpad or a Magic Mouse; `point` is in the root view. A sideways
    /// swipe on a card moves it with the fingers (`QuickSwipe`); scrolling up or down is left alone. Returns whether
    /// a swipe used the event.
    private func scroll(_ event: NSEvent, at point: NSPoint) -> Bool {
        if !event.momentumPhase.isEmpty {
            let used = swipeMomentum
            if !event.momentumPhase.isDisjoint(with: [.ended, .cancelled]) { swipeMomentum = false }
            return used
        }
        guard event.hasPreciseScrollingDeltas, !event.phase.isEmpty, !isSlidingOut else { return false }
        if event.phase.contains(.began) {
            swipeMomentum = false
            if swipe == nil { swipeStart = swipeTarget(at: point).map { (id: $0, dx: 0, dy: 0) } }
        }
        if !event.phase.isDisjoint(with: [.ended, .cancelled]) {
            swipeStart = nil
            guard swipe != nil else { return false }
            endSwipe(cancelled: event.phase.contains(.cancelled))
            return true
        }
        guard !event.phase.isDisjoint(with: [.began, .changed]) else { return false }
        // With the fingers, whichever way scrolling goes in System Settings.
        let dx = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        if var current = swipe {
            current.model.move(fingers: dx, at: now())
            swipe = current
            applySwipe()
            return true
        }
        guard var start = swipeStart else { return false }
        start.dx += dx
        start.dy += event.scrollingDeltaY
        swipeStart = start
        // Which way the fingers go, once they've moved a little.
        guard abs(start.dx) + abs(start.dy) >= QuickSwipe.slop else { return true }
        swipeStart = nil
        guard abs(start.dx) > abs(start.dy) else { return false }
        var model = QuickSwipe(edge: edgeDirection, width: metrics.width)
        model.move(fingers: start.dx, at: now())
        swipe = (start.id, model)
        pauseCountdown()
        applySwipe()
        return true
    }

    /// The capture whose card or row is at `point`, in the root view.
    private func swipeTarget(at point: NSPoint) -> UUID? {
        if let row = rows.first(where: { $0.frame.contains(point) }) { return row.id }
        guard let newest = items.first else { return nil }
        return (newest.isRecording ? videoCard.frame : card.frame).contains(point) ? newest.id : nil
    }

    private func swipeViews(for id: UUID) -> [NSView] {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return [] }
        if index == 0 { return items[0].isRecording ? [videoCard] : [card, preview] }
        return rows.first { $0.id == id }.map { [$0] } ?? []
    }

    /// The swiped card where the fingers have it, fading as it nears the edge; the others where `layoutStack` put them.
    private func applySwipe() {
        for view in [card, preview, videoCard] as [NSView] + rows { view.alphaValue = 1 }
        if let swipeLeavingID { swipeViews(for: swipeLeavingID).forEach { $0.alphaValue = 0 } }
        guard let swipe else { return }
        for view in swipeViews(for: swipe.id) {
            view.setFrameOrigin(NSPoint(x: Self.shadowInset + swipe.model.offset, y: view.frame.minY))
            view.alphaValue = swipe.model.opacity
        }
    }

    /// Let go: past the screen edge and closed (it can be restored) when far enough or flicked, otherwise back in place.
    private func endSwipe(cancelled: Bool) {
        guard let current = swipe else { return }
        let id = current.id, model = current.model
        swipe = nil
        swipeMomentum = true
        let views = swipeViews(for: id), inset = Self.shadowInset, reduced = RecordingMotion.reduceMotion
        guard !cancelled, model.dismisses else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduced ? 0 : 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                for view in views {
                    view.animator().setFrameOrigin(NSPoint(x: inset, y: view.frame.minY))
                    view.animator().alphaValue = 1
                }
            }
            restartCountdown()
            return
        }
        swipeLeavingID = id
        // On at the speed it was flicked, gone within a quarter of a second; Reduce Motion: a fade where it is.
        let gone = (metrics.width + inset) * edgeDirection
        let duration = reduced ? 0.12 : Double(min(0.25, max(0.08, abs(gone - model.offset) / max(model.speed, 1_200))))
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for view in views {
                if !reduced { view.animator().setFrameOrigin(NSPoint(x: inset + gone, y: view.frame.minY)) }
                view.animator().alphaValue = 0
            }
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.swipeLeavingID = nil
            self.dismiss(id)
        })
    }

    // MARK: Hover keys

    /// On while the pointer is over the stack, unless a menu or Quick Look has the keyboard.
    private func updateHoverKeys() {
        let ownWindowHasKeys = NSApp.keyWindow.map { $0 !== window } ?? false
        let wanted = isHovered && !menuOpen && quickLookID == nil && sharingID == nil && !ownWindowHasKeys && !isSlidingOut && !items.isEmpty
            && window?.isVisible == true
        let answer = wanted && deleting != nil
        guard wanted != hoverKeysOn || answer != hoverKeysAnswer else { return }
        hoverKeysOn = wanted
        hoverKeysAnswer = answer
        hoverKeys.unregisterAll()
        guard wanted else { return }
        for key in QuickHoverKey.allCases {
            if key == .copyLink, !ShareHost.isLinkSharingAvailable() { continue }
            hoverKeys.register(key.combo) { [weak self] in self?.press(key) }
        }
        guard answer else { return }
        for code in [kVK_Return, kVK_ANSI_KeypadEnter] { hoverKeys.register(KeyCombo(code, [])) { [weak self] in self?.confirmDelete() } }
    }

    private func keyWindowChanged() {
        // Quick Look closed without handing control back; it gives up the key window as it goes.
        if quickLookID != nil, QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared()?.isVisible != true { endQuickLook() }
        updateHoverKeys()
    }

    /// The capture under the pointer: a compact row, else the newest card.
    private var targetID: UUID? {
        guard let window else { return newestID }
        let point = window.convertPoint(fromScreen: pointer())
        return rows.first { $0.frame.contains(point) }?.id ?? newestID
    }

    /// A hover key was pressed.
    func press(_ key: QuickHoverKey) {
        // The overlay left the screen under the pointer without hearing it leave: the keys go back.
        guard let window, window.isVisible, NSMouseInRect(pointer(), window.frame, false) else { setHovered(false); return }
        // Asked before a delete: Esc keeps the capture, and so does any other key, which then does its own work.
        if deleting != nil, key != .delete {
            cancelDelete()
            if key == .escape { return }
        }
        if key == .restore { restoreRecentlyClosed(); return }
        guard let id = targetID else { return }
        switch key {
        case .copy: copy(id)
        case .copyText: if isRecording(id) { NSSound.beep() } else { copyText(id) }
        case .save: save(id)
        case .saveAs: saveAs(id)
        case .edit: open(id, inspector: nil)
        // A recording can't be pinned.
        case .pin: if isRecording(id) { NSSound.beep() } else { pin(id) }
        case .close, .escape: dismiss(id)
        case .quickLook: quickLook(id)
        case .restore: break
        // Neither works on a recording.
        case .recognize: if isRecording(id) { NSSound.beep() } else { recognize(id) }
        case .beautify: if isRecording(id) { NSSound.beep() } else { open(id, inspector: .beautify) }
        case .copyLink: if ShareHost.isLinkSharingAvailable() { copyLink(id) }
        case .delete: delete(id)
        }
    }

    // MARK: Quick Look

    /// Shows a capture in Quick Look; Space again, or Escape, closes it. Quick Look takes its own keys, so NeatShot is
    /// active while it shows, and the app that was in front gets the keyboard back when it closes.
    func quickLook(_ id: UUID) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if quickLookID != nil, panel.isVisible { panel.orderOut(nil); return }
        let front = NSWorkspace.shared.frontmostApplication
        appBeforeQuickLook = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        quickLookID = id
        updateHoverKeys()
        pauseCountdown()
        (window as? QuickPanelWindow)?.takesKey = true
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeMain()
        if (panel.currentController as AnyObject?) === self { panel.reloadData() }
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func quickLookNewest() { if let id = newestID { quickLook(id) } }

    // MARK: Share

    private func shareNewest() { if let id = newestID { share(id) } }

    /// Copy Link and Share… for a capture's More menu, from `Sharing`. The popover from Share… comes up beside the
    /// capture's card or row, as `share(_:)`'s does.
    private func shareMenuItems(for id: UUID) -> [NSMenuItem] {
        let session = ShareActivation()
        let items = ShareHost.menuItems(for: { [.capture(id)] }, anchor: { [weak self] in self?.beginSharing(id, session) },
                                      store: store, settings: settings, onClose: { [weak self] in self?.endSharing(session, $0) })
        // Shown with its hover key, as the other items are.
        if let link = items.first(where: { $0.identifier?.rawValue == "share.link" }) {
            link.keyEquivalent = "l"
            link.keyEquivalentModifierMask = [.command]
        }
        return items
    }

    @objc private func copyLinkNewest() { copyLink(newestID) }

    /// Inside a host: the newest capture's file to the host's input box (a recording's video, an image's rendered PNG).
    @objc private func askHostNewest() {
        guard let id = newestID, let url = hostFile(id) else { NSSound.beep(); return }
        EmbeddedCapture.askHost?(url)
    }

    @objc private func saveRecordingToHostNewest() {
        guard let id = newestID, let entry = store.entry(id), let url = store.mediaURL(id, entry: entry) else { NSSound.beep(); return }
        EmbeddedCapture.saveRecordingToHost?(url)
        Toast.show(L("Saved to Recordings"), symbol: "waveform")
    }

    private func hostFile(_ id: UUID) -> URL? {
        guard let entry = store.entry(id) else { return nil }
        if entry.isRecording { return store.mediaURL(id, entry: entry) }
        guard let document = try? store.load(id), let png = try? document.renderedPNG() else { return nil }
        return EmbeddedCaptureSession.writeTemporaryPNG(png, name: entry.title)
    }
    /// Uploads the capture to NeatShot Cloud and copies its link; a link it already has comes back at once. The card
    /// shows how far the upload is.
    private func copyLink(_ id: UUID?) {
        guard let id, ShareHost.isLinkSharingAvailable() else { return }
        ShareHost.copyLink(.capture(id), store: store, settings: settings)
    }

    /// The system share popover for a capture, beside its card or row.
    func share(_ id: UUID) {
        let session = ShareActivation()
        guard let place = beginSharing(id, session) else { return }
        ShareHost.showPicker([.capture(id)], relativeTo: place.rect, of: place.view, store: store, settings: settings) { [weak self] in
            self?.endSharing(session, $0)
        }
    }

    /// A share popover is about to show for `id`, pointing at its card or row. It takes clicks and keys, so NeatShot
    /// comes forward, and the overlay holds still (no countdown, no hover keys) until it closes. Nil while one shows.
    private func beginSharing(_ id: UUID, _ session: ShareActivation) -> (view: NSView, rect: NSRect)? {
        guard sharingID == nil, let window else { return nil }
        sharingID = id
        pauseCountdown()
        updateHoverKeys()
        let anchor: NSView = rows.first { $0.id == id } ?? (videoCard.isHidden ? preview : videoCard)
        (window as? QuickPanelWindow)?.takesKey = true
        session.begin()
        window.makeKeyAndOrderFront(nil)
        return (anchor, anchor.bounds)
    }

    /// The popover `session` showed has closed, with the service chosen (nil: nothing shared). A share that showed
    /// nothing (a link copied) changed nothing here.
    private func endSharing(_ session: ShareActivation, _ service: NSSharingService?) {
        guard session.end(service) else { return }
        sharingID = nil
        if quickLookID == nil { (window as? QuickPanelWindow)?.takesKey = false }
        setHovered(window.map { $0.isVisible && NSMouseInRect(pointer(), $0.frame, false) } ?? false)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { quickLookID != nil }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
        endQuickLook()
    }

    private func endQuickLook() {
        guard quickLookID != nil else { return }
        quickLookID = nil
        (window as? QuickPanelWindow)?.takesKey = false
        // Back to the app the user was in, unless they went to another one meanwhile.
        if let app = appBeforeQuickLook, NSApp.isActive, !app.isTerminated {
            NSApp.yieldActivation(to: app)
            _ = app.activate(options: [])
        }
        appBeforeQuickLook = nil
        setHovered(window.map { $0.isVisible && NSMouseInRect(pointer(), $0.frame, false) } ?? false)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { quickLookID == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard let id = quickLookID else { return nil }
        return QuickLookItem(url: store.fileURL(id), title: items.first { $0.id == id }?.title ?? store.entry(id)?.title)
    }

    /// Quick Look grows out of the card or row.
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect {
        guard let id = quickLookID, let window else { return .zero }
        let view: NSView? = rows.first { $0.id == id } ?? (id == newestID ? (videoCard.isHidden ? preview : videoCard) : nil)
        return view.map { window.convertToScreen($0.convert($0.bounds, to: nil)) } ?? .zero
    }

    @objc private func copyImage() { copy(newestID) }
    private func copy(_ id: UUID?) {
        guard let id else { return }
        if isRecording(id) {
            RecordingActions.copyReporting(id, store: store, settings: settings) { [weak self] in
                guard let self, let index = self.items.firstIndex(where: { $0.id == id }) else { return }
                self.items[index].copied = true
                self.layoutStack()
            }
            return
        }
        // The history PNG is the capture's rendering: nothing to load or render, and a large one is read in the background.
        CaptureActions.copy(id, store: store) { [weak self] error in
            if let error { CaptureUI.show(error); return }
            guard let self else { return }
            if let index = self.items.firstIndex(where: { $0.id == id }) { self.items[index].copied = true }
            self.noteCopied(id)
            self.layoutStack()
            Toast.showCopied(self.items.first { $0.id == id }.map { Format.pixels($0.pixelSize) })
        }
    }

    private func isRecording(_ id: UUID) -> Bool { items.first { $0.id == id }?.isRecording ?? store.entry(id)?.isRecording ?? false }

    @objc private func saveToFolder() { save(newestID) }
    private func save(_ id: UUID?) {
        guard let id else { return }
        if isRecording(id) {
            RecordingActions.saveToFolder(id, store: store, settings: settings) { result in
                switch result {
                case .success(let url): Toast.show(L("Saved"), detail: url.lastPathComponent, symbol: "square.and.arrow.down")
                case .failure(let error): CaptureUI.show(error)
                }
            }
            return
        }
        withDocument(id) { document in
            CaptureActions.saveToFolder(document, settings: settings) { result in
                switch result {
                case .success(let url): Toast.show(L("Saved"), detail: url.lastPathComponent, symbol: "square.and.arrow.down")
                case .failure(let error): CaptureUI.show(error)
                }
            }
        }
    }

    @objc private func edit() { open(newestID, inspector: nil) }
    @objc private func beautify() { open(newestID, inspector: .beautify) }
    private func open(_ id: UUID?, inspector: EditorInspectorTab?) {
        guard let id else { return }
        if isRecording(id) {
            RecordingActions.edit(id, store: store)
            dismiss(id)
            return
        }
        if withDocument(id, { self.openEditor($0, inspector) }) { dismiss(id) }
    }

    /// Saves the newest recording as a GIF in the recordings folder.
    @objc private func saveGIF() { if let id = newestID { RecordingActions.makeGIF(id, save: true, store: store, settings: settings) } }

    @objc private func pinNewest() { pin(newestID) }
    private func pin(_ id: UUID?) {
        guard let id else { return }
        withDocument(id) { document in
            CaptureActions.pin(document) { [weak self] error in
                if let error { CaptureUI.show(error) } else { self?.dismiss(id) }
            }
        }
    }

    @objc private func recognizeNewest() { recognize(newestID) }
    private func recognize(_ id: UUID?) {
        guard let id else { return }
        let url = store.imageURL(id), title = items.first { $0.id == id }?.title
        let pixels = store.entry(id).map { Double($0.pixelWidth) * Double($0.pixelHeight) } ?? 0
        // Decoding a large capture takes seconds; it happens in the background.
        CaptureWork.run(pixels: pixels, title: L("Preparing screenshot…"), { QuickDrag.decodedImage(at: url) }) { [weak self] decoded in
            guard let decoded else { return }
            self?.showRecognizedText(NSImage(cgImage: decoded.image, size: decoded.size), title)
        }
    }

    @objc private func showMoreMenu(_ sender: NSView) {
        guard let id = newestID else { return }
        popUpMenu(for: id, at: NSPoint(x: sender.bounds.minX, y: sender.bounds.minY - 4), in: sender)
    }

    func menu(for id: UUID) -> NSMenu {
        let menu = NSMenu(title: L("More Actions"))
        menu.autoenablesItems = false
        func add(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [.command], enabled: Bool = true,
                 danger: Bool = false, action selector: Selector) {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            item.representedObject = id
            item.isEnabled = enabled
            if danger { item.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: Theme.dangerText, .font: NSFont.menuFont(ofSize: 0)]) }
            menu.addItem(item)
        }
        // Shown with the hover keys that do the same: Space, ⌘W, ⌘⌫ and ⌘Z work while the pointer is over the overlay.
        func addStackItems() {
            add(L("Quick Look"), key: " ", modifiers: [], action: #selector(menuQuickLook(_:)))
            menu.addItem(.separator())
        }
        func addClosingItems() {
            add(L("Close"), key: "w", action: #selector(menuClose(_:)))
            add(L("Restore Recently Closed"), key: "z", enabled: canRestore, action: #selector(menuRestore(_:)))
        }
        if isRecording(id) {
            let entry = store.entry(id)
            add(L("Copy Video"), key: "c", action: #selector(menuCopy(_:)))
            add(L("Copy as GIF"), enabled: RecordingActions.canMakeGIF || entry?.isGIF == true, action: #selector(menuCopyGIF(_:)))
            add(L("Copy Without Sound"), enabled: RecordingHooks.exportEdited != nil && (entry?.audioTrackCount ?? 0) > 0 && entry?.isGIF != true,
                action: #selector(menuCopyMuted(_:)))
            menu.addItem(.separator())
            add(L("Save…"), key: "s", modifiers: [.command, .shift], action: #selector(menuSaveAs(_:)))
            add(L("Show in Finder"), action: #selector(menuReveal(_:)))
            shareMenuItems(for: id).forEach(menu.addItem)
            if RecordingActions.canEdit { add(L("Edit & Export…"), key: "e", action: #selector(menuEdit(_:))) }
            addStackItems()
            add(L("Delete Recording"), key: "\u{8}", danger: true, action: #selector(menuDelete(_:)))
            addClosingItems()
            return menu
        }
        let hasText = store.entry(id)?.hasText == true
        add(L("Copy Image"), key: "c", action: #selector(menuCopy(_:)))
        add(L("Copy as File"), action: #selector(menuCopyFile(_:)))
        add(L("Copy Recognized Text"), key: "c", modifiers: [.command, .shift], enabled: hasText, action: #selector(menuCopyText(_:)))
        add(L("Save As…"), key: "s", modifiers: [.command, .shift], action: #selector(menuSaveAs(_:)))
        add(L("Show in Finder"), action: #selector(menuReveal(_:)))
        shareMenuItems(for: id).forEach(menu.addItem)
        add(L("Print…"), action: #selector(menuPrint(_:)))
        menu.addItem(.separator())
        add(L("Open Editor"), key: "e", action: #selector(menuEdit(_:)))
        add(L("Pin to Screen"), key: "p", action: #selector(menuPin(_:)))
        add(L("Beautify…"), key: "b", action: #selector(menuBeautify(_:)))
        add(L("Recognize Text & QR Codes"), key: "t", action: #selector(menuRecognize(_:)))
        addStackItems()
        add(L("Delete Screenshot"), key: "\u{8}", danger: true, action: #selector(menuDelete(_:)))
        addClosingItems()
        return menu
    }

    private func popUpMenu(for id: UUID, at point: NSPoint, in view: NSView) {
        menuOpen = true
        pauseCountdown()
        updateHoverKeys()
        menu(for: id).popUp(positioning: nil, at: point, in: view)
        menuOpen = false
        // The pointer may have left while the menu was open; a Delete chosen there still asks on the card.
        let inside = window.map { NSMouseInRect(pointer(), $0.frame, false) } ?? false
        if deleting != nil, !inside { isHovered = false; updateHoverKeys() } else { setHovered(inside) }
    }

    private func id(of sender: NSMenuItem) -> UUID? { sender.representedObject as? UUID }
    @objc private func menuCopy(_ sender: NSMenuItem) { copy(id(of: sender)) }
    @objc private func menuCopyFile(_ sender: NSMenuItem) {
        guard let id = id(of: sender) else { return }
        CaptureActions.copyAsFile(id, store: store)
        Toast.show(L("Copied as File"), symbol: "doc.on.doc")
    }
    @objc private func menuCopyText(_ sender: NSMenuItem) { if let id = id(of: sender) { copyText(id) } }
    private func copyText(_ id: UUID) {
        if CaptureActions.copyText(id, store: store) { Toast.show(L("Text Copied"), symbol: "text.quote") }
        else { Toast.show(L("No text recognized in this screenshot"), symbol: "text.magnifyingglass") }
    }
    @objc private func menuSaveAs(_ sender: NSMenuItem) { if let id = id(of: sender) { saveAs(id) } }
    private func saveAs(_ id: UUID) {
        if isRecording(id) { RecordingActions.saveAs(id, store: store, settings: settings); return }
        withDocument(id) { try CaptureActions.exportImage($0, settings: settings) }
    }
    @objc private func menuCopyGIF(_ sender: NSMenuItem) {
        if let id = id(of: sender) { RecordingActions.makeGIF(id, save: false, store: store, settings: settings) }
    }
    @objc private func menuCopyMuted(_ sender: NSMenuItem) {
        guard let id = id(of: sender), let export = RecordingHooks.exportEdited, let source = store.videoURL(for: id), let entry = store.entry(id) else { return }
        var edit = store.videoEdit(for: id)
        edit.mutesMicrophone = true
        edit.mutesSystemAudio = true
        let base = RecordingActions.baseName(entry, settings: settings)
        let clipboard = ClipboardRequest()
        export(source, edit) { result in
            switch result {
            case .failure(let error): CaptureUI.show(error)
            case .success(let url):
                guard clipboard.isCurrent else {
                    if url != source { try? FileManager.default.removeItem(at: url) }
                    return
                }
                let named = QuickDrag.namedCopy(of: url, for: id, base: base, extension: url.pathExtension)
                if named != nil, url != source { try? FileManager.default.removeItem(at: url) }
                do {
                    try clipboard.perform {
                        NSPasteboard.general.clearContents()
                        guard NSPasteboard.general.writeObjects([(named ?? url) as NSURL]) else { throw CaptureError.imageUnavailable }
                    }
                    Toast.show(L("Video Copied"), detail: L("Without sound"), symbol: "speaker.slash")
                } catch { CaptureUI.show(error) }
            }
        }
    }
    @objc private func menuReveal(_ sender: NSMenuItem) { if let id = id(of: sender) { CaptureActions.revealInFinder(id, store: store) } }
    // After the menu has closed: the picker shows beside the card.
    @objc private func menuEdit(_ sender: NSMenuItem) { open(id(of: sender), inspector: nil) }
    @objc private func menuPin(_ sender: NSMenuItem) { pin(id(of: sender)) }
    @objc private func menuPrint(_ sender: NSMenuItem) { if let id = id(of: sender) { CapturePrint.print(id, store: store, in: nil) } }
    @objc private func menuBeautify(_ sender: NSMenuItem) { open(id(of: sender), inspector: .beautify) }
    @objc private func menuRecognize(_ sender: NSMenuItem) { recognize(id(of: sender)) }
    @objc private func menuDelete(_ sender: NSMenuItem) { if let id = id(of: sender) { delete(id) } }

    /// Deletes a capture from history once the user agrees, as History's Delete does, asking on its card: the app in
    /// front keeps the keyboard and nothing waits for the answer. Delete, Return or ⌘⌫ again deletes it; Cancel, Esc,
    /// the pointer leaving the stack or `deleteTimeout` passing keeps it. A deleted capture leaves Restore Recently
    /// Closed, which still brings back what was closed before.
    func delete(_ id: UUID) {
        if deleting?.id == id { confirmDelete(); return }
        cancelDelete()
        guard items.contains(where: { $0.id == id }) else { return }
        let title = isRecording(id) ? L("Delete this recording?") : L("Delete this screenshot?")
        let question = QuickDeleteQuestion(title: title, target: self, delete: #selector(confirmDelete), cancel: #selector(cancelDelete))
        root.addSubview(question)
        deleting = (id, question)
        placeDeleteQuestion()
        pauseCountdown()
        deleteTimer = Timer.scheduledTimer(withTimeInterval: deleteTimeout, repeats: false) { [weak self] _ in self?.cancelDelete() }
        updateHoverKeys()
        NSAccessibility.post(element: question, notification: .layoutChanged)
    }

    @objc private func confirmDelete() {
        guard let id = deleting?.id else { return }
        endDeleteQuestion()
        let deleted = CaptureActions.delete(id, store: store) { _, _ in true }
        if deleted { closings = closings.map { $0.filter { $0 != id } }.filter { !$0.isEmpty } }
        // History's change notice has usually taken it off the stack already.
        if deleted, items.contains(where: { $0.id == id }) {
            items.removeAll { $0.id == id }
            scrubFrames[id] = nil
            if items.isEmpty { hide() } else { layoutStack() }
        }
        restartCountdown()
    }

    @objc private func cancelDelete() {
        guard deleting != nil else { return }
        endDeleteQuestion()
        restartCountdown()
    }

    private func endDeleteQuestion() {
        deleteTimer?.invalidate()
        deleteTimer = nil
        deleting?.question.removeFromSuperview()
        deleting = nil
        updateHoverKeys()
    }

    /// Over the card or row of the capture asked about, wherever the stack has put it.
    private func placeDeleteQuestion() {
        guard let (id, question) = deleting else { return }
        let frame: NSRect?
        if id == newestID { frame = isRecording(id) ? videoCard.frame : card.frame } else { frame = rows.first { $0.id == id }?.frame }
        guard let frame else { endDeleteQuestion(); return }
        question.place(frame, beside: id != newestID, radius: id == newestID ? 12 : 10)
    }
    @objc private func menuClose(_ sender: NSMenuItem) { if let id = id(of: sender) { dismiss(id) } }
    @objc private func menuQuickLook(_ sender: NSMenuItem) { if let id = id(of: sender) { quickLook(id) } }
    @objc private func menuRestore(_ sender: NSMenuItem) { restoreRecentlyClosed() }

    #if DEBUG
    var itemIDsForTesting: [UUID] { items.map(\.id) }
    /// Seconds until the overlay hides itself; nil while it stays (hovered, a menu open, or no auto-hide).
    var autoHideRemainingForDiagnostics: TimeInterval? { deadline.map { $0 - now() } }
    var videoCardForTesting: NSView { videoCard }
    var headerTitleForTesting: String { headerLabel.stringValue }
    var headerTitleFitsForTesting: Bool { (headerLabel.cell?.cellSize.width ?? .infinity) <= headerLabel.bounds.width + 1 }
    /// Moves the pointer across the newest recording's poster (nil: away from it).
    func scrubForTesting(_ fraction: CGFloat?) { videoCard.preview.scrub(to: fraction) }
    var scrubFramesLoadedForTesting: Bool { newestID.map { scrubFrames[$0] != nil } ?? false }
    var scrubImageForTesting: NSImage? { videoCard.preview.shownImage }
    var previewSizesForTesting: [NSSize] { items.map { $0.image?.size ?? .zero } }
    var progressFractionForTesting: CGFloat { progress.fraction }
    var progressDrainScaleForTesting: CGFloat? { progress.drainScaleForTesting }
    var progressVisibleForTesting: Bool { !progress.isHidden }
    var countdownActiveForTesting: Bool { deadline != nil }
    func setHoveredForTesting(_ hovered: Bool) {
        setHovered(hovered)
        preview.setHovered(hovered)
    }
    func tickForTesting() { tick() }
    var isHoveredForTesting: Bool { isHovered }
    /// The question before a delete, while it's asked: the capture and the question's text.
    var deleteQuestionForTesting: (id: UUID, title: String, frame: NSRect)? { deleting.map { ($0.id, $0.question.title, $0.question.frame) } }
    func answerDeleteForTesting(_ delete: Bool) { (delete ? deleting?.question.deleteButton : deleting?.question.cancelButton)?.performClick(nil) }
    func pressForTesting(_ combo: KeyCombo) { hoverKeys.pressForTesting(combo) }
    /// The hover keys registered now.
    var hoverKeysForTesting: Set<KeyCombo> { Set(hoverKeys.registered.keys) }
    func pressForTesting(_ key: QuickHoverKey) { hoverKeys.pressForTesting(key.combo) }
    var quickLookIDForTesting: UUID? { quickLookID }
    func endQuickLookForTesting() { endQuickLook() }
    var sharingIDForTesting: UUID? { sharingID }
    var takesKeyForTesting: Bool { (window as? QuickPanelWindow)?.takesKey == true }
    /// A scroll event at `point` in the overlay's root view, as `QuickRootView` passes it on.
    func scrollForTesting(_ event: NSEvent, at point: NSPoint) -> Bool { scroll(event, at: point) }
    var swipeOffsetForTesting: CGFloat? { swipe?.model.offset }
    /// The newest capture's card, the rows and the header (nil when hidden), in the root view.
    var cardFrameForTesting: NSRect { items.first?.isRecording == true ? videoCard.frame : card.frame }
    var previewFrameForTesting: NSRect { preview.frame }
    var rowFramesForTesting: [UUID: NSRect] { Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.frame) }) }
    var headerFrameForTesting: NSRect? { header.isHidden ? nil : header.frame }
    /// "+N more": its count and frame, nil while hidden.
    var moreRowForTesting: (count: Int, frame: NSRect)? { moreRow.isHidden ? nil : (moreRow.count, moreRow.frame) }
    func clickMoreRowForTesting() { moreRow.performClick(nil) }
    var swipedAlphaForTesting: CGFloat { (items.first?.isRecording == true ? videoCard : card).alphaValue }
    #endif
}
