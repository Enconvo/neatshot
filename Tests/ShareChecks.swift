import Cocoa
import AVFoundation

/// Share links (NeatShot Cloud) and the system share popover. The server is `FakeShareServer`, an in-process stand-in
/// for cloud/share's API reached through URLProtocol: nothing goes over the network.
func runShareLinkChecks() throws {
    let previousRetryDelay = ShareUpload.retryDelay
    ShareUpload.retryDelay = 0.01
    defer {
        ShareUpload.retryDelay = previousRetryDelay
        Sharing.pickerForTesting = nil
    }
    try shareConfigurationChecks()
    try shareClientChecks()
    try shareLinkStoreChecks()
    try sharePayloadChecks()
    try shareFilesChecks()
    try shareFlowChecks()
    shareProgressPillChecks()
    try shareSettingsChecks()
}

private final class SpyShareSecrets: ShareSecrets {
    let backing = MemorySecrets()
    private(set) var lookups: [String] = []
    private(set) var stores: [String] = []
    private(set) var removes: [String] = []
    func lookup(_ account: String) -> SecretRead { lookups.append(account); return backing.lookup(account) }
    @discardableResult func store(_ value: String, for account: String) -> OSStatus { stores.append(account); return backing.store(value, for: account) }
    @discardableResult func remove(_ account: String) -> OSStatus { removes.append(account); return backing.remove(account) }
}

private func unconfiguredClient(secrets: ShareSecrets = MemorySecrets(), withFakeProtocol: Bool = true) -> ShareClient {
    let configuration = URLSessionConfiguration.ephemeral
    if withFakeProtocol { configuration.protocolClasses = [FakeShareProtocol.self] }
    return ShareClient(server: nil, configuration: configuration, secrets: secrets, usesEnvironmentDefaults: false)
}

/// A2: server resolution order, bad plist/override rejection, unconfigured build hiding Copy Link everywhere without
/// touching Keychain or network (while Share… keeps working), Settings › Sharing hidden vs list-only, and deletion
/// always targeting the link's own URL origin.
private func shareConfigurationChecks() throws {
    // Resolution order: explicit > DEBUG override > Info.plist ShareServer > none.
    let official = "https://share.neatshot.app"
    let custom = "https://custom.share.example"
    check(ShareClient.resolvedServer(explicit: nil, debugOverride: nil, plistValue: nil) == nil
          && ShareClient.resolvedServer(explicit: nil, debugOverride: "", plistValue: "   ") == nil,
          "A2: with no explicit server, override or Info.plist ShareServer, link sharing is off")
    check(ShareClient.resolvedServer(explicit: nil, debugOverride: nil, plistValue: official)?.absoluteString == official
          && ShareClient.resolvedServer(explicit: nil, debugOverride: nil, plistValue: official + "/")?.absoluteString == official,
          "A2: Info.plist ShareServer enables link sharing and normalizes a trailing slash")
    check(ShareClient.resolvedServer(explicit: URL(string: custom)!, debugOverride: "http://127.0.0.1:8787", plistValue: official)?.absoluteString == custom,
          "A2: explicit server argument takes precedence over override and Info.plist")
    #if DEBUG
    check(ShareClient.resolvedServer(explicit: nil, debugOverride: "http://127.0.0.1:8787", plistValue: official)?.absoluteString == "http://127.0.0.1:8787"
          && ShareClient.resolvedServer(explicit: nil, debugOverride: "http://localhost:8787/", plistValue: official)?.absoluteString == "http://localhost:8787"
          && ShareClient.resolvedServer(explicit: nil, debugOverride: "http://[::1]:8787", plistValue: official)?.absoluteString == "http://[::1]:8787",
          "A2: DEBUG loopback override takes precedence over Info.plist ShareServer")
    check(ShareClient.resolvedServer(explicit: nil, debugOverride: "http://evil.example", plistValue: official) == nil,
          "A2: an invalid DEBUG override disables link sharing instead of falling back")
    #endif
    for bad in [
        "http://share.neatshot.app",
        "ftp://share.neatshot.app",
        "file:///tmp",
        "https://",
        "https://share.neatshot.app/subpath",
        "https://share.neatshot.app?x=1",
        "https://share.neatshot.app#frag",
        "https://user:pass@share.neatshot.app",
        "https://user@share.neatshot.app",
        "not a url"
    ] {
        check(ShareClient.resolvedServer(explicit: nil, debugOverride: nil, plistValue: bad) == nil,
              "A2: bad Info.plist ShareServer value is rejected: \(bad)")
    }
    check(ShareClient.resolvedServer(explicit: URL(string: "http://evil.example")!, debugOverride: nil, plistValue: official) == nil,
          "A2: an invalid explicit server disables link sharing instead of falling back")

    // Unconfigured client: no install ID read/written, no upload request.
    let spy = SpyShareSecrets()
    let offClient = unconfiguredClient(secrets: spy)
    check(!offClient.isConfigured && offClient.server == nil && offClient.installID == nil
          && spy.lookups.isEmpty && spy.stores.isEmpty && spy.removes.isEmpty,
          "A2: an unconfigured ShareClient never reads or writes the Keychain install ID")

    let previous = (Sharing.client, Sharing.links, Sharing.askConsent, Sharing.pickerForTesting)
    defer { (Sharing.client, Sharing.links, Sharing.askConsent, Sharing.pickerForTesting) = previous }
    let emptyLinks = SharedLinkStore(file: TestEnv.temporary.appendingPathComponent("share-unconfigured-\(UUID().uuidString)/Shared Links.json"),
                                     secrets: MemorySecrets())
    Sharing.client = offClient
    Sharing.links = emptyLinks
    var consentAsked = 0
    Sharing.askConsent = { _ in consentAsked += 1; return true }
    check(!Sharing.isLinkSharingEnabled && !ShareHost.isLinkSharingAvailable(),
          "A2: unconfigured client disables Sharing and ShareHost link sharing")

    let store = TestEnv.store("share-unconfigured")
    let suite = "ENShotTests-share-unconfigured-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    let document = try TestEnv.document(title: "Unconfigured Shot")
    try store.save(document)
    let recordingURL = try makeTestVideo(name: "share-unconfigured-video", seconds: 1, fps: 10, size: CGSize(width: 320, height: 180), audio: [])
    let recordingEntry = try store.addRecording(RecordingResult(fileURL: recordingURL, duration: 1, pixelSize: CGSize(width: 320, height: 180),
                                                                hasMicrophone: false, hasSystemAudio: false, stopReason: .user),
                                                title: "Unconfigured Clip", sourceApp: nil)

    // No upload, no consent prompt, no Keychain touch, no request.
    var copyResult: Result<SharedLink, Error>?
    Sharing.copyLink(.capture(document.id), store: store, settings: settings) { copyResult = $0 }
    check(shareWait(2) { copyResult != nil }
          && (copyResult.map { if case .failure(ShareError.unconfigured) = $0 { return true }; return false } ?? false)
          && consentAsked == 0 && spy.lookups.isEmpty && spy.stores.isEmpty,
          "A2: copyLink when unconfigured fails with .unconfigured without consent, network, or Keychain access")
    let uploadOutcome = upload(offClient, ShareUpload.File(url: try writeShareFile(512), type: "image/png"))
    check(uploadOutcome.result == .failure(.unconfigured) && spy.lookups.isEmpty && spy.stores.isEmpty,
          "A2: ShareUpload when unconfigured fails immediately without touching Keychain")

    // Menus have Share… only (no Copy Link), and the macOS share sheet keeps working.
    let menu = Sharing.menuItems(for: { [.capture(document.id)] }, anchor: { nil }, store: store, settings: settings)
    check(menu.compactMap { $0.identifier?.rawValue } == ["share.picker"] && menu.map(\.title) == [L("Share…")],
          "A2: unconfigured menus omit Copy Link and keep Share…")
    let pickerDelegate = SharePickerDelegate(items: [.capture(document.id)], store: store, settings: settings, onClose: nil)
    let dummyPicker = NSSharingServicePicker(items: [])
    let proposed = [NSSharingService(title: "AirDrop", image: NSImage(), alternateImage: nil) {}]
    check(pickerDelegate.sharingServicePicker(dummyPicker, sharingServicesForItems: [], proposedSharingServices: proposed).map(\.title) == ["AirDrop"],
          "A2: unconfigured SharePickerDelegate does not add Copy NeatShot Link")
    var picked: [URL]?
    Sharing.pickerForTesting = { files, close in picked = files; close(nil) }
    let anchorWindow = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
    anchorWindow.isReleasedWhenClosed = false
    anchorWindow.orderFront(nil)
    defer { anchorWindow.orderOut(nil) }
    let shareMenu = ShareHost.menuItems(for: { [.capture(document.id)] }, anchor: { (anchorWindow.contentView!, .zero) },
                                        store: store, settings: settings)
    check(shareMenu.compactMap { $0.identifier?.rawValue } == ["share.picker"], "A2: ShareHost.menuItems returns only Share… when unconfigured")
    if let item = shareMenu.first, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
    check(shareWait { picked?.count == 1 }, "A2: Share… still opens the macOS share sheet when link sharing is off")

    // Pin menu and QuickCapturePanel (both image and video) hide Copy Link everywhere while keeping Share….
    let pin = PinManager.shared.pin(image: NSImage(cgImage: document.baseCGImage!, size: document.logicalSize),
                                    screenRect: NSRect(x: -20_000, y: -20_000, width: 200, height: 140), documentID: document.id)
    let pinShareIDs = pin.makeMenu().items.compactMap { $0.identifier?.rawValue }.filter { $0.hasPrefix("share.") }
    check(pinShareIDs == ["share.picker"], "A2: Pin menu omits Copy Link and keeps Share… when unconfigured")
    pin.dismiss()

    let quick = QuickCapturePanel(store: store, settings: settings)
    quick.present(document, copied: false)
    quick.window?.contentView?.layoutSubtreeIfNeeded()
    let quickLinkBtn = quick.window?.contentView?.descendant("quick.link")
    let quickMenuShareIDs = quick.menu(for: document.id).items.compactMap { $0.identifier?.rawValue }.filter { $0.hasPrefix("share.") }
    check(quickLinkBtn?.isHidden == true && quickMenuShareIDs == ["share.picker"],
          "A2: QuickCapturePanel hides quick.link and omits Copy Link from its menu when unconfigured")
    if let quickWin = quick.window {
        quick.pointer = { NSPoint(x: quickWin.frame.midX, y: quickWin.frame.midY) }
        quick.setHoveredForTesting(true)
        check(!quick.hoverKeysForTesting.contains(QuickHoverKey.copyLink.combo),
              "A2: QuickCapturePanel does not register the ⌘L hover key when unconfigured")
        quick.setHoveredForTesting(false)
    }
    quick.presentRecording(recordingEntry)
    quick.window?.contentView?.layoutSubtreeIfNeeded()
    let videoLinkBtn = quick.videoCardForTesting.descendant("quick.video.link")
    let videoMenuShareIDs = quick.menu(for: recordingEntry.id).items.compactMap { $0.identifier?.rawValue }.filter { $0.hasPrefix("share.") }
    check(videoLinkBtn?.isHidden == true && videoMenuShareIDs == ["share.picker"],
          "A2: QuickVideoCard hides quick.video.link and omits Copy Link from its menu when unconfigured")
    quick.hide()
    check(!WhatsNew.items.contains { $0.id == "copyLink" }, "A2: What's New omits Copy Link when unconfigured")

    // Settings › Sharing with no server: hidden when no saved links; list-only when saved links exist.
    let hotKeys = HotKeyManager(settings: settings)
    let hiddenSettings = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
    let hiddenContent = hiddenSettings.window!.contentView!
    check(!hiddenSettings.showsSharingSection && hiddenContent.descendant(SettingsSection.sharing.identifier)?.isHidden == true,
          "A2: Settings › Sharing is hidden when no server is configured and there are no saved links")
    hiddenSettings.select(.sharing)
    check(hiddenSettings.section == .general, "A2: selecting hidden Sharing section stays on General")
    hiddenSettings.select(.history)
    if let historyRow = hiddenContent.descendant(SettingsSection.history.identifier) {
        let downKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: hiddenSettings.window!.windowNumber, context: nil,
                                       characters: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)),
                                       charactersIgnoringModifiers: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)),
                                       isARepeat: false, keyCode: 125)!
        historyRow.keyDown(with: downKey)
        check(hiddenSettings.section == .permissions, "A2: arrow navigation skips hidden Sharing section")
    }
    hiddenSettings.window?.close()

    // With saved links and no server: Sharing section appears as list-only (no Share Links upload group).
    let savedLinks = SharedLinkStore(file: TestEnv.temporary.appendingPathComponent("share-saved-\(UUID().uuidString)/Shared Links.json"),
                                     secrets: MemorySecrets())
    let oldServer = FakeShareServer()
    let oldClient = fakeClient(oldServer)
    let made = upload(oldClient, ShareUpload.File(url: try writeShareFile(1_024), type: "image/png"))
    guard case .success(let oldShared)? = made.result else { check(false, "A2: seed saved link for unconfigured Settings check"); return }
    let savedRecord = SharedLink(id: oldShared.id, url: oldShared.url, createdAt: Date(), expiresAt: oldShared.expiresAt,
                                 kind: .image, title: "Previously Shared", byteCount: oldShared.byteCount, captureID: nil)
    savedLinks.add(savedRecord, token: oldShared.token)
    Sharing.links = savedLinks
    let listOnlySettings = SettingsWindowController(settings: settings, hotKeys: hotKeys, store: store)
    let listOnlyContent = listOnlySettings.window!.contentView!
    check(listOnlySettings.showsSharingSection && listOnlyContent.descendant(SettingsSection.sharing.identifier)?.isHidden == false,
          "A2: Settings › Sharing is visible when saved links exist without a configured server")
    listOnlySettings.select(.sharing)
    let listTexts = listOnlyContent.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue }
    check(listOnlySettings.section == .sharing
          && listOnlyContent.descendant("settings.share.link." + savedRecord.id) != nil
          && !listTexts.contains(L("Links expire after 1 day"))
          && !listTexts.contains(L("Share Links"))
          && !listTexts.contains(where: { $0.contains("Copy Link uploads") }),
          "A2: Settings › Sharing with no server shows only the saved links list without inviting new uploads")

    // Deletion goes to the link's own URL origin — even when Sharing.client is unconfigured!
    var deleteUnconfiguredErr: Error?? = .none
    Sharing.delete(savedRecord) { deleteUnconfiguredErr = .some($0) }
    check(shareWait { deleteUnconfiguredErr != nil } && deleteUnconfiguredErr! == nil
          && oldServer.share(savedRecord.id) == nil && oldServer.requests("DELETE").count == 1
          && savedLinks.links.isEmpty && spy.lookups.isEmpty && spy.stores.isEmpty,
          "A2: deleting a saved link without a configured server sends DELETE to the link's own host and never reads install ID")
    check(shareWait { listOnlyContent.descendant(SettingsSection.sharing.identifier)?.isHidden == true }
          && listOnlySettings.section == .general,
          "A2: deleting the last saved link hides Settings › Sharing and leaves the hidden section")
    listOnlySettings.window?.close()

    // Deletion with a DIFFERENT configured server still goes to the link's own URL origin (never the other server).
    let serverA = FakeShareServer(), serverB = FakeShareServer()
    let clientA = fakeClient(serverA), clientB = fakeClient(serverB)
    let uploadA = upload(clientA, ShareUpload.File(url: try writeShareFile(1_024), type: "image/png"))
    guard case .success(let sharedA)? = uploadA.result else { check(false, "A2: upload to serverA"); return }
    let linkA = SharedLink(id: sharedA.id, url: sharedA.url, createdAt: Date(), expiresAt: sharedA.expiresAt,
                           kind: .image, title: "On Server A", byteCount: sharedA.byteCount, captureID: nil)
    savedLinks.add(linkA, token: sharedA.token)
    Sharing.client = clientB
    check(Sharing.isLinkSharingEnabled && ShareHost.isLinkSharingAvailable() && WhatsNew.items.contains { $0.id == "copyLink" },
          "A2: configured server enables Sharing, ShareHost and What's New Copy Link")
    check(pickerDelegate.sharingServicePicker(dummyPicker, sharingServicesForItems: [], proposedSharingServices: proposed).first?.title == L("Copy NeatShot Link"),
          "A2: configured SharePickerDelegate prepends Copy NeatShot Link")
    var deleteCrossHostErr: Error?? = .none
    Sharing.delete(linkA) { deleteCrossHostErr = .some($0) }
    check(shareWait { deleteCrossHostErr != nil } && deleteCrossHostErr! == nil
          && serverA.share(linkA.id) == nil && serverA.requests("DELETE").count == 1 && serverB.requests.isEmpty
          && !savedLinks.links.contains { $0.id == linkA.id },
          "A2: deleting a link sends DELETE to the link's own host, not a different configured server")

    // Delete security: refuses plaintext non-loopback http:// link URLs and refuses HTTP redirects with the token.
    let insecureLink = SharedLink(id: "ABCDEF123456", url: URL(string: "http://evil.example/ABCDEF123456")!, createdAt: Date(),
                                  expiresAt: Date(timeIntervalSinceNow: 3600), kind: .image, title: "Insecure", byteCount: 100, captureID: nil)
    savedLinks.add(insecureLink, token: "secret-token")
    var insecureDeleteErr: Error?? = .none
    Sharing.delete(insecureLink) { insecureDeleteErr = .some($0) }
    check(shareWait { insecureDeleteErr != nil } && (insecureDeleteErr! as? ShareError) == .invalidResponse
          && savedLinks.links.contains { $0.id == insecureLink.id },
          "A2: deleting refuses to send the bearer token over plaintext non-loopback http://")
    savedLinks.remove(insecureLink.id)

    let uploadRedirect = upload(clientA, ShareUpload.File(url: try writeShareFile(1_024), type: "image/png"))
    guard case .success(let sharedRedirect)? = uploadRedirect.result else { check(false, "A2: upload for redirect check"); return }
    let redirectLink = SharedLink(id: sharedRedirect.id, url: sharedRedirect.url, createdAt: Date(), expiresAt: sharedRedirect.expiresAt,
                                  kind: .image, title: "Redirected", byteCount: sharedRedirect.byteCount, captureID: nil)
    savedLinks.add(redirectLink, token: sharedRedirect.token)
    serverA.redirectOnce = "https://evil.example/steal-token"
    let deletesBeforeRedirect = serverA.requests("DELETE").count
    var redirectDeleteErr: Error?? = .none
    Sharing.delete(redirectLink) { redirectDeleteErr = .some($0) }
    check(shareWait { redirectDeleteErr != nil }
          && (redirectDeleteErr! as? ShareError).map { if case .refused(302, _, _, _) = $0 { return true }; return false } == true
          && serverA.requests("DELETE").count == deletesBeforeRedirect + 1
          && serverA.share(redirectLink.id) != nil
          && savedLinks.links.contains { $0.id == redirectLink.id },
          "A2: deleting never follows a redirect with the delete token and keeps the link record on failure")
}

