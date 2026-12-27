import Cocoa
import ImageIO

// MARK: - adb

/// Runs adb. Checks replace it with a fake that answers like a phone would.
protocol AdbRunner: AnyObject {
    /// Where adb is; nil when it isn't installed.
    var adbURL: URL? { get }
    /// Runs `adb arguments…` off the main thread and calls back on the main thread with its output.
    func run(_ arguments: [String], timeout: TimeInterval, completion: @escaping (Result<Data, Error>) -> Void)
    /// Starts `adb arguments…` that runs until stopped (screenrecord); `exited` is called on the main thread.
    func launch(_ arguments: [String], exited: @escaping (Int32) -> Void) throws -> AdbTask
}

protocol AdbTask: AnyObject {
    var isRunning: Bool { get }
    func terminate()
}

enum AdbError: LocalizedError, Equatable {
    case missing
    case failed(String)
    case timedOut
    var errorDescription: String? {
        switch self {
        case .missing: return L("adb isn't installed.")
        case .failed(let message): return message
        case .timedOut: return L("The phone didn't answer in time.")
        }
    }
}

/// The adb of the Android SDK or Homebrew; a Mac app doesn't get the shell's PATH, so the usual places are searched too.
final class ProcessAdbRunner: AdbRunner {
    let adbURL: URL?

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        adbURL = Self.locate(environment: environment)
    }

    static func locate(environment: [String: String], fileExists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        var candidates: [String] = []
        for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
            if let sdk = environment[key], !sdk.isEmpty { candidates.append((sdk as NSString).appendingPathComponent("platform-tools/adb")) }
        }
        candidates += (environment["PATH"] ?? "").split(separator: ":").map { ($0 as NSString).appendingPathComponent("adb") }
        let home = environment["HOME"] ?? NSHomeDirectory()
        candidates += [(home as NSString).appendingPathComponent("Library/Android/sdk/platform-tools/adb"),
                       "/opt/homebrew/bin/adb", "/usr/local/bin/adb", "/opt/homebrew/share/android-commandlinetools/platform-tools/adb",
                       "/usr/local/share/android-commandlinetools/platform-tools/adb"]
        return candidates.first(where: fileExists).map { URL(fileURLWithPath: $0) }
    }

    private static let queue = DispatchQueue(label: "com.lionheart.enshort.adb", qos: .userInitiated, attributes: .concurrent)

    func run(_ arguments: [String], timeout: TimeInterval, completion: @escaping (Result<Data, Error>) -> Void) {
        guard let adbURL else { completion(.failure(AdbError.missing)); return }
        Self.queue.async {
            let process = Process()
            process.executableURL = adbURL
            process.arguments = arguments
            let output = Pipe(), errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            var data = Data(), errorData = Data()
            let reading = DispatchGroup()
            // Both read while it runs: a screenshot is larger than the pipe's buffer, and adb blocks on a full one.
            reading.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                data = output.fileHandleForReading.readDataToEndOfFile()
                reading.leave()
            }
            reading.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                errorData = errors.fileHandleForReading.readDataToEndOfFile()
                reading.leave()
            }
            let result: Result<Data, Error>
            do {
                try process.run()
                let deadline = DispatchTime.now() + timeout
                if reading.wait(timeout: deadline) == .timedOut {
                    process.terminate()
                    result = .failure(AdbError.timedOut)
                } else {
                    process.waitUntilExit()
                    if process.terminationStatus == 0 {
                        result = .success(data)
                    } else {
                        let message = String(data: errorData, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        result = .failure(AdbError.failed(message.isEmpty ? L("adb stopped with an error.") : message))
                    }
                }
            } catch {
                // Never launched: close the ends it would have, so the reads end.
                try? output.fileHandleForWriting.close()
                try? errors.fileHandleForWriting.close()
                result = .failure(error)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func launch(_ arguments: [String], exited: @escaping (Int32) -> Void) throws -> AdbTask {
        guard let adbURL else { throw AdbError.missing }
        let process = Process()
        process.executableURL = adbURL
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { process in
            let status = process.terminationStatus
            DispatchQueue.main.async { exited(status) }
        }
        try process.run()
        return ProcessTask(process: process)
    }

    private final class ProcessTask: AdbTask {
        let process: Process
        init(process: Process) { self.process = process }
        var isRunning: Bool { process.isRunning }
        func terminate() { process.interrupt() }
    }
}

// MARK: - Android source

/// Android phones over adb: `adb devices -l` lists them, `screencap` gives the picture (a few times a second for the
/// preview, at full resolution for a screenshot) and `screenrecord` records on the phone, copied over when it stops.
final class AndroidPhoneSource: PhoneSource, PhoneDeviceRecording {
    let runner: AdbRunner
    private(set) var devices: [PhoneDevice] = []
    /// Phones that are connected but haven't allowed this Mac (serial → state).
    private(set) var pendingStates: [String: String] = [:]
    var onDevicesChanged: (() -> Void)?
    var onVideoSizeChanged: (() -> Void)?
    var onError: ((PhoneError) -> Void)?
    let previewLayer = CALayer()
    private(set) var videoSize: CGSize = .zero
    var hasAudio: Bool { false }
    var samples: PhoneSampleHandler?
    var deviceRecording: PhoneDeviceRecording? { device == nil ? nil : self }
    var androidToolsMissing: Bool { runner.adbURL == nil }
    /// Seconds between device list refreshes, and between preview frames.
    let listInterval: TimeInterval
    let previewInterval: TimeInterval
    private var device: PhoneDevice?
    private var listTimer: Timer?
    private var previewTimer: Timer?
    private var listing = false
    private var capturingPreview = false
    private var generation = 0
    private(set) var previewFrames = 0
    /// Recording on the phone; nil again as soon as Stop is pressed, so closing the window or another phone can't
    /// cancel a recording that is being copied.
    private var recording: PhoneRecording?
    private final class PhoneRecording {
        let serial: String
        let path: String
        var task: AdbTask?
        private(set) var hasExited = false
        var onExit: (() -> Void)?
        init(serial: String, path: String) { self.serial = serial; self.path = path }
        func exited() { hasExited = true; onExit?() }
    }
    /// The phone went away mid-recording: its file can't be copied.
    private var recordingLost = false
    /// screenrecord stops by itself after 3 minutes.
    let maximumDuration: TimeInterval = 180

    init(runner: AdbRunner = ProcessAdbRunner(), listInterval: TimeInterval = 2, previewInterval: TimeInterval = 0.4) {
        self.runner = runner
        self.listInterval = listInterval
        self.previewInterval = previewInterval
        previewLayer.contentsGravity = .resizeAspect
        previewLayer.actions = ["contents": NSNull()]
        guard runner.adbURL != nil else { return }
        refreshDevices()
        listTimer = Timer.scheduledTimer(withTimeInterval: listInterval, repeats: true) { [weak self] _ in self?.refreshDevices() }
    }

    deinit {
        listTimer?.invalidate()
        previewTimer?.invalidate()
        recording?.task?.terminate()
    }

    /// Stops polling (the window closed).
    func invalidate() {
        listTimer?.invalidate()
        listTimer = nil
        stop()
    }

    // MARK: Devices

    func refreshDevices() {
        guard !listing else { return }
        listing = true
        runner.run(["devices", "-l"], timeout: 10) { [weak self] result in
            guard let self else { return }
            self.listing = false
            guard case .success(let data) = result else { return }
            self.update(Self.parseDevices(String(decoding: data, as: UTF8.self)))
        }
    }

    struct Listing: Equatable {
        var ready: [PhoneDevice] = []
        var pending: [String: String] = [:]
    }

    /// `adb devices -l`: "SERIAL  device usb:1-1 product:x model:Pixel_9 device:y transport_id:2", or "unauthorized" / "offline".
    static func parseDevices(_ output: String) -> Listing {
        var listing = Listing()
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 2, !line.hasPrefix("List of devices"), !line.hasPrefix("*") else { continue }
            let serial = fields[0], state = fields[1]
            guard state == "device" else {
                listing.pending[serial] = state
                // Connected but not allowed yet: listed, so the window can say what to do.
                if state == "unauthorized" {
                    listing.ready.append(PhoneDevice(id: "adb:" + serial, name: L("Android phone"), kind: .android, isReady: false))
                }
                continue
            }
            var properties: [String: String] = [:]
            for field in fields.dropFirst(2) {
                let parts = field.split(separator: ":", maxSplits: 1).map(String.init)
                if parts.count == 2 { properties[parts[0]] = parts[1] }
            }
            let name = (properties["model"] ?? properties["device"] ?? serial).replacingOccurrences(of: "_", with: " ")
            // Wireless debugging serials are an address and port ("192.168.1.5:5555") or an mDNS name.
            let network = serial.contains(":") || serial.contains("._adb-tls-connect.")
            listing.ready.append(PhoneDevice(id: "adb:" + serial, name: name, kind: .android, connection: network ? .network : .usb))
        }
        return listing
    }

    private func update(_ listing: Listing) {
        let previous = Dictionary(devices.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let merged = listing.ready.map { device -> PhoneDevice in
            var device = device
            device.pixelSize = previous[device.id]?.pixelSize
            device.scale = previous[device.id]?.scale
            return device
        }
        guard merged != devices || listing.pending != pendingStates else { return }
        devices = merged
        pendingStates = listing.pending
        if let device, !merged.contains(where: { $0.id == device.id }) {
            let wasRecording = recording != nil
            stop()
            if !wasRecording { onError?(.disconnected) }
        }
        onDevicesChanged?()
    }

    private func serial(_ device: PhoneDevice) -> String { String(device.id.dropFirst(4)) }

    // MARK: Showing

    func start(_ device: PhoneDevice, completion: @escaping (PhoneError?) -> Void) {
        stop()
        guard runner.adbURL != nil else { completion(.failed(L("adb isn't installed."))); return }
        guard device.isReady else { completion(.notAuthorized); return }
        self.device = device
        generation += 1
        let generation = self.generation
        let serial = serial(device)
        // The density gives the screenshot's point size; the first frame starts the preview.
        runner.run(["-s", serial, "shell", "wm", "density"], timeout: 5) { [weak self] result in
            guard let self, self.generation == generation, case .success(let data) = result,
                  let density = Self.parseDensity(String(decoding: data, as: UTF8.self)) else { return }
            self.device?.scale = density / 160
            if let index = self.devices.firstIndex(where: { $0.id == device.id }) { self.devices[index].scale = density / 160 }
        }
        screencap(serial) { [weak self] image, error in
            guard let self, self.generation == generation else { return }
            guard let image else {
                self.device = nil
                completion(error ?? .failed(L("The phone stopped sending its screen.")))
                return
            }
            self.show(image)
            self.previewTimer = Timer.scheduledTimer(withTimeInterval: self.previewInterval, repeats: true) { [weak self] _ in self?.pollPreview() }
            completion(nil)
        }
    }

    /// "Physical density: 420", with "Override density: 480" when changed in Display size.
    static func parseDensity(_ output: String) -> CGFloat? {
        var physical: CGFloat?, override: CGFloat?
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let value = Double(parts[1]), value > 0 else { continue }
            if parts[0].hasPrefix("Override") { override = CGFloat(value) } else if parts[0].hasPrefix("Physical") { physical = CGFloat(value) }
        }
        return override ?? physical
    }

    func stop() {
        generation += 1
        previewTimer?.invalidate()
        previewTimer = nil
        capturingPreview = false
        if recording != nil {
            cancelRecording()
            recordingLost = true
        }
        device = nil
        previewLayer.contents = nil
        videoSize = .zero
    }

    private func pollPreview() {
        // One screenshot at a time; a slow phone just updates less often.
        guard let device, !capturingPreview, recording == nil else { return }
        capturingPreview = true
        let generation = self.generation
        screencap(serial(device)) { [weak self] image, _ in
            guard let self, self.generation == generation else { return }
            self.capturingPreview = false
            // One that comes back after recording started stays out too.
            if let image, self.recording == nil { self.show(image) }
        }
    }

    private func show(_ image: CGImage) {
        previewFrames += 1
        previewLayer.contents = image
        let size = CGSize(width: image.width, height: image.height)
        guard size != videoSize else { return }
        videoSize = size
        if let index = devices.firstIndex(where: { $0.id == device?.id }) {
            devices[index].pixelSize = size
            onDevicesChanged?()
        }
        onVideoSizeChanged?()
    }

    /// `adb exec-out screencap -p`: a PNG of the screen at full resolution, decoded off the main thread.
    private func screencap(_ serial: String, completion: @escaping (CGImage?, PhoneError?) -> Void) {
        runner.run(["-s", serial, "exec-out", "screencap", "-p"], timeout: 10) { result in
            switch result {
            case .failure(let error):
                let message = (error as? AdbError)?.errorDescription ?? error.localizedDescription
                completion(nil, message.contains("unauthorized") ? .notAuthorized : message.contains("not found") ? .disconnected : .failed(message))
            case .success(let data):
                DispatchQueue.global(qos: .userInitiated).async {
                    let image = CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                    DispatchQueue.main.async { completion(image, image == nil ? .failed(L("The phone stopped sending its screen.")) : nil) }
                }
            }
        }
    }

    func captureFrame(completion: @escaping (CGImage?) -> Void) {
        guard let device else { completion(nil); return }
        screencap(serial(device)) { image, _ in completion(image) }
    }

    // MARK: Recording

    func startRecording(completion: @escaping (Error?) -> Void) {
        guard let device, recording == nil else { completion(AdbError.failed(L("The phone is already recording."))); return }
        let started = PhoneRecording(serial: serial(device), path: "/sdcard/neatshot-\(UUID().uuidString.prefix(8)).mp4")
        do {
            started.task = try runner.launch(["-s", started.serial, "shell", "screenrecord", "--bit-rate", "12000000", started.path]) { _ in
                started.exited()
            }
            recording = started
            recordingLost = false
            completion(nil)
        } catch {
            completion(error)
        }
    }

    func stopRecording(completion: @escaping (Result<URL, Error>) -> Void) {
        guard let stopping = recording, let task = stopping.task else {
            let lost = recordingLost
            recordingLost = false
            completion(.failure(AdbError.failed(lost ? L("The phone was disconnected before its recording could be copied to this Mac.") : L("The phone isn't recording."))))
            return
        }
        recording = nil
        let serial = stopping.serial, path = stopping.path, runner = runner
        let local = PhoneRecorder.temporaryURL()
        var finished = false
        func pull() {
            guard !finished else { return }
            finished = true
            stopping.onExit = nil
            // screenrecord finishes writing its file as it exits.
            runner.run(["-s", serial, "pull", path, local.path], timeout: 120) { result in
                runner.run(["-s", serial, "shell", "rm", "-f", path], timeout: 10) { _ in }
                switch result {
                case .success where FileManager.default.fileExists(atPath: local.path): completion(.success(local))
                case .success: completion(.failure(AdbError.failed(L("The recording couldn't be copied from the phone."))))
                case .failure(let error):
                    try? FileManager.default.removeItem(at: local)
                    completion(.failure(error))
                }
            }
        }
        stopping.onExit = { pull() }
        // SIGINT on the phone lets screenrecord finish the file; interrupting the local adb alone may not reach it.
        runner.run(["-s", serial, "shell", "pkill", "-INT", "screenrecord"], timeout: 10) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if task.isRunning { task.terminate() } else { pull() } }
        }
        if stopping.hasExited || !task.isRunning { pull() }
    }

    func cancelRecording() {
        guard let cancelled = recording else { return }
        recording = nil
        let runner = runner, serial = cancelled.serial, path = cancelled.path
        runner.run(["-s", serial, "shell", "pkill", "-INT", "screenrecord"], timeout: 10) { _ in
            runner.run(["-s", serial, "shell", "rm", "-f", path], timeout: 10) { _ in }
        }
        cancelled.task?.terminate()
    }

    #if DEBUG
    var isPreviewPollingForTesting: Bool { previewTimer != nil }
    var isListingForTesting: Bool { listTimer != nil }
    func pollPreviewForTesting() { pollPreview() }
    #endif
}
