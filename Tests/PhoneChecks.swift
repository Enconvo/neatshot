import Cocoa
import AVFoundation
import Carbon

/// A phone screen for the checks: a generic app page (no product artwork) at an iPhone's resolution.
func phoneScreenImage(width: Int = 1206, height: Int = 2622) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(min(width, height)) / 306
    let graphics = NSGraphicsContext(cgContext: context, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    let size = CGSize(width: width, height: height)
    NSGradient(colors: [NSColor(hex: 0xFDF6EC), NSColor(hex: 0xF3E5D3)])!.draw(in: NSRect(origin: .zero, size: size), angle: -80)
    func top(_ y: CGFloat, _ h: CGFloat) -> CGFloat { size.height - (y + h) * scale }
    let ink = NSColor(hex: 0x2A2420)
    ("9:41" as NSString).draw(at: NSPoint(x: 22 * scale, y: top(14, 16)), withAttributes: [.font: NSFont.systemFont(ofSize: 13 * scale, weight: .semibold), .foregroundColor: ink])
    ("Today" as NSString).draw(at: NSPoint(x: 18 * scale, y: top(54, 30)), withAttributes: [.font: NSFont.systemFont(ofSize: 24 * scale, weight: .heavy), .foregroundColor: ink])
    let hero = NSRect(x: 18 * scale, y: top(96, 120), width: size.width - 36 * scale, height: 120 * scale)
    NSGradient(colors: [NSColor(hex: 0xFF8A5B), NSColor(hex: 0xFF5E7E)])!.draw(in: NSBezierPath(roundedRect: hero, xRadius: 16 * scale, yRadius: 16 * scale), angle: -45)
    NSColor.white.setFill()
    let half = (size.width - 46 * scale) / 2
    NSBezierPath(roundedRect: NSRect(x: 18 * scale, y: top(228, 86), width: half, height: 86 * scale), xRadius: 14 * scale, yRadius: 14 * scale).fill()
    NSBezierPath(roundedRect: NSRect(x: 28 * scale + half, y: top(228, 86), width: half, height: 86 * scale), xRadius: 14 * scale, yRadius: 14 * scale).fill()
    for (y, fraction, alpha) in [(326.0, 0.7, 0.15), (350.0, 0.85, 0.10), (372.0, 0.6, 0.10)] as [(CGFloat, CGFloat, CGFloat)] {
        ink.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: NSRect(x: 18 * scale, y: top(y, 10), width: (size.width - 36 * scale) * fraction, height: 10 * scale), xRadius: 5 * scale, yRadius: 5 * scale).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()!
}

/// A phone for the checks: plugged and unplugged on demand, showing a still image, and sending frames and silent
/// audio in real time while something records.
final class FakePhoneSource: PhoneSource {
    var devices: [PhoneDevice] = []
    var onDevicesChanged: (() -> Void)?
    var onVideoSizeChanged: (() -> Void)?
    var onError: ((PhoneError) -> Void)?
    private(set) var videoSize: CGSize = .zero
    var hasAudio = true
    /// A phone that sends nothing (locked mid-recording).
    var sendsSamples: Bool { get { lock.withLock { sending } } set { lock.withLock { sending = newValue } } }
    private var sending = true
    let previewLayer = CALayer()
    /// What `start` answers.
    var startResult: PhoneError?
    private(set) var started: PhoneDevice?
    private(set) var startCount = 0
    private(set) var frameRequests = 0
    private(set) var portrait: CGImage
    private(set) var landscape: CGImage
    private var image: CGImage
    private var pixels: CVPixelBuffer?
    private let queue = DispatchQueue(label: "phone.fake.samples")
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    private var handler: PhoneSampleHandler?
    private(set) var framesSent = 0
    private(set) var audioSent = 0

    init(image: CGImage = phoneScreenImage()) {
        portrait = image
        landscape = phoneScreenImage(width: image.height, height: image.width)
        self.image = image
        previewLayer.contentsGravity = .resizeAspect
    }

    static let iPhone = PhoneDevice(id: "fake-iphone", name: "iPhone", kind: .iPhone)

    func plug(_ device: PhoneDevice = FakePhoneSource.iPhone) {
        devices.append(device)
        onDevicesChanged?()
    }
    func unplug() {
        devices.removeAll()
        stop()
        onDevicesChanged?()
    }
    func fail(_ error: PhoneError) { onError?(error) }

    /// Turns the phone: its frames swap width and height.
    func rotate() {
        lock.withLock { image = image.width < image.height ? landscape : portrait }
        previewLayer.contents = image
        videoSize = CGSize(width: image.width, height: image.height)
        onVideoSizeChanged?()
    }

    func start(_ device: PhoneDevice, completion: @escaping (PhoneError?) -> Void) {
        startCount += 1
        if let startResult { completion(startResult); return }
        started = device
        previewLayer.contents = image
        // Like a real iPhone: its format says 0 × 0 until the first frame gives the size.
        videoSize = .zero
        completion(nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.started == device else { return }
            self.videoSize = CGSize(width: self.image.width, height: self.image.height)
            if let index = self.devices.firstIndex(where: { $0.id == device.id }) { self.devices[index].pixelSize = self.videoSize; self.onDevicesChanged?() }
            self.onVideoSizeChanged?()
        }
    }

    func stop() {
        started = nil
        previewLayer.contents = nil
        videoSize = .zero
        samples = nil
    }

    func captureFrame(completion: @escaping (CGImage?) -> Void) {
        frameRequests += 1
        let image = started == nil ? nil : self.image
        DispatchQueue.main.async { completion(image) }
    }

    var samples: PhoneSampleHandler? {
        get { lock.withLock { handler } }
        set {
            lock.withLock { handler = newValue }
            if newValue == nil { timer?.cancel(); timer = nil } else if timer == nil { startPumping() }
        }
    }
    var isPumping: Bool { timer != nil }

    private func startPumping() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        // 30 frames a second, and 48 kHz audio in 1,600-frame packets alongside each.
        timer.schedule(deadline: .now(), repeating: 1.0 / 30)
        timer.setEventHandler { [weak self] in self?.pump() }
        self.timer = timer
        timer.resume()
    }

    private func pump() {
        guard let handler = lock.withLock({ sending ? self.handler : nil }) else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let image = lock.withLock { self.image }
        if pixels.map({ CVPixelBufferGetWidth($0) != image.width }) ?? true { pixels = Self.pixelBuffer(image) }
        if let pixels, let video = Self.videoSample(pixels, at: now) {
            handler.phoneVideo(video)
            framesSent += 1
        }
        if hasAudio, let audio = Self.silentAudio(at: now, frames: 1600) {
            handler.phoneAudio(audio)
            audioSent += 1
        }
    }

    static func pixelBuffer(_ image: CGImage) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    static func videoSample(_ pixels: CVPixelBuffer, at time: CMTime) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }

    static func silentAudio(at time: CMTime, frames: Int) -> CMSampleBuffer? {
        var description = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                                      mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                                      mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2,
                                                      mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                       extensions: nil, formatDescriptionOut: &format)
        let length = frames * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let format, let block else { return nil }
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
                                                             presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &sample)
        return sample
    }
}

private func runLoop(until condition: () -> Bool, timeout: TimeInterval = 10) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition(), Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    return condition()
}

private func wait(_ seconds: TimeInterval) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }

private func makeController(_ source: PhoneSource, settings: AppSettings, store: CaptureStore) -> PhoneCaptureWindowController {
    let controller = PhoneCaptureWindowController(source: source, settings: settings)
    controller.library = store
    controller.deliverScreenshot = { _ in }
    controller.deliverRecording = { _, _ in }
    return controller
}

private func phoneSettings() -> AppSettings {
    let settings = AppSettings(defaults: UserDefaults(suiteName: "ENShotPhoneTests-" + UUID().uuidString)!)
    return settings
}

/// Phone capture: the window's states, screenshots at the phone's resolution with and without a frame, recording
/// (pauses, turning, unplugging), errors, the entry points and the board's snapshots.
func runPhoneChecks() throws {
    RecordingMotion.reduceMotionForTesting = false
    defer { RecordingMotion.reduceMotionForTesting = nil }
    let store = TestEnv.store("phone")
    try runPhoneBezelChecks()
    try runPhoneWindowChecks(store: store)
    try runPhoneScreenshotChecks(store: store)
    try runPhoneRecordingChecks(store: store)
    try runPhoneErrorChecks(store: store)
    runPhoneEntryChecks()
    try runPhoneSnapshots(store: store)
    try runPhoneCompactChecks(store: store)
    try runPhoneCompactSnapshots(store: store)
    try runPhoneAndroidChecks()
    try runPhoneDevicePathChecks(store: store)
}

