import Cocoa
import CoreImage

func check(_ condition: Bool, _ message: String) {
    // stdout is buffered when piped to tee: flush so the PASS/NOTE lines before a failure aren't lost.
    // A failed run leaves no captures or recordings behind: they used to fill the mini's disk run after run.
    guard condition else { noteLayoutConflictsSoFar(); fflush(stdout); TestEnv.cleanUp(); fatalError("FAIL: \(message)") }
    print("PASS: \(message)")
}

/// Fixtures that assert loaded history wait at the asynchronous index boundary, not in production UI code.
func waitForHistory(_ index: CaptureIndex) {
    var result: Result<[CaptureEntry], Error>?
    var onMain = false
    index.load { result = $0; onMain = Thread.isMainThread }
    let deadline = Date(timeIntervalSinceNow: 10)
    while result == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
    check(onMain && result.flatMap { try? $0.get() } != nil, "history metadata finishes loading on the main-thread callback")
}

func testImage(width: Int = 600, height: Int = 400) -> CGImage {
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height { for x in 0..<width {
        let i = (y * width + x) * 4
        // Deterministic non-periodic texture for matching and exact seam checks.
        var v = UInt32(truncatingIfNeeded: y &* 2654435761 &+ x &* 2246822519)
        v ^= v >> 13; v &*= 3266489917; v ^= v >> 16
        pixels[i] = UInt8(v & 255); pixels[i + 1] = UInt8((v >> 8) & 255); pixels[i + 2] = UInt8((v >> 16) & 255)
    } }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

func pngData(_ image: CGImage) -> Data { NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])! }

/// Canonical sRGB pixels, converted using the image's own profile. `colorAt` on an AppKit display cache returns
/// generic RGB colors even when the cache is tagged with a monitor profile; converting those colors again is wrong.
struct TestRaster {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init?(_ image: CGImage) {
        let width = image.width, height = image.height
        self.width = width; self.height = height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        bytes = pixels
    }

    var hasVisiblePixels: Bool { stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] != 0 } }

    /// Top-left pixel coordinates, like CGImage and NSBitmapImageRep.
    func colorAt(x: Int, y: Int) -> NSColor? {
        guard (0..<width).contains(x), (0..<height).contains(y) else { return nil }
        let index = (y * width + x) * 4, alpha = CGFloat(bytes[index + 3])
        guard alpha > 0 else { return NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0) }
        return NSColor(srgbRed: CGFloat(bytes[index]) / alpha, green: CGFloat(bytes[index + 1]) / alpha,
                       blue: CGFloat(bytes[index + 2]) / alpha, alpha: alpha / 255)
    }

    func bitmap(size: NSSize) -> NSBitmapImageRep? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let result = NSBitmapImageRep(cgImage: image)
        result.size = size
        return result
    }
}