private func shareWait(_ timeout: TimeInterval = 15, _ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    return condition()
}

/// What cloud/share answers, kept in memory. Thread-safe: URL loading calls it on its own threads.
final class FakeShareServer {
    private static let registry = NSLock()
    private static var servers: [String: FakeShareServer] = [:]
    static func register(_ server: FakeShareServer) -> String {
        let host = "s\(UUID().uuidString.prefix(8).lowercased()).share.test"
        registry.withLock { servers[host] = server }
        return host
    }
    static func server(for host: String?) -> FakeShareServer? { registry.withLock { host.flatMap { servers[$0] } } }
    struct Share {
        var type: String
        var size: Int
        var token: String
        var createdAt: Date
        var expiresAt: Date
        var partSize: Int?
        var parts: [Int: Data] = [:]
        var file: Data?
        var poster: Data?
    }
    struct Logged { let method: String; let path: String; let headers: [String: String]; let body: Data }

    private let lock = NSLock()
    private var shares: [String: Share] = [:]
    private var log: [Logged] = []
    var singleLimit = 32 * 1024 * 1024
    var partSize = 16 * 1024 * 1024
    /// Answers the next create with this status and JSON.
    var refuseCreate: (status: Int, body: [String: Any])?
    /// The first upload of this part fails with a server error.
    var failPartOnce: Int?
    /// File uploads are answered with this status and error code.
    var refuseFile: (status: Int, code: String)?
    /// File and part uploads are answered after this long.
    var fileDelay: TimeInterval = 0
    var offline = false
    /// The create says the link's page waits for the file (`pendingPage`), as cloud/share does now; false answers as
    /// the Worker 1.2.0 shipped with, whose link said "not found" until the file was in.
    var pendingPages = true
    /// Optional transform applied to the create response JSON (for testing invalid server responses).
    var overrideCreate: (([String: Any]) -> [String: Any])?
    /// When set, the next request answers with a 302 redirect to this URL.
    var redirectOnce: String?
    enum Fault {
        case status(Int)
        /// The connection drops before the server gets the request.
        case network
        /// The server does what was asked, but the connection drops before its answer arrives.
        case lostAnswer
    }
    /// The next requests to a route ("create", "poster", "file", "parts", "complete") fail like these, one each, in order.
    var faults: [String: [Fault]] = [:]

    var requests: [Logged] { lock.withLock { log } }
    func share(_ id: String) -> Share? { lock.withLock { shares[id] } }
    var shareCount: Int { lock.withLock { shares.count } }
    func requests(_ method: String, _ suffix: String = "") -> [Logged] { requests.filter { $0.method == method && $0.path.hasSuffix(suffix) } }

    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    typealias Answer = (status: Int, headers: [String: String], body: Data)

    func handle(_ request: URLRequest, body: Data) -> Answer {
        lock.lock()
        defer { lock.unlock() }
        log.append(Logged(method: request.httpMethod ?? "GET", path: request.url?.path ?? "", headers: request.allHTTPHeaderFields ?? [:], body: body))
        if let location = redirectOnce {
            redirectOnce = nil
            return (302, ["Location": location], Data())
        }
        let parts = (request.url?.path ?? "").split(separator: "/")
        let name = parts.count == 3 ? "create" : parts.count >= 5 ? String(parts[4]) : ""
        guard let fault = faults[name]?.first else { return route(request, body: body) }
        faults[name]?.removeFirst()
        switch fault {
        case .status(let status): return reply(status, ["error": status >= 500 ? "server_error" : "invalid_request"])
        case .network: return Self.dropped
        case .lostAnswer:
            _ = route(request, body: body)
            return Self.dropped
        }
    }

