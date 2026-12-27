import Cocoa

/// Exercise the same selection and paint path used by the guide's Previous/Next controls.
func runTutorialPerformanceChecks() throws {
    let size = NSSize(width: 1920, height: 1080)
    let pixelsWide = 3840, pixelsHigh = 2160
    let texture = testImage(width: pixelsWide, height: pixelsHigh)
    let screenshots = (0..<2).map { index -> Data in
        let context = CGContext(data: nil, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(texture, in: CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh))
        context.setFillColor(index == 0 ? NSColor.red.cgColor : NSColor.blue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        return pngData(context.makeImage()!)
    }
    var guide = TutorialDocument()
    guide.steps = (0..<screenshots.count).map {
        TutorialStep(sequence: $0, title: "Performance step \($0 + 1)", imagePNG: screenshots[$0], logicalSize: size,
                     clickPoint: NSPoint(x: 200 + $0 * 100, y: 200), isRightClick: false)
    }
    let editor = TutorialEditorWindow(guide: guide)
    editor.saveDirectory = TestEnv.temporary.appendingPathComponent("tutorial-performance", isDirectory: true)
    let window = editor.window!, content = window.contentView!
    window.setContentSize(NSSize(width: 1120, height: 720))
    window.makeKeyAndOrderFront(nil)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    content.layoutSubtreeIfNeeded(); content.displayIfNeeded()
    var painted = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
    let canvas = content.descendant("tutorial.canvas", as: TutorialStepCanvas.self)!
    func paint() { content.layoutSubtreeIfNeeded(); content.cacheDisplay(in: content.bounds, to: painted) }
    func isPicture(red: Bool) -> Bool {
        let rect = canvas.imageRect
        let point = canvas.convert(NSPoint(x: rect.minX + rect.width * 0.03, y: rect.minY + rect.height * 0.04), to: content)
        let pixelX = Int(point.x / content.bounds.width * CGFloat(painted.pixelsWide))
        let pixelY = Int((content.isFlipped ? point.y : content.bounds.height - point.y) / content.bounds.height * CGFloat(painted.pixelsHigh))
        guard let color = painted.colorAt(x: pixelX, y: pixelY)?.usingColorSpace(.sRGB) else { return false }
        return red ? color.redComponent > 0.8 && color.blueComponent < 0.2 : color.blueComponent > 0.8 && color.redComponent < 0.2
    }
    func finishPreview() {
        let wasLoading = !canvas.isPreviewReadyForDiagnostics
        let deadline = Date(timeIntervalSinceNow: 3)
        while !canvas.isPreviewReadyForDiagnostics && Date() < deadline {
            paint()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001))
        }
        check(canvas.isPreviewReadyForDiagnostics, "selected guide preview finishes decoding")
        if wasLoading { paint() }
    }
    finishPreview()
    defer { window.orderOut(nil) }

    var samples: [Double] = []
    var selectionSamples: [Double] = [], paintSamples: [Double] = []
    var responseSamples: [Double] = []
    var correctPictures = true
    for index in 0..<18 {
        let elapsed: Double = autoreleasepool {
            let start = CFAbsoluteTimeGetCurrent()
            editor.select((index + 1) % guide.steps.count)
            let selectedAt = CFAbsoluteTimeGetCurrent()
            paint()
            responseSamples.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            finishPreview()
            let finishedAt = CFAbsoluteTimeGetCurrent()
            selectionSamples.append((selectedAt - start) * 1000)
            paintSamples.append((finishedAt - selectedAt) * 1000)
            return (finishedAt - start) * 1000
        }
        samples.append(elapsed)
        let isRed = (index + 1) % guide.steps.count == 0
        correctPictures = correctPictures && isPicture(red: isRed)
    }
    let warm = Array(samples.dropFirst(2)).sorted()
    let median = warm[warm.count / 2], p95 = warm[Int(Double(warm.count - 1) * 0.95)]
    var report: [String: Any] = ["host": ProcessInfo.processInfo.hostName, "pixelWidth": pixelsWide, "pixelHeight": pixelsHigh,
                               "windowWidth": content.bounds.width, "windowHeight": content.bounds.height,
                               "canvasWidth": canvas.bounds.width, "imageWidth": canvas.imageRect.width,
                               "samplesMS": samples, "selectionMS": selectionSamples, "paintMS": paintSamples, "responseMS": responseSamples,
                               "medianMS": median, "p95MS": p95]
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        .write(to: TestEnv.output.appendingPathComponent("tutorial-switch-performance.json"), options: .atomic)
    print(String(format: "Guide step switch: median %.2f ms, p95 %.2f ms", median, p95))
    check(correctPictures, "every painted guide step contains its own screenshot, including the first uncached switch")
    check(responseSamples.max()! < 50, "switching uncached 4K steps keeps main-thread response below 50 ms")
    check(p95 < 100, "revisiting 4K guide steps paints within 100 ms (p95 \(String(format: "%.2f", p95)) ms)")

    canvas.nearbySteps = []
    var first = guide.steps[0]; first.id = UUID()
    canvas.step = first; paint()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
    var replacement = first; replacement.imagePNG = screenshots[1]
    canvas.step = replacement; paint()
    check(!canvas.isPreviewReadyForDiagnostics && !isPicture(red: true), "a changed screenshot clears old pixels while its replacement decodes")
    finishPreview()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15)); paint()
    check(isPicture(red: false), "a cancelled older decode cannot overwrite the latest step screenshot")
    canvas.step = first; paint(); finishPreview()
    check(isPicture(red: true), "restoring the earlier PNG for the same step id restores its matching cached image")

    let oldWidth = canvas.previewPixelSizeForDiagnostics!.width
    window.setContentSize(NSSize(width: 1500, height: 900))
    content.layoutSubtreeIfNeeded()
    painted = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
    paint()
    check(canvas.isPreviewReadyForDiagnostics, "resizing keeps the current screenshot visible while preparing a sharper preview")
    let resizeDeadline = Date(timeIntervalSinceNow: 3)
    while (canvas.previewPixelSizeForDiagnostics?.width ?? 0) <= oldWidth && Date() < resizeDeadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001)); paint()
    }
    let resizedWidth = canvas.previewPixelSizeForDiagnostics?.width ?? 0
    check(resizedWidth > oldWidth && isPicture(red: true),
          "a larger guide window receives a higher-resolution preview of the same screenshot (\(oldWidth) → \(resizedWidth) pixels)")

    var many = TutorialDocument()
    many.steps = (0..<30).map {
        TutorialStep(sequence: $0, title: "Step \($0 + 1)", imagePNG: screenshots[$0 % 2], logicalSize: size,
                     clickPoint: NSPoint(x: 200, y: 200), isRightClick: false)
    }
    let manyEditor = TutorialEditorWindow(guide: many), manyWindow = manyEditor.window!
    manyWindow.setContentSize(NSSize(width: 1120, height: 720))
    manyWindow.makeKeyAndOrderFront(nil)
    defer { manyWindow.orderOut(nil) }
    let manyContent = manyWindow.contentView!
    manyContent.layoutSubtreeIfNeeded()
    let manyBitmap = manyContent.bitmapImageRepForCachingDisplay(in: manyContent.bounds)!
    manyContent.cacheDisplay(in: manyContent.bounds, to: manyBitmap)
    let jumpStart = CFAbsoluteTimeGetCurrent()
    manyEditor.select(29)
    manyContent.layoutSubtreeIfNeeded(); manyContent.cacheDisplay(in: manyContent.bounds, to: manyBitmap)
    let jumpMS = (CFAbsoluteTimeGetCurrent() - jumpStart) * 1000
    report["newRowJumpResponseMS"] = jumpMS; report["manyStepCount"] = many.steps.count
    let manyCanvas = manyContent.descendant("tutorial.canvas", as: TutorialStepCanvas.self)!
    let manyDeadline = Date(timeIntervalSinceNow: 3)
    while !manyCanvas.isPreviewReadyForDiagnostics && Date() < manyDeadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001))
        manyContent.cacheDisplay(in: manyContent.bounds, to: manyBitmap)
    }
    manyContent.cacheDisplay(in: manyContent.bounds, to: manyBitmap)
    report["newRowPictureVisibleMS"] = (CFAbsoluteTimeGetCurrent() - jumpStart) * 1000
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        .write(to: TestEnv.output.appendingPathComponent("tutorial-switch-performance.json"), options: .atomic)
    print(String(format: "Guide jump to an unseen row: %.2f ms", jumpMS))
    check(jumpMS < 50, "jumping to an unseen 4K step keeps the sidebar and controls responsive")
    let manyRect = manyCanvas.imageRect
    let manyPoint = manyCanvas.convert(NSPoint(x: manyRect.minX + manyRect.width * 0.03, y: manyRect.minY + manyRect.height * 0.04), to: manyContent)
    let manyColor = manyBitmap.colorAt(x: Int(manyPoint.x / manyContent.bounds.width * CGFloat(manyBitmap.pixelsWide)),
                                      y: Int((manyContent.bounds.height - manyPoint.y) / manyContent.bounds.height * CGFloat(manyBitmap.pixelsHigh)))?.usingColorSpace(.sRGB)
    check(manyCanvas.step?.id == many.steps[29].id && manyCanvas.isPreviewReadyForDiagnostics &&
          manyColor.map { $0.blueComponent > 0.8 && $0.redComponent < 0.2 } == true,
          "jumping past unseen sidebar rows finishes with the selected step's actual screenshot")
}
