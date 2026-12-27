import Cocoa
import Security

extension Notification.Name {
    /// Posted on the main thread when a shared link is added, changed or removed.
    static let sharedLinksChanged = Notification.Name("ENShot.SharedLinksChanged")
}

/// Outcome of a Keychain lookup: distinguishes a missing item from a locked/denied Keychain error.
enum SecretRead: Equatable {
    case value(String)
    case notFound
    case failed(OSStatus)
}

/// Where the app keeps Keychain secrets: NeatShot Cloud's install ID and share tokens, or the user's Soniox key.
protocol ShareSecrets: AnyObject {
    func lookup(_ account: String) -> SecretRead
    @discardableResult func store(_ value: String, for account: String) -> OSStatus
    @discardableResult func remove(_ account: String) -> OSStatus
}

extension ShareSecrets {
    func read(_ account: String) -> String? {
        if case .value(let value) = lookup(account) { return value }
        return nil
    }
    @discardableResult func write(_ value: String, for account: String) -> Bool { store(value, for: account) == errSecSuccess }
    func delete(_ account: String) { _ = remove(account) }
}

/// The login Keychain (non-synchronizable generic passwords for `service`).
final class KeychainSecrets: ShareSecrets {
    let service: String
    init(service: String = "NeatShot Cloud") { self.service = service }

    private func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    func lookup(_ account: String) -> SecretRead {
        var request = query(account)
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else { return .failed(errSecDecode) }
            return .value(value)
        case errSecItemNotFound:
            return .notFound
        default:
            return .failed(status)
        }
    }

    @discardableResult
    func store(_ value: String, for account: String) -> OSStatus {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData: data, kSecAttrLabel: service] as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        var item = query(account)
        item[kSecValueData] = data
        item[kSecAttrLabel] = service
        item[kSecAttrSynchronizable] = kCFBooleanFalse
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil)
    }

    @discardableResult
    func remove(_ account: String) -> OSStatus {
        let status = SecItemDelete(query(account) as CFDictionary)
        return status == errSecItemNotFound ? errSecSuccess : status
    }
}

/// Secrets kept only while the app runs (checks, and a Keychain that can't be written).
final class MemorySecrets: ShareSecrets {
    private(set) var values: [String: String] = [:]
    var readFailure: OSStatus?
    var writeFailure: OSStatus?
    var deleteFailure: OSStatus?

    func lookup(_ account: String) -> SecretRead {
        if let status = readFailure { return .failed(status) }
        return values[account].map(SecretRead.value) ?? .notFound
    }

    @discardableResult
    func store(_ value: String, for account: String) -> OSStatus {
        if let status = writeFailure { return status }
        values[account] = value
        return errSecSuccess
    }

    @discardableResult
    func remove(_ account: String) -> OSStatus {
        if let status = deleteFailure { return status }
        values[account] = nil
        return errSecSuccess
    }
}

/// A link made with Copy Link. The title and the capture stay on this Mac; only the file was uploaded.
struct SharedLink: Codable, Equatable {
    enum Kind: String, Codable { case image, recording }
    let id: String
    let url: URL
    let createdAt: Date
    var expiresAt: Date
    let kind: Kind
    let title: String
    let byteCount: Int
    /// The history capture it was shared from, when there is one.
    let captureID: UUID?
    /// What that capture was when it was uploaded (`Sharing.fingerprint`): Copy Link on it copies this link again,
    /// rather than uploading it again, as long as it hasn't changed.
    var source: String? = nil

    /// Every link stays up for 1 day, and NeatShot Cloud then deletes its file.
    static let lifetimeDays = 1
    static let lifetime: TimeInterval = TimeInterval(lifetimeDays) * 86_400

    func isExpired(now: Date = Date()) -> Bool { expiresAt <= now }
}

/// The links this Mac shared, newest first, with their tokens in `secrets`. Expired links are dropped as they are read.
/// Main thread.
final class SharedLinkStore {
    static let shared = SharedLinkStore(
        file: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ENShot/Shared Links.json"),
        secrets: KeychainSecrets())

    let file: URL
    let secrets: ShareSecrets
    private var loaded: [SharedLink]?

    init(file: URL, secrets: ShareSecrets) {
        self.file = file
        self.secrets = secrets
    }

