import Cocoa

/// Automatic image compression (libcaesium, linked in): real PNG and JPEG compression, lossless, fallbacks, the setting,
/// the thread it runs on, and the places an image leaves the app.
func runImageCompressionChecks() throws {
    func decoded(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
    func rgba(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixels
    }
    let screen = screenLikeImage(width: 1600, height: 1000)
    // A Retina capture's PNG says 144 dpi, which gives its point size.
    let retina = NSBitmapImageRep(cgImage: screen)
    retina.size = NSSize(width: screen.width / 2, height: screen.height / 2)
    let png = retina.representation(using: .png, properties: [:])!
    check(ImageCompressor.resolution(png) == 144, "the fixture says 144 dpi")
    // A Display P3 Retina PNG, to verify every PNG preset keeps the ICC color profile as well as every pixel and DPI.
    let p3Space = CGColorSpace(name: CGColorSpace.displayP3)!
    let p3Context = CGContext(data: nil, width: 400, height: 250, bitsPerComponent: 8, bytesPerRow: 0,
                              space: p3Space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    p3Context.draw(screen, in: CGRect(x: 0, y: 0, width: 400, height: 250))
    let p3Screen = p3Context.makeImage()!
    let p3Retina = NSBitmapImageRep(cgImage: p3Screen)
    p3Retina.size = NSSize(width: p3Screen.width / 2, height: p3Screen.height / 2)
    let p3PNG = p3Retina.representation(using: .png, properties: [:])!
    check(decoded(p3PNG)?.colorSpace?.name == CGColorSpace.displayP3 && ImageCompressor.resolution(p3PNG) == 144,
          "the P3 fixture carries its Display P3 profile and 144 dpi")
    let jpeg = try ImageEncoder.data(from: screen, format: .jpeg, quality: 0.95)
    let options = ImageCompression(quality: 80, lossless: false)

    // PNG: every preset is lossless — keeps every pixel, ICC profile and resolution, while shrinking the fixture.
    var start = CFAbsoluteTimeGetCurrent()
    let smallerPNG = ImageCompressor.compress(png, with: options)
    let pngTime = (CFAbsoluteTimeGetCurrent() - start) * 1000
    print(String(format: "TIMING: compress PNG 1600×1000 %.1f ms, %d → %d KB (%.1f%% smaller)", pngTime, png.count / 1024, smallerPNG.data.count / 1024, smallerPNG.saving * 100))
    check(smallerPNG.compressed && smallerPNG.data.count < png.count * 4 / 5,
          "a screenshot PNG gets smaller losslessly (\(png.count) → \(smallerPNG.data.count) bytes)")
    check(decoded(smallerPNG.data).map { $0.width == 1600 && $0.height == 1000 } == true, "the compressed PNG decodes at the same size")
    check(ImageCompressor.resolution(smallerPNG.data) == 144, "the compressed PNG keeps its Retina resolution (\(ImageCompressor.resolution(smallerPNG.data)) dpi)")
    check(smallerPNG.savingText == L("%d%% smaller", Int((smallerPNG.saving * 100).rounded())), "the saving reads as a percentage")
    let expectedRGBA = rgba(screen)
    let expectedP3RGBA = rgba(p3Screen)
    for preset in ImageCompression.presets {
        let out = ImageCompressor.compress(png, with: preset)
        let image = decoded(out.data)
        check(out.compressed && out.data.count < png.count
              && image.map { $0.width == 1600 && $0.height == 1000 && rgba($0) == expectedRGBA && $0.colorSpace?.name == screen.colorSpace?.name } == true
              && ImageCompressor.resolution(out.data) == 144,
              "PNG preset (quality \(preset.quality), lossless \(preset.lossless)) keeps every pixel, color space and 144 dpi (\(png.count) → \(out.data.count) bytes)")
        let p3Out = ImageCompressor.compress(p3PNG, with: preset)
        let p3Image = decoded(p3Out.data)
        check(p3Out.data.count <= p3PNG.count
              && p3Image.map { rgba($0) == expectedP3RGBA && $0.colorSpace?.name == CGColorSpace.displayP3 } == true
              && ImageCompressor.resolution(p3Out.data) == 144,
              "PNG preset (quality \(preset.quality), lossless \(preset.lossless)) keeps Display P3 ICC profile, pixels and 144 dpi")
    }

    // JPEG.
    start = CFAbsoluteTimeGetCurrent()
    let smallerJPEG = ImageCompressor.compress(jpeg, with: options)
    print(String(format: "TIMING: compress JPEG 1600×1000 %.1f ms, %d → %d KB", (CFAbsoluteTimeGetCurrent() - start) * 1000, jpeg.count / 1024, smallerJPEG.data.count / 1024))
    check(smallerJPEG.compressed && decoded(smallerJPEG.data).map { $0.width == 1600 && $0.height == 1000 } == true,
          "a JPEG gets smaller and decodes at the same size (\(jpeg.count) → \(smallerJPEG.data.count) bytes)")

    // Lossless preset: tighter PNG optimization, still every pixel the same.
    let lossless = ImageCompressor.compress(png, with: ImageCompression(quality: 80, lossless: true))
    check(lossless.compressed && lossless.data.count <= smallerPNG.data.count,
          "lossless preset optimizes PNG at least as tightly (\(png.count) → \(lossless.data.count) bytes)")
    if let image = decoded(lossless.data) { check(rgba(image) == expectedRGBA, "lossless compression keeps every pixel") }
    else { check(false, "the losslessly compressed PNG decodes") }

    // What can't be compressed comes back unchanged.
    let heic = try ImageEncoder.data(from: screen, format: .heic)
    check(ImageCompressor.compress(heic, with: options).data == heic, "HEIC passes through untouched")
    let garbage = Data(repeating: 0x89, count: 4_000)
    check(ImageCompressor.compress(garbage, with: options).data == garbage, "data that isn't an image passes through")
    var broken = png
    broken.replaceSubrange(200..<min(png.count, 4_000), with: Data(repeating: 0, count: min(png.count, 4_000) - 200))
    check(ImageCompressor.compress(broken, with: options).data == broken, "a PNG the library can't read is kept as it was")
    ImageCompressor.failsForTesting = true
    check(ImageCompressor.compress(png, with: options).data == png, "a failed compression keeps the original")
    ImageCompressor.failsForTesting = false
    // Already as small as it gets: the original stays when compressing doesn't help.
    let tiny = pngData(testImage(width: 8, height: 8))
    let tinyResult = ImageCompressor.compress(tiny, with: options)
    check(tinyResult.data.count <= tiny.count, "compression never makes a file bigger")

    // Off the main thread.
    var threads: [Bool] = []
    ImageCompressor.onCompressForTesting = { threads.append($0) }
    var outcome: ImageCompressor.Outcome?
    start = CFAbsoluteTimeGetCurrent()
    ImageCompressor.compress(png, with: options) { outcome = $0 }
    let handedOff = (CFAbsoluteTimeGetCurrent() - start) * 1000
    check(handedOff < 5, "asking for a compression returns at once (\(String(format: "%.1f", handedOff)) ms)")
    let deadline = Date(timeIntervalSinceNow: 20)
    while outcome == nil, Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    ImageCompressor.onCompressForTesting = nil
    check(outcome?.compressed == true && threads == [false], "compression runs off the main thread and reports on it")

    // A file compressed in place: same name, smaller, still a valid image.
    let folder = TestEnv.temporary.appendingPathComponent("compress-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("Capture.png")
    try png.write(to: file)
    let fileOutcome = ImageCompressor.compressFileNow(at: file, with: options)
    let written = try Data(contentsOf: file)
    check(fileOutcome?.compressed == true && written.count < png.count && decoded(written) != nil, "a saved file is compressed in place")
    check((try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["Capture.png"], "compressing a file in place leaves no temporary file")

    // The setting.
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotCompressionTests-" + UUID().uuidString)!)
    check(settings.compressesImages && settings.imageCompression == ImageCompression(quality: 80, lossless: false),
          "automatic compression is on by default, at quality 80, lossy")
    settings.compressesImages = false
    check(settings.imageCompression == nil, "turning it off stops compression")
    settings.compressesImages = true
    settings.compressionQuality = 60
    check(settings.imageCompression == ImageCompression(quality: 60, lossless: false), "turning it on gives the chosen quality")
    settings.defaults.set(500, forKey: "ENShot.CompressionQuality")
    check(settings.compressionQuality == 80, "an out-of-range quality reads as the default")

    try runCompressionHookChecks(png: png, screen: screen)
    runRealScreenshotCompression()

    // The app's Acknowledgements.txt (build-assets.sh) carries the licenses of everything linked in.
    let resources = FileManager.default.temporaryDirectory.appendingPathComponent("enshot-assets-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: resources) }
    let build = Process()
    build.executableURL = URL(fileURLWithPath: "/bin/zsh")
    build.arguments = [TestEnv.projectDirectory.appendingPathComponent("scripts/build-assets.sh").path, resources.path]
    try build.run()
    build.waitUntilExit()
    let notices = (try? String(contentsOf: resources.appendingPathComponent("Acknowledgements.txt"), encoding: .utf8)) ?? ""
    check(build.terminationStatus == 0
          && ["Sparkle", "libcaesium 0.21.2: Apache-2.0", "mozjpeg-sys", "oxipng", "libwebp-sys"].allSatisfy(notices.contains)
          && !notices.localizedCaseInsensitiveContains("imagequant")
          && !notices.contains("GNU GENERAL PUBLIC LICENSE"),
          "the app's acknowledgements list the bundled libraries with their licenses, without imagequant or GPL")
}

/// Real Retina screenshots of the app (marketing/screens) at the default setting: how much smaller they get, how long
/// it takes, and so how soon after a copy the smaller PNG is on the clipboard.
private func runRealScreenshotCompression() {
    let folder = TestEnv.projectDirectory.appendingPathComponent("marketing/screens/en/light")
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        print("NOTE: marketing/screens/en/light is not present; real-screenshot sizes were skipped")
        return
    }
    let options = ImageCompression(quality: ImageCompression.defaultQuality, lossless: false)
    for name in ["overlay-select", "home", "editor-beautify", "history"] {
        guard let png = try? Data(contentsOf: folder.appendingPathComponent(name + ".png")) else { check(false, "the \(name) screenshot is there"); continue }
        let start = CFAbsoluteTimeGetCurrent()
        let fast = ImageCompressor.compress(png, with: options)
        let fastTime = (CFAbsoluteTimeGetCurrent() - start) * 1000
        let losslessStart = CFAbsoluteTimeGetCurrent()
        let tighter = ImageCompressor.compress(png, with: ImageCompression(quality: options.quality, lossless: true))
        let tighterTime = (CFAbsoluteTimeGetCurrent() - losslessStart) * 1000
        print(String(format: "SIZE: %@ %d KB → %d KB (%.0f%% smaller) in %.0f ms; tighter %d KB (%.0f%%) in %.0f ms", name,
                     png.count / 1024, fast.data.count / 1024, fast.saving * 100, fastTime, tighter.data.count / 1024, tighter.saving * 100, tighterTime))
        check(fast.saving >= 0.15, "a real \(name) screenshot is at least 15% smaller at the default setting (\(Int((fast.saving * 100).rounded()))%)")
    }
}

/// Where images leave the app: saving after capture, exporting, copying, dragging, the pin's save and MCP files.
private func runCompressionHookChecks(png: Data, screen: CGImage) throws {
    func waitFor(_ condition: () -> Bool, timeout: TimeInterval = 20) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !condition(), Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
        return condition()
    }
    func wait(_ seconds: TimeInterval) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }
    func size(_ url: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0 }
    func settings(compressing: Bool, folder: URL) -> AppSettings {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotCompressionHooks-" + UUID().uuidString)!)
        settings.saveFolder = folder
        settings.imageFormat = .png
        settings.saveAtFullResolution = true
        settings.compressesImages = compressing
        return settings
    }
    let root = TestEnv.temporary.appendingPathComponent("compress-hooks-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let document = try CaptureDocument(image: screen, logicalSize: NSSize(width: 800, height: 500))
    let plainPNG = try ImageEncoder.data(from: ImageEncoder.exportImage(document, fullResolution: true), format: .png)
    let expectedPNG = ImageCompressor.compress(plainPNG, with: ImageCompression(quality: 80, lossless: false))
    check(expectedPNG.compressed && expectedPNG.data.count < plainPNG.count * 4 / 5,
          "lossless PNG compression shrinks the hook fixture (\(plainPNG.count) → \(expectedPNG.data.count) bytes)")

    // Save to the folder: untouched when off, compressed in place (same name) when on.
    let offFolder = root.appendingPathComponent("off", isDirectory: true), onFolder = root.appendingPathComponent("on", isDirectory: true)
    let savedOff = try CaptureActions.saveToFolder(document, settings: settings(compressing: false, folder: offFolder))
    wait(0.3)
    check((try? Data(contentsOf: savedOff)) == plainPNG, "with automatic compression off, a saved capture is written as before")
    let savedOn = try CaptureActions.saveToFolder(document, settings: settings(compressing: true, folder: onFolder))
    check(waitFor { size(savedOn) == expectedPNG.data.count }, "with it on, the saved capture is compressed under its name (\(size(savedOn)) bytes)")
    check((try? FileManager.default.contentsOfDirectory(atPath: onFolder.path)) == [savedOn.lastPathComponent], "the compressed save leaves one file")
    var result: Result<URL, Error>?
    CaptureActions.saveToFolder(document, settings: settings(compressing: true, folder: onFolder)) { result = $0 }
    if waitFor({ result != nil }), case .success(let url)? = result {
        check(waitFor { size(url) == expectedPNG.data.count }, "saving in the background compresses too")
    } else { check(false, "the background save finishes") }

    // The clipboard: the PNG at once, the smaller one when ready, on the same clipboard item.
    let shared = AppSettings.shared
    let wasOn = shared.compressesImages
    defer { shared.compressesImages = wasOn }
    shared.compressesImages = false
    try CaptureActions.copy(document)
    let board = NSPasteboard.general
    let plainCopy = board.data(forType: .png)
    wait(0.3)
    check(board.data(forType: .png) == plainCopy && plainCopy != nil, "with compression off, the clipboard keeps the PNG as it was")
    let expectedCopySize = plainCopy.map { ImageCompressor.compress($0, with: ImageCompression(quality: 80, lossless: false)).data.count } ?? 0
    check(expectedCopySize > 0 && expectedCopySize < (plainCopy?.count ?? 0) * 4 / 5,
          "lossless PNG compression shrinks the clipboard fixture (\(plainCopy?.count ?? 0) → \(expectedCopySize) bytes)")
    shared.compressesImages = true
    try CaptureActions.copy(document)
    let count = board.changeCount
    check(board.data(forType: .png)?.count == plainCopy?.count, "a copy is on the clipboard at once")
    check(waitFor { (board.data(forType: .png)?.count ?? .max) == expectedCopySize }, "the smaller PNG replaces it once compressed")
    check(board.changeCount == count, "replacing it doesn't count as a new copy (clipboard history keeps one entry)")
    try CaptureActions.copy(document)
    board.clearContents()
    board.setString("newer", forType: .string)
    wait(1)
    check(board.string(forType: .string) == "newer" && board.data(forType: .png) == nil, "something copied meanwhile isn't replaced")
    shared.compressesImages = wasOn

    // Dragging out of the quick panel or history: the named copy is compressed, the history file isn't.
    let store = TestEnv.store("compress-hooks")
    try store.save(document)
    let history = store.fileURL(document.id)
    let historySize = size(history)
    let expectedHistorySize = ImageCompressor.compress((try? Data(contentsOf: history)) ?? Data(), with: ImageCompression(quality: 80, lossless: false)).data.count
    let dragged = QuickDrag.deliverableURL(for: document.id, store: store, settings: settings(compressing: true, folder: onFolder))
    check(dragged != history && expectedHistorySize < historySize * 4 / 5 && waitFor { size(dragged) == expectedHistorySize },
          "a dragged capture's file is compressed")
    check(size(history) == historySize, "history's own image isn't recompressed")
    let undragged = QuickDrag.deliverableURL(for: document.id, store: store, settings: settings(compressing: false, folder: onFolder))
    wait(0.3)
    check(size(undragged) == historySize, "with compression off, the dragged file is history's PNG")

    // Exporting from history, and the command line's output file.
    let exportFolder = root.appendingPathComponent("export", isDirectory: true)
    let entry = store.entry(document.id)!
    let exportedOn = try LibraryViewController.exportImages([(store.fileURL(entry.id), entry)], to: exportFolder, format: .png, template: "{title}",
                                                            compression: ImageCompression(quality: 80, lossless: false))
    let exportedOff = try LibraryViewController.exportImages([(store.fileURL(entry.id), entry)], to: exportFolder, format: .png, template: "{title}")
    check(exportedOn.count == 1 && size(exportedOn[0]) < size(exportedOff[0]) * 4 / 5, "exported images are compressed when it's on")
    let cliOn = root.appendingPathComponent("cli-on.png"), cliOff = root.appendingPathComponent("cli-off.png")
    try MCPToolbox.write(screen, to: cliOn.path, format: .png, compression: ImageCompression(quality: 80, lossless: false))
    try MCPToolbox.write(screen, to: cliOff.path, format: .png)
    check(size(cliOn) < size(cliOff) * 4 / 5, "the command line's output file is compressed when it's on")
    _ = png
}
