import Cocoa
import AVFoundation
import CoreMediaIO
import VideoToolbox

// MARK: - Model

/// A phone or tablet whose screen can be shown, captured and recorded.
struct PhoneDevice: Equatable {
    enum Kind: Equatable { case iPhone, iPad, android }
    enum Connection: Equatable { case usb, network }
    let id: String
    let name: String
    /// From the name, then from the screen's shape once frames arrive (iOS devices all say "iOS Device" as their model).
    var kind: Kind
    var connection: Connection = .usb
    /// False for an Android phone that hasn't allowed USB debugging yet.
    var isReady = true
    /// The screen in pixels, upright; nil until the first frame says.
    var pixelSize: CGSize?
    /// Pixels per point when the phone says (Android's density / 160).
    var scale: CGFloat?

    /// "1206 × 2622 · USB", "1080 × 2424 · USB debugging".
    var detail: String {
        let link: String
        switch (kind, connection) {
        case (.android, .usb): link = L("USB debugging")
        case (.android, .network): link = L("Wi-Fi debugging")
        case (_, .usb): link = L("USB")
        case (_, .network): link = L("Wi-Fi")
        }
        guard let pixelSize, pixelSize.width > 0 else { return link }
        return L("%@ · %@", Format.pixels(pixelSize), link)
    }

    /// Points per pixel used for a screenshot's logical size: what the phone says, else 3x for phones and 2x for tablets.
    var pixelScale: CGFloat {
        if let scale, scale >= 1, scale <= 5 { return scale }
        return kind == .iPad ? 2 : 3
    }

    /// An iPad is named so, or has a screen squarer than any iPhone's (iPads are 4:3 to 1.6:1, iPhones 16:9 and longer).
    static func appleKind(name: String, size: CGSize?) -> Kind {
        if name.localizedCaseInsensitiveContains("iPad") { return .iPad }
        if let size, size.width > 0, size.height > 0, max(size.width, size.height) / min(size.width, size.height) < 1.65 { return .iPad }
        return .iPhone
    }
}

/// Why the phone's screen can't be shown.
enum PhoneError: Error, Equatable {
    /// Camera access, which macOS asks for to show a phone's screen, was refused.
    case permissionDenied
    /// The phone is connected but sends no picture: locked, or not trusted yet.
    case lockedOrUntrusted
    /// Another app (QuickTime Player) is showing the phone's screen.
    case inUse
    /// It was unplugged.
    case disconnected
    /// An Android phone that hasn't allowed USB debugging from this Mac.
    case notAuthorized
    case failed(String)

    var title: String {
        switch self {
        case .permissionDenied: return L("Camera access is off")
        case .lockedOrUntrusted: return L("Unlock your phone and tap Trust")
        case .inUse: return L("Another app is showing this phone")
        case .disconnected: return L("The phone was disconnected")
        case .notAuthorized: return L("Allow USB debugging on the phone")
        case .failed: return L("The phone's screen can't be shown")
        }
    }

    var message: String {
        switch self {
        case .permissionDenied:
            return L("macOS treats a connected phone's screen like a camera. Turn on NeatShot in System Settings › Privacy & Security › Camera, then try again.")
        case .lockedOrUntrusted:
            return L("Its screen appears once the phone is unlocked and trusts this Mac. Unplug and reconnect it if no Trust prompt shows.")
        case .inUse:
            return L("Close the phone's screen in QuickTime Player or the other app, then try again.")
        case .disconnected:
            return L("Plug it in again to continue.")
        case .notAuthorized:
            return L("Unlock the phone and allow USB debugging for this Mac when it asks. Unplug and reconnect it if no prompt shows.")
        case .failed(let reason):
            return reason
        }
    }
}

// MARK: - Settings

enum PhoneFrameColor: Int, CaseIterable {
    case graphite, silver, gold
    var color: NSColor {
        switch self {
        case .graphite: return NSColor(hex: 0x1C1C1E)
        case .silver: return NSColor(hex: 0xE3E4E6)
        case .gold: return NSColor(hex: 0xC9B79C)
        }
    }
    var title: String {
        switch self {
        case .graphite: return L("Graphite")
        case .silver: return L("Silver")
        case .gold: return L("Gold")
        }
    }
}