private func runPhoneBezelChecks() throws {
    let screen = phoneScreenImage()
    guard let framed = PhoneBezel.compose(screen, color: PhoneFrameColor.graphite.color, kind: .iPhone), let raster = TestRaster(framed),
          let source = TestRaster(screen) else { check(false, "the device frame is composed"); return }
    let bezel = PhoneBezel.width(CGSize(width: screen.width, height: screen.height))
    check(framed.width == screen.width + Int(bezel) * 2 && framed.height == screen.height + Int(bezel) * 2,
          "the framed screenshot is the full-resolution screen plus the frame on each side (\(framed.width) × \(framed.height))")
    check(framed.alphaInfo != .none && framed.alphaInfo != .noneSkipLast && framed.alphaInfo != .noneSkipFirst, "the framed screenshot keeps an alpha channel")
    check((raster.colorAt(x: 2, y: 2)?.alphaComponent ?? 1) == 0, "the frame's rounded corners are transparent")
    check((raster.colorAt(x: framed.width - 3, y: framed.height - 3)?.alphaComponent ?? 1) == 0, "every corner is transparent")
    let edge = raster.colorAt(x: Int(bezel) / 2, y: framed.height / 2)
    check(edge.map { abs($0.redComponent - 0x1C / 255.0) < 0.06 && $0.alphaComponent == 1 } ?? false, "the frame is drawn in the chosen color")
    let center = raster.colorAt(x: framed.width / 2, y: framed.height / 2), original = source.colorAt(x: screen.width / 2, y: screen.height / 2)
    check(center != nil && original != nil && abs(center!.redComponent - original!.redComponent) < 0.02 && abs(center!.blueComponent - original!.blueComponent) < 0.02,
          "the screen is drawn 1:1 inside the frame")
    let silver = PhoneBezel.compose(screen, color: PhoneFrameColor.silver.color, kind: .iPhone).flatMap(TestRaster.init)
    check(silver?.colorAt(x: Int(bezel) / 2, y: framed.height / 2).map { $0.redComponent > 0.8 } ?? false, "a light frame color is used")
    let android = PhoneBezel.screenRadius(CGSize(width: 1080, height: 2424), kind: .android)
    check(android < PhoneBezel.screenRadius(CGSize(width: 1080, height: 2424), kind: .iPhone), "Android screens have smaller corners than iPhones")

    // The same frame around a video's picture, wherever it is drawn (the video editor's device frame).
    let video = CGRect(x: 40, y: 30, width: 1206, height: 2622)
    let shape = PhoneBezel.shape(around: video, kind: .iPhone), videoBezel = PhoneBezel.width(video.size)
    check(shape.outerRect == video.insetBy(dx: -videoBezel, dy: -videoBezel) && shape.outer.boundingBox == shape.outerRect
          && shape.screen.boundingBox == video && shape.edgeWidth >= 1
          && shape.outer.contains(CGPoint(x: video.minX - videoBezel / 2, y: video.midY)) && !shape.screen.contains(CGPoint(x: video.minX - videoBezel / 2, y: video.midY))
          && !shape.screen.contains(CGPoint(x: video.minX + 1, y: video.minY + 1)) && shape.screen.contains(CGPoint(x: video.midX, y: video.midY)),
          "the device frame's shapes go around any picture: the frame outside it, the screen's rounded corners inside")
    let device = RecordingEvents.Device(.android, frame: .gold)
    check(device == .init(kind: .android, frameColor: .gold) && device.phoneKind == .android && device.color == PhoneFrameColor.gold.color
          && RecordingEvents.Device(.iPad, frame: .silver).phoneKind == .iPad,
          "a recording's phone is kept as its kind and frame color")
    let mac = RecordingEvents.Source(kind: .display, frame: .init(x: 0, y: 0, width: 10, height: 10), scale: 1, videoSize: .init(width: 10, height: 10),
                                     displayID: 1, windowID: nil, app: nil)
    let written = try JSONEncoder().encode(mac)
    check(!String(decoding: written, as: UTF8.self).contains("device") && (try? JSONDecoder().decode(RecordingEvents.Source.self, from: written))?.device == nil,
          "a Mac recording's events have no phone, as before")
}

private func runPhoneWindowChecks(store: CaptureStore) throws {
    let settings = phoneSettings()
    let source = FakePhoneSource()
    func open() -> (PhoneCaptureWindowController, Double) {
        let opened = CFAbsoluteTimeGetCurrent()
        let controller = makeController(source, settings: settings, store: store)
        controller.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        controller.showWindow(nil)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        controller.window?.displayIfNeeded()
        return (controller, (CFAbsoluteTimeGetCurrent() - opened) * 1000)
    }
    // The first window of the process pays for AppKit's own start-up (fonts, symbol images); the app has paid it.
    let (cold, coldTime) = open()
    cold.close()
    let (controller, openTime) = open()
    print("phone window open: cold \(Int(coldTime)) ms, warm \(Int(openTime)) ms")
    check(openTime < 100, "the phone window opens in under 100 ms (\(Int(openTime)) ms)")
    defer { controller.close() }

    check(controller.state == .empty, "with no phone the window waits for one")
    check(controller.pickerTitleForTesting == L("No device") && controller.subtitleForTesting == L("Waiting for a phone…"), "the picker says no device is connected")
    check(!controller.emptyViewForTesting.isHidden, "the connect steps are shown")
    let buttons = controller.buttonsForTesting
    check(!buttons.screenshot.isEnabled && !buttons.record.isEnabled && buttons.pause.isHidden, "Screenshot and Record wait for a phone")
    check(!source.isPumping && source.frameRequests == 0, "an empty window asks the source for nothing")

    source.plug()
    check(controller.state == .live && source.started == FakePhoneSource.iPhone, "plugging a phone in shows it right away")
    // A real iPhone's format says 0 × 0 until its first frame: the size isn't shown before then.
    check(controller.subtitleForTesting == L("USB"), "before the first frame the subtitle gives only the connection (\(controller.subtitleForTesting))")
    check(runLoop(until: { controller.subtitleForTesting == L("%@ · %@", "1206 × 2622", L("USB")) }, timeout: 2),
          "the subtitle gives the phone's resolution and connection once the first frame arrives")
    check(controller.emptyViewForTesting.isHidden && !controller.screenViewForTesting.isHidden, "the live screen replaces the connect steps")
    check(buttons.screenshot.isEnabled && buttons.record.isEnabled, "Screenshot and Record are ready")
    wait(0.2)
    check(!source.isPumping && source.frameRequests == 0, "while only previewing, no frames reach the app (the preview layer shows them)")
    let screen = controller.screenViewForTesting
    check(abs(screen.frame.width / screen.frame.height - (1206 + 2 * 1206 * 12 / 306) / (2622 + 2 * 1206 * 12 / 306)) < 0.01,
          "the phone keeps its screen's shape, aspect-fit (\(screen.frame.size))")
    let stageHeight = controller.window!.contentView!.bounds.height - PhoneStyle.titleBarHeight - PhoneStyle.bottomBarHeight
    check(screen.frame.height <= stageHeight && screen.frame.height > stageHeight - 60, "the phone fills the height of the window")
    check(screen.framed, "the device frame is on by default")

    // Turning the phone turns the picture.
    source.rotate()
    check(screen.frame.width > screen.frame.height, "turning the phone shows it landscape")
    check(controller.subtitleForTesting.hasPrefix("2622 × 1206"), "the subtitle follows the turn")
    source.rotate()

    // Hover and press motion, and Reduce Motion.
    buttons.screenshot.setHoveringForTesting(true)
    check(buttons.screenshot.isHoveringForTesting && buttons.screenshot.layer?.animation(forKey: "transition") != nil, "hovering a bar button cross-fades it")
    buttons.screenshot.setHoveringForTesting(false)

    // The settings popover.
    controller.showSettingsForTesting()
    let panel = controller.settingsPanelForTesting
    check(!panel.isHidden && panel.frame.maxX <= controller.window!.contentView!.bounds.width - 13, "the settings popover opens at the top right")
    check(panel.frameRowForTesting.isOn && panel.audioRowForTesting.isOn && !panel.gifForTesting.isOn, "the popover shows the defaults: frame on, phone audio on, MP4")
    check(panel.microphoneTitleForTesting.hasPrefix(L("Off [microphone]")), "the Mac microphone is off by default")
    panel.frameRowForTesting.performClick(nil)
    check(!settings.phoneDeviceFrame && !screen.framed, "turning the frame off updates the preview")
    check(panel.swatchesForTesting.allSatisfy { !$0.isEnabled }, "frame colors wait for the frame")
    panel.frameRowForTesting.performClick(nil)
    panel.swatchesForTesting[1].performClick(nil)
    check(settings.phoneFrameColor == .silver && screen.frameColor == PhoneFrameColor.silver.color, "choosing a frame color repaints the frame")
    settings.phoneFrameColor = .graphite
    panel.gifForTesting.performClick(nil)
    check(settings.phoneRecordsGIF, "GIF can be chosen")
    settings.phoneRecordsGIF = false
    panel.audioRowForTesting.performClick(nil)
    check(!settings.phoneAudio, "phone audio can be turned off")
    settings.phoneAudio = true
    let escape = keyEvent("\u{1b}", code: 53, window: controller.window!)
    check(controller.handleKeyForTesting(escape) && panel.isHidden, "Escape closes the settings popover")

    // Unplugging goes back to the connect steps.
    source.unplug()
    check(controller.state == .empty && !controller.emptyViewForTesting.isHidden, "unplugging the phone shows the connect steps again")
    source.plug()
    check(controller.state == .live, "plugging back in shows the phone again")
}