    /// Answered as a dropped connection.
    static let dropped: Answer = (0, [:], Data())

    private func reply(_ status: Int, _ json: [String: Any]? = nil) -> Answer {
        (status, ["Content-Type": "application/json"], json.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data())
    }

    private func json(_ body: Data) -> [String: Any] { ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:] }

    /// cloud/share's routes, called with the lock held.
    private func route(_ request: URLRequest, body: Data) -> Answer {
        let parts = (request.url?.path ?? "").split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0] == "api", parts[1] == "v1", parts[2] == "shares" else { return reply(404, ["error": "not_found"]) }
        let method = request.httpMethod ?? "GET"
        if parts.count == 3, method == "POST" { return create(request, details: json(body)) }
        guard parts.count >= 4, var share = shares[parts[3]] else { return reply(404, ["error": "not_found"]) }
        let id = parts[3]
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer " + share.token else { return reply(403, ["error": "forbidden"]) }
        let route = parts.dropFirst(4).joined(separator: "/")
        let host = request.url?.host ?? "share.test"
        let done: [String: Any] = ["id": id, "url": "https://\(host)/" + id, "expiresAt": Self.iso(share.expiresAt)]
        switch (method, route) {
        case ("DELETE", ""):
            shares[id] = nil
            return reply(204)
        case ("PATCH", ""):
            let seconds = json(body)["expiresIn"] as? Int ?? 0
            share.expiresAt = share.createdAt.addingTimeInterval(TimeInterval(seconds))
            shares[id] = share
            return reply(200, ["id": id, "expiresAt": Self.iso(share.expiresAt)])
        case ("PUT", "poster"):
            share.poster = body
            shares[id] = share
            return reply(204)
        case ("PUT", "file"):
            if let refusal = refuseFile { return reply(refusal.status, ["error": refusal.code]) }
            if share.file != nil { return reply(409, ["error": "already_uploaded"]) }
            guard body.count == share.size else { return reply(400, ["error": "wrong_length"]) }
            share.file = body
            shares[id] = share
            return reply(200, done)
        case ("POST", "complete"):
            if share.file != nil { return reply(409, ["error": "already_uploaded"]) }
            let list = json(body)["parts"] as? [[String: Any]] ?? []
            let numbers = list.compactMap { $0["partNumber"] as? Int }
            let tagged = list.allSatisfy { ($0["etag"] as? String) == "etag-\($0["partNumber"] as? Int ?? 0)" }
            guard tagged, numbers == Array(1...max(1, share.parts.count)) else { return reply(400, ["error": "invalid_parts"]) }
            share.file = numbers.reduce(into: Data()) { $0.append(share.parts[$1] ?? Data()) }
            shares[id] = share
            return reply(200, done)
        default:
            guard method == "PUT", parts.count == 6, parts[4] == "parts", let number = Int(parts[5]) else { return reply(404, ["error": "not_found"]) }
            if failPartOnce == number { failPartOnce = nil; return reply(500, ["error": "server_error"]) }
            share.parts[number] = body
            shares[id] = share
            return reply(200, ["partNumber": number, "etag": "etag-\(number)"])
        }
    }

    private func create(_ request: URLRequest, details: [String: Any]) -> Answer {
        if let refusal = refuseCreate { refuseCreate = nil; return reply(refusal.status, refusal.body) }
        guard request.value(forHTTPHeaderField: "X-NeatShot-Install")?.isEmpty == false,
              let type = details["type"] as? String, let size = details["size"] as? Int else { return reply(400, ["error": "invalid_request"]) }
        let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)), token = UUID().uuidString
        let now = Date(), expires = now.addingTimeInterval(TimeInterval(details["expiresIn"] as? Int ?? 2_592_000))
        let multipart = size > singleLimit
        shares[id] = Share(type: type, size: size, token: token, createdAt: now, expiresAt: expires, partSize: multipart ? partSize : nil)
        let plan: [String: Any] = multipart ? ["method": "multipart", "partSize": partSize, "parts": (size + partSize - 1) / partSize] : ["method": "single"]
        let host = request.url?.host ?? "share.test"
        var answer: [String: Any] = ["id": id, "url": "https://\(host)/" + id, "token": token, "expiresAt": Self.iso(expires), "upload": plan]
        if details["poster"] != nil { answer["poster"] = "https://\(host)/api/v1/shares/\(id)/poster" }
        if pendingPages { answer["pendingPage"] = true }
        if let overrideCreate { answer = overrideCreate(answer) }
        return reply(201, answer)
    }
}