extension AppSettings {
    /// Phone screenshots get a drawn device frame.
    var phoneDeviceFrame: Bool {
        get { defaults.object(forKey: "ENShot.Phone.DeviceFrame") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "ENShot.Phone.DeviceFrame") }
    }
    var phoneFrameColor: PhoneFrameColor {
        get { PhoneFrameColor(rawValue: defaults.integer(forKey: "ENShot.Phone.FrameColor")) ?? .graphite }
        set { defaults.set(newValue.rawValue, forKey: "ENShot.Phone.FrameColor") }
    }
    /// Phone recordings keep the phone's sound.
    var phoneAudio: Bool {
        get { defaults.object(forKey: "ENShot.Phone.Audio") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "ENShot.Phone.Audio") }
    }
    /// The Mac microphone added to phone recordings; nil is off.
    var phoneMicrophoneID: String? {
        get { defaults.string(forKey: "ENShot.Phone.Microphone") }
        set { defaults.set(newValue, forKey: "ENShot.Phone.Microphone") }
    }
    var phoneRecordsGIF: Bool {
        get { defaults.bool(forKey: "ENShot.Phone.GIF") }
        set { defaults.set(newValue, forKey: "ENShot.Phone.GIF") }
    }
}

// MARK: - Sources

/// Where phone screens come from. The window talks only to this, so checks can use a fake phone.
/// Everything is called, and calls back, on the main thread, except the sample handlers (see `samples`).
protocol PhoneSource: AnyObject {
    /// Connected phones; changes as they are plugged in and out.
    var devices: [PhoneDevice] { get }
    var onDevicesChanged: (() -> Void)? { get set }
    /// The live picture: shows `device`'s screen, aspect-fit, once `start` succeeds.
    var previewLayer: CALayer { get }
    /// The current picture size in pixels (it turns with the phone); `.zero` until the first frame.
    var videoSize: CGSize { get }
    var onVideoSizeChanged: (() -> Void)? { get set }
    /// The phone sends sound.
    var hasAudio: Bool { get }
    /// Errors after `start`: unplugged, taken by another app.
    var onError: ((PhoneError) -> Void)? { get set }
    /// Starts showing `device`. Calls back once with nil when the picture runs, or the error.
    func start(_ device: PhoneDevice, completion: @escaping (PhoneError?) -> Void)
    func stop()
    /// The next frame at the phone's full resolution.
    func captureFrame(completion: @escaping (CGImage?) -> Void)
    /// Video and audio sample buffers while set (on a background queue): set for recording, nil otherwise.
    var samples: PhoneSampleHandler? { get set }
    /// Set when the phone records itself (Android's screenrecord) instead of sending samples.
    var deviceRecording: PhoneDeviceRecording? { get }
    /// Android phones need adb, which isn't installed.
    var androidToolsMissing: Bool { get }
    /// Stops for good (the window closed): nothing is shown or polled any more.
    func invalidate()
}

extension PhoneSource {
    var deviceRecording: PhoneDeviceRecording? { nil }
    var androidToolsMissing: Bool { false }
    func invalidate() { stop() }
}

/// A phone that records its own screen; the file is copied to the Mac when it stops.
protocol PhoneDeviceRecording: AnyObject {
    /// Seconds a recording can last on the phone.
    var maximumDuration: TimeInterval { get }
    func startRecording(completion: @escaping (Error?) -> Void)
    /// Stops, and calls back with the MP4 copied to the Mac.
    func stopRecording(completion: @escaping (Result<URL, Error>) -> Void)
    /// Stops without keeping anything.
    func cancelRecording()
}

/// iPhones and iPads (CoreMediaIO) and Android phones (adb) in one list; the device chosen decides which shows.
final class CombinedPhoneSource: PhoneSource {
    let sources: [PhoneSource]
    private var active: PhoneSource?
    let previewLayer: CALayer = FillingLayer()
    var onDevicesChanged: (() -> Void)?
    var onVideoSizeChanged: (() -> Void)?
    var onError: ((PhoneError) -> Void)?