private func runPhoneScreenshotChecks(store: CaptureStore) throws {
    let settings = phoneSettings()
    let source = FakePhoneSource()
    source.plug()
    let controller = makeController(source, settings: settings, store: store)
    controller.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    controller.showWindow(nil)
    defer { controller.close() }
    var delivered: [CaptureDocument] = []
    controller.deliverScreenshot = { delivered.append($0) }

    let command = keyEvent("s", code: 1, window: controller.window!, modifiers: .command)
    check(controller.handleKeyForTesting(command), "⌘S takes a screenshot")
    check(runLoop(until: { delivered.count == 1 }), "the screenshot reaches the capture pipeline")
    check(source.frameRequests == 1, "a screenshot asks for exactly one frame")
    check(controller.screenViewForTesting.flashesForTesting == 1, "the screen flashes")
    check(!controller.thumbnailForTesting.isHidden, "the screenshot card appears")
    func pixelSize(_ document: CaptureDocument) -> CGSize {
        document.baseCGImage.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
    }
    if let document = delivered.first {
        let bezel = Int(PhoneBezel.width(CGSize(width: 1206, height: 2622)))
        check(pixelSize(document) == CGSize(width: 1206 + bezel * 2, height: 2622 + bezel * 2), "a framed screenshot is the phone's full resolution plus the frame (\(pixelSize(document)))")
        check(document.logicalSize == NSSize(width: CGFloat(1206 + bezel * 2) / 3, height: CGFloat(2622 + bezel * 2) / 3), "a phone screenshot is shown at 3x")
        check(document.kind == .fullscreen && document.sourceApp == "iPhone" && document.title == "iPhone", "the screenshot is named after the phone")
    }

    settings.phoneDeviceFrame = false
    controller.takeScreenshot()
    check(runLoop(until: { delivered.count == 2 }), "a second screenshot is delivered")
    if delivered.count == 2 {
        check(pixelSize(delivered[1]) == CGSize(width: 1206, height: 2622), "without the frame, the screenshot is exactly the phone's pixels")
        let pixels = try delivered[1].renderedCGImage()
        let raster = TestRaster(pixels), expected = TestRaster(source.portrait)
        let a = raster?.colorAt(x: 600, y: 1300), b = expected?.colorAt(x: 600, y: 1300)
        check(a != nil && b != nil && abs(a!.redComponent - b!.redComponent) < 0.01 && abs(a!.greenComponent - b!.greenComponent) < 0.01,
              "the screenshot is the frame's pixels, not the scaled preview")
    }

    // The real pipeline: history gets the full-resolution PNG.
    let quiet = phoneSettings()
    quiet.showQuickOverlay = false
    quiet.copyAfterCapture = false
    controller.deliverScreenshot = { document in _ = CaptureActions.deliver(document, store: store, settings: quiet) }
    let before = (try store.entries()).count
    controller.takeScreenshot()
    check(runLoop(until: { ((try? store.entries())?.count ?? 0) == before + 1 }), "the screenshot is added to history")
    if let entry = try store.entries().first {
        check(entry.pixelWidth == 1206 && entry.pixelHeight == 2622, "history keeps the phone's resolution")
    }

    RecordingMotion.reduceMotionForTesting = true
    controller.deliverScreenshot = { delivered.append($0) }
    controller.takeScreenshot()
    check(runLoop(until: { delivered.count == 3 }), "screenshots work with Reduce Motion")
    RecordingMotion.reduceMotionForTesting = false

    source.unplug()
    controller.takeScreenshot()
    check(source.frameRequests == 4, "without a phone, Screenshot does nothing")
}

private func videoTracks(_ url: URL) -> (duration: Double, size: CGSize, audio: Int)? {
    let asset = AVURLAsset(url: url)
    let semaphore = DispatchSemaphore(value: 0)
    var result: (Double, CGSize, Int)?
    Task {
        let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        let video = try? await asset.loadTracks(withMediaType: .video).first
        let size = (try? await video?.load(.naturalSize)) ?? .zero
        let audio = (try? await asset.loadTracks(withMediaType: .audio).count) ?? 0
        result = (duration, size, audio)
        semaphore.signal()
    }
    while semaphore.wait(timeout: .now()) == .timedOut { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    return result
}

private func runPhoneRecordingChecks(store: CaptureStore) throws {
    let settings = phoneSettings()
    let source = FakePhoneSource()
    source.plug()
    let controller = makeController(source, settings: settings, store: store)
    controller.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    controller.showWindow(nil)
    defer { controller.close() }
    var finished: [Result<CaptureEntry, Error>] = []
    var deliveredEntries: [CaptureEntry] = []
    controller.onRecordingFinished = { finished.append($0) }
    controller.deliverRecording = { entry, _ in deliveredEntries.append(entry) }
    let buttons = controller.buttonsForTesting

    // With a default look, which a framed recording starts on, as the editor first opens it.
    settings.defaultVideoLook = VideoLook.presets[1].look
    // ⌘R records; pause, turn the phone and stop.
    check(controller.handleKeyForTesting(keyEvent("r", code: 15, window: controller.window!, modifiers: .command)), "⌘R starts recording")
    check(controller.recorder != nil && source.isPumping, "recording asks the phone for its frames and sound")
    check(controller.isTimerShownForTesting && controller.screenViewForTesting.isRingShownForTesting, "the timer and the red ring show while recording")
    check(buttons.record.kind == .stop && buttons.record.title == L("Stop") && !buttons.pause.isHidden, "Record becomes Stop, and Pause appears")
    check(buttons.screenshot.isEnabled, "screenshots can still be taken while recording")
    wait(0.8)
    buttons.pause.performClick(nil)
    check(controller.recorder?.isPaused == true && buttons.pause.title == L("Resume"), "Pause pauses the recording")
    let pausedElapsed = controller.recorder?.elapsed ?? 0
    wait(0.6)
    check(abs((controller.recorder?.elapsed ?? 0) - pausedElapsed) < 0.01, "the timer stops while paused")
    buttons.pause.performClick(nil)
    check(controller.recorder?.isPaused == false, "Resume continues it")
    wait(0.3)
    source.rotate()
    wait(0.5)
    let letterboxed = controller.recorder?.letterboxedFrames ?? 0
    check(letterboxed > 0, "frames from a turned phone are letterboxed into the first orientation (\(letterboxed))")
    controller.toggleRecording()
    check(controller.recorder == nil && !controller.isTimerShownForTesting, "Stop ends the recording")
    check(!source.isPumping, "after recording, frames stop reaching the app")
    check(runLoop(until: { !finished.isEmpty }), "the recording finishes")
    if case .success(let entry)? = finished.first {
        check(deliveredEntries.first?.id == entry.id, "the recording is handed off like a Mac recording")
        check(entry.kind == .recording && entry.title == "iPhone", "history has the recording, named after the phone")
        let events = store.recordingEvents(for: entry.id)
        var framed = VideoEdit()
        framed.look = VideoLook.presets[1].look
        framed.look?.device = .init(kind: .iPhone, frameColor: .graphite)
        check(events?.source.kind == .phone && events?.source.device == .init(kind: .iPhone, frameColor: .graphite)
              && events?.source.videoSize == .init(width: 1206, height: 2622)
              && events.map { abs($0.source.frame.width * $0.source.scale - 1206) < 1 && $0.cursor.isEmpty && $0.clicks.isEmpty } == true
              && RecordingResult.startingEdit(events: events) == nil && store.entry(entry.id)?.videoEdit == framed,
              "a phone recording says which phone it shows, and with Device frame on starts in that frame on the default look")
        if let url = store.videoURL(for: entry.id), let tracks = videoTracks(url) {
            check(abs(tracks.duration - 1.6) < 0.35, "the recording leaves out the pause (\(tracks.duration) s)")
            check(tracks.size == CGSize(width: 1206, height: 2622), "the video keeps the first orientation's size (\(tracks.size))")
            check(tracks.audio == 1, "the phone's sound is recorded")
            check(entry.hasSystemAudio == true && entry.hasMicrophone != true, "history knows it has the phone's sound")
        } else { check(false, "the recording's file is in history") }
        try runPhoneRecordingFrameChecks(entry, store: store, settings: settings)
    } else { check(false, "the recording is added to history: \(String(describing: finished.first))") }
    source.rotate()

    // Phone audio off: no audio track. Device frame off: handed out as recorded.
    settings.phoneAudio = false
    settings.phoneDeviceFrame = false
    finished.removeAll()
    controller.toggleRecording()
    wait(0.6)
    controller.toggleRecording()
    check(runLoop(until: { !finished.isEmpty }), "a recording without sound finishes")
    if case .success(let entry)? = finished.first, let url = store.videoURL(for: entry.id), let tracks = videoTracks(url) {
        check(tracks.audio == 0 && tracks.duration > 0.3, "with Phone audio off the recording is silent")
        check(store.entry(entry.id)?.videoEdit == nil && store.recordingEvents(for: entry.id)?.source.device != nil,
              "with Device frame off a phone recording is handed out as recorded, and still says which phone it shows")
    } else { check(false, "a silent recording is saved") }
    settings.phoneAudio = true
    settings.phoneDeviceFrame = true
    settings.defaultVideoLook = nil

    // GIF: the finished MP4 goes through the GIF export.
    settings.phoneRecordsGIF = true
    finished.removeAll()
    var converted: [URL] = []
    controller.convertToGIF = { url, done in
        converted.append(url)
        let gif = VideoExport.temporaryURL(extension: "gif")
        let destination = CGImageDestinationCreateWithURL(gif as CFURL, "com.compuserve.gif" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, testImage(width: 40, height: 80), nil)
        CGImageDestinationFinalize(destination)
        done(.success(gif))
    }
    controller.toggleRecording()
    wait(0.5)
    controller.toggleRecording()
    check(runLoop(until: { !finished.isEmpty }), "a GIF recording finishes")
    check(converted.count == 1 && converted.first?.pathExtension == "mp4", "GIF recordings are converted from the recorded MP4")
    if case .success(let entry)? = finished.first {
        check(entry.mediaFile?.hasSuffix(".gif") == true, "history keeps the GIF")
        check(!FileManager.default.fileExists(atPath: converted[0].path), "the MP4 it was made from is removed")
    } else { check(false, "the GIF is added to history") }
    settings.phoneRecordsGIF = false

    // Unplugged mid-recording: what was recorded is saved.
    finished.removeAll()
    controller.toggleRecording()
    wait(0.6)
    source.unplug()
    check(controller.state == .empty && controller.recorder == nil, "unplugging mid-recording stops it")
    check(runLoop(until: { !finished.isEmpty }), "the recording up to the unplug finishes")
    if case .success(let entry)? = finished.first, let url = store.videoURL(for: entry.id), let tracks = videoTracks(url) {
        check(tracks.duration > 0.3, "what was recorded before the unplug is saved (\(tracks.duration) s)")
    } else { check(false, "an interrupted recording is saved") }
    NoticeCenter.shared.dismissAll()

    // Stopping before any frame arrived reports it, and keeps nothing.
    source.plug()
    finished.removeAll()
    source.sendsSamples = false
    controller.toggleRecording()
    wait(0.2)
    controller.toggleRecording()
    check(runLoop(until: { !finished.isEmpty }), "an empty recording ends")
    if case .failure? = finished.first { check(true, "a recording with no frames is reported, not saved") } else { check(false, "a recording with no frames is reported") }
    NoticeCenter.shared.dismissAll()
}

/// A phone recording started in its device frame (Device frame on in Phone settings):
/// - Copy hands it out framed, with "Preparing the video…" at once while that takes;
/// - the editor's first open gives what it gives a recording without the starting frame;
/// - the editor's Device frame switch takes the frame off for good.
private func runPhoneRecordingFrameChecks(_ entry: CaptureEntry, store: CaptureStore, settings: AppSettings) throws {
    let previousExport = RecordingHooks.exportEdited, previousLibrary = RecordingServices.library
    defer { RecordingHooks.exportEdited = previousExport; RecordingServices.library = previousLibrary }
    RecordingServices.library = store
    guard let raw = store.videoURL(for: entry.id).flatMap(videoTracks), let export = previousExport else { return check(false, "a phone recording to hand out") }

    // Copy, as a long recording whose export takes a while: the pill shows at once, then the framed video is copied.
    var finish: (() -> Void)?
    RecordingHooks.exportEdited = { source, edit, completion in
        export(source, edit) { result in finish = { completion(result) } }
    }
    NSPasteboard.general.clearContents()
    var copied: Error??
    let began = CFAbsoluteTimeGetCurrent()
    RecordingActions.copy(entry.id, store: store, settings: settings) { copied = $0 }
    let returned = (CFAbsoluteTimeGetCurrent() - began) * 1000
    let shown = runLoop(until: { RecordingShareCache.pillForTesting?.isVisibleForTesting == true }, timeout: 2)
    let showsAfter = (CFAbsoluteTimeGetCurrent() - began) * 1000
    check(returned < 100 && shown && showsAfter < RecordingShareCache.noticeDelay * 1000 + 300
          && RecordingShareCache.pillForTesting?.titleForTesting == L("Preparing the video…"),
          String(format: "Copy of a framed phone recording returns at once (%.0f ms) and says \"Preparing the video…\" after %.0f ms", returned, showsAfter))
    check(runLoop(until: { finish != nil }, timeout: 60), "the framed video is drawn")
    finish?()
    check(runLoop(until: { copied != nil }, timeout: 10) && copied! == nil, "then it is copied")
    let pasted = (NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL])?.first
    if let pasted, let tracks = videoTracks(pasted) {
        check(tracks.size.width / tracks.size.height > raw.size.width / raw.size.height + 0.01 && RecordingShareCache.pillForTesting?.isVisibleForTesting != true,
              "what's copied is in the phone's frame (\(tracks.size), recorded \(raw.size)), and the pill is gone")
    } else { check(false, "a video file is copied") }

    // The editor's first open: the same as without the starting frame.
    func open(_ edit: VideoEdit) -> VideoEditorWindowController {
        let editor = VideoEditorWindowController(entryID: entry.id, videoURL: store.videoURL(for: entry.id)!, edit: edit, settings: settings)
        editor.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        editor.window?.orderFront(nil)
        _ = runLoop(until: { editor.info != nil }, timeout: 20)
        return editor
    }
    let seeded = store.videoEdit(for: entry.id)
    let bare = open(VideoEdit())
    let today = bare.edit
    bare.close()
    let first = open(seeded)
    check(first.info != nil && first.edit == today && today.look?.device == .init(kind: .iPhone, frameColor: .graphite),
          "the editor first opens a framed phone recording as it opens one without the starting frame")

    // Its Device frame switch takes the frame off, and it stays off.
    first.show(.look)
    first.window?.contentView?.layoutSubtreeIfNeeded()
    let toggle = first.window?.contentView?.descendant("video.look.device", as: NSSwitch.self)
    toggle?.state = .off
    _ = toggle.map { $0.sendAction($0.action, to: $0.target) }
    check(first.edit.look?.device == nil && store.videoEdit(for: entry.id).look?.device == nil, "the editor's Device frame switch takes the frame off")
    first.close()
    let again = open(store.videoEdit(for: entry.id))
    check(again.edit.look?.device == nil, "and opened again, the recording stays without it")
    again.close()
}