    /// Live links, newest first.
    var links: [SharedLink] {
        let all = loaded ?? load()
        let live = all.filter { !$0.isExpired() }
        if live.count != all.count {
            all.filter { $0.isExpired() }.forEach { secrets.delete(Self.tokenAccount($0.id)) }
            save(live)
        }
        return live
    }

    static func tokenAccount(_ id: String) -> String { "share." + id }
    func token(for id: String) -> String? { secrets.read(Self.tokenAccount(id)) }
    func tokenStatus(for id: String) -> SecretRead { secrets.lookup(Self.tokenAccount(id)) }

    /// The newest live link to a history capture.
    func link(forCapture id: UUID) -> SharedLink? { links.first { $0.captureID == id } }

    func add(_ link: SharedLink, token: String) {
        secrets.write(token, for: Self.tokenAccount(link.id))
        save([link] + links.filter { $0.id != link.id })
    }

    func update(_ id: String, expiresAt: Date) {
        save(links.map { link in
            guard link.id == id else { return link }
            var changed = link
            changed.expiresAt = expiresAt
            return changed
        })
    }

    func remove(_ id: String) {
        secrets.delete(Self.tokenAccount(id))
        save(links.filter { $0.id != id })
    }

    private func load() -> [SharedLink] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Links made when 7 and 30 days were offered end 1 day after they were made, as they do on the server.
        let links = ((try? Data(contentsOf: file)).flatMap { try? decoder.decode([SharedLink].self, from: $0) } ?? []).map { link in
            var link = link
            link.expiresAt = min(link.expiresAt, link.createdAt.addingTimeInterval(SharedLink.lifetime))
            return link
        }
        loaded = links
        return links
    }

    private func save(_ links: [SharedLink]) {
        let changed = links != loaded
        loaded = links
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let data = try? encoder.encode(links) {
            try? data.write(to: file, options: .atomic)
            // The links are private: anyone who reads the file could open them.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        if changed { NotificationCenter.default.post(name: .sharedLinksChanged, object: self) }
    }
}

/// Why a share didn't work, as the person sharing should read it.
enum ShareError: LocalizedError, Equatable {
    case offline
    case cancelled
    /// The server's answer: its error code (`cloud/share/src/api.js`), and how long to wait when it says.
    case refused(status: Int, code: String, retryAfter: Int?, limit: Int?)
    case invalidResponse
    case fileUnavailable
    /// Keychain couldn't be read (locked or denied), so the share's token couldn't be retrieved.
    case keychainUnavailable
    /// Preparing the file took longer than `Sharing.preparationTimeout`.
    case timedOut
    /// No share server is configured in this build.
    case unconfigured

    /// Upper bound on server-supplied `retryAfter` before arithmetic (7 days).
    static let maxRetryAfter = 7 * 86_400

    static func clampedRetryAfter(_ value: Int?) -> Int? {
        value.map { min(max($0, 0), maxRetryAfter) }
    }

    var errorDescription: String? {
        switch self {
        case .offline: return L("Couldn't reach NeatShot Cloud. Check your internet connection and try again.")
        case .cancelled: return L("The upload was cancelled.")
        case .invalidResponse: return L("NeatShot Cloud sent an answer NeatShot doesn't understand. Try again later.")
        case .fileUnavailable: return L("The file to share couldn't be read.")
        case .keychainUnavailable: return L("Couldn't read this link's key from Keychain. Unlock your Keychain or allow access, then try again.")
        case .timedOut: return L("The file to share took too long to prepare. Try again.")
        case .unconfigured: return L("Link sharing isn't turned on in this build.")
        case .refused(let status, let code, let retryAfter, let limit):
            let clamped = Self.clampedRetryAfter(retryAfter) ?? 60
            let minutes = max(1, (clamped + 59) / 60)
            switch code {
            case "too_large", "poster_too_large":
                return L("This file is too big to share with a link. The limit is %@.", Format.bytes(limit ?? 0))
            case "unsupported_type": return L("This kind of file can't be shared with a link.")
            case "rate_limited": return L("You've shared a lot in the last hour. Try again in %d min.", minutes)
            case "quota_exceeded": return L("You've reached today's sharing limit. Try again tomorrow.")
            case "busy", "paused": return L("Sharing is busy right now. Try again in %d min.", minutes)
            case "not_found": return L("This link no longer exists. It may have expired.")
            case "upload_expired": return L("The upload took too long, so NeatShot Cloud stopped waiting for it. Try again on a faster connection.")
            case "forbidden": return L("NeatShot no longer has this link's key, so it can't be changed here. It goes away when it expires.")
            default:
                return status >= 500 ? L("NeatShot Cloud couldn't take the upload right now. Try again later.")
                    : L("NeatShot Cloud refused the upload (%@).", code)
            }
        }
    }

