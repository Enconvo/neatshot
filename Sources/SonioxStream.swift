import Cocoa
import AVFoundation
import Network

// Spoken labels with the user's own Soniox API key: stored in the login Keychain under "NeatShot Soniox"
// (non-synchronizable, read lazily off the drawing path, cached in memory), and streamed straight to Soniox's
// real-time WebSocket (`wss://stt-rt.soniox.com/transcribe-websocket`, model `stt-rt-v6`) using
// `Authorization: Bearer <key>` on the upgrade handshake. Without a key, spoken labels stay on this Mac.

// MARK: - Key store & cloud provider

/// Holds the user's optional Soniox API key in Keychain and tracks cloud pause/error state.
/// Never reads Keychain in `init`, the CLI, the MCP helper, or tests. Main thread.
final class SonioxKeyStore: CloudSpeechProvider {
    static let keychainService = "NeatShot Soniox"
    static let keychainAccount = "api_key"
    static let consoleURL = URL(string: "https://console.soniox.com")!
    static let websocketURL = URL(string: "wss://stt-rt.soniox.com/transcribe-websocket")!
    static let model = SonioxConfig.defaultModel
    static let offlinePause: TimeInterval = 30
    static let rateLimitPause: TimeInterval = 60
    static let serverErrorPause: TimeInterval = 60

    static let shared = SonioxKeyStore()

