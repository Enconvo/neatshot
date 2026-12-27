import Cocoa

/// WebP export (`WebPEncoder`) and the conversion to sRGB it and Settings › Saving use.
func runWebPChecks() throws {
    // A Display P3 capture with a half-transparent corner, as captured on most Macs.
    let p3 = try webpFixture(space: CGColorSpace(name: CGColorSpace.displayP3)!)
    let expected = try pixel(of: p3, at: CGPoint(x: 30, y: 30)), corner = try pixel(of: p3, at: CGPoint(x: 590, y: 390))

    let converted = ImageEncoder.sRGB(p3)
    let convertedPixel = try pixel(of: converted, at: CGPoint(x: 30, y: 30))
    check(converted.colorSpace?.name == CGColorSpace.sRGB && near(convertedPixel, expected),
          "a P3 capture converted to sRGB keeps its colors (\(convertedPixel) for \(expected))")
    let sRGB = try webpFixture(space: CGColorSpace(name: CGColorSpace.sRGB)!)
    check(ImageEncoder.sRGB(sRGB) === sRGB, "an sRGB capture isn't converted again")

    let lossless = try WebPEncoder.data(from: p3)
    let read = try decoded(lossless)
    check(WebPEncoder.isWebP(lossless) && read.type == "org.webmproject.webp" && read.image.width == 600 && read.image.height == 400,
          "a lossless WebP is written and reads back at its size (\(lossless.count) bytes)")
    let readPixel = try pixel(of: read.image, at: CGPoint(x: 30, y: 30)), readCorner = try pixel(of: read.image, at: CGPoint(x: 590, y: 390))
    check(near(readPixel, expected) && near(readCorner, corner),
          "the WebP shows the P3 capture's colors and keeps its transparency (\(readPixel), \(readCorner) for \(expected), \(corner))")
    check(read.profile == nil, "the WebP has no color profile, which reads as sRGB")

    let lossy = try WebPEncoder.data(from: p3, quality: 80)
    let lossyRead = try decoded(lossy)
    let lossyPixel = try pixel(of: lossyRead.image, at: CGPoint(x: 30, y: 30)), lossyCorner = try pixel(of: lossyRead.image, at: CGPoint(x: 590, y: 390))
    check(lossyRead.image.width == 600 && near(lossyPixel, expected, by: 12) && lossyCorner[3] < 200 && lossy.count < lossless.count,
          "a lossy WebP of a P3 capture with transparency reads back, smaller (\(lossy.count) of \(lossless.count) bytes)")
    let png = try ImageEncoder.data(from: p3, format: .png)
    check(!WebPEncoder.isWebP(png) && !WebPEncoder.isWebP(Data("RIFF".utf8)), "only WebP data is taken for WebP")
    check(chunks(lossless).allSatisfy { !["ICCP", "EXIF", "XMP "].contains($0) } && chunks(lossy).allSatisfy { !["ICCP", "EXIF", "XMP "].contains($0) },
          "the WebP files hold no profile or metadata chunk (\(chunks(lossless)), \(chunks(lossy)))")

    // Compressing: a lossless WebP becomes a smaller lossy one that keeps its transparency, a lossy one is kept unless
    // compressing makes it smaller, and lossless compression keeps every pixel.
    let compressed = ImageCompressor.compress(lossless, with: ImageCompression(quality: 80, lossless: false))
    let compressedRead = try decoded(compressed.data)
    let compressedCorner = try pixel(of: compressedRead.image, at: CGPoint(x: 590, y: 390))
    check(compressed.compressed && WebPEncoder.isWebP(compressed.data) && compressedRead.image.width == 600 && compressedCorner[3] < 200
          && chunks(compressed.data).allSatisfy { !["ICCP", "EXIF", "XMP "].contains($0) },
          "compressing a WebP gives a smaller WebP that keeps its transparency (\(lossless.count) → \(compressed.data.count) bytes)")
    let again = ImageCompressor.compress(lossy, with: ImageCompression(quality: 80, lossless: false))
    check(again.data.count <= lossy.count && (again.data == lossy) != again.compressed && WebPEncoder.isWebP(again.data),
          "a lossy WebP is replaced only by a smaller one (\(lossy.count) → \(again.data.count) bytes)")
    let tight = ImageCompressor.compress(lossless, with: ImageCompression(quality: 80, lossless: true))
    check(try rgba(decoded(tight.data).image) == rgba(read.image), "compressing a WebP losslessly keeps every pixel (\(lossless.count) → \(tight.data.count) bytes)")

    // Settings: WebP as the format, and Convert to sRGB (off by default) for the other formats.
    let root = TestEnv.temporary.appendingPathComponent("webp-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func settings(_ format: ImageFormat, sRGB: Bool, compressing: Bool = false, folder: String) -> AppSettings {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotWebP-" + UUID().uuidString)!)
        settings.saveFolder = root.appendingPathComponent(folder, isDirectory: true)
        settings.imageFormat = format
        settings.saveAtFullResolution = true
        settings.compressesImages = compressing
        settings.convertsToSRGB = sRGB
        return settings
    }
    check(!AppSettings(defaults: UserDefaults(suiteName: "ENShotWebP-" + UUID().uuidString)!).convertsToSRGB, "Convert to sRGB is off by default")
    let document = try CaptureDocument(image: p3, logicalSize: NSSize(width: 300, height: 200))
    let rendered = try ImageEncoder.exportImage(document, fullResolution: true)
    let renderedPixel = try pixel(of: rendered, at: CGPoint(x: 30, y: 30)), renderedCorner = try pixel(of: rendered, at: CGPoint(x: 590, y: 390))
    let savedWebP = try CaptureActions.saveToFolder(document, settings: settings(.webp, sRGB: false, folder: "webp"))
    let savedData = try Data(contentsOf: savedWebP)
    let saved = try decoded(savedData)
    let savedPixel = try pixel(of: saved.image, at: CGPoint(x: 30, y: 30)), savedCorner = try pixel(of: saved.image, at: CGPoint(x: 590, y: 390))
    check(savedWebP.pathExtension == "webp" && WebPEncoder.isWebP(savedData) && saved.profile == nil
          && near(savedPixel, renderedPixel) && near(savedCorner, renderedCorner),
          "a capture saved as WebP shows its colors in sRGB and keeps its transparency (\(savedPixel), \(savedCorner) for \(renderedPixel), \(renderedCorner); rendered in \(rendered.colorSpace?.name.map { $0 as String } ?? "no space"))")
    let compressedWebP = try CaptureActions.saveToFolder(document, settings: settings(.webp, sRGB: false, compressing: true, folder: "webp-compressed"))
    check(waitUntil { ((try? Data(contentsOf: compressedWebP)).map { WebPEncoder.isWebP($0) && $0.count < savedData.count }) == true },
          "with automatic compression on, the saved WebP is made smaller and stays WebP")

    let plain = try ImageEncoder.data(from: rendered, format: .png)
    let savedPlain = try CaptureActions.saveToFolder(document, settings: settings(.png, sRGB: false, folder: "png"))
    check((try? Data(contentsOf: savedPlain)) == plain, "with Convert to sRGB off, a PNG is written as before")
    let savedSRGB = try CaptureActions.saveToFolder(document, settings: settings(.png, sRGB: true, folder: "png-srgb"))
    let savedPNG = try decoded(Data(contentsOf: savedSRGB))
    let convertedSaved = try pixel(of: savedPNG.image, at: CGPoint(x: 30, y: 30))
    check(savedPNG.image.colorSpace?.name == CGColorSpace.sRGB && near(convertedSaved, renderedPixel),
          "with it on, the PNG is in sRGB with the same colors (\(savedPNG.profile ?? "no profile"), \(convertedSaved) for \(renderedPixel))")
    let savedJPEG = try CaptureActions.saveToFolder(document, settings: settings(.jpeg, sRGB: true, folder: "jpeg-srgb"))
    check(try decoded(Data(contentsOf: savedJPEG)).image.colorSpace?.name == CGColorSpace.sRGB, "and so is a JPEG")

    // Dragged out of the quick overlay or History: the copy is converted, then compressed; History's file stays as it is.
    let store = TestEnv.store("webp-drag-\(UUID().uuidString)")
    try store.save(document)
    // History's file in P3, as on a Mac with a P3 display: a save draws in the display's colors, which are sRGB on
    // other Macs, and then there is nothing to convert.
    let history = store.fileURL(document.id)
    try ImageEncoder.data(from: p3, format: .png).write(to: history)
    let historyData = try Data(contentsOf: history)
    let historySpace = try decoded(historyData).image.colorSpace?.name.map { $0 as String } ?? "no space"
    let dragged = QuickDrag.deliverableURL(for: document.id, store: store, settings: settings(.png, sRGB: true, compressing: true, folder: "drag"))
    check(waitUntil { ((try? Data(contentsOf: dragged)).flatMap { try? decoded($0) })?.image.colorSpace?.name == CGColorSpace.sRGB }
          && waitUntil { ((try? Data(contentsOf: dragged))?.count ?? .max) < historyData.count },
          "a dragged capture's file is converted to sRGB, then compressed if that makes it smaller (History's is in \(historySpace))")
    if let draggedData = try? Data(contentsOf: dragged), let draggedImage = try? decoded(draggedData) {
        let draggedPixel = try pixel(of: draggedImage.image, at: CGPoint(x: 30, y: 30))
        check(near(draggedPixel, renderedPixel, by: 6) && ImageCompressor.resolution(draggedData) == ImageCompressor.resolution(historyData),
              "with the same colors and resolution (\(draggedPixel) for \(renderedPixel), \(ImageCompressor.resolution(draggedData)) dpi)")
    } else { check(false, "the dragged file reads") }
    check((try? Data(contentsOf: history)) == historyData, "History's own image isn't converted")
}