    /// Whether trying the same request again right away may work: the network failed, or the server did without
    /// saying when to come back (a Retry-After, as "busy" and "paused" have, means not in the next few seconds).
    var isTransient: Bool {
        switch self {
        case .offline: return true
        case .refused(let status, _, let retryAfter, _): return status >= 500 && retryAfter == nil
        default: return false
        }
    }
}

/// The NeatShot Cloud API (cloud/share). Anonymous: a random install ID, made once and kept in the Keychain, is what
/// the server limits uploads by. Main thread.
final class ShareClient {
    static let shared = ShareClient()

    let server: URL?
    var isConfigured: Bool { server != nil }
    let configuration: URLSessionConfiguration
    let secrets: ShareSecrets
    /// When the Keychain can't be written, the ID made this launch.
    private var unsavedInstallID: String?

    /// Server resolution order: explicit `server` argument, then DEBUG UserDefaults override (`ENShot.ShareServer`),
    /// then Info.plist `ShareServer`, then nil (link sharing off).
    /// Debug builds can use a local server: `defaults write com.lionheart.enshort ENShot.ShareServer http://127.0.0.1:8787`.
    init(server: URL? = nil, configuration: URLSessionConfiguration = .ephemeral, secrets: ShareSecrets = KeychainSecrets(),
         usesEnvironmentDefaults: Bool = true) {
        #if DEBUG
        let override = usesEnvironmentDefaults ? UserDefaults.standard.string(forKey: "ENShot.ShareServer") : nil
        #else
        let override: String? = nil
        #endif
        let plist = usesEnvironmentDefaults ? (Bundle.main.object(forInfoDictionaryKey: "ShareServer") as? String) : nil
        self.server = Self.resolvedServer(explicit: server, debugOverride: override, plistValue: plist)
        // No cookies, no cache: nothing about past shares stays in URL loading's storage.
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = ["User-Agent": "NeatShot/" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1")]
        configuration.timeoutIntervalForRequest = 60
        self.configuration = configuration
        self.secrets = secrets
    }

    /// Resolves the share server in precedence order: explicit argument, DEBUG override, Info.plist `ShareServer`, none.
    /// A non-empty invalid value stops resolution and disables link sharing rather than falling through.
    static func resolvedServer(explicit: URL?, debugOverride: String?, plistValue: String?) -> URL? {
        if let explicit { return validatedServer(explicit) }
        #if DEBUG
        if let debugOverride, !debugOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return validatedServer(debugOverride)
        }
        #endif
        if let plistValue, !plistValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return validatedServer(plistValue)
        }
        return nil
    }

    /// Accepts only `https://` with a non-empty host and no credentials, path, query or fragment
    /// (plus loopback `http://` in DEBUG builds). A trailing `/` is normalized away.
    static func validatedServer(_ raw: URL) -> URL? {
        guard var components = URLComponents(url: raw, resolvingAgainstBaseURL: false),
              components.percentEncodedUser == nil, components.percentEncodedPassword == nil,
              components.percentEncodedQuery == nil, components.percentEncodedFragment == nil,
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              components.path.isEmpty || components.path == "/" else { return nil }
        let allowedScheme: Bool
        if scheme == "https" {
            allowedScheme = true
        } else {
            #if DEBUG
            allowedScheme = scheme == "http" && isLoopbackHost(host)
            #else
            allowedScheme = false
            #endif
        }
        guard allowedScheme else { return nil }
        components.scheme = scheme
        components.path = ""
        return components.url
    }

    static func validatedServer(_ rawString: String) -> URL? {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return nil }
        return validatedServer(url)
    }

    /// The scheme, host and optional port of a saved link's URL, only when safe for bearer-token requests
    /// (`https://`, or loopback `http://` in DEBUG, with no credentials).
    static func origin(of linkURL: URL) -> URL? {
        guard isSafeBrowserURL(linkURL),
              var components = URLComponents(url: linkURL, resolvingAgainstBaseURL: false),
              components.percentEncodedUser == nil, components.percentEncodedPassword == nil,
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty else { return nil }
        components.scheme = scheme
        components.path = ""
        components.percentEncodedQuery = nil
        components.percentEncodedFragment = nil
        return components.url
    }

    /// The anonymous install ID, read/created lazily in Keychain only when a share server is configured.
    var installID: String? {
        guard server != nil else { return nil }
        switch secrets.lookup("install") {
        case .value(let saved):
            return saved
        case .notFound:
            if let unsavedInstallID { return unsavedInstallID }
            let made = UUID().uuidString
            if secrets.store(made, for: "install") != errSecSuccess { unsavedInstallID = made }
            return made
        case .failed:
            // Keychain read failed (locked or denied): never overwrite or regenerate the persisted install ID (C01).
            if let unsavedInstallID { return unsavedInstallID }
            let ephemeral = UUID().uuidString
            unsavedInstallID = ephemeral
            return ephemeral
        }
    }

    static func isValidShareID(_ id: String) -> Bool {
        id.count == 12 && id.unicodeScalars.allSatisfy {
            (0x30...0x39).contains($0.value) || (0x41...0x5A).contains($0.value) || (0x61...0x7A).contains($0.value)
        }
    }

    static func isLoopbackHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    /// Whether `url` is safe to open in a browser (including already-saved records): https, or loopback http in DEBUG.
    static func isSafeBrowserURL(_ url: URL) -> Bool {
        guard url.user == nil, url.password == nil, let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty else {
            return false
        }
        if scheme == "https" { return true }
        #if DEBUG
        if scheme == "http", isLoopbackHost(host) { return true }
        #endif
        return false
    }

    /// Accepts a server-returned share link only if it is https (or DEBUG loopback http override) on this client's
    /// configured share server with a valid 12-character base62 ID and no credentials, query or fragment (C02/SEC-03).
    func validatedLink(_ rawURL: URL, id: String) -> URL? {
        guard let server,
              Self.isValidShareID(id),
              Self.isSafeBrowserURL(rawURL),
              rawURL.query == nil, rawURL.fragment == nil,
              let serverScheme = server.scheme?.lowercased(),
              let rawScheme = rawURL.scheme?.lowercased(),
              rawScheme == serverScheme,
              let serverHost = server.host?.lowercased(),
              let rawHost = rawURL.host?.lowercased(),
              rawHost == serverHost else { return nil }
        func effectivePort(_ url: URL, scheme: String) -> Int? {
            url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : nil)
        }
        guard effectivePort(rawURL, scheme: rawScheme) == effectivePort(server, scheme: serverScheme) else { return nil }
        let basePath = server.path.hasSuffix("/") ? String(server.path.dropLast()) : server.path
        let expectedPath = (basePath.isEmpty ? "" : basePath) + "/" + id
        guard rawURL.path == expectedPath else { return nil }
        return rawURL
    }

    func endpoint(_ path: String) -> URL? { server?.appendingPathComponent("api/v1/" + path) }

    func request(_ path: String, method: String, token: String? = nil, json: [String: Any]? = nil) -> URLRequest? {
        guard let url = endpoint(path) else { return nil }
        return makeRequest(url: url, method: method, token: token, json: json)
    }

    private func makeRequest(url: URL, method: String, token: String? = nil, json: [String: Any]? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: json)
        }
        return request
    }

    /// Refuses HTTP redirects so bearer tokens and install IDs are never forwarded to another host.
    private final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    private static let redirectBlocker = RedirectBlocker()

    /// Runs `request` on a session of its own; `completion` runs on the main thread.
    func send(_ request: URLRequest, completion: @escaping (Result<[String: Any], ShareError>) -> Void) {
        let session = URLSession(configuration: configuration, delegate: Self.redirectBlocker, delegateQueue: nil)
        session.dataTask(with: request) { data, response, error in
            let result = Self.decode(data: data, response: response, error: error)
            DispatchQueue.main.async { completion(result) }
        }.resume()
        session.finishTasksAndInvalidate()
    }

    /// The server's JSON, or the error it means.
    static func decode(data: Data?, response: URLResponse?, error: Error?) -> Result<[String: Any], ShareError> {
        if let error {
            return .failure((error as? URLError)?.code == .cancelled ? .cancelled : .offline)
        }
        guard let http = response as? HTTPURLResponse else { return .failure(.invalidResponse) }
        let body = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        guard (200..<300).contains(http.statusCode) else {
            let rawRetry = (body["retryAfter"] as? Int) ?? http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            let retry = ShareError.clampedRetryAfter(rawRetry)
            return .failure(.refused(status: http.statusCode, code: body["error"] as? String ?? "http_\(http.statusCode)",
                                     retryAfter: retry, limit: body["limit"] as? Int))
        }
        return .success(body)
    }

    /// Deletes a share at the origin of its own URL, so deleting still reaches the host that created it even if this
    /// build uses another server or has link sharing turned off. Sends the token only over https (plus DEBUG loopback
    /// http) and never follows redirects. A share the server no longer has counts as deleted.
    func delete(_ id: String, at linkURL: URL, token: String, completion: @escaping (ShareError?) -> Void) {
        guard Self.isValidShareID(id), let origin = Self.origin(of: linkURL) else {
            DispatchQueue.main.async { completion(.invalidResponse) }
            return
        }
        let target = origin.appendingPathComponent("api/v1/shares/" + id)
        send(makeRequest(url: target, method: "DELETE", token: token)) { result in
            switch result {
            case .success: completion(nil)
            case .failure(.refused(404, _, _, _)): completion(nil)
            case .failure(let error): completion(error)
            }
        }
    }

    /// Deletes a share on this client's configured server. A share the server no longer has counts as deleted.
    func delete(_ id: String, token: String, completion: @escaping (ShareError?) -> Void) {
        guard let server else {
            DispatchQueue.main.async { completion(.unconfigured) }
            return
        }
        delete(id, at: server.appendingPathComponent(id), token: token, completion: completion)
    }
}