private func runPhoneErrorChecks(store: CaptureStore) throws {
    let settings = phoneSettings()
    let source = FakePhoneSource()
    source.startResult = .permissionDenied
    source.plug()
    let controller = makeController(source, settings: settings, store: store)
    controller.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    controller.showWindow(nil)
    defer { controller.close() }
    check(controller.state == .failed(.permissionDenied), "camera access refused shows the permission state")
    check(!controller.failureViewForTesting.isHidden && controller.failureViewForTesting.buttonTitle == L("Open System Settings"),
          "the permission state offers System Settings")
    check(!controller.buttonsForTesting.screenshot.isEnabled && !controller.buttonsForTesting.record.isEnabled, "nothing can be captured without access")

    source.startResult = .lockedOrUntrusted
    source.unplug()
    source.plug()
    check(controller.state == .failed(.lockedOrUntrusted), "a locked or untrusted phone asks to unlock and trust")
    check(controller.failureViewForTesting.buttonTitle == L("Try Again"), "a locked phone offers Try Again")
    source.startResult = nil
    controller.failureViewForTesting.descendant("phone.failure.action", as: PhoneBarButton.self)?.performClick(nil)
    check(controller.state == .live, "Try Again shows the phone once it is unlocked")

    source.fail(.inUse)
    check(controller.state == .failed(.inUse), "another app taking the phone shows why")
    check(PhoneError.inUse.message.contains("QuickTime"), "the in-use message names QuickTime Player")
    source.startResult = nil
    controller.failureViewForTesting.descendant("phone.failure.action", as: PhoneBarButton.self)?.performClick(nil)
    check(controller.state == .live, "Try Again reconnects")
}

private func runPhoneEntryChecks() {
    check(AppAction.allCases.firstIndex(of: .phone) == 9, "Phone keeps its position, so the other hot key IDs keep their numbers")
    check(AppAction.phone.defaultShortcut == KeyCombo(kVK_ANSI_P, [.control, .option]), "Phone defaults to ⌃⌥P")
    check(!AppAction.phone.needsScreenRecording, "Phone capture doesn't need Screen Recording permission")
    let others = AppAction.allCases.filter { $0 != .phone }.compactMap(\.defaultShortcut)
    check(!others.contains(KeyCombo(kVK_ANSI_P, [.control, .option])), "⌃⌥P is free")
    let plist = (try? String(contentsOf: TestEnv.projectDirectory.appendingPathComponent("Resources/Info.plist"), encoding: .utf8)) ?? ""
    check(plist.contains("iPhone or iPad"), "the camera permission explains phone capture")
}

private func runPhoneSnapshots(store: CaptureStore) throws {
    for language in ["en", "zh-Hans"] {
        try withLanguage(language) {
            let suffix = language == "en" ? "" : "-" + language
            let settings = phoneSettings()
            let source = FakePhoneSource()
            let controller = makeController(source, settings: settings, store: store)
            defer { controller.close() }
            try snapshot(controller, name: "phone-empty" + suffix)
            source.plug(PhoneDevice(id: "fake-17", name: "iPhone 17 Pro", kind: .iPhone))
            try snapshot(controller, name: "phone-live" + suffix)
            controller.showFlashForTesting(source.portrait)
            try snapshot(controller, name: "phone-screenshot" + suffix)
            controller.showFlashForTesting(nil)
            controller.toggleRecording()
            controller.setTimerForTesting(42)
            RecordingMotion.reduceMotionForTesting = true
            try snapshot(controller, name: "phone-recording" + suffix)
            RecordingMotion.reduceMotionForTesting = false
            controller.recorder?.discard()
            controller.finishRecording(reason: .user)
            _ = runLoop(until: { !controller.isFinishing })
            NoticeCenter.shared.dismissAll()
            controller.showSettingsForTesting()
            try snapshot(controller, name: "phone-settings" + suffix)
            controller.hideSettingsForTesting()
            settings.phoneDeviceFrame = false
            controller.settingsPanelForTesting.refresh()
            source.rotate(); source.rotate()
            try snapshot(controller, name: "phone-live-noframe" + suffix)
            source.startResult = .permissionDenied
            source.unplug()
            source.plug()
            try snapshot(controller, name: "phone-error-permission" + suffix)
        }
    }
}

// MARK: - Android

/// adb for the checks: answers `devices -l`, `wm density`, `screencap`, `screenrecord`, `pkill` and `pull` like a phone.
final class FakeAdbRunner: AdbRunner {
    var adbURL: URL? = URL(fileURLWithPath: "/fake/platform-tools/adb")
    var devicesOutput = "List of devices attached\n"
    var screen: CGImage
    lazy var screenPNG = pngData(screen)
    /// What `screencap` fails with, as adb prints it.
    var screencapError: String?
    var recording: URL?
    private(set) var commands: [[String]] = []
    private var tasks: [FakeTask] = []