    enum SaveError: LocalizedError, Equatable {
        case invalidKey
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .invalidKey: return L("Enter a valid Soniox API key without line breaks.")
            case .keychain: return L("Couldn't save your Soniox API key to Keychain.")
            }
        }
    }

    enum RemoveError: LocalizedError, Equatable {
        case keychain(OSStatus)

        var errorDescription: String? {
            L("Couldn't remove your Soniox API key from Keychain.")
        }
    }

    private enum LoadState: Equatable {
        case unloaded
        case loading
        case loaded(String?)
        case failed(OSStatus)
    }

    private enum FailureState: Equatable {
        case invalidKey
        case permissionDenied
        case billingExhausted
        case rateLimited(until: Date)
        case serverUnavailable(until: Date)
        case offline(until: Date)

        var isSticky: Bool {
            switch self {
            case .invalidKey, .permissionDenied, .billingExhausted: return true
            case .rateLimited, .serverUnavailable, .offline: return false
            }
        }
    }

    var now: () -> Date = Date.init
    private let secrets: ShareSecrets
    private let queue = DispatchQueue(label: "com.lionheart.enshort.soniox-key", qos: .userInitiated)
    private let connect: ((URLRequest) -> SonioxConnection)?
    private let watchesNetwork: Bool
    private(set) var generation = 0
    private var loadState: LoadState = .unloaded
    private var prepareWaiters: [() -> Void] = []
    private var failureState: FailureState?
    private var sawNetworkDown = false
    private var networkAvailable: Bool?
    private var pathMonitor: NWPathMonitor?

    init(secrets: ShareSecrets = KeychainSecrets(service: SonioxKeyStore.keychainService),
         connect: ((URLRequest) -> SonioxConnection)? = nil,
         watchesNetwork: Bool? = nil) {
        self.secrets = secrets
        self.connect = connect
        self.watchesNetwork = watchesNetwork ?? (connect == nil && secrets is KeychainSecrets)
    }

    deinit { pathMonitor?.cancel() }

    /// Trims outer whitespace and rejects empty or control-character strings (preventing header injection).
    static func normalizedKey(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else {
            return nil
        }
        return trimmed
    }

    var hasSavedKey: Bool {
        if case .loaded(let key) = loadState { return key != nil }
        return false
    }

    var isKeyUnreadable: Bool {
        if case .failed = loadState { return true }
        return false
    }

    var state: CloudSpeechState {
        switch loadState {
        case .unloaded, .loading:
            return .loading
        case .failed:
            return .keyStoreError
        case .loaded(nil):
            return .unconfigured
        case .loaded(.some):
            guard let failureState else { return .ready }
            switch failureState {
            case .invalidKey: return .invalidKey
            case .permissionDenied: return .permissionDenied
            case .billingExhausted: return .billingExhausted
            case .rateLimited(let until): return now() < until ? .rateLimited(until: until) : .ready
            case .serverUnavailable(let until): return now() < until ? .serverUnavailable(until: until) : .ready
            case .offline(let until): return now() < until ? .offline(until: until) : .ready
            }
        }
    }

    /// Reads the saved key off the main thread once and caches it in memory.
    func prepare(_ completion: (() -> Void)? = nil) {
        switch loadState {
        case .loaded, .failed:
            completion?()
            return
        case .loading:
            if let completion { prepareWaiters.append(completion) }
            return
        case .unloaded:
            loadState = .loading
            if let completion { prepareWaiters.append(completion) }
            let readGeneration = generation
            let secrets = self.secrets
            queue.async { [weak self] in
                let result = secrets.lookup(Self.keychainAccount)
                DispatchQueue.main.async {
                    guard let self else { return }
                    if self.generation == readGeneration, self.loadState == .loading {
                        switch result {
                        case .value(let raw):
                            self.loadState = .loaded(Self.normalizedKey(raw))
                        case .notFound:
                            self.loadState = .loaded(nil)
                        case .failed(let status):
                            self.loadState = .failed(status)
                        }
                        self.notifyChanged()
                    }
                    let waiters = self.prepareWaiters
                    self.prepareWaiters = []
                    waiters.forEach { $0() }
                }
            }
        }
    }

    /// Saves or replaces the Soniox API key in Keychain. Reports failure instead of claiming success.
    func save(_ rawKey: String, completion: @escaping (Result<Void, SaveError>) -> Void) {
        guard let key = Self.normalizedKey(rawKey) else {
            completion(.failure(.invalidKey))
            return
        }
        let secrets = self.secrets
        queue.async { [weak self] in
            let status = secrets.store(key, for: Self.keychainAccount)
            DispatchQueue.main.async {
                guard let self else { return }
                guard status == errSecSuccess else {
                    completion(.failure(.keychain(status)))
                    return
                }
                self.generation += 1
                self.loadState = .loaded(key)
                self.failureState = nil
                self.sawNetworkDown = false
                SonioxStream.letGoOfHeldConnection()
                self.notifyChanged()
                completion(.success(()))
            }
        }
    }

    /// Removes the Soniox API key from Keychain and immediately cancels any cloud streams in flight.
    /// Reports failure instead of claiming success when Keychain refuses deletion.
    func remove(completion: @escaping (Result<Void, RemoveError>) -> Void) {
        // Bump generation immediately so any in-flight cloud stream stops sending before Keychain I/O completes.
        generation += 1
        SonioxStream.letGoOfHeldConnection()
        notifyChanged()
        let secrets = self.secrets
        queue.async { [weak self] in
            let status = secrets.remove(Self.keychainAccount)
            DispatchQueue.main.async {
                guard let self else { return }
                guard status == errSecSuccess else {
                    if self.loadState == .loading {
                        self.loadState = .unloaded
                        self.prepare()
                    }
                    self.notifyChanged()
                    completion(.failure(.keychain(status)))
                    return
                }
                self.generation += 1
                self.loadState = .loaded(nil)
                self.failureState = nil
                self.sawNetworkDown = false
                SonioxStream.letGoOfHeldConnection()
                self.notifyChanged()
                completion(.success(()))
            }
        }
    }

    func makeStream(languages: [String], generation expectedGeneration: Int) -> SpeechStream? {
        guard expectedGeneration == generation, state == .ready, case .loaded(let key?) = loadState else { return nil }
        return SonioxStream(apiKey: key, websocketURL: Self.websocketURL, connect: connect)
    }

    func recordFailure(_ failure: SonioxFailure, for streamGeneration: Int) {
        guard streamGeneration == generation, case .loaded(let key?) = loadState, !key.isEmpty else { return }
        let previous = failureState
        switch failure {
        case .invalidKey:
            failureState = .invalidKey
        case .permissionDenied:
            failureState = .permissionDenied
        case .billing:
            failureState = .billingExhausted
        case .rateLimited:
            if failureState?.isSticky != true {
                setTimedFailure(.rateLimited(until: now().addingTimeInterval(Self.rateLimitPause)))
            }
        case .serverError:
            if failureState?.isSticky != true {
                setTimedFailure(.serverUnavailable(until: now().addingTimeInterval(Self.serverErrorPause)))
            }
        case .connection:
            if failureState?.isSticky != true {
                setTimedFailure(.offline(until: now().addingTimeInterval(Self.offlinePause)))
                sawNetworkDown = networkAvailable == false
                watchNetwork()
            }
        case .timeout, .maxDuration, .refused:
            return
        }
        if failureState != previous { notifyChanged() }
    }

    /// Explicit retry: clears billing/rate/server/offline pauses or retries a failed Keychain read.
    /// Does not clear 401/403 (those require saving a new key).
    func retry() {
        if case .failed = loadState {
            loadState = .unloaded
            prepare()
            return
        }
        guard let failureState else { return }
        switch failureState {
        case .billingExhausted, .rateLimited, .serverUnavailable, .offline:
            self.failureState = nil
            sawNetworkDown = false
            notifyChanged()
        case .invalidKey, .permissionDenied:
            break
        }
    }

    /// The Mac's network went down or came back. Back after being down during an offline pause, the pause ends:
    /// the next label goes to Soniox again.
    func networkChanged(available: Bool) {
        networkAvailable = available
        guard case .offline(let until) = failureState, now() < until else { return }
        if !available {
            sawNetworkDown = true
        } else if sawNetworkDown {
            failureState = nil
            sawNetworkDown = false
            notifyChanged()
        }
    }

    private func setTimedFailure(_ next: FailureState) {
        let nextUntil: Date
        switch next {
        case .rateLimited(let until), .serverUnavailable(let until), .offline(let until): nextUntil = until
        default: failureState = next; return
        }
        if let existing = failureState {
            switch existing {
            case .rateLimited(let until), .serverUnavailable(let until), .offline(let until):
                if until > nextUntil { return }
            default: break
            }
        }
        failureState = next
    }

    private func watchNetwork() {
        guard watchesNetwork, pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            DispatchQueue.main.async { self?.networkChanged(available: available) }
        }
        monitor.start(queue: .global(qos: .utility))
        pathMonitor = monitor
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: .spokenLabelServiceChanged, object: self)
    }
}