    /// Keeps the active source's preview the size of the container.
    private final class FillingLayer: CALayer {
        override func layoutSublayers() {
            super.layoutSublayers()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sublayers?.forEach { $0.frame = bounds }
            CATransaction.commit()
        }
    }

    init(_ sources: [PhoneSource]) {
        self.sources = sources
        for source in sources {
            source.onDevicesChanged = { [weak self] in self?.onDevicesChanged?() }
            source.onVideoSizeChanged = { [weak self, weak source] in if self?.active === source { self?.onVideoSizeChanged?() } }
            source.onError = { [weak self, weak source] error in if self?.active === source { self?.onError?(error) } }
        }
    }

    var devices: [PhoneDevice] { sources.flatMap(\.devices) }
    var videoSize: CGSize { active?.videoSize ?? .zero }
    var hasAudio: Bool { active?.hasAudio ?? false }
    var deviceRecording: PhoneDeviceRecording? { active?.deviceRecording }
    var androidToolsMissing: Bool { sources.contains { $0.androidToolsMissing } }
    var samples: PhoneSampleHandler? {
        get { active?.samples }
        set { active?.samples = newValue }
    }

    func start(_ device: PhoneDevice, completion: @escaping (PhoneError?) -> Void) {
        stop()
        guard let source = sources.first(where: { $0.devices.contains { $0.id == device.id } }) else { completion(.disconnected); return }
        active = source
        let layer = source.previewLayer
        layer.frame = previewLayer.bounds
        previewLayer.addSublayer(layer)
        source.start(device, completion: completion)
    }

    func stop() {
        active?.stop()
        active?.previewLayer.removeFromSuperlayer()
        active = nil
    }

    func invalidate() {
        stop()
        sources.forEach { $0.invalidate() }
    }

    func captureFrame(completion: @escaping (CGImage?) -> Void) {
        guard let active else { completion(nil); return }
        active.captureFrame(completion: completion)
    }
}

/// Receives a phone's samples for recording, on the source's queue.
protocol PhoneSampleHandler: AnyObject {
    func phoneVideo(_ sample: CMSampleBuffer)
    func phoneAudio(_ sample: CMSampleBuffer)
}