/// Offscreen AppKit snapshots sometimes return an entirely transparent cache for a layer-backed window.
/// Render its actual layer tree in that case. No WindowServer capture or screen recording permission is needed.
func renderedTestBitmap(of view: NSView, rect: NSRect? = nil) -> NSBitmapImageRep? {
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    let area = (rect ?? view.bounds).integral.intersection(view.bounds)
    guard area.width > 0, area.height > 0, let bitmap = view.bitmapImageRepForCachingDisplay(in: area) else { return nil }
    view.cacheDisplay(in: area, to: bitmap)
    if let image = bitmap.cgImage, let raster = TestRaster(image), raster.hasVisiblePixels {
        return raster.bitmap(size: area.size)
    }
    guard let layer = view.layer else { return nil }
    func displayLayers(_ view: NSView) {
        view.displayIfNeeded()
        view.layer?.displayIfNeeded()
        view.subviews.forEach(displayLayers)
    }
    displayLayers(view)
    CATransaction.flush()
    guard let context = CGContext(data: nil, width: bitmap.pixelsWide, height: bitmap.pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
    context.scaleBy(x: CGFloat(bitmap.pixelsWide) / area.width, y: CGFloat(bitmap.pixelsHigh) / area.height)
    context.translateBy(x: -area.minX, y: -area.minY)
    layer.render(in: context)
    if let image = context.makeImage(), let raster = TestRaster(image), raster.hasVisiblePixels {
        return raster.bitmap(size: area.size)
    }

    // AppKit's template-image tint filters can make render(in:) return an empty image for the entire window.
    // Its public printing path correctly resolves image tint, but omits updateLayer-only backgrounds. Keep the
    // real layer model (geometry, backgrounds, borders and rendered contents), replacing only NSImageViews with
    // their own printed pixels. No colors, labels or layout are inferred from product types or expected values.
    func printedImage(_ imageView: NSImageView) -> CGImage? {
        guard imageView.image != nil, imageView.bounds.width > 0, imageView.bounds.height > 0 else { return nil }
        let pdf = imageView.dataWithPDF(inside: imageView.bounds)
        guard let provider = CGDataProvider(data: pdf as CFData), let document = CGPDFDocument(provider), let page = document.page(at: 1) else { return nil }
        let scale = imageView.window?.backingScaleFactor ?? 2
        let width = max(1, Int((imageView.bounds.width * scale).rounded())), height = max(1, Int((imageView.bounds.height * scale).rounded()))
        guard let target = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        let pageRect = page.getBoxRect(.mediaBox)
        target.scaleBy(x: CGFloat(width) / pageRect.width, y: CGFloat(height) / pageRect.height)
        target.translateBy(x: -pageRect.minX, y: -pageRect.minY)
        target.drawPDFPage(page)
        return target.makeImage()
    }
    func detachedLayer(_ original: CALayer) -> CALayer {
        let copy: CALayer
        if let shape = original as? CAShapeLayer {
            let result = CAShapeLayer()
            result.path = shape.path; result.fillColor = shape.fillColor; result.fillRule = shape.fillRule
            result.strokeColor = shape.strokeColor; result.strokeStart = shape.strokeStart; result.strokeEnd = shape.strokeEnd
            result.lineWidth = shape.lineWidth; result.lineCap = shape.lineCap; result.lineJoin = shape.lineJoin
            result.lineDashPattern = shape.lineDashPattern; result.lineDashPhase = shape.lineDashPhase; result.miterLimit = shape.miterLimit
            copy = result
        } else if let gradient = original as? CAGradientLayer {
            let result = CAGradientLayer()
            result.colors = gradient.colors; result.locations = gradient.locations; result.startPoint = gradient.startPoint
            result.endPoint = gradient.endPoint; result.type = gradient.type
            copy = result
        } else {
            copy = CALayer()
        }
        copy.bounds = original.bounds; copy.position = original.position; copy.anchorPoint = original.anchorPoint
        copy.transform = original.transform; copy.sublayerTransform = original.sublayerTransform
        copy.isGeometryFlipped = original.isGeometryFlipped; copy.isHidden = original.isHidden; copy.opacity = original.opacity
        copy.backgroundColor = original.backgroundColor; copy.borderColor = original.borderColor; copy.borderWidth = original.borderWidth
        copy.cornerRadius = original.cornerRadius; copy.maskedCorners = original.maskedCorners; copy.masksToBounds = original.masksToBounds
        copy.contents = original.contents; copy.contentsScale = original.contentsScale
        copy.contentsRect = original.contentsRect; copy.contentsCenter = original.contentsCenter; copy.contentsGravity = original.contentsGravity
        copy.shadowColor = original.shadowColor; copy.shadowOpacity = original.shadowOpacity; copy.shadowOffset = original.shadowOffset
        copy.shadowRadius = original.shadowRadius; copy.shadowPath = original.shadowPath
        if let mask = original.mask { copy.mask = detachedLayer(mask) }
        if let imageView = original.delegate as? NSImageView, let image = printedImage(imageView) {
            copy.contents = image
            copy.contentsGravity = .resize
        } else {
            copy.sublayers = original.sublayers?.map(detachedLayer)
        }
        return copy
    }
    detachedLayer(layer).render(in: context)
    guard let image = context.makeImage(), let raster = TestRaster(image), raster.hasVisiblePixels else { return nil }
    return raster.bitmap(size: area.size)
}

/// Shared fixtures and output locations for every check file.
enum TestEnv {
    /// build/tests: snapshots and the annotation preview are written here.
    static let output = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
    static let projectDirectory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ENSHOT_PROJECT_DIR"]
        ?? output.deletingLastPathComponent().deletingLastPathComponent().path)
    static let temporary: URL = {
        // Runs that crashed or timed out never clean up: remove theirs, once nothing has touched them for 3 hours
        // (a full run is stopped after 90 minutes, so none of these belongs to a run still going).
        let files = FileManager.default, stale = Date(timeIntervalSinceNow: -3 * 3600)
        for old in (try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where old.lastPathComponent.hasPrefix("ENShot-tests-")
            && ((try? old.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantFuture) < stale {
            try? files.removeItem(at: old)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ENShot-tests-" + UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    /// Isolated preferences; never touches the installed app's settings.
    static let settings: AppSettings = {
        let defaults = UserDefaults(suiteName: "ENShotTests-" + UUID().uuidString)!
        return AppSettings(defaults: defaults)
    }()

    static func store(_ name: String, indexesText: Bool = false) -> CaptureStore {
        CaptureStore(directory: temporary.appendingPathComponent(name, isDirectory: true), indexesText: indexesText)
    }

    static func document(title: String = "Fixture", annotations: [AnnotationItem]? = nil) throws -> CaptureDocument {
        let rectangle = AnnotationItem(tool: .rectangle, color: .red, size: .medium, startPoint: NSPoint(x: 30, y: 40), endPoint: NSPoint(x: 180, y: 120))
        return try CaptureDocument(image: testImage(), logicalSize: NSSize(width: 300, height: 200), annotations: annotations ?? [rectangle], title: title)
    }

    static func cleanUp() { try? FileManager.default.removeItem(at: temporary) }
}

/// Renders `body` with the interface in one language, then restores the default.
func withLanguage(_ code: String, _ body: () throws -> Void) rethrows {
    let previous = L10n.bundle
    let path = TestEnv.projectDirectory.appendingPathComponent("Resources/Localization/\(code).lproj").path
    L10n.bundle = Bundle(path: path) ?? previous
    defer { L10n.bundle = previous }
    try body()
}

/// Writes a PNG of the window's content to build/tests/<name>.png for visual review.
func snapshot(_ controller: NSWindowController, name: String, maxHeight: CGFloat = 900) throws {
    try snapshot(window: controller.window!, name: name, maxHeight: maxHeight)
}

func snapshot(window: NSWindow, name: String, maxHeight: CGFloat = 900) throws {
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.makeKeyAndOrderFront(nil)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    let content = window.contentView!
    content.layoutSubtreeIfNeeded()
    content.displayIfNeeded()
    try autoreleasepool {
        let rendered = renderedTestBitmap(of: content)
        check(rendered != nil, "\(name): snapshot contains rendered pixels")
        let bitmap = rendered!
        try bitmap.representation(using: .png, properties: [:])!.write(to: TestEnv.output.appendingPathComponent(name + ".png"))
    }
    check(window.frame.height <= maxHeight, "\(name) stays within a normal desktop window height")
    window.orderOut(nil)
}

func mouseEvent(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, window: NSWindow, modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                       context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1)!
}

func keyEvent(_ chars: String, code: UInt16, window: NSWindow, modifiers: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                     characters: chars, charactersIgnoringModifiers: chars, isARepeat: repeatKey, keyCode: code)!
}