    init(screen: CGImage = phoneScreenImage(width: 1080, height: 2424)) { self.screen = screen }

    final class FakeTask: AdbTask {
        var isRunning = true
        var exited: ((Int32) -> Void)?
        func terminate() { finish() }
        func finish() {
            guard isRunning else { return }
            isRunning = false
            let exited = self.exited
            DispatchQueue.main.async { exited?(0) }
        }
    }

    func commandCount(_ word: String) -> Int { commands.filter { $0.contains(word) }.count }

    func run(_ arguments: [String], timeout: TimeInterval, completion: @escaping (Result<Data, Error>) -> Void) {
        commands.append(arguments)
        let result: Result<Data, Error>
        if arguments.first == "devices" {
            result = .success(Data(devicesOutput.utf8))
        } else if arguments.contains("density") {
            result = .success(Data("Physical density: 420\n".utf8))
        } else if arguments.contains("screencap") {
            result = screencapError.map { .failure(AdbError.failed($0)) } ?? .success(screenPNG)
        } else if arguments.contains("pkill") {
            tasks.forEach { $0.finish() }
            tasks.removeAll()
            result = .success(Data())
        } else if arguments.contains("pull"), let recording, let local = arguments.last {
            try? FileManager.default.copyItem(at: recording, to: URL(fileURLWithPath: local))
            result = .success(Data())
        } else {
            result = .success(Data())
        }
        DispatchQueue.main.async { completion(result) }
    }

    func launch(_ arguments: [String], exited: @escaping (Int32) -> Void) throws -> AdbTask {
        guard adbURL != nil else { throw AdbError.missing }
        commands.append(arguments)
        let task = FakeTask()
        task.exited = exited
        tasks.append(task)
        return task
    }
}

