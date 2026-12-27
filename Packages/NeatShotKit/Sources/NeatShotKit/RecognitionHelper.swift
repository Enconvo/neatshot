import Foundation
import CoreGraphics
import MachO
import Vision

/// Text is read in helper processes, `NeatShot --recognize`. Vision on macOS 27 sometimes never returns from a reading,
/// and after that no reading in the same process works (`VisionGuard`), but a new process reads normally. So a helper
/// that stalls is killed, and the reading is tried once more in a new one. The helper is this executable: signed with
/// the app and in its bundle, so it shares the models compiled for it. One is started when a reading needs it and reads
/// one image at a time; at most two run at once. A helper exits a minute after its last reading, when its input closes,
/// or when the app quits, also while a reading is stuck. When none can be started, or it's another build (an update
/// replaced the app while it ran), text is read in this process, guarded as before.
enum RecognitionHelper {
    static let protocolVersion = 1
    /// Pixels above this size go through a file in the app's caches folder instead of the pipe.
    static let largeImageBytes = 16 * 1024 * 1024
    /// Helpers left without a reading longer than this are ended here rather than reused: each exits after a minute.
    private static let reuseLimit: TimeInterval = 50

    private static let lock = NSLock()
    private static var idleHelpers: [Helper] = []
    private static let slots = DispatchSemaphore(value: 2)
    private static var unavailable: String?
    private static var stallsInARow = 0, warm = false, lastID: UInt64 = 0, cleanedSpillFolder = false
    /// Set in a helper, which reads in its own process.
    private static var isHelper = false

    /// Whether readings go to helpers.
    static var isAvailable: Bool {
        #if DEBUG
        // Checks that stand in for Vision do so in this process.
        if VisionGuard.performerForTesting != nil || !isEnabledForTesting { return false }
        #endif
        return !isHelper && lock.withLock { unavailable == nil }
    }

    /// A reading stalled in two helpers one after another, with no reading finished since.
    static var keepsStalling: Bool { lock.withLock { stallsInARow >= 2 } }