/// One share being uploaded: it is created (the server says how to upload), then the poster and the file are sent,
/// the file in one request or, when it is big, in parts. If anything fails or it is cancelled, the share is deleted,
/// so nothing half-uploaded stays on the server. Main thread.
final class ShareUpload: NSObject, URLSessionTaskDelegate {
    struct File {
        var url: URL
        var type: String
        var width: Int?
        var height: Int?
        /// Pixels per point: 2 for a Retina screenshot.
        var density: Double?
        var duration: Double?
        /// The still link previews show: a JPEG.
        var poster: Data?
    }
    struct Shared: Equatable { let id: String; let url: URL; let token: String; let expiresAt: Date; let byteCount: Int }

    let client: ShareClient
    let file: File
    let expiresIn: Int
    /// 0…1 of the bytes sent.
    var onProgress: ((Double) -> Void)?
    /// Why an upload stands still for now: there's no network to send on, or a request failed and is tried again.
    enum Stall { case offline, retrying }
    /// Called when the upload stalls; progress coming again means it goes on.
    var onStall: ((Stall) -> Void)?
    /// The link, as soon as the share is made and its poster is sent, so it can be handed out while the file uploads:
    /// until the file is there its page says it's still uploading, and previews show the poster. Not called for a
    /// share without a poster, whose link would preview without a picture, nor for one that fails first. Nor when the
    /// server's answer has no `pendingPage`: on an older server the link says "not found" until the file is in.
    var onLink: ((URL) -> Void)?
    private var completion: ((Result<Shared, ShareError>) -> Void)?
    private var session: URLSession?
    private var task: URLSessionTask?
    private var created: (id: String, token: String, url: URL, expiresAt: Date)?
    private var totalBytes = 0
    private var sentBefore = 0
    private(set) var isCancelled = false
    /// Tries per request (the create, the poster, the file or each part, and the complete) when the network or the
    /// server fails, waiting `retryDelay`, then twice that. A create whose answer was lost leaves a share that is never
    /// uploaded; the server removes it after a day.
    static var attempts = 3
    static var retryDelay: TimeInterval = 1.5
    static func delay(beforeTry number: Int) -> TimeInterval { retryDelay * pow(2, Double(max(0, number - 2))) }
    /// How long one request may wait for a network and then run, all told: a part, or a file sent whole, takes
    /// minutes on a slow connection.
    static var requestLifetime: TimeInterval = 15 * 60