final class FakeShareProtocol: URLProtocol {
    private var stopped = false
    private var body = Data()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".share.test") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let server = FakeShareServer.server(for: request.url?.host) else { return }
        if server.offline { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        body = Self.readBody(of: request)
        guard request.httpMethod == "PUT", server.fileDelay > 0 else { return respond() }
        // Answered later on the thread that asked, as URLProtocol's client expects.
        let thread = Thread.current, mode = RunLoop.current.currentMode ?? .default
        DispatchQueue.global().asyncAfter(deadline: .now() + server.fileDelay) { [weak self] in
            self?.perform(#selector(FakeShareProtocol.respond), on: thread, with: nil, waitUntilDone: false, modes: [mode.rawValue])
        }
    }

    @objc private func respond() {
        guard !stopped, let server = FakeShareServer.server(for: request.url?.host) else { return }
        let answer = server.handle(request, body: body)
        guard answer.status != 0 else { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return }
        let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { stopped = true }

    static func readBody(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

private func fakeClient(_ server: FakeShareServer, secrets: ShareSecrets = MemorySecrets()) -> ShareClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FakeShareProtocol.self]
    return ShareClient(server: URL(string: "https://" + FakeShareServer.register(server))!, configuration: configuration, secrets: secrets)
}

private func writeShareFile(_ count: Int, name: String = UUID().uuidString) throws -> URL {
    let folder = TestEnv.temporary.appendingPathComponent("share-files", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent(name + ".bin")
    try Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: url)
    return url
}

private func upload(_ client: ShareClient, _ file: ShareUpload.File, days: Int = SharedLink.lifetimeDays)
    -> (result: Result<ShareUpload.Shared, ShareError>?, progress: [Double], stalls: [ShareUpload.Stall]) {
    var result: Result<ShareUpload.Shared, ShareError>?
    var progress: [Double] = [], stalls: [ShareUpload.Stall] = []
    let upload = ShareUpload(client: client, file: file, expiresIn: days) { result = $0 }
    upload.onProgress = { progress.append($0) }
    upload.onStall = { stalls.append($0) }
    upload.start()
    _ = shareWait { result != nil }
    return (result, progress, stalls)
}

// MARK: - Client

private func shareClientChecks() throws {
    let secrets = MemorySecrets()
    let server = FakeShareServer()
    let client = fakeClient(server, secrets: secrets)
    let install = client.installID
    check(install.flatMap(UUID.init(uuidString:)) != nil && client.installID == install && secrets.values["install"] == install,
          "the install ID is a random UUID, made once and kept in the Keychain")

    // One request.
    let bytes = try writeShareFile(5_000)
    let poster = Data([0xFF, 0xD8, 0xFF, 0xE0] + Array(repeating: 1, count: 300))
    let single = upload(client, ShareUpload.File(url: bytes, type: "image/png", width: 300, height: 200, density: 2, duration: nil, poster: poster))
    guard case .success(let shared)? = single.result else { check(false, "a screenshot is shared: \(String(describing: single.result))"); return }
    let create = server.requests("POST").first
    let details = create.flatMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] } ?? [:]
    check(create?.headers["X-NeatShot-Install"] == install && details["type"] as? String == "image/png" && details["size"] as? Int == 5_000
          && details["expiresIn"] as? Int == 86_400 && details["density"] as? Double == 2 && details["width"] as? Int == 300,
          "a share is created with its type, size, expiry and size on screen, and the install ID")
    check(details["title"] == nil && details["name"] == nil && !String(decoding: create?.body ?? Data(), as: UTF8.self).contains("share-files"),
          "no file name or title is sent")
    let sent = try Data(contentsOf: bytes)
    check(server.share(shared.id)?.file == sent && server.share(shared.id)?.poster == poster,
          "the file and its poster are uploaded")
    check(server.requests("PUT").allSatisfy { $0.headers["Authorization"] == "Bearer " + shared.token },
          "uploads carry the share's token")
    check(shared.url.absoluteString == client.server?.appendingPathComponent(shared.id).absoluteString && shared.byteCount == 5_000 && single.progress.last == 1,
          "the link comes back, and progress reaches the end")

    // In parts, with a part that fails once.
    let partServer = FakeShareServer()
    partServer.singleLimit = 1_000
    partServer.partSize = 2_048
    partServer.failPartOnce = 2
    let partClient = fakeClient(partServer)
    let big = try writeShareFile(5_000)
    let parted = upload(partClient, ShareUpload.File(url: big, type: "video/mp4"))
    guard case .success(let partShare)? = parted.result else { check(false, "a big video is shared in parts: \(String(describing: parted.result))"); return }
    let bigData = try Data(contentsOf: big)
    check(partServer.share(partShare.id)?.file == bigData,
          "a file bigger than one request is sent in parts and completed in order")
    check(partServer.requests("PUT").map(\.body.count) == [2_048, 2_048, 2_048, 904] && partServer.requests("POST", "complete").count == 1,
          "every part is the part size but the last, and a part the server failed is sent again")

    // Refusals and failures.
    let refusing = FakeShareServer()
    refusing.refuseCreate = (429, ["error": "rate_limited", "retryAfter": 600])
    let refused = upload(fakeClient(refusing), ShareUpload.File(url: bytes, type: "image/png"))
    check(refused.result == .failure(.refused(status: 429, code: "rate_limited", retryAfter: 600, limit: nil)) && refusing.requests("DELETE").isEmpty
          && refusing.requests("POST").count == 1,
          "a refused share reports the server's reason, without asking again")
    check(ShareError.refused(status: 429, code: "rate_limited", retryAfter: 600, limit: nil).localizedDescription.contains("10"),
          "a rate limit says how many minutes to wait")
    check(ShareError.refused(status: 413, code: "too_large", retryAfter: nil, limit: 25 * 1024 * 1024).localizedDescription.contains("MB"),
          "a file that is too big says the limit")
    check(ShareError.refused(status: 503, code: "server_error", retryAfter: nil, limit: nil).isTransient && !ShareError.refused(status: 400, code: "x", retryAfter: nil, limit: nil).isTransient
          && !ShareError.refused(status: 503, code: "busy", retryAfter: 120, limit: nil).isTransient,
          "server errors are tried again, refusals aren't, nor a server that says when to come back")
    check(ShareUpload.delay(beforeTry: 2) == ShareUpload.retryDelay && ShareUpload.delay(beforeTry: 3) == 2 * ShareUpload.retryDelay,
          "each try waits twice as long as the one before")

    let mismatching = FakeShareServer()
    mismatching.refuseFile = (415, "content_mismatch")
    let mismatched = upload(fakeClient(mismatching), ShareUpload.File(url: bytes, type: "image/png"))
    check(mismatched.result.map { if case .failure(.refused(415, "content_mismatch", _, _)) = $0 { return true }; return false } == true
          && shareWait { mismatching.shareCount == 0 } && mismatching.requests("DELETE").count == 1 && mismatching.requests("PUT", "file").count == 1,
          "a share whose upload failed is deleted from the server, and a refused upload isn't sent again")

    let offlineServer = FakeShareServer()
    offlineServer.offline = true
    check(upload(fakeClient(offlineServer), ShareUpload.File(url: bytes, type: "image/png")).result == .failure(.offline),
          "no network is reported as such")

    // A dropped connection or a server error is tried again, three tries at most; a refusal isn't.
    let flaky = FakeShareServer()
    flaky.faults = ["create": [.network, .status(502)], "poster": [.status(500)], "file": [.network, .status(503)]]
    let retried = upload(fakeClient(flaky), ShareUpload.File(url: bytes, type: "image/png", poster: poster))
    guard case .success(let flakyShare)? = retried.result else { check(false, "a share survives failures that pass: \(String(describing: retried.result))"); return }
    check(flaky.requests("POST").count == 3 && flaky.requests("PUT", "poster").count == 2 && flaky.requests("PUT", "file").count == 3
          && flaky.share(flakyShare.id)?.file == sent && flaky.requests("DELETE").isEmpty,
          "the create, the poster and the file are each tried again after a dropped connection or a server error")
    check(retried.stalls == Array(repeating: .retrying, count: 5) && single.stalls.isEmpty,
          "each try again is said while it waits, and an upload that never failed says nothing of the kind")

    let lostCreate = FakeShareServer()
    lostCreate.faults = ["create": [.lostAnswer]]
    let remade = upload(fakeClient(lostCreate), ShareUpload.File(url: bytes, type: "image/png"))
    guard case .success(let remadeShare)? = remade.result else { check(false, "a create whose answer was lost is made again: \(String(describing: remade.result))"); return }
    check(lostCreate.requests("POST").count == 2 && lostCreate.shareCount == 2 && lostCreate.share(remadeShare.id)?.file == sent,
          "a create whose answer was lost is made again; the first is never uploaded, and the server removes it")

    let lostFile = FakeShareServer()
    lostFile.faults = ["file": [.lostAnswer]]
    let landed = upload(fakeClient(lostFile), ShareUpload.File(url: bytes, type: "image/png"))
    guard case .success(let landedShare)? = landed.result else { check(false, "a file whose answer was lost still makes a link: \(String(describing: landed.result))"); return }
    _ = shareWait(0.2) { false }
    check(lostFile.requests("PUT", "file").count == 2 && lostFile.share(landedShare.id)?.file == sent && lostFile.requests("DELETE").isEmpty,
          "a file that got there though its answer was lost makes the link, and isn't deleted when the try again is told it's uploaded")

    let lostComplete = FakeShareServer()
    lostComplete.singleLimit = 1_000
    lostComplete.partSize = 2_048
    lostComplete.faults = ["parts": [.status(500)], "complete": [.lostAnswer]]
    let completed = upload(fakeClient(lostComplete), ShareUpload.File(url: big, type: "video/mp4"))
    guard case .success(let completedShare)? = completed.result else { check(false, "parts whose complete answer was lost still make a link: \(String(describing: completed.result))"); return }
    _ = shareWait(0.2) { false }
    check(lostComplete.requests("POST", "complete").count == 2 && lostComplete.share(completedShare.id)?.file == bigData
          && lostComplete.requests("DELETE").isEmpty,
          "a complete whose answer was lost makes the link the same way")

    let down = FakeShareServer()
    down.faults = ["file": [.status(500), .status(502), .status(503), .status(500)]]
    let gaveUp = upload(fakeClient(down), ShareUpload.File(url: bytes, type: "image/png"))
    check(gaveUp.result == .failure(.refused(status: 503, code: "server_error", retryAfter: nil, limit: nil))
          && down.requests("PUT", "file").count == 3 && shareWait { down.shareCount == 0 },
          "after three failed tries the upload stops with the error, and the share is deleted")

    let badRequest = FakeShareServer()
    badRequest.faults = ["create": [.status(400)]]
    check(upload(fakeClient(badRequest), ShareUpload.File(url: bytes, type: "image/png")).result
          == .failure(.refused(status: 400, code: "invalid_request", retryAfter: nil, limit: nil)) && badRequest.requests("POST").count == 1,
          "a request the server refuses (4xx) is asked once")

    let slow = FakeShareServer()
    slow.fileDelay = 2
    let slowClient = fakeClient(slow)
    var cancelResult: Result<ShareUpload.Shared, ShareError>?
    let cancelled = ShareUpload(client: slowClient, file: ShareUpload.File(url: bytes, type: "image/png"), expiresIn: 30) { cancelResult = $0 }
    cancelled.start()
    check(shareWait { slow.shareCount == 1 }, "the slow upload starts")
    _ = shareWait(0.3) { false }
    cancelled.cancel()
    check(cancelResult == .failure(.cancelled) && shareWait { slow.shareCount == 0 },
          "cancelling an upload stops it and deletes the share")

    // Managing a link.
    var deleted: ShareError?? = .none
    client.delete(shared.id, token: shared.token) { deleted = .some($0) }
    check(shareWait { deleted != nil } && deleted! == nil && server.share(shared.id) == nil, "a link is deleted with its token")
    deleted = .none
    client.delete(shared.id, token: shared.token) { deleted = .some($0) }
    check(shareWait { deleted != nil } && deleted! == nil, "a link the server no longer has counts as deleted")

    // C02/SEC-03: strict link, upload plan, part read, redirect, and retryAfter validation.
    let prodClient = ShareClient(server: URL(string: "https://share.neatshot.app")!, secrets: MemorySecrets())
    let validID = "AbCdEf012345"
    check(ShareClient.isValidShareID(validID)
          && !ShareClient.isValidShareID("short")
          && !ShareClient.isValidShareID("AbCdEf0123456")
          && !ShareClient.isValidShareID("AbCdEf01234-")
          && !ShareClient.isValidShareID("AbCdEf012/45"),
          "only 12-character base62 share IDs are accepted")
    check(prodClient.validatedLink(URL(string: "https://share.neatshot.app/" + validID)!, id: validID)?.absoluteString == "https://share.neatshot.app/" + validID,
          "a valid https link on the configured share server is accepted")
    for bad in [
        ("http://share.neatshot.app/" + validID, validID),
        ("file:///etc/passwd", validID),
        ("https://evil.example/" + validID, validID),
        ("https://share.neatshot.app:8443/" + validID, validID),
        ("https://share.neatshot.app/other/" + validID, validID),
        ("https://share.neatshot.app/" + validID + "?x=1", validID),
        ("https://share.neatshot.app/" + validID + "#frag", validID),
        ("https://user:pass@share.neatshot.app/" + validID, validID),
        ("https://share.neatshot.app/bad-id", "bad-id"),
        ("https://share.neatshot.app/OtherID12345", validID)
    ] {
        check(prodClient.validatedLink(URL(string: bad.0)!, id: bad.1) == nil, "invalid returned share link is rejected: \(bad.0)")
    }
    #if DEBUG
    let localClient = ShareClient(server: URL(string: "http://127.0.0.1:8787")!, secrets: MemorySecrets())
    check(localClient.validatedLink(URL(string: "http://127.0.0.1:8787/" + validID)!, id: validID) != nil
          && localClient.validatedLink(URL(string: "http://127.0.0.1:9999/" + validID)!, id: validID) == nil,
          "DEBUG loopback override works for matching loopback host and port")
    #endif
    check(ShareClient.isSafeBrowserURL(URL(string: "https://share.test/AAAAAAAAAAAA")!)
          && !ShareClient.isSafeBrowserURL(URL(string: "file:///Applications/Calculator.app")!)
          && !ShareClient.isSafeBrowserURL(URL(string: "http://evil.example/AAAAAAAAAAAA")!),
          "browser URL guard keeps already-saved https links working while blocking file:// and non-loopback http://")

    // End-to-end: server returning a malicious URL, invalid plan, or HTTP redirect is rejected.
    for (label, mutate): (String, ([String: Any]) -> [String: Any]) in [
        ("file:// URL", { var body = $0; body["url"] = "file:///etc/passwd"; return body }),
        ("foreign host URL", { var body = $0; body["url"] = "https://evil.example/\(body["id"] ?? "")"; return body }),
        ("bad share ID", { var body = $0; body["id"] = "../escape"; return body }),
        ("unknown upload method", { var body = $0; body["upload"] = ["method": "ftp"]; return body }),
        ("oversized partSize", { var body = $0; body["upload"] = ["method": "multipart", "partSize": ShareUpload.maxPartSize + 1, "parts": 1]; return body }),
        ("mismatched parts count", { var body = $0; body["upload"] = ["method": "multipart", "partSize": 1000, "parts": 2]; return body })
    ] {
        let badServer = FakeShareServer()
        badServer.overrideCreate = mutate
        let result = upload(fakeClient(badServer), ShareUpload.File(url: bytes, type: "image/png"))
        check(result.result == .failure(.invalidResponse), "server returning \(label) is rejected as invalidResponse")
    }
    let redirecting = FakeShareServer()
    redirecting.redirectOnce = "https://evil.example/steal"
    check(upload(fakeClient(redirecting), ShareUpload.File(url: bytes, type: "image/png")).result != nil
          && redirecting.requests.count == 1,
          "ShareUpload refuses HTTP redirects instead of following them")

    // Upload plan validation & readPart failure on short read / invalid seek.
    check(ShareUpload.validatedPlan(["method": "single"], fileSize: 100) == .single
          && ShareUpload.validatedPlan(["method": "multipart", "partSize": 1000, "parts": 5], fileSize: 5_000) == .multipart(partSize: 1000, parts: 5)
          && ShareUpload.validatedPlan(["method": "multipart", "partSize": 0, "parts": 1], fileSize: 100) == nil
          && ShareUpload.validatedPlan(["method": "multipart", "partSize": 100, "parts": 0], fileSize: 100) == nil
          && ShareUpload.validatedPlan(["method": "multipart", "partSize": 100, "parts": ShareUpload.maxParts + 1], fileSize: 100 * (ShareUpload.maxParts + 1)) == nil,
          "upload plan bounds check method, partSize, parts, and exact file coverage")
    check(ShareUpload.readPart(from: bytes, offset: 0, expectedLength: 5_000)?.count == 5_000
          && ShareUpload.readPart(from: bytes, offset: 4_500, expectedLength: 1_000) == nil
          && ShareUpload.readPart(from: bytes, offset: 99_999, expectedLength: 10) == nil
          && ShareUpload.readPart(from: TestEnv.temporary.appendingPathComponent("missing-share-part.bin"), offset: 0, expectedLength: 10) == nil,
          "readPart fails on short read, seek past EOF, and unreadable file")

    // Retry-After clamping before arithmetic (no Int overflow).
    check(ShareError.clampedRetryAfter(Int.max) == ShareError.maxRetryAfter
          && ShareError.clampedRetryAfter(Int.min) == 0
          && ShareError.clampedRetryAfter(-50) == 0
          && !ShareError.refused(status: 429, code: "rate_limited", retryAfter: Int.max, limit: nil).localizedDescription.isEmpty
          && !ShareError.refused(status: 503, code: "busy", retryAfter: Int.min, limit: nil).localizedDescription.isEmpty,
          "extreme retryAfter values are clamped cleanly before arithmetic")
    let hugeRetry = FakeShareServer()
    hugeRetry.refuseCreate = (429, ["error": "rate_limited", "retryAfter": Int.max])
    let hugeResult = upload(fakeClient(hugeRetry), ShareUpload.File(url: bytes, type: "image/png"))
    check(hugeResult.result == .failure(.refused(status: 429, code: "rate_limited", retryAfter: ShareError.maxRetryAfter, limit: nil)),
          "ShareClient.decode clamps server retryAfter before surfacing ShareError")

    // C01: Keychain read error must not overwrite or regenerate the persisted install ID.
    let lockedSecrets = MemorySecrets()
    let lockedClient = fakeClient(FakeShareServer(), secrets: lockedSecrets)
    let originalInstall = lockedClient.installID
    lockedSecrets.readFailure = errSecInteractionNotAllowed
    let whileLocked = lockedClient.installID
    check(lockedSecrets.values["install"] == originalInstall && whileLocked != originalInstall,
          "a Keychain read failure does not overwrite or regenerate the saved install ID")
    lockedSecrets.readFailure = nil
    check(lockedClient.installID == originalInstall, "once Keychain is readable again, the original install ID is returned")
}