    /// This build: an update or a reinstall that replaced the executable while the app ran starts helpers that differ.
    static let build: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(protocolVersion) \(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? "")) \(executableUUID)"
    }()

    // MARK: Reading, in the app

    /// Reads `image` in a helper; nil when no helper can, and the caller reads in this process. Blocks; nothing here
    /// waits for the main queue.
    static func recognize(_ image: CGImage, languages: RecognitionLanguages, cancellation: RecognitionCancellation) throws -> CaptureRecognitionResult? {
        guard isAvailable else { return nil }
        while slots.wait(timeout: .now() + 0.25) == .timedOut { if cancellation.isCancelled { throw CancellationError() } }
        defer { slots.signal() }
        #if DEBUG
        lock.withLock { busy += 1; mostBusyForTesting = max(mostBusyForTesting, busy) }
        defer { lock.withLock { busy -= 1 } }
        #endif
        guard let request = Request(image) else { return nil }
        defer { request.removeFile() }
        // The helper reads at the priority asked for, never below utility (`VisionGuard`).
        let qos = max(qos_class_self().rawValue, QOS_CLASS_UTILITY.rawValue)
        var attempts = 0
        while attempts < 2 {
            if cancellation.isCancelled { throw CancellationError() }
            guard let helper = checkOut() else { return nil }
            switch read(request, languages: languages, qos: qos, in: helper, afterStall: attempts > 0, cancellation: cancellation) {
            case .read(let result):
                checkIn(helper)
                lock.withLock { stallsInARow = 0; warm = true }
                return result
            case .cancelled(let reusable):
                if reusable { checkIn(helper) } else { helper.end() }
                throw CancellationError()
            case .failed(let message):
                checkIn(helper)
                throw message.map(RecognitionError.failed) ?? CaptureError.imageUnavailable
            case .gone:
                // It exited, idle, before the reading reached it.
                helper.end()
            case .stalled:
                helper.end()
                lock.withLock { stallsInARow += 1 }
                attempts += 1
                NSLog("Text recognition stalled in helper %d on a %d × %d image; %@", helper.pid, image.width, image.height,
                      attempts < 2 ? "trying a new one" : "giving up")
            }
        }
        throw RecognitionError.notResponding
    }

    private enum Outcome { case read(CaptureRecognitionResult), cancelled(reusable: Bool), failed(String?), gone, stalled }

    /// `afterStall`: the reading is done again after it stalled in another helper, and is given as long as a first
    /// one. Vision prepares some text once (a script it hasn't read since the app was updated) and keeps that only
    /// when the reading finishes: about 28 s on a busy mini. A helper ended at the usual timeout would leave it to
    /// the next one, which would end too.
    private static func read(_ request: Request, languages: RecognitionLanguages, qos: UInt32, in helper: Helper, afterStall: Bool,
                             cancellation: RecognitionCancellation) -> Outcome {
        let (id, isWarm) = lock.withLock { () -> (UInt64, Bool) in lastID += 1; return (lastID, warm && !afterStall) }
        var message = RecognitionMessage(kind: .read, id: id)
        message.image = request.pixels; message.qos = qos; message.warm = isWarm
        message.languages = languages.codes; message.detectsLanguage = languages.detects
        let patience = watchdog(for: request.pixels, warm: isWarm)
        #if DEBUG
        let started = ProcessInfo.processInfo.systemUptime
        #endif
        func trace(_ phase: String) {
            #if DEBUG
            let event = ReadingTrace(request: id, helper: helper.pid, phase: phase,
                                     elapsed: ProcessInfo.processInfo.systemUptime - started, budget: patience,
                                     width: request.pixels.width, height: request.pixels.height, warm: isWarm,
                                     afterStall: afterStall, languages: languages.codes, detectsLanguage: languages.detects, qos: qos)
            lock.withLock {
                guard tracesReadings else { return }
                readingTrace.append(event)
                if readingTrace.count > 512 { readingTrace.removeFirst(readingTrace.count - 512) }
            }
            #endif
        }
        #if DEBUG
        message.test = lock.withLock { () -> String? in
            lastSentToForTesting = helper.pid
            sentWarmForTesting.append(isWarm)
            return testBehaviorsForTesting.isEmpty ? nil : testBehaviorsForTesting.removeFirst()
        }
        #endif
        trace("send")
        guard helper.send(message, payload: request.payload) else {
            trace("sendFailed")
            return helper.readings > 0 ? .gone : .stalled
        }
        // Each step of a reading reports progress, and each step stalls within its own timeout in the helper; this
        // waits longer, for a helper that stopped answering altogether.
        var deadline = Date() + patience, cancelled = false
        while true {
            if !cancelled, cancellation.isCancelled {
                cancelled = true
                trace("cancelRequested")
                _ = helper.send(RecognitionMessage(kind: .cancel, id: id))
                deadline = Date() + 3
            }
            switch helper.next(waiting: 0.25) {
            case .message(let reply) where reply.id == id:
                switch (reply.kind, reply.failure) {
                case (.progress, _):
                    trace("progress")
                    if !cancelled { deadline = Date() + patience }
                case (.result, _):
                    trace("result")
                    #if DEBUG
                    lock.withLock { lastReadingForTesting = (helper.pid, reply.qos, request.pixels.file != nil) }
                    #endif
                    return cancelled ? .cancelled(reusable: true) : .read(reply.result ?? CaptureRecognitionResult())
                case (.failure, .stalled?):
                    trace("stalled")
                    return cancelled ? .cancelled(reusable: false) : .stalled
                case (.failure, _):
                    trace("failure." + (reply.failure?.rawValue ?? "unknown"))
                    return cancelled ? .cancelled(reusable: true) : .failed(reply.message)
                default: break
                }
            case .message: break
            // Its output closed before the answer: as good as stalled.
            case .closed:
                trace("closed")
                return cancelled ? .cancelled(reusable: false) : .stalled
            case .nothing:
                if Date() > deadline {
                    trace("watchdog")
                    return cancelled ? .cancelled(reusable: false) : .stalled
                }
            }
        }
    }

    private static func watchdog(for pixels: RecognitionPixels, warm: Bool) -> TimeInterval {
        #if DEBUG
        if let watchdogForTesting { return watchdogForTesting }
        #endif
        return (warm ? VisionGuard.usualTimeout(width: pixels.width, height: pixels.height) : VisionGuard.coldTimeout) + 10
    }

    /// An idle helper that's still there, or a new one that answered as this build.
    private static func checkOut() -> Helper? {
        while let helper = lock.withLock({ idleHelpers.popLast() }) {
            if helper.isReusable(within: reuseLimit) { return helper }
            helper.end()
        }
        guard let executable = Bundle.main.executableURL else { disable("there's no executable"); return nil }
        let helper: Helper, started = Date()
        do { helper = try Helper(executable: executable, environment: environment) } catch { disable("it couldn't start: \(error)"); return nil }
        let deadline = Date() + 15
        while Date() < deadline {
            switch helper.next(waiting: 0.25) {
            case .message(let hello) where hello.kind == .hello:
                #if DEBUG
                let build = buildForTesting ?? self.build
                #endif
                guard hello.build == build else { helper.end(); disable("it's another build (\(hello.build ?? "?"))"); return nil }
                #if DEBUG
                lock.withLock { lastStartForTesting = Date().timeIntervalSince(started) }
                #endif
                return helper
            case .closed: helper.end(); disable("it exited at once"); return nil
            default: continue
            }
        }
        helper.end()
        disable("it didn't answer")
        return nil
    }

    private static func checkIn(_ helper: Helper) {
        helper.lastUsed = Date()
        helper.readings += 1
        lock.withLock { idleHelpers.append(helper) }
    }

    private static func disable(_ reason: String) {
        NSLog("Text recognition runs in NeatShot itself: a helper isn't used because %@", reason)
        lock.withLock { unavailable = reason }
    }

    private static var environment: [String: String] {
        #if DEBUG
        return ProcessInfo.processInfo.environment.merging(helperEnvironmentForTesting) { $1 }
        #else
        return ProcessInfo.processInfo.environment
        #endif
    }

    /// The image to read, as pixels a helper can rebuild; large ones in a file the helper maps.
    private final class Request {
        private(set) var pixels: RecognitionPixels
        private let data: CFData

        init?(_ image: CGImage) {
            guard let (pixels, data) = RecognitionPixels.of(image) else { return nil }
            self.pixels = pixels
            self.data = data
            guard CFDataGetLength(data) > RecognitionHelper.largeImageBytes else { return }
            guard let file = RecognitionHelper.spill(data) else { return nil }
            self.pixels.file = file.path
        }

        /// The pixels for the pipe; nil when they're in a file.
        var payload: UnsafeRawBufferPointer? {
            guard pixels.file == nil, let bytes = CFDataGetBytePtr(data) else { return nil }
            return UnsafeRawBufferPointer(start: bytes, count: CFDataGetLength(data))
        }

        /// The helper deletes the file when it's done; this deletes it in any case, e.g. after the helper was killed.
        func removeFile() { if let file = pixels.file { unlink(file) } }
    }

    static var spillFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "ENShot", isDirectory: true)
            .appendingPathComponent("Recognition", isDirectory: true)
    }

    private static func spill(_ data: CFData) -> URL? {
        let folder = spillFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if lock.withLock({ () -> Bool in defer { cleanedSpillFolder = true }; return !cleanedSpillFolder }) {
            // Left by a NeatShot that was killed mid-reading.
            let old = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in old where ((try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) < Date() - 3600 {
                try? FileManager.default.removeItem(at: file)
            }
        }
        let url = folder.appendingPathComponent(UUID().uuidString + ".pixels")
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0, let bytes = CFDataGetBytePtr(data) else { return nil }
        let written = RecognitionWire.writeAll(fd, UnsafeRawBufferPointer(start: bytes, count: CFDataGetLength(data)), deadline: nil)
        close(fd)
        guard written else { unlink(url.path); return nil }
        return url
    }

    /// A helper process, as the app sees it.
    private final class Helper {
        enum Next { case message(RecognitionMessage), closed, nothing }

        let pid: pid_t
        var lastUsed = Date(), readings = 0
        private let input: Int32
        private let lock = NSLock()
        private var inbox: [RecognitionMessage] = []
        private var closed = false, ended = false, exited = false
        private let arrived = DispatchSemaphore(value: 0)

        init(executable: URL, environment: [String: String]) throws {
            var toHelper: [Int32] = [-1, -1], fromHelper: [Int32] = [-1, -1]
            guard pipe(&toHelper) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard pipe(&fromHelper) == 0 else {
                toHelper.forEach { close($0) }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            posix_spawn_file_actions_adddup2(&actions, toHelper[0], STDIN_FILENO)
            posix_spawn_file_actions_adddup2(&actions, fromHelper[1], STDOUT_FILENO)
            posix_spawn_file_actions_addinherit_np(&actions, STDERR_FILENO)
            var attributes: posix_spawnattr_t?
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            // Nothing but the three standard descriptors reaches the helper.
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
            var pid: pid_t = 0
            let status = withCStrings([executable.path, "--recognize"]) { argv in
                withCStrings(environment.map { "\($0.key)=\($0.value)" }) { envp in
                    posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
                }
            }
            close(toHelper[0]); close(fromHelper[1])
            guard status == 0 else {
                close(toHelper[1]); close(fromHelper[0])
                throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO)
            }
            self.pid = pid
            input = toHelper[1]
            // Writing never blocks for good, and a helper that exited is a failed write, not SIGPIPE ending the app.
            _ = fcntl(input, F_SETFL, fcntl(input, F_GETFL) | O_NONBLOCK)
            _ = fcntl(input, F_SETNOSIGPIPE, 1)
            let output = fromHelper[0]
            let reader = Thread { [self] in
                while let (message, _) = RecognitionWire.receive(from: output) {
                    lock.withLock { inbox.append(message) }
                    arrived.signal()
                }
                close(output)
                lock.withLock { closed = true }
                arrived.signal()
                // Noted while its pid is still reserved, before it's collected: `end` never signals a pid used again.
                var info = siginfo_t()
                while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) < 0, errno == EINTR {}
                lock.withLock { exited = true }
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            }
            reader.qualityOfService = .userInitiated
            reader.start()
        }

        deinit { close(input) }

        func isReusable(within limit: TimeInterval) -> Bool {
            lock.withLock { !closed && !ended } && Date().timeIntervalSince(lastUsed) < limit
        }

        /// Gives up after a while for large pixels, sooner for small messages.
        func send(_ message: RecognitionMessage, payload: UnsafeRawBufferPointer? = nil) -> Bool {
            let deadline = Date() + 5 + Double(payload?.count ?? 0) / 50_000_000
            return !lock.withLock { ended } && RecognitionWire.send(message, payload: payload, to: input, deadline: deadline)
        }

        func next(waiting seconds: TimeInterval) -> Next {
            if let ready = take() { return ready }
            _ = arrived.wait(timeout: .now() + seconds)
            return take() ?? .nothing
        }

        private func take() -> Next? {
            lock.withLock {
                if !inbox.isEmpty { return .message(inbox.removeFirst()) }
                return closed ? .closed : nil
            }
        }

        /// Kills it; its reader then collects its exit.
        func end() {
            lock.withLock {
                ended = true
                if !exited { kill(pid, SIGKILL) }
            }
        }
    }

    // MARK: The helper process

    /// `NeatShot --recognize`: reads for the app that started it until its input closes. Never sets up AppKit.
    static func run(_ arguments: [String]) -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        #if DEBUG
        if arguments.contains("--parent-for-testing") { return runParentForTesting() }
        #endif
        isHelper = true
        return Server().serve()
    }

    private final class Server {
        private let output = NSLock(), state = NSLock()
        private var current: (id: UInt64, cancellation: RecognitionCancellation)?
        private let idleTimer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        private let idle = ProcessInfo.processInfo.environment["ENSHOT_RECOGNIZE_IDLE"].flatMap(Double.init) ?? 60

        func serve() -> Int32 {
            let parent = getppid()
            guard parent > 1 else { return 0 }
            // The app quit or crashed: leave, also while a reading is stuck. Its end of the pipe closing ends the loop too.
            let parentExit = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global(qos: .utility))
            parentExit.setEventHandler { _exit(0) }
            parentExit.resume()
            guard getppid() == parent else { return 0 }
            idleTimer.setEventHandler { [self] in if state.withLock({ current == nil }) { _exit(0) } }
            idleTimer.schedule(deadline: .now() + idle)
            idleTimer.resume()
            VisionGuard.afterReading = { [self] in
                if let id = state.withLock({ current?.id }) { send(RecognitionMessage(kind: .progress, id: id)) }
            }
            var hello = RecognitionMessage(kind: .hello)
            hello.build = RecognitionHelper.build
            send(hello)
            withExtendedLifetime(parentExit) {
                while let (message, payload) = RecognitionWire.receive(from: STDIN_FILENO) {
                    switch message.kind {
                    case .read: start(message, payload)
                    case .cancel: state.withLock { current?.id == message.id ? current?.cancellation : nil }?.cancel()
                    default: break
                    }
                }
            }
            _exit(0)
        }

        private func start(_ message: RecognitionMessage, _ payload: Data) {
            let cancellation = RecognitionCancellation()
            state.withLock { current = (message.id, cancellation) }
            idleTimer.schedule(deadline: .distantFuture)
            let qos = DispatchQoS.QoSClass(rawValue: qos_class_t(message.qos ?? QOS_CLASS_UTILITY.rawValue)) ?? .utility
            DispatchQueue.global(qos: qos).async { [self] in
                let reply = autoreleasepool { read(message, payload, cancellation) }
                state.withLock { current = nil }
                idleTimer.schedule(deadline: .now() + idle)
                if let reply { send(reply) }
            }
        }

        /// The answer to `message`; nil for none (a check's helper that hangs).
        private func read(_ message: RecognitionMessage, _ payload: Data, _ cancellation: RecognitionCancellation) -> RecognitionMessage? {
            var reply = RecognitionMessage(kind: .failure, id: message.id)
            #if DEBUG
            guard prepare(message.test) else { return nil }
            #endif
            guard let pixels = message.image, let image = pixels.image(payload: payload) else { reply.failure = .failed; return reply }
            // Done with the file, unless the reading stalls: then the app tries again in a new helper, with the same file.
            defer { if let file = pixels.file { unlink(file) } }
            if message.warm == true { VisionGuard.markWarm() }
            do {
                let languages = RecognitionLanguages(codes: message.languages ?? [], detects: message.detectsLanguage ?? false)
                reply.result = try CaptureRecognition.recognizeHere(image, languages: languages, cancellation: cancellation)
                reply.kind = .result
                reply.qos = qos_class_self().rawValue
            } catch is CancellationError {
                reply.failure = .cancelled
            } catch RecognitionError.stalled {
                // Nothing more can be read in this process: say so, and leave it to the app to start another.
                reply.failure = .stalled
                send(reply)
                _exit(3)
            } catch {
                reply.failure = .failed
                reply.message = error.localizedDescription
            }
            return reply
        }

        private func send(_ message: RecognitionMessage) {
            output.withLock { _ = RecognitionWire.send(message, to: STDOUT_FILENO) }
        }

        #if DEBUG
        /// Behaviors checks ask for. False: never answer this reading.
        private func prepare(_ test: String?) -> Bool {
            VisionGuard.performerForTesting = nil; VisionGuard.timeoutForTesting = nil
            switch test {
            case "stall":
                VisionGuard.timeoutForTesting = 1
                VisionGuard.performerForTesting = { _, _ in Thread.sleep(forTimeInterval: 3600) }
            case "slow":
                VisionGuard.performerForTesting = { requests, image in
                    Thread.sleep(forTimeInterval: 1)
                    try VNImageRequestHandler(cgImage: image, options: [:]).perform(requests)
                }
            case "hang": return false
            case "close":
                // Half a message, then the output closes; the helper stays.
                output.withLock { _ = write(STDOUT_FILENO, [0, 0, 0, 9, 123], 5); close(STDOUT_FILENO) }
                return false
            default: break
            }
            return true
        }
        #endif
    }

    /// The UUID of this executable's running image.
    private static var executableUUID: String {
        guard let header = _dyld_get_image_header(0) else { return "" }
        var command = UnsafeRawPointer(header) + MemoryLayout<mach_header_64>.size
        for _ in 0..<header.pointee.ncmds {
            let load = command.assumingMemoryBound(to: load_command.self).pointee
            if load.cmd == UInt32(LC_UUID) { return UUID(uuid: command.assumingMemoryBound(to: uuid_command.self).pointee.uuid).uuidString }
            command += Int(load.cmdsize)
        }
        return ""
    }

    #if DEBUG
    /// Opt-in acceptance diagnostics: bounded metadata only, never pixels, recognized text or source paths.
    struct ReadingTrace: Codable {
        var request: UInt64
        var helper: pid_t
        var phase: String
        var elapsed: TimeInterval
        var budget: TimeInterval
        var width: Int
        var height: Int
        var warm: Bool
        var afterStall: Bool
        var languages: [String]
        var detectsLanguage: Bool
        var qos: UInt32
    }
    private static var tracesReadings = false
    private static var readingTrace: [ReadingTrace] = []
    static var readingTraceForTesting: [ReadingTrace] { lock.withLock { readingTrace } }
    static func startTracingReadings() { lock.withLock { tracesReadings = true; readingTrace = [] } }
    static func stopTracingReadings() { lock.withLock { tracesReadings = false; readingTrace = [] } }
    static func writeReadingTrace(to url: URL) {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(readingTraceForTesting).write(to: url, options: .atomic)
    }

    static var isEnabledForTesting = true
    /// One behavior for each next reading's attempt: "stall", "slow", "hang" or "close".
    static var testBehaviorsForTesting: [String] = []
    static var watchdogForTesting: TimeInterval?
    /// The build this side expects helpers to be, e.g. to see what an update while running does.
    static var buildForTesting: String?
    static var helperEnvironmentForTesting: [String: String] = [:]
    /// The last reading: its helper, the priority it read at, whether its pixels went through a file.
    private(set) static var lastReadingForTesting: (pid: pid_t, qos: UInt32?, viaFile: Bool)?
    /// The helper the last reading went to, answered or not.
    private(set) static var lastSentToForTesting: pid_t?
    /// Whether each reading sent was told the models are ready, in order.
    private(set) static var sentWarmForTesting: [Bool] = []
    /// Seconds from starting the newest helper to its hello.
    private(set) static var lastStartForTesting: TimeInterval?
    private static var busy = 0
    private(set) static var mostBusyForTesting = 0
    static var idlePIDsForTesting: [pid_t] { lock.withLock { idleHelpers.map(\.pid) } }
    static var unavailableForTesting: String? { lock.withLock { unavailable } }

    /// Ends every idle helper and forgets stalls and the reason helpers weren't used.
    static func resetForTesting() {
        let helpers = lock.withLock { () -> [Helper] in
            defer { idleHelpers = []; unavailable = nil; stallsInARow = 0; mostBusyForTesting = 0; testBehaviorsForTesting = [] }
            return idleHelpers
        }
        helpers.forEach { $0.end() }
    }

    /// Checks kill this process to see that its helper doesn't outlive it: starts one, prints its pid, waits.
    private static func runParentForTesting() -> Int32 {
        guard let helper = checkOut() else { print("no helper"); return 1 }
        print("helper \(helper.pid)")
        fflush(stdout)
        while true { sleep(60) }
    }
    #endif
}