/// iPhones and iPads over USB: CoreMediaIO's screen capture devices, the path QuickTime Player uses.
final class PhoneDeviceSource: NSObject, PhoneSource, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    private(set) var devices: [PhoneDevice] = []
    var onDevicesChanged: (() -> Void)?
    var onVideoSizeChanged: (() -> Void)?
    var onError: ((PhoneError) -> Void)?
    private(set) var videoSize: CGSize = .zero
    private(set) var hasAudio = false
    let previewLayer: CALayer
    private let preview: AVCaptureVideoPreviewLayer
    private var session: AVCaptureSession?
    private var captureDevice: AVCaptureDevice?
    private var input: AVCaptureDeviceInput?
    private var formatObserver: NSObjectProtocol?
    /// The size of the last frame delivered, read on the sample queue.
    private var frameSize: CGSize = .zero
    /// The current session's outputs, made for each session: an output belongs to one session at a time, and the
    /// previous session still has its outputs until its `stopRunning` on `queue` releases it. Read on the sample queue.
    private var videoOutput = AVCaptureVideoDataOutput()
    private var audioOutput = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "com.lionheart.enshort.phone-samples", qos: .userInitiated)
    private var observers: [NSObjectProtocol] = []
    /// Frame requests waiting for the next video sample.
    private var frameRequests: [(id: UUID, completion: (CGImage?) -> Void)] = []
    /// A frame request with no frame by then (the phone locked, or stopped sending) is answered with nil.
    static let frameTimeout: TimeInterval = 3
    private let lock = NSLock()
    private var recordingHandler: PhoneSampleHandler?
    /// Set from `start` until a frame gives the screen's size: the device's format says 0 × 0 until then.
    private var needsSize = false

    var samples: PhoneSampleHandler? {
        get { lock.withLock { recordingHandler } }
        set {
            lock.withLock { recordingHandler = newValue }
            updateOutputs()
        }
    }

    override init() {
        preview = AVCaptureVideoPreviewLayer()
        preview.videoGravity = .resizeAspect
        previewLayer = preview
        super.init()
        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                self?.deviceListChanged(note)
            })
        }
        Self.allowScreenCaptureDevices { [weak self] in self?.refreshDevices() }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        if let formatObserver { NotificationCenter.default.removeObserver(formatObserver) }
        session?.stopRunning()
    }

    /// iOS devices show up as capture devices only once an app asks for them: once per process, at first use.
    private static var allowed = false
    private static func allowScreenCaptureDevices(then: @escaping () -> Void) {
        guard !allowed else { then(); return }
        allowed = true
        DispatchQueue.global(qos: .userInitiated).async {
            var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
                                                    mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                    mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            var allow: UInt32 = 1
            CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &allow)
            DispatchQueue.main.async(execute: then)
        }
    }

    private static func discover() -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType]
        if #available(macOS 14.0, *) { types = [.external] } else { types = [.externalUnknown] }
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .muxed, position: .unspecified).devices
    }

    private func refreshDevices() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = Self.discover().map { device -> PhoneDevice in
                PhoneDevice(id: device.uniqueID, name: device.localizedName, kind: PhoneDevice.appleKind(name: device.localizedName, size: nil))
            }
            DispatchQueue.main.async {
                guard let self else { return }
                let sizes = Dictionary(self.devices.map { ($0.id, $0.pixelSize) }, uniquingKeysWith: { first, _ in first })
                let updated = found.map { device -> PhoneDevice in
                    var device = device
                    device.pixelSize = sizes[device.id] ?? nil
                    device.kind = PhoneDevice.appleKind(name: device.name, size: device.pixelSize)
                    return device
                }
                guard updated != self.devices else { return }
                self.devices = updated
                self.onDevicesChanged?()
            }
        }
    }

    private func deviceListChanged(_ note: Notification) {
        if note.name == AVCaptureDevice.wasDisconnectedNotification, let device = note.object as? AVCaptureDevice, device == captureDevice {
            stop()
            onError?(.disconnected)
        }
        refreshDevices()
    }

    func start(_ device: PhoneDevice, completion: @escaping (PhoneError?) -> Void) {
        stop()
        Permissions.requestAccess(.camera) { [weak self] granted in
            guard let self else { return }
            guard granted else { completion(.permissionDenied); return }
            guard let capture = AVCaptureDevice(uniqueID: device.id) else { completion(.disconnected); return }
            if capture.isSuspended { completion(.lockedOrUntrusted); return }
            if capture.isInUseByAnotherApplication { completion(.inUse); return }
            let session = AVCaptureSession()
            do {
                let input = try AVCaptureDeviceInput(device: capture)
                guard session.canAddInput(input) else { completion(.inUse); return }
                session.addInput(input)
                self.input = input
            } catch {
                completion(capture.isInUseByAnotherApplication ? .inUse : .failed(error.localizedDescription))
                return
            }
            let outputs = Self.addOutputs(to: session, delegate: self, queue: queue)
            lock.withLock { self.videoOutput = outputs.video; self.audioOutput = outputs.audio }
            // A muxed device has an audio port only when the phone sends sound.
            hasAudio = input?.ports.contains { $0.mediaType == .audio } ?? capture.hasMediaType(.audio)
            preview.session = session
            self.session = session
            captureDevice = capture
            lock.withLock { self.needsSize = true }
            updateOutputs()
            NotificationCenter.default.addObserver(self, selector: #selector(sessionError(_:)), name: AVCaptureSession.runtimeErrorNotification, object: session)
            formatObserver = NotificationCenter.default.addObserver(forName: AVCaptureInput.Port.formatDescriptionDidChangeNotification, object: nil,
                                                                    queue: .main) { [weak self] _ in self?.formatChanged() }
            queue.async { [weak self] in
                session.startRunning()
                DispatchQueue.main.async {
                    guard let self, self.session === session else { return }
                    self.formatChanged()
                    completion(session.isRunning ? nil : .lockedOrUntrusted)
                }
            }
        }
    }

    /// Full resolution BGRA video, only delivered while a frame or a recording wants it, and the phone's sound.
    static func addOutputs(to session: AVCaptureSession, delegate: AVCaptureVideoDataOutputSampleBufferDelegate & AVCaptureAudioDataOutputSampleBufferDelegate,
                           queue: DispatchQueue) -> (video: AVCaptureVideoDataOutput, audio: AVCaptureAudioDataOutput) {
        let video = AVCaptureVideoDataOutput()
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        video.alwaysDiscardsLateVideoFrames = true
        video.setSampleBufferDelegate(delegate, queue: queue)
        if session.canAddOutput(video) { session.addOutput(video) }
        let audio = AVCaptureAudioDataOutput()
        audio.setSampleBufferDelegate(delegate, queue: queue)
        if session.canAddOutput(audio) { session.addOutput(audio) }
        return (video, audio)
    }

    func stop() {
        guard let session else { return }
        NotificationCenter.default.removeObserver(self, name: AVCaptureSession.runtimeErrorNotification, object: session)
        if let formatObserver { NotificationCenter.default.removeObserver(formatObserver) }
        formatObserver = nil
        self.session = nil
        captureDevice = nil
        input = nil
        preview.session = nil
        queue.async { session.stopRunning() }
        let waiting = lock.withLock { () -> [(CGImage?) -> Void] in
            let requests = frameRequests
            frameRequests = []
            needsSize = false
            return requests.map(\.completion)
        }
        waiting.forEach { $0(nil) }
        videoSize = .zero
        queue.async { [weak self] in self?.frameSize = .zero }
    }

    /// Posted on the session's thread.
    @objc private func sessionError(_ note: Notification) {
        let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
        DispatchQueue.main.async { [weak self] in
            guard let self, self.session != nil else { return }
            let inUse = self.captureDevice?.isInUseByAnotherApplication == true || error?.code == .deviceInUseByAnotherApplication
            self.onError?(inUse ? .inUse : .failed(error?.localizedDescription ?? L("The phone stopped sending its screen.")))
        }
    }

    /// The picture's size, which changes when the phone turns: the input port's format follows the phone.
    private func formatChanged() {
        guard let format = input?.ports.first(where: { $0.mediaType == .video })?.formatDescription ?? captureDevice?.activeFormat.formatDescription else { return }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        updateVideoSize(CGSize(width: CGFloat(dimensions.width), height: CGFloat(dimensions.height)))
    }

    private func updateVideoSize(_ size: CGSize) {
        guard session != nil, size.width > 0, size != videoSize else { return }
        videoSize = size
        if let index = devices.firstIndex(where: { $0.id == captureDevice?.uniqueID }) {
            devices[index].pixelSize = size
            devices[index].kind = PhoneDevice.appleKind(name: devices[index].name, size: size)
            onDevicesChanged?()
        }
        onVideoSizeChanged?()
    }

    func captureFrame(completion: @escaping (CGImage?) -> Void) {
        guard session != nil else { completion(nil); return }
        let id = UUID()
        lock.withLock { frameRequests.append((id, completion)) }
        updateOutputs()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.frameTimeout) { [weak self] in
            guard let self else { return }
            let expired = self.lock.withLock { () -> ((CGImage?) -> Void)? in
                guard let index = self.frameRequests.firstIndex(where: { $0.id == id }) else { return nil }
                return self.frameRequests.remove(at: index).completion
            }
            guard let expired else { return }
            expired(nil)
            self.updateOutputs()
        }
    }

    /// Frames reach the app only while someone waits for one or records: the preview layer alone costs the app nothing.
    private func updateOutputs() {
        let (active, recording, video, audio) = lock.withLock {
            (!frameRequests.isEmpty || recordingHandler != nil || needsSize, recordingHandler != nil, videoOutput, audioOutput)
        }
        video.connection(with: .video)?.isEnabled = active
        audio.connection(with: .audio)?.isEnabled = recording
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let (video, audio) = lock.withLock { (videoOutput, audioOutput) }
        if output === audio {
            samples?.phoneAudio(sampleBuffer)
            return
        }
        // A sample from the previous session, still stopping.
        guard output === video else { return }
        // Frames also tell the size, in case a turn came without a format change.
        if let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) {
            let size = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
            let sized = lock.withLock { () -> Bool in let first = needsSize; needsSize = false; return first }
            if size != frameSize || sized {
                frameSize = size
                DispatchQueue.main.async { [weak self] in
                    self?.updateVideoSize(size)
                    if sized { self?.updateOutputs() }
                }
            }
        }
        let requests = lock.withLock { () -> [(CGImage?) -> Void] in let requests = frameRequests; frameRequests = []; return requests.map(\.completion) }
        if !requests.isEmpty, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) {
            // Copied out on another queue: the image VideoToolbox makes keeps the capture buffer, which the
            // recording needs back, for as long as the screenshot is kept.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let image = Self.image(from: pixels)
                DispatchQueue.main.async {
                    requests.forEach { $0(image) }
                    self?.updateOutputs()
                }
            }
        } else if !requests.isEmpty {
            DispatchQueue.main.async { requests.forEach { $0(nil) } }
        }
        samples?.phoneVideo(sampleBuffer)
    }
}