// MARK: - Transcript

/// What Soniox has heard so far. Each result message carries newly final tokens and the whole current preview: finals
/// add to the confirmed text, the preview is rebuilt from scratch every message.
struct SonioxTranscript: Equatable {
    /// Words Soniox won't change any more.
    private(set) var confirmed = ""
    /// Words it may still revise.
    private(set) var preview = ""
    /// Soniox finished after the end of the audio.
    private(set) var finished = false
    /// Soniox answered the finalize with its `<fin>` marker: every word before it is final.
    private(set) var finalized = false
    /// Soniox heard the speech end (its `<end>` marker, from endpoint detection) and nothing has been said since:
    /// every word is final, and the label may end here. Words after it carry the label on.
    private(set) var endpointed = false
    /// How much of the audio Soniox has heard, in seconds (its `total_audio_proc_ms`); nil until it says.
    private(set) var heard: TimeInterval?
    /// Soniox's error fields (HTTP-equivalent `error_code`, stable `error_type`, human `error_message`).
    private(set) var errorCode: Int?
    private(set) var errorType: String?
    private(set) var errorMessage: String?

    var hasError: Bool { errorCode != nil || errorType != nil || errorMessage != nil }
    var text: String { confirmed + preview }
    /// Every word is final.
    var isSettled: Bool { finalized || finished }

    /// Applies one message. Returns true when `text` changed.
    @discardableResult
    mutating func apply(_ message: Data) -> Bool {
        guard let json = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any] else { return false }
        if json["error_code"] != nil || json["error_type"] != nil || json["error_message"] != nil {
            errorCode = json["error_code"] as? Int ?? (json["error_code"] as? String).flatMap { Int($0) }
            errorType = json["error_type"] as? String
            errorMessage = json["error_message"] as? String ?? ""
            return false
        }
        let before = text, lastPreview = preview
        if let processed = json["total_audio_proc_ms"] as? Double { heard = processed / 1000 }
        let tokens = json["tokens"] as? [[String: Any]]
        if let tokens {
            var nextPreview = ""
            for token in tokens {
                guard let piece = token["text"] as? String, !piece.isEmpty else { continue }
                let isFinal = token["is_final"] as? Bool == true
                // The speech ended, once there are words; before any, it was only noise.
                if piece == "<end>", isFinal, !confirmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { endpointed = true }
                // Endpoint and finalize markers aren't words.
                if piece == "<fin>", isFinal { finalized = true }
                if piece == "<end>" || piece == "<fin>" { continue }
                endpointed = false
                if isFinal { confirmed += piece } else { nextPreview += piece }
            }
            preview = nextPreview
        }
        if json["finished"] as? Bool == true {
            finished = true
            // Everything is final when Soniox finishes; if the last message came without tokens, the words that showed are kept.
            confirmed += (tokens ?? []).isEmpty ? lastPreview : preview
            preview = ""
        }
        return text != before
    }
}

// MARK: - WebSocket stream