/// One message between the app and a helper. On the wire: the header's length (4 bytes, big-endian), the header as
/// JSON, the payload's length (8 bytes), and the payload: the pixels of an image sent through the pipe.
struct RecognitionMessage: Codable {
    enum Kind: String, Codable { case hello, read, cancel, progress, result, failure }
    enum Failure: String, Codable { case stalled, cancelled, failed }

    var kind: Kind
    var id: UInt64 = 0
    var build: String?
    var image: RecognitionPixels?
    var languages: [String]?
    /// Whether Vision tells from the text which of `languages` it is.
    var detectsLanguage: Bool?
    /// The priority a reading is asked to run at, or ran at.
    var qos: UInt32?
    /// Whether a reading finished in another helper: the models are compiled.
    var warm: Bool?
    var result: CaptureRecognitionResult?
    var failure: Failure?
    var message: String?
    /// A check's behavior for the helper (debug builds only).
    var test: String?

    init(kind: Kind, id: UInt64 = 0) { self.kind = kind; self.id = id }
}

/// How an image's pixels are laid out, so a helper can rebuild it as it was.
struct RecognitionPixels: Codable {
    var width: Int, height: Int, bitsPerComponent: Int, bitsPerPixel: Int, bytesPerRow: Int
    var bitmapInfo: UInt32
    var colorSpace: String?
    /// The file holding the pixels; nil: they're the message's payload.
    var file: String?