extension PhoneDeviceSource {
    /// A frame as an image with its own pixels, in the color space the phone tagged it with (sRGB when it didn't).
    static func image(from pixels: CVPixelBuffer) -> CGImage? {
        var wrapped: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &wrapped)
        guard let wrapped else { return nil }
        let tagged = wrapped.colorSpace.flatMap { space -> CGColorSpace? in
            guard space.model == .rgb, let name = space.name as String?, name != "kCGColorSpaceDeviceRGB" else { return nil }
            return space
        }
        guard let space = tagged ?? CGColorSpace(name: CGColorSpace.sRGB) else { return wrapped }
        guard let context = CGContext(data: nil, width: wrapped.width, height: wrapped.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return wrapped }
        context.interpolationQuality = .none
        context.draw(wrapped, in: CGRect(x: 0, y: 0, width: wrapped.width, height: wrapped.height))
        return context.makeImage() ?? wrapped
    }
}

// MARK: - Device frame

/// A generic rounded device frame drawn around a phone screen: no product artwork.
enum PhoneBezel {
    /// Corner radius of the screen, as a fraction of its shorter side.
    static func screenRadius(_ size: CGSize, kind: PhoneDevice.Kind) -> CGFloat {
        min(size.width, size.height) * (kind == .android ? 0.09 : kind == .iPad ? 0.035 : 0.135)
    }
    /// Width of the frame around the screen.
    static func width(_ size: CGSize) -> CGFloat { round(min(size.width, size.height) * 0.04) }