    init(client: ShareClient, file: File, expiresIn days: Int, completion: @escaping (Result<Shared, ShareError>) -> Void) {
        self.client = client
        self.file = file
        self.expiresIn = days * 86_400
        self.completion = completion
    }

    /// Bounds on server-supplied multipart upload plans (C02).
    static let maxPartSize = 64 * 1024 * 1024
    static let maxParts = 10_000

    enum UploadPlan: Equatable {
        case single
        case multipart(partSize: Int, parts: Int)
    }

    static func validatedPlan(_ plan: [String: Any], fileSize: Int) -> UploadPlan? {
        guard fileSize > 0, let method = plan["method"] as? String else { return nil }
        switch method {
        case "single":
            return .single
        case "multipart":
            guard let partSize = plan["partSize"] as? Int, let parts = plan["parts"] as? Int,
                  partSize >= 1, partSize <= maxPartSize,
                  parts >= 1, parts <= maxParts else { return nil }
            let expectedParts = (fileSize - 1) / partSize + 1
            guard parts == expectedParts else { return nil }
            return .multipart(partSize: partSize, parts: parts)
        default:
            return nil
        }
    }

    /// Reads exactly `expectedLength` bytes at `offset`, failing on failed seek or short read (C02).
    static func readPart(from url: URL, offset: UInt64, expectedLength: Int) -> Data? {
        guard expectedLength > 0 else { return nil }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            var data = Data()
            data.reserveCapacity(expectedLength)
            while data.count < expectedLength {
                guard let piece = try handle.read(upToCount: expectedLength - data.count), !piece.isEmpty else {
                    return nil
                }
                data.append(piece)
            }
            return data
        } catch {
            return nil
        }
    }

    func start() {
        guard client.isConfigured else { return finish(.failure(.unconfigured)) }
        // Offline, a request waits for the network (the pill says so) instead of failing at once, and a connection
        // lost midway is tried again once the network is back.
        let configuration = client.configuration.copy() as? URLSessionConfiguration ?? client.configuration
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForResource = Self.requestLifetime
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        guard let size = (try? file.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0 else { return finish(.failure(.fileUnavailable)) }
        totalBytes = size + (file.poster?.count ?? 0)
        var details: [String: Any] = ["type": file.type, "size": size, "expiresIn": expiresIn]
        if let width = file.width { details["width"] = width }
        if let height = file.height { details["height"] = height }
        if let density = file.density { details["density"] = density }
        if let duration = file.duration { details["duration"] = duration }
        if let poster = file.poster { details["poster"] = ["type": "image/jpeg", "size": poster.count] }
        guard var request = client.request("shares", method: "POST", json: details), let installID = client.installID else {
            return finish(.failure(.unconfigured))
        }
        request.setValue(installID, forHTTPHeaderField: "X-NeatShot-Install")
        run(request) { [weak self] body in
            guard let self else { return }
            guard let id = body["id"] as? String,
                  let token = body["token"] as? String, !token.isEmpty,
                  let rawURL = (body["url"] as? String).flatMap(URL.init(string:)),
                  let url = self.client.validatedLink(rawURL, id: id),
                  let expires = (body["expiresAt"] as? String).flatMap(Self.parseDate),
                  let rawPlan = body["upload"] as? [String: Any],
                  let plan = Self.validatedPlan(rawPlan, fileSize: size) else {
                return self.finish(.failure(.invalidResponse))
            }
            self.created = (id, token, url, expires)
            let linkWorksNow = body["pendingPage"] as? Bool == true
            self.sendPoster {
                if self.file.poster != nil, linkWorksNow { self.onLink?(url) }
                self.sendFile(plan: plan, size: size)
            }
        }
    }

    func cancel() {
        guard completion != nil else { return }
        isCancelled = true
        task?.cancel()
        finish(.failure(.cancelled))
    }

    static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    private func sendPoster(then next: @escaping () -> Void) {
        guard let poster = file.poster, let created else { return next() }
        guard var request = client.request("shares/\(created.id)/poster", method: "PUT", token: created.token) else {
            return finish(.failure(.unconfigured))
        }
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        run(request, body: .data(poster)) { [weak self] _ in
            self?.sentBefore += poster.count
            next()
        }
    }

    private func sendFile(plan: UploadPlan, size: Int) {
        guard let created else { return }
        switch plan {
        case .multipart(let partSize, let parts):
            return sendPart(1, of: parts, partSize: partSize, size: size, etags: [])
        case .single:
            guard var request = client.request("shares/\(created.id)/file", method: "PUT", token: created.token) else {
                return finish(.failure(.unconfigured))
            }
            request.setValue(file.type, forHTTPHeaderField: "Content-Type")
            run(request, body: .file(file.url), finishes: true) { [weak self] _ in self?.succeed(size: size) }
        }
    }

    private func sendPart(_ number: Int, of count: Int, partSize: Int, size: Int, etags: [[String: Any]]) {
        guard let created, !isCancelled else { return }
        guard number <= count else {
            guard let request = client.request("shares/\(created.id)/complete", method: "POST", token: created.token, json: ["parts": etags]) else {
                return finish(.failure(.unconfigured))
            }
            return run(request, finishes: true) { [weak self] _ in self?.succeed(size: size) }
        }
        let url = file.url
        let (byteOffset, overflow) = (number - 1).multipliedReportingOverflow(by: partSize)
        guard !overflow, byteOffset < size else { return finish(.failure(.invalidResponse)) }
        let expectedLength = min(partSize, size - byteOffset)
        // A part is read off the main thread: it can be many megabytes.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = Self.readPart(from: url, offset: UInt64(byteOffset), expectedLength: expectedLength)
            DispatchQueue.main.async {
                guard let self, !self.isCancelled else { return }
                guard let data, data.count == expectedLength else { return self.finish(.failure(.fileUnavailable)) }
                guard var request = self.client.request("shares/\(created.id)/parts/\(number)", method: "PUT", token: created.token) else {
                    return self.finish(.failure(.unconfigured))
                }
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                self.run(request, body: .data(data)) { [weak self] body in
                    guard let self else { return }
                    guard let etag = body["etag"] as? String else { return self.finish(.failure(.invalidResponse)) }
                    self.sentBefore += data.count
                    self.sendPart(number + 1, of: count, partSize: partSize, size: size, etags: etags + [["partNumber": number, "etag": etag]])
                }
            }
        }
    }

    private func succeed(size: Int) {
        guard let created else { return }
        onProgress?(1)
        finish(.success(Shared(id: created.id, url: created.url, token: created.token, expiresAt: created.expiresAt, byteCount: size)))
    }

    private enum Body { case none, data(Data), file(URL) }

    /// Sends one request, trying it again while a failure may pass (not a refusal), and continues with the JSON it
    /// answers. `finishes`: the request makes the link work (the file, or the complete), so when a later try is told
    /// "already_uploaded", an earlier one got there and only its answer was lost.
    private func run(_ request: URLRequest, body: Body = .none, finishes: Bool = false, attempt number: Int = 1,
                     then next: @escaping ([String: Any]) -> Void) {
        guard let session, !isCancelled else { return }
        let handler: (Data?, URLResponse?, Error?) -> Void = { [weak self] data, response, error in
            guard let self, !self.isCancelled else { return }
            self.task = nil
            switch ShareClient.decode(data: data, response: response, error: error) {
            case .success(let json): next(json)
            case .failure(.refused(409, "already_uploaded", _, _)) where finishes && number > 1: next([:])
            case .failure(let failure) where failure.isTransient && number < Self.attempts:
                self.onStall?(.retrying)
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.delay(beforeTry: number + 1)) {
                    self.run(request, body: body, finishes: finishes, attempt: number + 1, then: next)
                }
            case .failure(let failure): self.finish(.failure(failure))
            }
        }
        let task: URLSessionTask
        switch body {
        case .none: task = session.dataTask(with: request, completionHandler: handler)
        case .data(let data): task = session.uploadTask(with: request, from: data, completionHandler: handler)
        case .file(let url): task = session.uploadTask(with: request, fromFile: url, completionHandler: handler)
        }
        self.task = task
        task.resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        guard task === self.task, !isCancelled else { return }
        onStall?(.offline)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytes > 0, task === self.task else { return }
        onProgress?(min(0.99, Double(sentBefore + Int(totalBytesSent)) / Double(totalBytes)))
    }

    private func finish(_ result: Result<Shared, ShareError>) {
        guard let completion else { return }
        self.completion = nil
        session?.finishTasksAndInvalidate()
        session = nil
        if case .failure = result, let created {
            // Nothing half-uploaded stays behind; the server also removes it after a day.
            client.delete(created.id, at: created.url, token: created.token) { _ in }
        }
        completion(result)
    }
}