    /// The bytes the pixels take: the last row may end without its padding (a cropped image).
    var byteCount: Int { bytesPerRow * (height - 1) + (width * bitsPerPixel + 7) / 8 }

    /// `image`'s pixels as they are, or drawn into 8-bit RGBA when a helper couldn't rebuild them from a layout.
    static func of(_ image: CGImage) -> (RecognitionPixels, CFData)? {
        let plain = image.colorSpace.map { ($0.model == .rgb || $0.model == .monochrome) && $0.name != nil } == true
            && [8, 16].contains(image.bitsPerComponent)
        guard let source = plain ? image : redrawn(image), let data = source.dataProvider?.data else { return nil }
        let pixels = RecognitionPixels(width: source.width, height: source.height, bitsPerComponent: source.bitsPerComponent,
                                       bitsPerPixel: source.bitsPerPixel, bytesPerRow: source.bytesPerRow,
                                       bitmapInfo: source.bitmapInfo.rawValue, colorSpace: source.colorSpace?.name as String?)
        guard source.width > 0, source.height > 0, CFDataGetLength(data) >= pixels.byteCount else { return nil }
        return (pixels, data)
    }

    private static func redrawn(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// The image again, in a helper: from `payload` or from `file`, which is mapped, not read.
    func image(payload: Data) -> CGImage? {
        let bytes: CFData
        if let file {
            guard let mapped = try? NSData(contentsOfFile: file, options: .alwaysMapped) else { return nil }
            bytes = mapped as CFData
        } else {
            bytes = payload as CFData
        }
        guard width > 0, height > 0, CFDataGetLength(bytes) >= byteCount, let provider = CGDataProvider(data: bytes) else { return nil }
        let space = colorSpace.flatMap { CGColorSpace(name: $0 as CFString) } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return CGImage(width: width, height: height, bitsPerComponent: bitsPerComponent, bitsPerPixel: bitsPerPixel, bytesPerRow: bytesPerRow,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo), provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }
}

enum RecognitionWire {
    /// Writes `message` and `payload`. With `deadline`, `fd` is non-blocking and the write gives up then.
    static func send(_ message: RecognitionMessage, payload: UnsafeRawBufferPointer? = nil, to fd: Int32, deadline: Date? = nil) -> Bool {
        guard let header = try? JSONEncoder().encode(message) else { return false }
        var frame = Data()
        withUnsafeBytes(of: UInt32(header.count).bigEndian) { frame.append(contentsOf: $0) }
        frame.append(header)
        withUnsafeBytes(of: UInt64(payload?.count ?? 0).bigEndian) { frame.append(contentsOf: $0) }
        return frame.withUnsafeBytes { writeAll(fd, $0, deadline: deadline) } && (payload.map { writeAll(fd, $0, deadline: deadline) } ?? true)
    }