// MARK: - Shared links

private func shareLinkStoreChecks() throws {
    let file = TestEnv.temporary.appendingPathComponent("share-links/Shared Links.json")
    let secrets = MemorySecrets()
    let store = SharedLinkStore(file: file, secrets: secrets)
    let capture = UUID()
    let live = SharedLink(id: "AAAAAAAAAAAA", url: URL(string: "https://share.test/AAAAAAAAAAAA")!, createdAt: Date(),
                          expiresAt: Date(timeIntervalSinceNow: 20 * 3_600), kind: .image, title: "Board", byteCount: 1_000, captureID: capture)
    let old = SharedLink(id: "BBBBBBBBBBBB", url: URL(string: "https://share.test/BBBBBBBBBBBB")!, createdAt: Date(timeIntervalSinceNow: -86_400 + 600),
                         expiresAt: Date(timeIntervalSinceNow: 60), kind: .recording, title: "Demo", byteCount: 9_000, captureID: nil)
    var changes = 0
    let observer = NotificationCenter.default.addObserver(forName: .sharedLinksChanged, object: store, queue: nil) { _ in changes += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }
    store.add(old, token: "old-token")
    store.add(live, token: "live-token")
    check(store.links.map(\.id) == [live.id, old.id] && store.token(for: live.id) == "live-token" && secrets.values["share.AAAAAAAAAAAA"] == "live-token",
          "shared links are listed newest first, with their tokens in the Keychain")
    check(changes == 2 && store.link(forCapture: capture) == live, "adding a link is announced, and a capture finds its link")
    let reloaded = SharedLinkStore(file: file, secrets: secrets)
    check(reloaded.links.map(\.id) == store.links.map(\.id) && reloaded.links.map(\.captureID) == store.links.map(\.captureID)
          && zip(reloaded.links, store.links).allSatisfy { abs($0.expiresAt.timeIntervalSince($1.expiresAt)) < 1 && $0.title == $1.title },
          "shared links are kept across launches")
    let mode = (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0
    check(mode & 0o077 == 0, "the list of links can only be read by the user")
    let contents = try String(contentsOf: file, encoding: .utf8)
    check(!contents.contains("live-token"), "tokens aren't written to the list")
    reloaded.update(old.id, expiresAt: Date(timeIntervalSinceNow: -1))
    check(reloaded.links.map(\.id) == [live.id] && secrets.values["share.BBBBBBBBBBBB"] == nil, "an expired link is dropped with its token")
    reloaded.remove(live.id)
    check(reloaded.links.isEmpty && secrets.values.isEmpty, "a removed link forgets its token")

    // A link saved when 7 and 30 days were offered ends 1 day after it was made, as it does on the server.
    let longFile = TestEnv.temporary.appendingPathComponent("share-links-long/Shared Links.json")
    let longStore = SharedLinkStore(file: longFile, secrets: MemorySecrets())
    let made = Date(timeIntervalSinceNow: -3_600)
    let recent = SharedLink(id: "DDDDDDDDDDDD", url: URL(string: "https://share.test/DDDDDDDDDDDD")!, createdAt: made,
                            expiresAt: made.addingTimeInterval(30 * 86_400), kind: .image, title: "Month", byteCount: 1, captureID: nil)
    let stale = SharedLink(id: "EEEEEEEEEEEE", url: URL(string: "https://share.test/EEEEEEEEEEEE")!, createdAt: Date(timeIntervalSinceNow: -2 * 86_400),
                           expiresAt: Date(timeIntervalSinceNow: 5 * 86_400), kind: .image, title: "Week", byteCount: 1, captureID: nil)
    longStore.add(stale, token: "stale"); longStore.add(recent, token: "recent")
    let relaunched = SharedLinkStore(file: longFile, secrets: MemorySecrets())
    check(relaunched.links.map(\.id) == [recent.id]
          && relaunched.links.first.map { abs($0.expiresAt.timeIntervalSince(made.addingTimeInterval(86_400))) < 1 } == true,
          "a link saved with a longer expiry lasts 1 day from when it was made, and one older than that is dropped")
}

// MARK: - What is uploaded

private func preparePayload(_ item: ShareItem, store: CaptureStore, settings: AppSettings) throws -> SharePayload {
    var prepared: Result<SharePayload, Error>?
    Sharing.prepare(item, store: store, settings: settings) { prepared = $0 }
    check(shareWait(30) { prepared != nil }, "the file to share is prepared")
    return try prepared!.get()
}

private func sharePayloadChecks() throws {
    let store = TestEnv.store("share-payload")
    let settings = TestEnv.settings
    let previous = (settings.compressesImages, settings.compressionQuality, settings.compressesLosslessly)
    defer { settings.compressesImages = previous.0; settings.compressionQuality = previous.1; settings.compressesLosslessly = previous.2 }
    let document = try TestEnv.document(title: "Payload")
    try store.save(document)
    let original = try Data(contentsOf: store.imageURL(document.id))

    settings.compressesImages = false
    let plain = try preparePayload(.capture(document.id), store: store, settings: settings)
    let plainData = try Data(contentsOf: plain.file.url)
    check(plainData == original && plain.file.type == "image/png" && !plain.temporary && plain.kind == .image,
          "without compression, a screenshot is shared as its history PNG")
    check(plain.file.url.path.hasPrefix(QuickDrag.folder.path) && plain.file.url.lastPathComponent != "image.png",
          "a capture is uploaded from the same named copy the share popover gets")
    check(plain.file.width == 600 && plain.file.height == 400 && plain.title == "Payload" && plain.captureID == document.id && plain.file.poster == nil,
          "a screenshot is shared with its pixel size, and a small one needs no poster")

    settings.compressesImages = true
    settings.compressionQuality = 60
    settings.compressesLosslessly = false
    let compressed = try preparePayload(.capture(document.id), store: store, settings: settings)
    let expected = ImageCompressor.compress(original, with: settings.imageCompression!).data
    let uploaded = try Data(contentsOf: compressed.file.url)
    check(uploaded == expected, "with automatic compression on, the image is shared as automatic compression makes it")

    let edited = try preparePayload(.document(document), store: store, settings: settings)
    check(edited.file.density == Double(document.exportPixelSize.width / document.exportLogicalSize.width) && edited.captureID == document.id,
          "the editor shares its rendering at its own scale")
    let pinImage = NSImage(cgImage: testImage(width: 400, height: 200), size: NSSize(width: 200, height: 100))
    let pinned = try preparePayload(.image(pinImage, title: "Pinned", captureID: nil), store: store, settings: settings)
    check(pinned.file.density == 2 && pinned.file.width == 400 && pinned.captureID == nil, "a pin is shared at its Retina scale")

    let wideDocument = try CaptureDocument(image: testImage(width: 3_000, height: 600), logicalSize: NSSize(width: 1_500, height: 300), annotations: [], title: "Wide")
    try store.save(wideDocument)
    let widePayload = try preparePayload(.capture(wideDocument.id), store: store, settings: settings)
    let posterSize = widePayload.file.poster.flatMap { NSBitmapImageRep(data: $0) }.map { max($0.pixelsWide, $0.pixelsHigh) }
    check(widePayload.file.poster?.starts(with: [0xFF, 0xD8, 0xFF]) == true && (posterSize ?? 0) <= 1_600,
          "a big screenshot gets a small JPEG poster for link previews")
    for payload in [edited, pinned] { try? FileManager.default.removeItem(at: payload.file.url) }

    // A recording: the edited export, as Copy and Save deliver it.
    let previousExport = RecordingHooks.exportEdited
    defer { RecordingHooks.exportEdited = previousExport }
    let source = try makeTestVideo(name: "share-source", seconds: 1, fps: 10, size: CGSize(width: 320, height: 180), audio: [])
    let recording = try store.addRecording(RecordingResult(fileURL: source, duration: 1, pixelSize: CGSize(width: 320, height: 180),
                                                           hasMicrophone: false, hasSystemAudio: false, stopReason: .user),
                                           title: "Share demo", sourceApp: nil)
    try store.setVideoEdit(VideoEdit(start: 0.2, end: 0.8), for: recording.id)
    let exportedVideo = try makeTestVideo(name: "share-edited", seconds: 1, fps: 10, size: CGSize(width: 240, height: 136), audio: [])
    var exports = 0
    RecordingHooks.exportEdited = { _, _, completion in
        exports += 1
        let copy = TestEnv.temporary.appendingPathComponent("share-export-\(exports).mp4")
        try? FileManager.default.copyItem(at: exportedVideo, to: copy)
        completion(.success(copy))
    }
    let video = try preparePayload(.capture(recording.id), store: store, settings: settings)
    let shared = try Data(contentsOf: video.file.url), exported = try Data(contentsOf: exportedVideo)
    check(exports == 1 && shared == exported && video.kind == .recording,
          "a recording is shared with its edit, through the same export as Copy and Save")
    check(video.file.type == "video/mp4" && video.file.width == 240 && video.file.height == 136 && (video.file.duration ?? 0) > 0.5
          && video.file.poster?.starts(with: [0xFF, 0xD8, 0xFF]) == true,
          "a shared video says its size and length, and has a poster")
    check(!video.temporary && video.file.url.path.hasPrefix(QuickDrag.folder.path),
          "the upload reads a named copy of its own, so a later export of the recording can't change it midway")

    // An export that fails or is cancelled says so, rather than that the file is missing.
    for (edit, failure) in [(VideoEdit(start: 0.3, end: 0.7), VideoExportError.cancelled),
                            (VideoEdit(start: 0.1, end: 0.9), VideoExportError.failed("The camera couldn't be drawn in."))] {
        try store.setVideoEdit(edit, for: recording.id)
        RecordingHooks.exportEdited = { _, _, completion in completion(.failure(failure)) }
        var prepared: Result<SharePayload, Error>?
        Sharing.prepare(.capture(recording.id), store: store, settings: settings) { prepared = $0 }
        _ = shareWait(30) { prepared != nil }
        var error: Error?
        if case .failure(let failed)? = prepared { error = failed }
        check((error as? VideoExportError) == failure && error.map(Sharing.isCancellation) == (failure == .cancelled),
              failure == .cancelled ? "a recording's export cancelled while it's prepared counts as the share cancelled"
                                    : "a recording's export that fails gives its reason")
    }

    // The video editor's own export.
    let handed = TestEnv.temporary.appendingPathComponent("share-editor-export.mp4")
    try FileManager.default.copyItem(at: exportedVideo, to: handed)
    let editorVideo = try preparePayload(.exported(title: "From the editor", captureID: recording.id, make: { $0(.success(handed)) }),
                                         store: store, settings: settings)
    check(editorVideo.file.url == handed && editorVideo.temporary && editorVideo.kind == .recording && editorVideo.file.type == "video/mp4"
          && editorVideo.file.width == 240 && editorVideo.title == "From the editor" && editorVideo.captureID == recording.id,
          "the video editor shares the file its export made, which the share then owns")
    try? FileManager.default.removeItem(at: handed)
}

// MARK: - Files other apps get

private func shareFilesChecks() throws {
    let store = TestEnv.store("share-files")
    let settings = TestEnv.settings
    let previous = (settings.compressesImages, settings.compressionQuality, settings.compressesLosslessly)
    defer { settings.compressesImages = previous.0; settings.compressionQuality = previous.1; settings.compressesLosslessly = previous.2 }
    let first = try TestEnv.document(title: "Files first"), second = try TestEnv.document(title: "Files second"), gone = try TestEnv.document(title: "Files gone")
    for document in [first, second, gone] { try store.save(document) }
    try store.delete(gone.id)
    settings.compressesImages = false
    var shared: [URL]?
    Sharing.files(for: [second.id, gone.id, first.id], store: store, settings: settings) { shared = $0 }
    check(shareWait { shared != nil }, "the files are prepared")
    let owners = shared?.map { $0.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent }
    check(owners == [second.id.uuidString, first.id.uuidString] && shared?.allSatisfy { $0.path.hasPrefix(QuickDrag.folder.path) } == true
          && shared?.last.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: store.fileURL(first.id))),
          "named copies of the captures come in order, leaving out deleted ones")

    settings.compressesImages = true
    settings.compressionQuality = 60
    settings.compressesLosslessly = false
    var compressed: [URL]?
    Sharing.files(for: [first.id], store: store, settings: settings, compressed: true) { compressed = $0 }
    let expected = ImageCompressor.compress(try Data(contentsOf: store.fileURL(first.id)), with: settings.imageCompression!).data
    check(shareWait { compressed != nil } && compressed?.first.flatMap { try? Data(contentsOf: $0) } == expected,
          "for uploads, an image is handed over once it is compressed")

    // Several items in one popover, closed by the checks.
    var picked: [URL]?, closed: NSSharingService?? = .none
    Sharing.pickerForTesting = { files, close in picked = files; close(nil) }
    let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderFront(nil)
    defer { window.orderOut(nil); Sharing.pickerForTesting = nil }
    let pinImage = NSImage(cgImage: testImage(width: 200, height: 100), size: NSSize(width: 100, height: 50))
    Sharing.showPicker([.capture(first.id), .image(pinImage, title: "Pinned board", captureID: nil), .capture(gone.id)], relativeTo: .zero,
                       of: window.contentView!, store: store, settings: settings) { closed = .some($0) }
    check(shareWait { closed != nil } && picked?.count == 2 && picked?.allSatisfy { $0.pathExtension == "png" && $0.lastPathComponent.hasPrefix("NeatShot ") } == true,
          "the share popover takes several items at once, named as they're saved, and says when it closes")
    closed = .none
    var beeps = 0
    let previousBeep = Sharing.beep
    Sharing.beep = { beeps += 1 }
    defer { Sharing.beep = previousBeep }
    Sharing.showPicker([.capture(gone.id)], relativeTo: .zero, of: window.contentView!, store: store, settings: settings) { closed = .some($0) }
    check(shareWait { closed != nil } && closed! == nil && beeps == 1, "with nothing to share, the popover isn't shown, it beeps and closes at once")
    closed = .none
    Sharing.showPicker([.exported(title: "Cancelled", captureID: nil, make: { $0(.failure(VideoExportError.cancelled)) })], relativeTo: .zero,
                       of: window.contentView!, store: store, settings: settings) { closed = .some($0) }
    check(shareWait { closed != nil } && closed! == nil && beeps == 1, "an export the person cancelled closes it quietly")
}