/// What a stream talks to Soniox over: a WebSocket task, or a fake in checks.
protocol SonioxConnection: AnyObject {
    /// The upgrade's HTTP status, once Soniox has answered it.
    var status: Int? { get }
    func open()
    func send(_ message: URLSessionWebSocketTask.Message, done: @escaping (Error?) -> Void)
    func receive(_ done: @escaping (Result<URLSessionWebSocketTask.Message, Error>) -> Void)
    func close()
}

extension URLSessionWebSocketTask: SonioxConnection {
    var status: Int? { (response as? HTTPURLResponse)?.statusCode }
    func open() { resume() }
    func send(_ message: Message, done: @escaping (Error?) -> Void) { send(message, completionHandler: done) }
    func receive(_ done: @escaping (Result<Message, Error>) -> Void) { receive(completionHandler: done) }
    func close() { cancel(with: .normalClosure, reason: nil) }
}

/// Refuses HTTP redirects on WebSocket upgrade so the `Authorization` header can never be forwarded to another host.
private final class SonioxRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Soniox's real-time WebSocket, authenticated with `Authorization: Bearer <user key>` on the upgrade.
/// The connection opens at once and is held without billing until speech starts (when the start config goes ahead of
/// the first audio). One connection at most is held in the whole app, none while in the background, and none for long.
/// Main thread.
final class SonioxStream: SpeechStream {
    static let finalize = #"{"type":"finalize"}"#
    /// A held connection is let go after this long: a label waits 5 s for speech, and Soniox closes a connection that
    /// hasn't started a stream after 40 s.
    static var holdLimit: TimeInterval = 15
    /// When a `send` error races an incoming error JSON frame (such as 401), wait briefly for `receive` to deliver the
    /// server's error frame before falling back to `.connection`.
    static var sendFailureGrace: TimeInterval = 0.25
    /// Hard audio cap on bytes transmitted over the socket: 30 s of 16 kHz mono Int16 PCM.
    static var maxAudioBytes = SonioxConfig.maxAudioBytes