    /// A device frame's shapes around a screen shown in `screen`, in that rect's units (a screenshot's or a video's
    /// pixels): fill `outer` with the frame's color, stroke `edge` `edgeWidth` wide in `edgeColor(for:)`, and show
    /// the screen clipped to `screen`.
    struct Shape {
        let outerRect: CGRect
        let outer: CGPath
        let edge: CGPath
        let edgeWidth: CGFloat
        let screen: CGPath
    }

    static func shape(around screen: CGRect, kind: PhoneDevice.Kind) -> Shape {
        let bezel = width(screen.size), inner = screenRadius(screen.size, kind: kind)
        let outerRect = screen.insetBy(dx: -bezel, dy: -bezel)
        // A hairline highlight along the edge, so a dark frame reads against a dark background.
        let edge = max(1, bezel * 0.08)
        return Shape(outerRect: outerRect,
                     outer: CGPath(roundedRect: outerRect, cornerWidth: inner + bezel, cornerHeight: inner + bezel, transform: nil),
                     edge: CGPath(roundedRect: outerRect.insetBy(dx: edge / 2, dy: edge / 2), cornerWidth: inner + bezel - edge / 2,
                                  cornerHeight: inner + bezel - edge / 2, transform: nil),
                     edgeWidth: edge,
                     screen: CGPath(roundedRect: screen, cornerWidth: inner, cornerHeight: inner, transform: nil))
    }