/// A small two-frame GIF, which gets a poster as a recording does.
private func writeShareGIF() throws -> URL {
    let url = TestEnv.temporary.appendingPathComponent("share-clip.gif")
    try? FileManager.default.removeItem(at: url)
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "com.compuserve.gif" as CFString, 2, nil),
          let context = CGContext(data: nil, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CaptureError.imageUnavailable }
    for shade in [0.2, 0.8] {
        context.setFillColor(CGColor(red: shade, green: 0.4, blue: 1 - shade, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 40))
        guard let frame = context.makeImage() else { throw CaptureError.imageUnavailable }
        CGImageDestinationAddImage(destination, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
    }
    guard CGImageDestinationFinalize(destination) else { throw CaptureError.imageUnavailable }
    return url
}

// MARK: - The upload pill

private func shareProgressPillChecks() {
    let pill = ShareProgressHUD()
    // A share done before the pill would show only shows its toast.
    let quick = pill.begin(cancel: {})
    pill.end(quick)
    check(!shareWait(pill.showDelay + 0.3) { pill.isVisibleForTesting }, "a share done at once shows no pill")

    var clock = Date()
    pill.now = { clock }
    let job = pill.begin(cancel: {})
    check(!pill.isVisibleForTesting, "the pill waits a moment before it shows")
    clock += pill.showDelay + 0.1
    check(shareWait(1) { pill.isVisibleForTesting } && pill.titleForTesting == L("Preparing to share…") && pill.remainingForTesting == nil,
          "then it says the file is being prepared")
    pill.update(job, fraction: 0.1)
    check(pill.titleForTesting == L("Uploading…") && pill.remainingForTesting == nil, "it says when the upload starts, without a guess at the time yet")
    clock += 10
    pill.update(job, fraction: 0.6)
    check(pill.remainingForTesting == L("About %d s left", 10), "after a few seconds it says about how long is left")
    // 410 s for 60% of it: 205 s more for the last 30%.
    clock += 400
    pill.update(job, fraction: 0.7)
    check(pill.remainingForTesting == L("About %d min left", 3), "a long time left is said in minutes")
    pill.stall(job, .offline)
    check(pill.titleForTesting == L("Waiting for the network…") && pill.remainingForTesting == nil && (pill.widthForTesting ?? 0) >= 340,
          "with no network it says it waits for one")
    pill.stall(job, .retrying)
    check(pill.titleForTesting == L("Trying again…"), "a failed request tried again says so")
    pill.update(job, fraction: 0.71)
    check(pill.titleForTesting == L("Uploading…") && pill.remainingForTesting == nil, "progress again goes back to uploading, timed afresh")
    let second = pill.begin(cancel: {})
    pill.update(second, fraction: 0.2)
    check(pill.titleForTesting == L("Uploading %d items…", 2) && pill.isVisibleForTesting, "several uploads share the pill at once")
    pill.linkCopied(second)
    check(pill.titleForTesting == L("Uploading %d items…", 2), "it says the links were copied only once all of them were")
    pill.linkCopied(job)
    check(pill.titleForTesting == L("Links copied, uploading %d items…", 2), "then it says the links are copied while they upload")
    pill.end(job)
    pill.end(second)
    check(!pill.isVisibleForTesting, "the pill goes when the uploads end")
}

// MARK: - Copy NeatShot Link

private final class TestShareProgress: ShareProgressReporting {
    var active: Set<Int> = []
    var started = 0
    var fractions: [Double] = []
    var stalls: [ShareUpload.Stall] = []
    private var next = 0
    private var cancels: [Int: () -> Void] = [:]
    func begin(cancel: @escaping () -> Void) -> Int { next += 1; started += 1; active.insert(next); cancels[next] = cancel; return next }
    func update(_ job: Int, fraction: Double) { fractions.append(fraction) }
    func stall(_ job: Int, _ stall: ShareUpload.Stall) { stalls.append(stall) }
    var copied: [Int] = []
    func linkCopied(_ job: Int) { copied.append(job) }
    func setCancel(_ job: Int, _ cancel: @escaping () -> Void) { cancels[job] = cancel }
    func end(_ job: Int) { active.remove(job); cancels[job] = nil }
    func cancelAll() { cancels.values.forEach { $0() } }
}