    private static let redirectBlocker = SonioxRedirectBlocker()
    /// One ephemeral session for every stream: no cookies, no cache, no redirects, callbacks on main.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: redirectBlocker, delegateQueue: .main)
    }()
    /// The stream whose connection is held now.
    private static weak var held: SonioxStream?
    /// The app going to the background lets the held connection go.
    private static let backgroundObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in SonioxStream.letGoOfHeldConnection() }

    var onEvent: ((SpeechStreamEvent) -> Void)?
    private let apiKey: String
    private let websocketURL: URL
    private let makeConnection: (URLRequest) -> SonioxConnection
    private var connection: SonioxConnection?
    private var config: Data?
    /// The config went: Soniox's stream has started.
    private var started = false
    private var sentAudioBytes = 0
    private var sendFailed = false
    private var sendFailureTimer: DispatchWorkItem?
    private(set) var transcript = SonioxTranscript()
    private var ended = false

    /// `connect` opens the WebSocket; checks pass a fake.
    init(apiKey: String, websocketURL: URL = SonioxKeyStore.websocketURL, connect: ((URLRequest) -> SonioxConnection)? = nil) {
        self.apiKey = apiKey
        self.websocketURL = websocketURL
        makeConnection = connect ?? { Self.session.webSocketTask(with: $0) }
    }

    /// Maps Soniox's documented JSON error fields or HTTP upgrade status to a typed failure.
    static func classifyFailure(status: Int?, type: String?) -> SonioxFailure {
        switch type?.lowercased() {
        case "unauthenticated": return .invalidKey
        case "permission_denied": return .permissionDenied
        case "limit_exceeded", "max_concurrent_connections_reached": return .rateLimited
        case "request_timeout": return .timeout
        case "max_audio_duration_reached", "max_duration_reached": return .maxDuration
        case "internal_error": return .serverError(status ?? 500)
        case "service_unavailable": return .serverError(status ?? 503)
        default: break
        }
        switch status {
        case 401?: return .invalidKey
        case 402?: return .billing
        case 403?: return .permissionDenied
        case 408?: return .timeout
        case 413?: return .maxDuration
        case 429?: return .rateLimited
        case let code? where code >= 500: return .serverError(code)
        default: return .refused(status)
        }
    }

    /// Connects, and holds the connection until the audio comes.
    func open(config: Data) {
        self.config = config
        connect()
        _ = Self.backgroundObserver
        if let other = Self.held, other !== self { other.letGo() }
        Self.held = self
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdLimit) { [weak self] in self?.letGo() }
    }

    func send(_ audio: Data) {
        guard !ended, !sendFailed, !audio.isEmpty else { return }
        let frameBytes = MemoryLayout<Int16>.size
        let remaining = Self.maxAudioBytes - sentAudioBytes
        guard remaining >= frameBytes else { return }
        let count = min(audio.count, (remaining / frameBytes) * frameBytes)
        guard count > 0 else { return }
        start()
        sentAudioBytes += count
        send(.data(count == audio.count ? audio : audio.prefix(count)))
    }

    func finish() {
        guard !ended, !sendFailed else { return }
        start()
        send(.string(Self.finalize))
        // An empty text message ends the audio; an empty binary one would only be an empty piece of it.
        send(.string(""))
    }

    func cancel() { close() }

    /// Closes the connection held now, if there is one; its label connects again if it's spoken to after all.
    static func letGoOfHeldConnection() { held?.letGo() }

    private func connect() {
        var request = URLRequest(url: websocketURL)
        request.timeoutInterval = 15
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        let connection = makeConnection(request)
        self.connection = connection
        sendFailed = false
        sendFailureTimer?.cancel()
        sendFailureTimer = nil
        connection.open()
        receive(on: connection)
    }

    /// Soniox's stream starts with the config, ahead of the first audio: on the held connection, or on a new one when
    /// the held connection was let go or dropped.
    private func start() {
        guard !started, !ended, let config else { return }
        started = true
        if Self.held === self { Self.held = nil }
        if connection == nil { connect() }
        send(.string(String(decoding: config, as: UTF8.self)))
    }

    /// Closes a connection whose stream hasn't started, so it reconnects if speech arrives.
    private func letGo() {
        guard !started, !ended else { return }
        if Self.held === self { Self.held = nil }
        sendFailureTimer?.cancel()
        sendFailureTimer = nil
        connection?.close()
        connection = nil
    }

    private func send(_ message: URLSessionWebSocketTask.Message) {
        guard !ended, !sendFailed, let connection else { return }
        connection.send(message) { [weak self, weak connection] error in
            guard let self, let connection, connection === self.connection, !self.ended, error != nil else { return }
            if let status = connection.status, status >= 400 {
                return self.failed(Self.classifyFailure(status: status, type: nil))
            }
            // A send error can race an incoming JSON error frame (e.g. 401 before socket close):
            // give `receive` a short window to deliver the server's error frame before calling it offline.
            guard !self.sendFailed else { return }
            self.sendFailed = true
            let work = DispatchWorkItem { [weak self, weak connection] in
                guard let self, let connection, connection === self.connection, !self.ended else { return }
                if let status = connection.status, status >= 400 {
                    self.failed(Self.classifyFailure(status: status, type: nil))
                } else {
                    self.failed(.connection)
                }
            }
            self.sendFailureTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.sendFailureGrace, execute: work)
        }
    }

    private func receive(on connection: SonioxConnection) {
        connection.receive { [weak self, weak connection] result in
            guard let self, let connection, connection === self.connection, !self.ended else { return }
            switch result {
            case .success(.string(let text)): self.handle(Data(text.utf8))
            case .success(.data(let data)): self.handle(data)
            case .success: break
            case .failure:
                if let status = connection.status, status >= 400 {
                    return self.failed(Self.classifyFailure(status: status, type: nil))
                }
                // Held connection dropped silently before speech started: reconnects when audio comes.
                guard self.started || self.sendFailed else { return self.letGo() }
                return self.failed(.connection)
            }
            if !self.ended { self.receive(on: connection) }
        }
    }

    private func handle(_ message: Data) {
        let wasEndpointed = transcript.endpointed
        let changed = transcript.apply(message)
        if transcript.hasError {
            let failure = Self.classifyFailure(status: transcript.errorCode, type: transcript.errorType)
            // Idle timeout on an unused held connection before speech: let go quietly so it reconnects if spoken to.
            if !started, failure == .timeout { return letGo() }
            return failed(failure)
        }
        if changed { onEvent?(.words(transcript.text)) }
        if transcript.isSettled {
            close()
            onEvent?(.finished(transcript.text))
        } else if transcript.endpointed, !wasEndpointed {
            onEvent?(.endpoint(transcript.text, heard: transcript.heard ?? .infinity))
        }
    }

    private func failed(_ failure: SonioxFailure) {
        guard !ended else { return }
        close()
        onEvent?(.failed(failure))
    }

    private func close() {
        guard !ended else { return }
        ended = true
        sendFailureTimer?.cancel()
        sendFailureTimer = nil
        if Self.held === self { Self.held = nil }
        connection?.close()
        connection = nil
    }
}