/// The chunks of a WebP file after its RIFF header: "VP8L", "VP8X", "ALPH", "ICCP"…
private func chunks(_ data: Data) -> [String] {
    let bytes = [UInt8](data)
    var names: [String] = [], offset = 12
    while offset + 8 <= bytes.count {
        names.append(String(decoding: bytes[offset..<offset + 4], as: UTF8.self))
        let size = Int(bytes[offset + 4]) | Int(bytes[offset + 5]) << 8 | Int(bytes[offset + 6]) << 16 | Int(bytes[offset + 7]) << 24
        offset += 8 + size + size % 2
    }
    return names
}

private func rgba(_ image: CGImage) -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return pixels
}

private func waitUntil(_ condition: () -> Bool) -> Bool {
    let deadline = Date() + 10
    while !condition(), Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    return condition()
}

/// 600 × 400 in `space`: a field of greens and blues with noise (so lossy and lossless differ), a transparent corner.
private func webpFixture(space: CGColorSpace) throws -> CGImage {
    let width = 600, height = 400
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CaptureError.imageUnavailable }
    var seed: UInt32 = 7
    for y in stride(from: 0, to: height, by: 4) {
        for x in stride(from: 0, to: width, by: 4) {
            seed = seed &* 1_103_515_245 &+ 12_345
            let noise = CGFloat(seed >> 24) / 255 * 0.2
            context.setFillColor(CGColor(colorSpace: space, components: [0.15 + noise, 0.55 + CGFloat(x) / CGFloat(width) * 0.3, 0.35 + CGFloat(y) / CGFloat(height) * 0.3, 1])!)
            context.fill(CGRect(x: x, y: y, width: 4, height: 4))
        }
    }
    // A flat square to sample, and a corner that's half transparent.
    context.setFillColor(CGColor(colorSpace: space, components: [0.2, 0.6, 0.3, 1])!)
    context.fill(CGRect(x: 10, y: height - 60, width: 50, height: 50))
    context.clear(CGRect(x: width - 40, y: 0, width: 40, height: 40))
    context.setFillColor(CGColor(colorSpace: space, components: [0.9, 0.2, 0.2, 0.5])!)
    context.fill(CGRect(x: width - 40, y: 0, width: 40, height: 40))
    guard let image = context.makeImage() else { throw CaptureError.imageUnavailable }
    return image
}

private func decoded(_ data: Data) throws -> (image: CGImage, type: String, profile: String?) {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CaptureError.imageUnavailable }
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    return (image, type as String, properties?[kCGImagePropertyProfileName] as? String)
}

/// The pixel at `point` (top-left origin), drawn into sRGB: red, green, blue, alpha (premultiplied).
private func pixel(of image: CGImage, at point: CGPoint) throws -> [Int] {
    var bytes = [UInt8](repeating: 0, count: 4)
    guard let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CaptureError.imageUnavailable }
    context.draw(image, in: CGRect(x: -point.x, y: point.y - CGFloat(image.height) + 1, width: CGFloat(image.width), height: CGFloat(image.height)))
    return bytes.map(Int.init)
}

private func near(_ a: [Int], _ b: [Int], by tolerance: Int = 2) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
}