private func shareFlowChecks() throws {
    let store = TestEnv.store("share-flow")
    let suite = "ENShotTests-share-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    settings.compressesImages = false
    let document = try TestEnv.document(title: "Flow")
    try store.save(document)
    let server = FakeShareServer()
    let previous = (Sharing.client, Sharing.links, Sharing.askConsent, Sharing.progress)
    defer { (Sharing.client, Sharing.links, Sharing.askConsent, Sharing.progress) = previous }
    Sharing.client = fakeClient(server)
    Sharing.links = SharedLinkStore(file: TestEnv.temporary.appendingPathComponent("share-flow/Shared Links.json"), secrets: MemorySecrets())
    let progress = TestShareProgress()
    Sharing.progress = progress
    var asked = 0, answer = false
    Sharing.askConsent = { _ in asked += 1; return answer }

    func share(_ item: ShareItem) -> Result<SharedLink, Error>? {
        var result: Result<SharedLink, Error>?
        Sharing.copyLink(item, store: store, settings: settings) { result = $0 }
        _ = shareWait(30) { result != nil }
        return result
    }
    // As an edit saved in the capture does: its file changes, so a link made before no longer shows it.
    var changes = 0
    func change(_ id: UUID) {
        changes += 1
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(changes))], ofItemAtPath: store.fileURL(id).path)
    }

    check(!settings.sharingConsented, "nothing was agreed to yet")
    let declined = share(.capture(document.id))
    check(asked == 1 && server.requests.isEmpty && (declined.map { if case .failure(ShareError.cancelled) = $0 { return true }; return false } ?? false),
          "the first share asks, and declining uploads nothing")
    var made = 0
    _ = share(.exported(title: "Editor", captureID: nil, make: { made += 1; $0(.failure(CocoaError(.userCancelled))) }))
    check(asked == 2 && made == 0, "nothing is exported for a share until the person agrees")

    answer = true
    NSPasteboard.general.clearContents()
    let temporaryFiles = { ((try? FileManager.default.contentsOfDirectory(atPath: Sharing.temporaryFolder.path)) ?? []).count }
    let filesBefore = temporaryFiles()
    guard case .success(let link)? = share(.capture(document.id)) else { check(false, "Copy Share Link makes a link"); return }
    check(asked == 3 && settings.sharingConsented, "agreeing is remembered")
    check(NSPasteboard.general.string(forType: .string) == link.url.absoluteString && Toast.lastMessageForTesting == L("Link Copied"),
          "the link is copied, with a toast")
    check(Sharing.links.links.first == link && link.captureID == document.id && link.title == "Flow"
          && abs(link.expiresAt.timeIntervalSinceNow - 86_400) < 60 && server.requests("POST").contains { ((try? JSONSerialization.jsonObject(with: $0.body)) as? [String: Any])?["expiresIn"] as? Int == 86_400 },
          "the link is listed under Shared Links, and lasts 1 day")
    check(progress.started == 1 && progress.active.isEmpty && progress.fractions.last == 1, "progress is shown while it uploads, then goes")
    let historyPNG = try Data(contentsOf: store.imageURL(document.id))
    check(server.share(link.id)?.file == historyPNG, "the capture's image is uploaded")

    // Copy Link again: the same link while the capture is unchanged, a new upload once it changed.
    let createsBefore = server.requests("POST").count
    NSPasteboard.general.clearContents()
    var reused: Result<SharedLink, Error>?
    Sharing.copyLink(.capture(document.id), store: store, settings: settings) { reused = $0 }
    check(shareWait(1) { reused != nil } && (try? reused?.get()) == link && server.requests("POST").count == createsBefore && progress.started == 1
          && NSPasteboard.general.string(forType: .string) == link.url.absoluteString && Toast.lastMessageForTesting == L("Link Copied"),
          "Copy Link on a capture with a live link copies that link again at once, without uploading")
    change(document.id)
    guard case .success(let changedLink)? = share(.capture(document.id)) else { check(false, "a changed capture gets a new link"); return }
    check(changedLink.id != link.id && server.requests("POST").count == createsBefore + 1 && changedLink.source != link.source,
          "a capture that changed since its link was made is uploaded again")
    let source = Sharing.fingerprint(of: document.id, store: store) ?? ""
    check(Sharing.liveLink(for: document.id, source: source) == changedLink
          && Sharing.liveLink(for: document.id, source: source, now: changedLink.expiresAt.addingTimeInterval(-60)) == nil,
          "a link about to expire isn't copied again: a new one is made")
    _ = share(.document(document))
    check(temporaryFiles() == filesBefore, "a rendering made for an upload is removed once it's done")

    _ = share(.capture(document.id))
    check(asked == 3, "later shares don't ask again")

    // The quick overlay's Copy Link button and ⌘L over it copy the same link, and its preview shows an upload.
    let quick = QuickCapturePanel(store: store, settings: settings)
    quick.present(document, copied: false)
    let content = quick.window?.contentView
    let liveLink = Sharing.liveLink(for: document.id, source: Sharing.fingerprint(of: document.id, store: store) ?? "")
    let postsBefore = server.requests("POST").count
    NSPasteboard.general.clearContents()
    content?.descendant("quick.link", as: NSButton.self)?.performClick(nil)
    check(liveLink != nil && shareWait { NSPasteboard.general.string(forType: .string) == liveLink?.url.absoluteString }
          && server.requests("POST").count == postsBefore, "the quick overlay's Copy Link copies the capture's live link")
    if let window = quick.window {
        quick.pointer = { NSPoint(x: window.frame.midX, y: window.frame.midY) }
        quick.setHoveredForTesting(true)
        // The hover keys are off while one of NeatShot's windows is key.
        if quick.hoverKeysForTesting.contains(QuickHoverKey.copyLink.combo) {
            NSPasteboard.general.clearContents()
            quick.pressForTesting(.copyLink)
            check(shareWait { NSPasteboard.general.string(forType: .string) == liveLink?.url.absoluteString }, "and so does ⌘L over it")
        }
        quick.setHoveredForTesting(false)
    }
    let linkItem = quick.menu(for: document.id).items.first { $0.identifier?.rawValue == "share.link" }
    check(linkItem?.keyEquivalent == "l" && linkItem?.keyEquivalentModifierMask == [.command], "its More menu shows Copy Link with ⌘L")
    let upload = content?.descendant("share.upload.badge", as: NSView.self)
    check(upload?.isHidden == true, "the quick preview shows no upload while none runs")
    Sharing.setUploadProgressForTesting(0.5, for: document.id)
    content?.layoutSubtreeIfNeeded()
    let previewFrame = quick.previewFrameForTesting
    let uploadFrame = upload.flatMap { view in view.superview.map { view.convert(view.bounds, to: $0) } } ?? .zero
    check(upload?.isHidden == false && uploadFrame.maxY <= previewFrame.height - 8 && uploadFrame.minX >= 40
          && uploadFrame.maxX <= previewFrame.width - 74,
          "while it uploads the preview shows how far, between its hover buttons (hidden \(upload?.isHidden == true), \(uploadFrame), preview \(previewFrame))")
    Sharing.setUploadProgressForTesting(nil, for: document.id)
    check(upload?.isHidden == true, "and stops showing it once it's done")
    quick.hide()

    // Several captures: one link each, a line each.
    let other = try TestEnv.document(title: "Flow two")
    try store.save(other)
    var several: Result<[SharedLink], Error>?
    Sharing.copyLinks([.capture(document.id), .capture(other.id)], store: store, settings: settings) { several = $0 }
    check(shareWait(30) { several != nil } && (try? several?.get())?.map(\.title) == ["Flow", "Flow two"]
          && NSPasteboard.general.string(forType: .string) == (try? several?.get())?.map(\.url.absoluteString).joined(separator: "\n")
          && Toast.lastMessageForTesting == L("%d Links Copied", 2),
          "several captures get a link each, copied one per line in order")
    let sharesBefore = server.shareCount

    // Something else copied during the upload isn't replaced. Meanwhile the capture's card or row shows the upload,
    // and Copy Link on it again waits for the same link.
    change(document.id)
    server.fileDelay = 0.6
    let badge = ShareUploadBadge(captureID: document.id)
    check(badge.isHidden && Sharing.uploadProgress(for: document.id) == nil, "a card's upload badge is hidden while nothing uploads")
    var late: Result<SharedLink, Error>?, joined: Result<SharedLink, Error>?
    Sharing.copyLink(.capture(document.id), store: store, settings: settings) { late = $0 }
    Sharing.copyLink(.capture(document.id), store: store, settings: settings) { joined = $0 }
    check(shareWait { server.shareCount == sharesBefore + 1 }, "the next upload starts")
    check(!badge.isHidden && badge.fractionForTesting != nil && Sharing.uploadProgress(for: document.id) != nil
          && ShareUploadBadge(captureID: other.id).isHidden,
          "the capture's card or row shows its upload, and no other's does")
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString("copied meanwhile", forType: .string)
    check(shareWait(30) { late != nil } && NSPasteboard.general.string(forType: .string) == "copied meanwhile"
          && NoticeCenter.shared.lastNoticeForTesting?.title == L("Your link is ready"),
          "a link that finishes after something else was copied waits in a notice instead of replacing it")
    check(shareWait { joined != nil } && (try? joined?.get())?.id == (try? late?.get())?.id && server.shareCount == sharesBefore + 1,
          "Copy Link again while it uploads gets the same link, from one upload")
    check(shareWait { badge.isHidden } && Sharing.uploadProgress(for: document.id) == nil, "once the link is made, the card's badge goes")
    let otherBadge = ShareUploadBadge(captureID: other.id)
    Sharing.setUploadProgressForTesting(0.5, for: other.id)
    check(!otherBadge.isHidden && otherBadge.percentForTesting == "50%" && badge.isHidden, "checks can show a capture uploading without a server")
    Sharing.setUploadProgressForTesting(nil, for: other.id)
    check(otherBadge.isHidden && Sharing.uploadProgress(for: other.id) == nil, "and stop it")
    server.fileDelay = 0

    // Cancelling while it uploads.
    change(document.id)
    server.fileDelay = 2
    var stopped: Result<SharedLink, Error>?
    let before = Sharing.links.links.count
    Sharing.copyLink(.capture(document.id), store: store, settings: settings) { stopped = $0 }
    check(shareWait { Sharing.uploads.count == 1 }, "the upload is under way")
    _ = shareWait(0.3) { false }
    progress.cancelAll()
    check(shareWait { stopped != nil } && Sharing.links.links.count == before && progress.active.isEmpty
          && NoticeCenter.shared.lastNoticeForTesting?.title != L("Couldn't make a link"),
          "a cancelled share makes no link and reports no error")
    server.fileDelay = 0

    // A failure offers to try again.
    change(document.id)
    server.refuseCreate = (503, ["error": "busy", "retryAfter": 120])
    _ = share(.capture(document.id))
    check(NoticeCenter.shared.lastNoticeForTesting?.title == L("Couldn't make a link")
          && NoticeCenter.shared.lastNoticeForTesting?.actions.contains { $0.title == L("Try Again") } == true,
          "a share that fails says why and offers to try again")
    // Not when trying again can't make it.
    change(document.id)
    server.refuseCreate = (413, ["error": "too_large", "limit": 1_000])
    _ = share(.capture(document.id))
    check(NoticeCenter.shared.lastNoticeForTesting?.message == ShareError.refused(status: 413, code: "too_large", retryAfter: nil, limit: 1_000).localizedDescription
          && NoticeCenter.shared.lastNoticeForTesting?.actions.map(\.title) == [L("Close")],
          "a file the server won't take is said without Try Again")
    check(Sharing.canTryAgain(ShareError.offline) && Sharing.canTryAgain(ShareError.timedOut)
          && Sharing.canTryAgain(ShareError.refused(status: 429, code: "rate_limited", retryAfter: 600, limit: nil))
          && Sharing.canTryAgain(ShareError.refused(status: 500, code: "server_error", retryAfter: nil, limit: nil))
          && !Sharing.canTryAgain(ShareError.refused(status: 429, code: "quota_exceeded", retryAfter: 3_600, limit: nil))
          && !Sharing.canTryAgain(ShareError.refused(status: 415, code: "unsupported_type", retryAfter: nil, limit: nil))
          && !Sharing.canTryAgain(CocoaError(.fileNoSuchFile)) && Sharing.canTryAgain(VideoExportError.failed("x")),
          "Try Again is offered for failures that pass, not for a file the server won't take, the day's limit or a deleted capture")

    // A recording's link is copied as soon as the share is made and its poster sent, while its file uploads.
    let clip = try writeShareGIF()
    func recording() -> ShareItem {
        // Each share deletes its temporary file once uploaded.
        let copy = TestEnv.temporary.appendingPathComponent("share-clip-\(UUID().uuidString).gif")
        try? FileManager.default.copyItem(at: clip, to: copy)
        return .exported(title: "Clip", captureID: nil, make: { $0(.success(copy)) })
    }
    let sharePrefix = (Sharing.client.server?.absoluteString ?? "") + "/"
    let isShareLink = { NSPasteboard.general.string(forType: .string)?.hasPrefix(sharePrefix) == true }
    server.fileDelay = 1.5
    NSPasteboard.general.clearContents()
    var instant: Result<SharedLink, Error>?
    let copiedBefore = progress.copied.count, postersBefore = server.requests("PUT", "poster").count
    Sharing.copyLink(recording(), store: store, settings: settings) { instant = $0 }
    check(shareWait { isShareLink() } && instant == nil && progress.copied.count == copiedBefore + 1
          && server.requests("PUT", "poster").count == postersBefore + 1,
          "a recording's link is copied once its share is made and its poster sent, before its file is uploaded")
    check(shareWait { instant != nil } && (try? instant?.get())?.url.absoluteString == NSPasteboard.general.string(forType: .string)
          && Toast.lastMessageForTesting == L("Upload Finished"),
          "and once the file is there a toast says the upload finished, without copying again")
    // A server that doesn't say its link waits for the file (the Worker 1.2.0 shipped with) gets the link copied only
    // once the upload has finished, as 1.2.0 does.
    server.pendingPages = false
    NSPasteboard.general.clearContents()
    var atTheEnd: Result<SharedLink, Error>?
    let copiedThen = progress.copied.count, postersThen = server.requests("PUT", "poster").count
    Sharing.copyLink(recording(), store: store, settings: settings) { atTheEnd = $0 }
    check(shareWait { server.requests("PUT", "poster").count == postersThen + 1 } && !shareWait(0.5) { isShareLink() } && atTheEnd == nil,
          "with a server that has no page for a link still uploading, the link isn't copied once the poster is sent")
    check(shareWait { atTheEnd != nil } && (try? atTheEnd?.get())?.url.absoluteString == NSPasteboard.general.string(forType: .string)
          && progress.copied.count == copiedThen && Toast.lastMessageForTesting == L("Link Copied"),
          "but once its file is uploaded, with the toast 1.2.0 shows")
    server.pendingPages = true
    // Cancelled once its link was copied: the toast says the link won't work.
    var abandoned: Result<SharedLink, Error>?
    NSPasteboard.general.clearContents()
    Sharing.copyLink(recording(), store: store, settings: settings) { abandoned = $0 }
    check(shareWait { isShareLink() }, "the next recording's link is copied while it uploads")
    let deletesBefore = server.requests("DELETE").count
    progress.cancelAll()
    check(shareWait { abandoned != nil } && Toast.lastMessageForTesting == L("Upload Cancelled") && shareWait { server.requests("DELETE").count == deletesBefore + 1 },
          "cancelling it says the copied link won't work, and deletes the share")
    server.fileDelay = 0
    // Failing once its link was copied says so plainly, offers to try again, and deletes the half-made share.
    server.refuseFile = (500, "server_error")
    NSPasteboard.general.clearContents()
    let deletesThen = server.requests("DELETE").count
    let broken = share(recording())
    server.refuseFile = nil
    let refusal = ShareError.refused(status: 500, code: "server_error", retryAfter: nil, limit: nil)
    check((try? broken?.get()) == nil && isShareLink()
          && NoticeCenter.shared.lastNoticeForTesting?.title == L("The link you copied won't work")
          && NoticeCenter.shared.lastNoticeForTesting?.message == L("Its file didn't finish uploading. %@", refusal.localizedDescription)
          && NoticeCenter.shared.lastNoticeForTesting?.actions.contains { $0.title == L("Try Again") } == true
          && shareWait { server.requests("DELETE").count == deletesThen + 1 },
          "an upload that fails after its link was copied says the link won't work, offers Try Again, and deletes the share")
    check(Sharing.canTryAgain(ShareError.refused(status: 410, code: "upload_expired", retryAfter: nil, limit: nil))
          && ShareError.refused(status: 410, code: "upload_expired", retryAfter: nil, limit: nil).localizedDescription.contains("NeatShot Cloud"),
          "an upload the server stopped waiting for says so, and can be tried again")

    // An export that never answers (the video editor's, cancelled there) doesn't keep the pill up.
    let timeout = Sharing.preparationTimeout
    Sharing.preparationTimeout = 0.3
    let stuck = share(.exported(title: "Stuck", captureID: nil, make: { _ in }))
    Sharing.preparationTimeout = timeout
    check(stuck.map { if case .failure(ShareError.timedOut) = $0 { return true }; return false } == true && progress.active.isEmpty
          && NoticeCenter.shared.lastNoticeForTesting?.message == ShareError.timedOut.localizedDescription,
          "preparing a file that never finishes times out with an error, and the progress goes")
    var dropped: Result<SharedLink, Error>?
    Sharing.copyLink(.exported(title: "Stuck", captureID: nil, make: { _ in }), store: store, settings: settings) { dropped = $0 }
    progress.cancelAll()
    check(shareWait(2) { dropped != nil } && dropped.map { if case .failure(ShareError.cancelled) = $0 { return true }; return false } == true && progress.active.isEmpty,
          "cancelling while a file is prepared ends the share at once")
    let lastMessage = NoticeCenter.shared.lastNoticeForTesting?.message
    let cancelledExport = share(.exported(title: "Cancelled", captureID: nil, make: { $0(.failure(VideoExportError.cancelled)) }))
    check(cancelledExport.map { if case .failure(VideoExportError.cancelled) = $0 { return true }; return false } == true
          && NoticeCenter.shared.lastNoticeForTesting?.message == lastMessage,
          "an export the person cancelled ends the share without a notice")

    // Managing links (including C01: locked Keychain keeps the record, truly missing token still forgets locally).
    let flowSecrets = Sharing.links.secrets as? MemorySecrets
    flowSecrets?.readFailure = errSecInteractionNotAllowed
    let deletesBeforeLocked = server.requests("DELETE").count
    var lockedDelete: Error?? = .none
    Sharing.delete(link) { lockedDelete = .some($0) }
    check(shareWait { lockedDelete != nil }
          && (lockedDelete! as? ShareError) == .keychainUnavailable
          && Sharing.links.links.contains { $0.id == link.id }
          && server.requests("DELETE").count == deletesBeforeLocked,
          "C01: when Keychain read fails, deleting a link reports keychainUnavailable and keeps the saved record")
    flowSecrets?.readFailure = nil

    // Truly missing token (notFound) keeps existing behavior: forgets locally and succeeds.
    let orphan = SharedLink(id: "ORPHAN123456", url: URL(string: "https://share.test/ORPHAN123456")!, createdAt: Date(),
                            expiresAt: Date(timeIntervalSinceNow: 3600), kind: .image, title: "Orphan", byteCount: 100, captureID: nil)
    Sharing.links.add(orphan, token: "temp")
    flowSecrets?.delete(SharedLinkStore.tokenAccount(orphan.id))
    var orphanDelete: Error?? = .none
    Sharing.delete(orphan) { orphanDelete = .some($0) }
    check(shareWait { orphanDelete != nil } && orphanDelete! == nil && !Sharing.links.links.contains { $0.id == orphan.id },
          "C01: when a link's token genuinely does not exist in Keychain, deleting still forgets it locally")

    var removed: Error?? = .none
    Sharing.delete(link) { removed = .some($0) }
    check(shareWait { removed != nil } && !Sharing.links.links.contains { $0.id == link.id } && server.share(link.id) == nil,
          "deleting a link removes it from NeatShot Cloud and from the list")

    check(Sharing.expiryDescription(Date(timeIntervalSinceNow: 30 * 86_400 - 5)) == L("Expires in %d days", 30)
          && Sharing.expiryDescription(Date(timeIntervalSinceNow: 86_400 - 5)) == L("Expires in %d hours", 24)
          && Sharing.expiryDescription(Date(timeIntervalSinceNow: 600)) == L("Expires in less than an hour"),
          "expiry is said in days, then hours")

    let items = Sharing.menuItems(for: { [.capture(document.id)] }, anchor: { nil })
    check(items.map(\.title) == [L("Copy Link"), L("Share…")] && items.compactMap { $0.identifier?.rawValue } == ["share.link", "share.picker"]
          && items.allSatisfy { $0.target != nil && $0.image != nil && $0.submenu == nil },
          "menus get Copy Link and Share…, the system share popover, as first-level items")
    check(Sharing.menuItems(for: { [.capture(document.id), .capture(other.id)] }, anchor: { nil }).first?.title == L("Copy Links"),
          "a selection gets one link per capture")

    // Share… asks where to point once, right before the popover; a toolbar Share button opens it with no menu first.
    var picked: [URL]?
    Sharing.pickerForTesting = { files, close in picked = files; close(nil) }
    defer { Sharing.pickerForTesting = nil }
    let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    var anchored = 0, closes = 0
    let menu = Sharing.menuItems(for: { [.capture(document.id)] }, anchor: { anchored += 1; return (window.contentView!, .zero) },
                                 store: store, settings: settings, onClose: { _ in closes += 1 })
    if let share = menu.last, let action = share.action { NSApp.sendAction(action, to: share.target, from: share) }
    check(shareWait { picked != nil } && picked?.count == 1 && anchored == 1 && closes == 1,
          "Share… opens the system share popover where the menu was, and says when it closes")
    // A menu whose items are final only later (the editor finishing a spoken label) reads them once it says so.
    picked = nil
    anchored = 0
    var finish: (() -> Void)?, read = 0
    let waiting = Sharing.menuItems(for: { read += 1; return [.capture(document.id)] }, anchor: { anchored += 1; return (window.contentView!, .zero) },
                                    store: store, settings: settings, prepare: { finish = $0 })
    read = 0
    if let share = waiting.last, let action = share.action { NSApp.sendAction(action, to: share.target, from: share) }
    check(finish != nil && read == 0 && anchored == 0 && picked == nil, "a menu that is asked to wait reads nothing until it may go")
    finish?()
    check(shareWait { picked?.count == 1 } && read == 1 && anchored == 1, "then it shares what is there by then")

    picked = nil
    let exported = try writeShareFile(2_000, name: "Toolbar export")
    Sharing.showPicker([.exported(title: "Toolbar", captureID: nil, make: { $0(.success(exported)) })], from: window.contentView!)
    check(shareWait { picked == [exported] }, "a toolbar Share button opens the system share popover directly")
}