    /// The edge's hairline on a frame of `color`.
    static func edgeColor(for color: NSColor) -> NSColor { NSColor(white: 1, alpha: color.perceivedBrightness < 0.5 ? 0.16 : 0.5) }

    /// The screenshot inside a frame of `color`, with transparent corners.
    static func compose(_ screen: CGImage, color: NSColor, kind: PhoneDevice.Kind) -> CGImage? {
        let size = CGSize(width: screen.width, height: screen.height)
        let bezel = width(size)
        let canvas = CGSize(width: size.width + bezel * 2, height: size.height + bezel * 2)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let screenRect = CGRect(x: bezel, y: bezel, width: size.width, height: size.height)
        let shape = shape(around: screenRect, kind: kind)
        context.addPath(shape.outer)
        context.setFillColor(color.cgColor)
        context.fillPath()
        context.addPath(shape.edge)
        context.setStrokeColor(edgeColor(for: color).cgColor)
        context.setLineWidth(shape.edgeWidth)
        context.strokePath()
        context.addPath(shape.screen)
        context.clip()
        context.interpolationQuality = .none
        context.draw(screen, in: screenRect)
        return context.makeImage()
    }
}

extension RecordingEvents {
    /// A phone recording's events: only what it was recorded of, for the editor's device frame. No pointer, clicks or
    /// keys; phones are recorded at up to 60 fps.
    static func phone(_ device: PhoneDevice, frame: PhoneFrameColor, duration: Double, pixelSize: CGSize) -> RecordingEvents {
        let scale = device.pixelScale
        let source = Source(kind: .phone, frame: .init(x: 0, y: 0, width: Double(pixelSize.width / scale), height: Double(pixelSize.height / scale)),
                            scale: Double(scale), videoSize: .init(width: Double(pixelSize.width), height: Double(pixelSize.height)), displayID: 0,
                            windowID: nil, app: device.name, device: Device(device.kind, frame: frame))
        let nothing = InVideo(cursor: false, clicks: false, keys: false, camera: false)
        return RecordingEvents(duration: duration, framesPerSecond: 60, source: source, inVideo: nothing, shows: nothing)
    }
}

extension RecordingEvents.Device {
    init(_ kind: PhoneDevice.Kind, frame: PhoneFrameColor) {
        switch kind {
        case .iPhone: self.kind = .iPhone
        case .iPad: self.kind = .iPad
        case .android: self.kind = .android
        }
        switch frame {
        case .graphite: frameColor = .graphite
        case .silver: frameColor = .silver
        case .gold: frameColor = .gold
        }
    }

    /// The kind `PhoneBezel` draws.
    var phoneKind: PhoneDevice.Kind {
        switch kind {
        case .iPhone: return .iPhone
        case .iPad: return .iPad
        case .android: return .android
        }
    }

    var color: NSColor {
        switch frameColor {
        case .graphite: return PhoneFrameColor.graphite.color
        case .silver: return PhoneFrameColor.silver.color
        case .gold: return PhoneFrameColor.gold.color
        }
    }
}

/// A phone screenshot as it goes to history: framed or not, at the phone's point size. Off the main thread.
enum PhoneScreenshot {
    static func image(_ screen: CGImage, device: PhoneDevice, framed: Bool, color: NSColor) -> CGImage {
        framed ? PhoneBezel.compose(screen, color: color, kind: device.kind) ?? screen : screen
    }

    static func document(_ image: CGImage, device: PhoneDevice) throws -> CaptureDocument {
        let scale = device.pixelScale
        return try CaptureDocument(image: image, logicalSize: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale),
                                   title: device.name, kind: .fullscreen, sourceApp: device.name)
    }
}