/// A short MP4 like screenrecord writes, for the fake phone's `pull`.
private func makeAndroidRecording(size: CGSize = CGSize(width: 1080, height: 2424), frames: Int = 30) throws -> URL {
    let url = TestEnv.temporary.appendingPathComponent("android-\(UUID().uuidString).mp4")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    let pixels = FakePhoneSource.pixelBuffer(phoneScreenImage(width: Int(size.width), height: Int(size.height)))!
    for frame in 0..<frames {
        while !input.isReadyForMoreMediaData { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
        adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
    }
    input.markAsFinished()
    var done = false
    writer.finishWriting { done = true }
    while !done { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    return url
}

private let androidListing = """
List of devices attached
4B201FDAQ000AB         device usb:1-1 product:komodo model:Pixel_9 device:komodo transport_id:3
192.168.1.20:5555      device product:husky model:Pixel_8_Pro device:husky transport_id:4
R58N123ABC             unauthorized usb:1-2 transport_id:5
emulator-5556          offline transport_id:6

"""

func runPhoneAndroidChecks() throws {
    let store = TestEnv.store("phone-android")

    // Parsing what adb prints.
    let listing = AndroidPhoneSource.parseDevices(androidListing)
    check(listing.ready.map(\.name) == ["Pixel 9", "Pixel 8 Pro", L("Android phone")], "adb devices -l gives each phone's model name (\(listing.ready.map(\.name)))")
    check(listing.ready.first?.connection == .usb && listing.ready[1].connection == .network, "USB and Wi-Fi debugging are told apart")
    check(listing.ready[2].isReady == false && listing.pending["R58N123ABC"] == "unauthorized" && listing.pending["emulator-5556"] == "offline",
          "a phone that hasn't allowed this Mac is listed as not ready; offline ones are left out")
    check(AndroidPhoneSource.parseDevices("List of devices attached\n\n").ready.isEmpty, "no phones, no devices")
    check(AndroidPhoneSource.parseDensity("Physical density: 420\n") == 420, "the screen density is read")
    check(AndroidPhoneSource.parseDensity("Physical density: 420\nOverride density: 480\n") == 480, "a changed display size wins")
    check(PhoneDevice(id: "a", name: "Pixel", kind: .android, pixelSize: CGSize(width: 1080, height: 2424)).detail == L("%@ · %@", "1080 × 2424", L("USB debugging")),
          "an Android phone's subtitle says USB debugging")

    // Finding adb.
    let home = "/Users/someone"
    func locate(_ environment: [String: String], _ existing: Set<String>) -> String? {
        ProcessAdbRunner.locate(environment: environment, fileExists: { existing.contains($0) })?.path
    }
    check(locate(["ANDROID_HOME": "/sdk", "PATH": "/usr/bin:/bin", "HOME": home], ["/sdk/platform-tools/adb", "/opt/homebrew/bin/adb"]) == "/sdk/platform-tools/adb",
          "adb is found in ANDROID_HOME first")
    check(locate(["PATH": "/usr/bin:/custom/bin", "HOME": home], ["/custom/bin/adb"]) == "/custom/bin/adb", "adb is found on the PATH")
    check(locate(["PATH": "/usr/bin", "HOME": home], [home + "/Library/Android/sdk/platform-tools/adb"]) == home + "/Library/Android/sdk/platform-tools/adb",
          "adb is found in Android Studio's SDK")
    check(locate(["PATH": "/usr/bin", "HOME": home], ["/opt/homebrew/bin/adb"]) == "/opt/homebrew/bin/adb", "adb is found from Homebrew")
    check(locate(["PATH": "/usr/bin", "HOME": home], []) == nil, "no adb anywhere is reported as missing")

    // adb missing: nothing is polled, and the window explains how to set it up.
    let missing = FakeAdbRunner()
    missing.adbURL = nil
    let noTools = AndroidPhoneSource(runner: missing, listInterval: 0.05, previewInterval: 0.05)
    check(noTools.androidToolsMissing && !noTools.isListingForTesting && missing.commands.isEmpty, "without adb, nothing runs")
    check(CombinedPhoneSource([FakePhoneSource(), noTools]).androidToolsMissing, "the window knows adb is missing")

    // A phone over adb, in the window.
    let adb = FakeAdbRunner()
    adb.devicesOutput = "List of devices attached\n4B201FDAQ000AB device usb:1-1 product:komodo model:Pixel_9 device:komodo transport_id:3\n"
    let android = AndroidPhoneSource(runner: adb, listInterval: 0.05, previewInterval: 0.1)
    let iPhones = FakePhoneSource()
    let combined = CombinedPhoneSource([iPhones, android])
    let settings = phoneSettings()
    let controller = makeController(combined, settings: settings, store: store)
    controller.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    controller.showWindow(nil)
    defer { controller.close() }
    check(runLoop(until: { controller.state == .live }), "an Android phone with USB debugging appears and shows its screen")
    check(controller.pickerTitleForTesting == "Pixel 9", "the picker shows the phone's model")
    check(controller.subtitleForTesting == L("%@ · %@", "1080 × 2424", L("USB debugging")), "the subtitle gives the screen size and USB debugging")
    let polls = android.previewFrames
    wait(0.45)
    check(android.previewFrames - polls >= 2 && android.previewFrames - polls <= 6, "the preview refreshes a few times a second from screencap (\(android.previewFrames - polls))")
    check(controller.screenViewForTesting.frame.width / controller.screenViewForTesting.frame.height < 0.5, "the Android phone keeps its shape")

    var delivered: [CaptureDocument] = []
    controller.deliverScreenshot = { delivered.append($0) }
    settings.phoneDeviceFrame = false
    controller.takeScreenshot()
    check(runLoop(until: { delivered.count == 1 }), "an Android screenshot is delivered")
    if let document = delivered.first, let image = document.baseCGImage {
        check(image.width == 1080 && image.height == 2424, "an Android screenshot is the phone's full resolution (\(image.width) × \(image.height))")
        check(abs(document.logicalSize.width - 1080 / 2.625) < 0.5, "an Android screenshot's point size follows the phone's density")
    }
    settings.phoneDeviceFrame = true

    // Recording on the phone, copied over when it stops.
    adb.recording = try makeAndroidRecording()
    var finished: [Result<CaptureEntry, Error>] = []
    controller.onRecordingFinished = { finished.append($0) }
    controller.toggleRecording()
    check(runLoop(until: { controller.isRecording }), "recording starts on the phone")
    check(adb.commands.last?.contains("screenrecord") == true, "Android recordings use screenrecord")
    check(controller.buttonsForTesting.pause.isHidden && controller.isTimerShownForTesting, "a phone recording itself shows the timer, without Pause")
    let previewsWhileRecording = android.previewFrames
    wait(0.4)
    check(android.previewFrames == previewsWhileRecording, "the preview pauses while the phone records, so screencap doesn't compete with it")
    controller.toggleRecording()
    check(runLoop(until: { !finished.isEmpty }), "the recording is copied to the Mac")
    check(adb.commandCount("pkill") == 1 && adb.commandCount("pull") == 1 && adb.commandCount("rm") == 1, "stopping ends screenrecord, copies the file and removes it from the phone")
    if case .success(let entry)? = finished.first, let url = store.videoURL(for: entry.id), let tracks = videoTracks(url) {
        check(entry.title == "Pixel 9" && entry.hasSystemAudio != true, "history has the Android recording, without sound")
        check(tracks.size == CGSize(width: 1080, height: 2424) && tracks.duration > 0.5, "the copied recording plays at the phone's resolution")
    } else { check(false, "the Android recording is added to history: \(String(describing: finished.first))") }

    // Unplugged while recording: the file stays on the phone, and the window says so.
    finished.removeAll()
    controller.toggleRecording()
    check(runLoop(until: { controller.isRecording }), "a second recording starts")
    adb.devicesOutput = "List of devices attached\n"
    check(runLoop(until: { !finished.isEmpty }), "unplugging mid-recording ends it")
    if case .failure(let error)? = finished.first {
        check(error.localizedDescription == L("The phone was disconnected before its recording could be copied to this Mac."), "the window explains the recording couldn't be copied")
    } else { check(false, "an Android recording cut off by unplugging is reported") }
    check(controller.state == .empty, "the window waits for a phone again")
    NoticeCenter.shared.dismissAll()

    // A phone that hasn't allowed this Mac yet, then allows it.
    adb.devicesOutput = "List of devices attached\nR58N123ABC unauthorized usb:1-2 transport_id:5\n"
    check(runLoop(until: { controller.state == .failed(.notAuthorized) }), "a phone that hasn't allowed USB debugging asks for it")
    check(controller.failureViewForTesting.buttonTitle == L("Try Again"), "it offers Try Again")
    adb.devicesOutput = "List of devices attached\nR58N123ABC device usb:1-2 product:a model:Galaxy_S24 device:b transport_id:5\n"
    check(runLoop(until: { controller.state == .live }), "allowing USB debugging shows the phone without another click")

    // screencap failing reports why.
    adb.screencapError = "error: device unauthorized."
    let retry = android.devices.first!
    combined.stop()
    var startError: PhoneError?
    combined.start(retry) { startError = $0 }
    check(runLoop(until: { startError != nil }) && startError == .notAuthorized, "an unauthorized screencap is reported as needing permission")
    adb.screencapError = nil

    // Snapshots of the Android board.
    for language in ["en", "zh-Hans"] {
        try withLanguage(language) {
            let runner = FakeAdbRunner()
            runner.devicesOutput = "List of devices attached\n4B201FDAQ000AB device usb:1-1 product:komodo model:Pixel_9 device:komodo transport_id:3\n"
            let source = CombinedPhoneSource([FakePhoneSource(), AndroidPhoneSource(runner: runner, listInterval: 0.05, previewInterval: 10)])
            let window = makeController(source, settings: phoneSettings(), store: store)
            defer { window.close() }
            window.showWindow(nil)
            _ = runLoop(until: { window.state == .live })
            try snapshot(window, name: "phone-android-live" + (language == "en" ? "" : "-" + language))
        }
    }
    android.invalidate()
    check(!android.isListingForTesting && !android.isPreviewPollingForTesting, "closing stops polling adb")
}

// MARK: - Real-device paths

/// What the fakes skip: the capture session's outputs, frames copied out of the capture buffer, audio arriving late
/// around a pause, closing the window while an Android phone records, and adb run as a real process.
private func runPhoneDevicePathChecks(store: CaptureStore) throws {
    // An output belongs to one session at a time, so every session gets its own.
    let first = AVCaptureSession(), second = AVCaptureSession()
    let queue = DispatchQueue(label: "phone-checks")
    let firstOutputs = PhoneDeviceSource.addOutputs(to: first, delegate: PhoneDeviceSourceDelegate(), queue: queue)
    let secondOutputs = PhoneDeviceSource.addOutputs(to: second, delegate: PhoneDeviceSourceDelegate(), queue: queue)
    check(!second.canAddOutput(firstOutputs.video), "a capture output still in a session can't join the next one")
    check(first.outputs.count == 2 && second.outputs.count == 2 && firstOutputs.video !== secondOutputs.video,
          "showing the phone again (Try Again, another phone) gives the new session its own outputs")

    // iOS devices all give "iOS Device" as their model: an iPad is told by its name or its screen's shape.
    check(PhoneDevice.appleKind(name: "咸光金’s iPhone", size: nil) == .iPhone && PhoneDevice.appleKind(name: "Studio iPad", size: nil) == .iPad,
          "an iPhone or iPad is told by its name")
    check(PhoneDevice.appleKind(name: "Work device", size: CGSize(width: 2048, height: 2732)) == .iPad
          && PhoneDevice.appleKind(name: "Work device", size: CGSize(width: 2556, height: 1179)) == .iPhone,
          "an unnamed iPad is told by its screen's shape once frames arrive, either way up")
    check(!PhoneDevice(id: "x", name: "iPhone", kind: .iPhone, pixelSize: .zero).detail.contains("0 × 0"), "a phone whose size isn't known yet shows no 0 × 0")

    // A screenshot's frame has its own pixels, tagged sRGB when the phone didn't tag it.
    if let pixels = FakePhoneSource.pixelBuffer(phoneScreenImage(width: 600, height: 1300)), let image = PhoneDeviceSource.image(from: pixels) {
        check(image.width == 600 && image.height == 1300 && image.colorSpace?.name == CGColorSpace.sRGB,
              "a phone frame becomes an sRGB image at full size (\(String(describing: image.colorSpace?.name)))")
        func pixel(_ x: Int, _ y: Int) -> UInt32 {
            var value: UInt32 = 0
            let context = CGContext(data: &value, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            context?.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
            return value
        }
        let before = pixel(300, 650)
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), 0, CVPixelBufferGetDataSize(pixels))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        check(before & 0xFFFFFF != 0 && pixel(300, 650) == before, "the screenshot no longer uses the capture buffer, which the next frame refills")
    } else { check(false, "a phone frame becomes an image") }

    // Audio from before a pause that arrives after it is dropped rather than written out of order.
    let url = PhoneRecorder.temporaryURL()
    let recorder = PhoneRecorder(fileURL: url, phoneAudio: true, microphoneID: nil)
    recorder.start()
    let pixels = FakePhoneSource.pixelBuffer(phoneScreenImage(width: 300, height: 650))!
    func video(_ seconds: Double) {
        if let sample = FakePhoneSource.videoSample(pixels, at: CMTime(seconds: seconds, preferredTimescale: 600)) { recorder.phoneVideo(sample) }
        wait(0.005)
    }
    func audio(_ seconds: Double) {
        if let sample = FakePhoneSource.silentAudio(at: CMTime(seconds: seconds, preferredTimescale: 48_000), frames: 960) { recorder.phoneAudio(sample) }
        wait(0.005)
    }
    for step in 0...30 { video(Double(step) / 30); audio(Double(step) / 30) }
    recorder.pause()
    recorder.resume()
    video(1.5)
    audio(0.9)
    for step in 1...15 { video(1.5 + Double(step) / 30); audio(1.5 + Double(step) / 30) }
    var result: Result<RecordingResult, Error>?
    recorder.finish { result = $0 }
    check(runLoop(until: { result != nil }), "the recording with a late sample finishes")
    if case .success(let recording)? = result, let tracks = videoTracks(recording.fileURL) {
        check(tracks.audio == 1 && tracks.duration > 1.4 && tracks.duration < 1.7, "a late sample from before a pause doesn't break the recording (\(tracks.duration) s)")
    } else { check(false, "a late sample from before a pause doesn't break the recording: \(String(describing: result))") }
    try? FileManager.default.removeItem(at: url)

    // Closing the window while an Android phone records keeps the recording.
    let adb = FakeAdbRunner()
    adb.devicesOutput = "List of devices attached\n4B201FDAQ000AB device usb:1-1 product:komodo model:Pixel_9 device:komodo transport_id:3\n"
    adb.recording = try makeAndroidRecordingForChecks()
    let android = AndroidPhoneSource(runner: adb, listInterval: 0.05, previewInterval: 10)
    let controller = makeController(CombinedPhoneSource([FakePhoneSource(), android]), settings: phoneSettings(), store: store)
    controller.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    controller.showWindow(nil)
    var finished: [Result<CaptureEntry, Error>] = []
    controller.onRecordingFinished = { finished.append($0) }
    check(runLoop(until: { controller.state == .live }), "the Android phone shows")
    controller.toggleRecording()
    check(runLoop(until: { controller.isRecording }), "the Android phone records")
    controller.close()
    check(runLoop(until: { !finished.isEmpty }, timeout: 3), "closing the window while the phone records still copies the recording")
    if case .success? = finished.first {} else { check(false, "the recording reaches history after the window closed: \(String(describing: finished.first))") }
    let pulled = adb.commands.firstIndex { $0.contains("pull") }, removed = adb.commands.firstIndex { $0.contains("rm") }
    check(pulled != nil && removed.map { $0 > pulled! } ?? true, "the phone's file is removed only after it was copied")
    check(!android.isListingForTesting && !android.isPreviewPollingForTesting, "closing the window stops polling adb")

    // adb as a real process: large output on both pipes, errors and timeouts.
    let sdk = TestEnv.temporary.appendingPathComponent("fake-sdk-\(UUID().uuidString)")
    let tools = sdk.appendingPathComponent("platform-tools")
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    let script = tools.appendingPathComponent("adb")
    try """
    #!/bin/sh
    case "$1" in
      big) head -c 3000000 /dev/zero ;;
      noisy) head -c 300000 /dev/zero >&2; echo "error: device offline" >&2; exit 1 ;;
      slow) sleep 10 ;;
    esac
    """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let runner = ProcessAdbRunner(environment: ["ANDROID_HOME": sdk.path, "PATH": "/usr/bin:/bin"])
    func run(_ argument: String, timeout: TimeInterval) -> (Result<Data, Error>?, Double) {
        var outcome: Result<Data, Error>?
        let start = CFAbsoluteTimeGetCurrent()
        runner.run([argument], timeout: timeout) { outcome = $0 }
        _ = runLoop(until: { outcome != nil }, timeout: timeout + 5)
        return (outcome, CFAbsoluteTimeGetCurrent() - start)
    }
    let big = run("big", timeout: 10)
    check((try? big.0?.get())?.count == 3_000_000, "a screenshot larger than the pipe's buffer is read whole")
    let noisy = run("noisy", timeout: 5)
    if case .failure(let error)? = noisy.0 {
        check((error as? AdbError) != .timedOut && error.localizedDescription.contains("device offline") && noisy.1 < 3,
              "adb printing a lot of errors fails with its message instead of blocking (\(String(format: "%.1f", noisy.1)) s)")
    } else { check(false, "adb printing errors fails: \(String(describing: noisy.0))") }
    let slow = run("slow", timeout: 0.5)
    if case .failure(let error)? = slow.0 { check((error as? AdbError) == .timedOut && slow.1 < 3, "adb that doesn't answer times out") }
    else { check(false, "adb that doesn't answer times out") }
    try? FileManager.default.removeItem(at: sdk)
}

/// Receives nothing: the outputs' delegate in the session checks.
private final class PhoneDeviceSourceDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {}

private func makeAndroidRecordingForChecks() throws -> URL { try makeAndroidRecording(frames: 20) }

// MARK: - Compact

/// Compact mode: the borderless phone-shaped window, switching both ways with the session and a recording kept,
/// hover controls, keys, resizing in the phone's shape, and each look's remembered frame.
private func runPhoneCompactChecks(store: CaptureStore) throws {
    RecordingMotion.reduceMotionForTesting = true
    defer { RecordingMotion.reduceMotionForTesting = false }
    guard let visible = NSScreen.main?.visibleFrame else { check(false, "a display for the compact window"); return }
    let settings = phoneSettings()
    let source = FakePhoneSource()
    source.plug()
    let controller = makeController(source, settings: settings, store: store)
    let window = controller.window!
    let full = NSRect(x: visible.minX + 40, y: visible.minY + 20, width: 760, height: min(820, visible.height - 40))
    // This check supplies hover transitions explicitly below. The shared desktop's real pointer may already sit
    // inside this frame; its tracking events must not override the state being exercised.
    let hover = (controller.rootViewForTesting as? PhoneRootView)?.onHover
    (controller.rootViewForTesting as? PhoneRootView)?.onHover = nil
    window.setFrame(full, display: false)
    controller.showWindow(nil)
    var closed = false
    defer { if !closed { controller.close() } }
    _ = runLoop(until: { source.videoSize.width > 0 }, timeout: 2)
    let controls = controller.compactControlsForTesting
    let compactButton = controller.compactButtonForTesting
    let buttons = controls.buttonsForTesting

    check(!controller.isCompact && !settings.phoneCompact && settings.phoneKeepOnTop, "the phone window opens full, with Keep on top on for compact")
    check(!compactButton.isHidden && compactButton.isEnabled && compactButton.title == L("Compact"), "the title bar has the Compact button")
    let titleBar = controller.rootViewForTesting.subviews
    let settingsButton = titleBar.first { $0.identifier?.rawValue == "phone.settings" }
    check(settingsButton.map { compactButton.frame.maxX <= $0.frame.minX - 6 } ?? false, "Compact sits just left of the settings button")
    check(compactButton.accessibilityLabel() == L("Compact mode") && compactButton.toolTip?.contains("⇧⌘M") == true, "Compact is labeled and shows its shortcut")

    // A recording in progress, then ⇧⌘M.
    controller.toggleRecording()
    let recorder = controller.recorder
    let starts = source.startCount
    let phoneInFull = window.convertToScreen(controller.rootViewForTesting.convert(controller.screenViewForTesting.frame, to: nil))
    let shiftCommandM = keyEvent("m", code: 46, window: window, modifiers: [.command, .shift])
    check(controller.handleKeyForTesting(shiftCommandM) && controller.isCompact && settings.phoneCompact, "⇧⌘M switches to compact")
    check(!window.styleMask.contains(.titled) && window.standardWindowButton(.closeButton) == nil, "the compact window has no title bar or traffic lights")
    check(!window.isOpaque && window.backgroundColor == .clear && window.hasShadow, "the compact window is transparent around the phone, with a real shadow")
    check(window.level == .floating, "Keep on top floats the compact window")
    check(window.canBecomeKey && window.canBecomeMain, "the borderless window still takes the keys")
    check(source.startCount == starts && source.started != nil, "switching doesn't restart the phone")
    check(controller.recorder === recorder && source.isPumping, "a recording in progress keeps going")
    let outer = PhoneCompactGeometry.outerSize(CGSize(width: 1206, height: 2622), framed: true)
    check(abs(window.frame.width / window.frame.height - outer.width / outer.height) < 0.01, "the compact window has the phone's shape (\(window.frame.size))")
    check(abs(window.frame.midX - phoneInFull.midX) < 2 && abs(window.frame.height - phoneInFull.height) < 3,
          "the first compact window is where the phone was in the full window (\(window.frame) vs \(phoneInFull))")
    let content = window.contentView!
    let screen = controller.screenViewForTesting
    check(abs(screen.frame.width - content.bounds.width) <= 1 && abs(screen.frame.height - content.bounds.height) <= 1, "the phone fills the compact window")
    for view in titleBar where ["phone.device", "phone.settings", "phone.compact", "phone.screenshot", "phone.record", "phone.pause"].contains(view.identifier?.rawValue ?? "") {
        check(view.isHidden, "\(view.identifier!.rawValue) is hidden in the compact window")
    }
    if let raster = renderedTestBitmap(of: content).flatMap({ $0.cgImage }).flatMap(TestRaster.init) {
        check((raster.colorAt(x: 1, y: 1)?.alphaComponent ?? 1) == 0, "the compact window's corners are see-through")
        check((raster.colorAt(x: raster.width / 2, y: raster.height / 2)?.alphaComponent ?? 0) == 1, "the phone is opaque")
    } else { check(false, "the compact window renders") }

    // Recording shows without hovering; the controls wait for the pointer.
    check(!controls.timer.isHidden && screen.isRingShownForTesting, "the red ring and the timer show in the compact window without hovering")
    check(!controls.isShown && controls.hoverGroupForTesting.isHidden, "the hover controls are hidden until the pointer comes in")
    check(controls.hitTest(NSPoint(x: controls.frame.midX, y: controls.frame.midY)) == nil, "a press on the screen goes to the window, to move it")
    hover?(true)
    check(controls.isShown && !controls.hoverGroupForTesting.isHidden, "the pointer coming in shows the controls")
    check(controls.nameForTesting == "iPhone", "the controls name the phone")
    check(buttons.record.style == .stop && buttons.record.title == L("Stop") && !buttons.pause.isHidden, "while recording the capsule has Stop and Pause")
    check(buttons.keepOnTop.accessibilityLabel() == L("Keep on top") && buttons.full.accessibilityLabel() == L("Full window")
          && buttons.screenshot.accessibilityLabel() == L("Screenshot") && buttons.pause.accessibilityLabel() == L("Pause"),
          "VoiceOver names the icon-only buttons")
    check(controls.layer?.animation(forKey: "phone.compact.fade") == nil && controls.hoverGroupForTesting.layer?.animation(forKey: "phone.compact.fade") == nil,
          "Reduce Motion shows the controls without a fade")
    hover?(false)
    wait(0.3)
    check(controls.isShown, "the controls stay a moment after the pointer leaves")
    check(runLoop(until: { controls.hoverGroupForTesting.isHidden }, timeout: 1.5) && !controls.isShown, "then they hide")
    RecordingMotion.reduceMotionForTesting = false
    hover?(true)
    let fadeIn = controls.hoverGroupForTesting.layer?.animation(forKey: "phone.compact.fade") as? CABasicAnimation
    check(fadeIn.map { abs($0.duration - 0.14) < 0.001 && ($0.toValue as? Float) == 1 } ?? false, "the controls fade in over 140 ms, on the layer")
    hover?(false)
    check(runLoop(until: { controls.hoverGroupForTesting.layer?.animation(forKey: "phone.compact.fade") != nil && !controls.isShown }, timeout: 1.5),
          "and fade out after the pointer has left")
    check(runLoop(until: { controls.hoverGroupForTesting.isHidden }, timeout: 1), "the faded controls stop taking clicks")
    RecordingMotion.reduceMotionForTesting = true
    hover?(true)
    let opaque = { () -> CGFloat in
        var alpha: CGFloat = -1
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance { alpha = Theme.hudSurface(0x181A1F, alpha: 0.86).usingColorSpace(.sRGB)?.alphaComponent ?? -1 }
        return alpha
    }
    Theme.reduceTransparencyForTesting = true
    check(opaque() == 1, "Reduce Transparency makes the controls' fills opaque")
    Theme.reduceTransparencyForTesting = nil

    // Keys and buttons in the compact window.
    let flashes = screen.flashesForTesting
    check(controller.handleKeyForTesting(keyEvent("s", code: 1, window: window, modifiers: .command)), "⌘S works in the compact window")
    check(runLoop(until: { screen.flashesForTesting == flashes + 1 }, timeout: 2), "⌘S takes a screenshot in the compact window")
    _ = runLoop(until: { controller.lastDocument != nil }, timeout: 2)
    check(controller.thumbnailForTesting.isHidden, "the compact window doesn't cover the phone with the screenshot card")
    var finished = false
    controller.onRecordingFinished = { _ in finished = true }
    check(controller.handleKeyForTesting(keyEvent("r", code: 15, window: window, modifiers: .command)) && !controller.isRecording, "⌘R stops the recording in the compact window")
    check(runLoop(until: { finished }), "the recording made across the switch is saved")
    check(controls.timer.isHidden && !screen.isRingShownForTesting && buttons.record.style == .record && buttons.pause.isHidden, "after it, the capsule has Record again")
    buttons.record.performClick(nil)
    check(controller.isRecording, "Record in the capsule starts recording")
    buttons.record.performClick(nil)
    finished = false
    check(runLoop(until: { finished }), "Stop in the capsule ends it")
    buttons.keepOnTop.performClick(nil)
    check(!settings.phoneKeepOnTop && window.level == .normal && !buttons.keepOnTop.isOn, "the pin turns Keep on top off")
    buttons.keepOnTop.performClick(nil)
    check(settings.phoneKeepOnTop && window.level == .floating, "and back on")

    // Resizing keeps the phone's shape, down to a minimum; moving snaps to the screen's edges.
    let start = window.frame
    let bigger = PhoneCompactGeometry.resized(start, corner: .bottomRight, by: CGVector(dx: 60, dy: -10), in: visible)
    check(abs(bigger.width / bigger.height - start.width / start.height) < 0.01 && bigger.width > start.width, "dragging a corner resizes in the phone's shape")
    check(bigger.minX == start.minX && abs(bigger.maxY - start.maxY) < 0.5, "the opposite corner stays put")
    let tiny = PhoneCompactGeometry.resized(start, corner: .topLeft, by: CGVector(dx: 2000, dy: -2000), in: visible)
    check(min(tiny.width, tiny.height) >= PhoneCompactGeometry.minimumShortSide - 1, "the compact window has a minimum size (\(tiny.size))")
    let huge = PhoneCompactGeometry.resized(start, corner: .topRight, by: CGVector(dx: 5000, dy: 5000), in: visible)
    check(huge.height <= visible.height + 0.5 && abs(huge.width / huge.height - start.width / start.height) < 0.01, "and fits the screen at most")
    check(PhoneCompactGeometry.corner(at: NSPoint(x: 5, y: 5), in: content.bounds) == .topLeft
          && PhoneCompactGeometry.corner(at: NSPoint(x: content.bounds.maxX - 5, y: content.bounds.maxY - 5), in: content.bounds) == .bottomRight
          && PhoneCompactGeometry.corner(at: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: content.bounds) == nil, "corners resize, the rest moves")
    let near = NSRect(x: visible.minX + 7, y: visible.midY, width: start.width, height: start.height)
    check(PhoneCompactGeometry.snapped(near, to: visible).minX == visible.minX, "a window dragged near the screen's edge snaps to it")
    check(PhoneCompactGeometry.snapped(near.offsetBy(dx: 40, dy: 0), to: visible).minX == visible.minX + 47, "farther away it doesn't")

    // Each look remembers its frame.
    let compactFrame = NSRect(x: visible.maxX - 400, y: visible.minY + 60, width: bigger.width, height: bigger.height)
    window.setFrame(compactFrame, display: true)
    check(settings.phoneCompactFrame == compactFrame, "the compact window's frame is remembered")
    buttons.full.performClick(nil)
    check(!controller.isCompact && !settings.phoneCompact && window.styleMask.contains(.titled), "↗ goes back to the full window")
    check(window.frame == full && window.isOpaque && window.level == .normal, "the full window comes back where it was (\(window.frame))")
    check(window.standardWindowButton(.closeButton) != nil, "with its traffic lights")
    compactButton.performClick(nil)
    check(controller.isCompact && abs(window.frame.minX - compactFrame.minX) <= 1 && abs(window.frame.height - compactFrame.height) <= 1,
          "the Compact button brings the compact window back where it was (\(window.frame))")
    check(controller.handleKeyForTesting(shiftCommandM) && !controller.isCompact, "⇧⌘M goes back to the full window")
    check(controller.handleKeyForTesting(shiftCommandM) && controller.isCompact, "and to compact again")

    // A double-click on the phone goes back to the full window.
    let middle = NSPoint(x: content.bounds.midX, y: content.bounds.midY)
    controller.rootViewForTesting.mouseDown(with: mouseEvent(.leftMouseDown, middle.x, middle.y, window: window, clickCount: 2))
    check(!controller.isCompact, "double-clicking the phone goes back to the full window")
    compactButton.performClick(nil)

    // The switch animates the frame, and the phone keeps showing.
    RecordingMotion.reduceMotionForTesting = false
    buttons.full.performClick(nil)
    check(window.frame != full, "the switch animates instead of jumping")
    check(runLoop(until: { window.frame == full }, timeout: 1), "the switch takes about 0.2 s")
    compactButton.performClick(nil)
    check(runLoop(until: { abs(window.frame.minX - compactFrame.minX) <= 1 }, timeout: 1), "and back")
    _ = runLoop(until: { false }, timeout: 0.1)
    RecordingMotion.reduceMotionForTesting = true
    check(source.startCount == starts && source.started != nil, "the phone streamed through every switch")

    // The phone going away goes back to the full window; it comes back when the phone does.
    source.unplug()
    check(!controller.isCompact && window.styleMask.contains(.titled) && !controller.emptyViewForTesting.isHidden, "unplugging the phone goes back to the full window")
    check(settings.phoneCompact, "the chosen look is kept")
    source.plug()
    check(controller.isCompact, "plugging it back in brings the compact window back")
    source.fail(.inUse)
    check(!controller.isCompact, "an error leaves compact too")
    source.unplug()
    source.plug()
    check(controller.isCompact, "and a working phone brings it back")

    // The window reopens in the last look.
    controller.close()
    closed = true
    let reopened = makeController(source, settings: settings, store: store)
    defer { reopened.close() }
    check(reopened.isCompact && !reopened.window!.styleMask.contains(.titled), "the window reopens compact")
    check(abs(reopened.window!.frame.minX - compactFrame.minX) <= 1 && abs(reopened.window!.frame.height - compactFrame.height) <= 1,
          "at the compact window's last frame (\(reopened.window!.frame))")
    reopened.showWindow(nil)
    check(reopened.handleKeyForTesting(keyEvent("w", code: 13, window: reopened.window!, modifiers: .command)) && !reopened.window!.isVisible,
          "⌘W closes the compact window")
    source.unplug()
    let empty = makeController(source, settings: phoneSettings(), store: store)
    defer { empty.close() }
    empty.compactButtonForTesting.performClick(nil)
    check(!empty.isCompact && !empty.compactButtonForTesting.isEnabled, "without a phone there's nothing to make compact")
}

/// The compact states of the board, over a desktop-like backdrop: idle, hover, recording, recording with hover, and
/// the frame off.
private func runPhoneCompactSnapshots(store: CaptureStore) throws {
    RecordingMotion.reduceMotionForTesting = true
    defer { RecordingMotion.reduceMotionForTesting = false }
    for language in ["en", "zh-Hans"] {
        try withLanguage(language) {
            let suffix = language == "en" ? "" : "-" + language
            let settings = phoneSettings()
            let source = FakePhoneSource()
            source.plug(PhoneDevice(id: "fake-17", name: "iPhone 17 Pro", kind: .iPhone))
            let controller = makeController(source, settings: settings, store: store)
            defer { controller.close() }
            controller.showWindow(nil)
            _ = runLoop(until: { source.videoSize.width > 0 }, timeout: 2)
            controller.setCompact(true, animated: false)
            let controls = controller.compactControlsForTesting
            try compactSnapshot(controller, name: "phone-compact-idle" + suffix)
            controls.setShown(true, animated: false)
            try compactSnapshot(controller, name: "phone-compact-hover" + suffix)
            controls.setShown(false, animated: false)
            controller.toggleRecording()
            controller.setTimerForTesting(12)
            try compactSnapshot(controller, name: "phone-compact-recording" + suffix)
            controls.setShown(true, animated: false)
            try compactSnapshot(controller, name: "phone-compact-recording-hover" + suffix)
            controls.setShown(false, animated: false)
            controller.recorder?.discard()
            controller.finishRecording(reason: .user)
            _ = runLoop(until: { !controller.isFinishing })
            NoticeCenter.shared.dismissAll()
            controller.setCompact(false, animated: false)
            settings.phoneDeviceFrame = false
            settings.phoneCompactFrame = nil
            controller.setCompact(true, animated: false)
            try compactSnapshot(controller, name: "phone-compact-noframe" + suffix)
            settings.phoneDeviceFrame = true
            controller.setCompact(false, animated: false)
            try snapshot(controller, name: "phone-full-compact-button" + suffix)
        }
    }
}

/// The compact window as it looks on a desktop: its content over a gradient, with room around it.
private func compactSnapshot(_ controller: PhoneCaptureWindowController, name: String) throws {
    let content = controller.window!.contentView!
    content.layoutSubtreeIfNeeded()
    content.displayIfNeeded()
    guard let phone = renderedTestBitmap(of: content)?.cgImage else { check(false, "\(name): the compact window renders"); return }
    let scale = CGFloat(phone.width) / content.bounds.width, margin: CGFloat = 60
    let width = Int((content.bounds.width + margin * 2) * scale), height = Int((content.bounds.height + margin * 2) * scale)
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    let colors = [NSColor(hex: 0x2B3550).cgColor, NSColor(hex: 0x46385A).cgColor, NSColor(hex: 0x6B4A5C).cgColor] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 0.55, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(height)), end: CGPoint(x: CGFloat(width), y: 0), options: [])
    context.setShadow(offset: CGSize(width: 0, height: -26 * scale), blur: 60 * scale, color: NSColor(white: 0, alpha: 0.55).cgColor)
    context.draw(phone, in: CGRect(x: margin * scale, y: margin * scale, width: CGFloat(phone.width), height: CGFloat(phone.height)))
    guard let image = context.makeImage() else { return }
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: TestEnv.output.appendingPathComponent(name + ".png"))
}