// MARK: - Settings › Sharing

private func shareSettingsChecks() throws {
    let links = SharedLinkStore(file: TestEnv.temporary.appendingPathComponent("share-settings/Shared Links.json"), secrets: MemorySecrets())
    let store = TestEnv.store("share-settings")
    let section = SharedLinksSection(store: store, links: links)
    check(section.rowCountForTesting == 0, "with no links, Shared Links says so")
    for (index, title) in ["Release board", "Checkout bug"].enumerated() {
        links.add(SharedLink(id: "CCCCCCCCCCC\(index)", url: URL(string: "https://share.neatshot.app/CCCCCCCCCCC\(index)")!, createdAt: Date(),
                             expiresAt: Date(timeIntervalSinceNow: Double(index * 6 + 1) * 86_400), kind: index == 0 ? .image : .recording,
                             title: title, byteCount: 120_000 * (index + 1), captureID: nil), token: "token-\(index)")
    }
    check(shareWait(2) { section.rowCountForTesting == 2 }, "Shared Links lists each link, and updates when one is added")
    links.remove("CCCCCCCCCCC0")
    check(shareWait(2) { section.rowCountForTesting == 1 }, "a deleted link leaves the list")

    let suite = "ENShotTests-share-settings-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    let previous = (Sharing.client, Sharing.links)
    defer { (Sharing.client, Sharing.links) = previous }
    Sharing.client = ShareClient(server: URL(string: "https://share.neatshot.app")!, secrets: MemorySecrets())
    Sharing.links = links
    let window = SettingsWindowController(settings: settings, hotKeys: HotKeyManager(settings: settings), store: store)
    window.select(.sharing)
    let content = window.window?.contentView
    let texts = content?.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue } ?? []
    check(texts.contains(L("Links expire after 1 day")) && !(content?.allSubviews.contains { $0 is NSPopUpButton && $0.identifier?.rawValue.hasPrefix("settings.share.") == true } ?? true),
          "Settings › Sharing says links last 1 day, with nothing to choose")
    try snapshot(window, name: "share-settings")
    window.window?.close()
}