    /// The next message and its payload; nil once `fd` is closed or sends something that isn't a message.
    static func receive(from fd: Int32) -> (RecognitionMessage, Data)? {
        guard let length = read(fd, 4).map({ $0.reduce(0) { $0 << 8 | Int($1) } }), length <= 256 << 20,
              let header = read(fd, length), let message = try? JSONDecoder().decode(RecognitionMessage.self, from: header),
              let size = read(fd, 8).map({ $0.reduce(0) { $0 << 8 | UInt64($1) } }), size <= UInt64(RecognitionHelper.largeImageBytes),
              let payload = read(fd, Int(size)) else { return nil }
        return (message, payload)
    }

    static func writeAll(_ fd: Int32, _ bytes: UnsafeRawBufferPointer, deadline: Date?) -> Bool {
        guard var pointer = bytes.baseAddress else { return true }
        var left = bytes.count
        while left > 0 {
            let written = write(fd, pointer, left)
            if written > 0 { pointer += written; left -= written; continue }
            if written < 0, errno == EINTR { continue }
            guard written < 0, errno == EAGAIN, let deadline else { return false }
            let wait = Int32(min(1000, deadline.timeIntervalSinceNow * 1000))
            guard wait > 0 else { return false }
            var ready = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            _ = poll(&ready, 1, wait)
        }
        return true
    }

    private static func read(_ fd: Int32, _ count: Int) -> Data? {
        guard count > 0 else { return Data() }
        var data = Data(count: count)
        let complete = data.withUnsafeMutableBytes { raw -> Bool in
            var offset = 0
            while offset < count {
                let got = Darwin.read(fd, raw.baseAddress! + offset, count - offset)
                if got > 0 { offset += got } else if got < 0, errno == EINTR { continue } else { return false }
            }
            return true
        }
        return complete ? data : nil
    }
}

private func withCStrings<Result>(_ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> Result) -> Result {
    let pointers = strings.map { strdup($0) } + [nil]
    defer { pointers.forEach { free($0) } }
    return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
}
