import Cocoa

// Settings › Sharing: how long links stay up, and the links this Mac shared.
extension SettingsWindowController {
    func sharingPage() -> [NSView] {
        guard Sharing.isLinkSharingEnabled else { return [SharedLinksSection(store: store)] }
        let links = SettingsUI.group(L("Share Links"), rows: [
            SettingsUI.row(L("Links expire after 1 day"), detail: L("Then the file is deleted from NeatShot Cloud. Delete a link below to remove it sooner."), control: nil)
        ], footer: L("Copy Link uploads the image or video to NeatShot Cloud, free for now, and copies a link anyone can open. Nothing is uploaded unless you choose it."))
        return [links, SharedLinksSection(store: store)]
    }
}

/// The shared links, newest first: copy one again, see when it expires, open or delete it.
/// Rebuilds itself when the links change.
final class SharedLinksSection: NSView {
    static let maxRows = 100
    private let store: CaptureStore
    private let links: SharedLinkStore
    private var group: NSView?
    private var observer: NSObjectProtocol?

    init(store: CaptureStore, links: SharedLinkStore = Sharing.links) {
        self.store = store
        self.links = links
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("settings.share.links")
        observer = NotificationCenter.default.addObserver(forName: .sharedLinksChanged, object: links, queue: .main) { [weak self] _ in self?.rebuild() }
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { observer.map(NotificationCenter.default.removeObserver) }

    #if DEBUG
    var rowCountForTesting: Int { allSubviews.filter { $0.identifier?.rawValue.hasPrefix("settings.share.link.") == true }.count }
    #endif

    func rebuild() {
        group?.removeFromSuperview()
        let all = links.links
        var rows = all.prefix(Self.maxRows).map(row)
        if rows.isEmpty {
            let detail = Sharing.isLinkSharingEnabled
                ? L("Choose Copy Link on a capture to make one. It shows here until it expires.")
                : L("Links you shared earlier appear here until they expire or are deleted.")
            rows = [SettingsUI.row(L("No shared links"), detail: detail, control: nil)]
        }
        let deleteAll = all.isEmpty ? nil : SettingsUI.button(L("Delete All…"), style: .danger, identifier: "settings.share.deleteAll") { [weak self] in
            self?.deleteAll()
        }
        let footer = all.count > Self.maxRows ? L("Showing the newest %d of %d links.", Self.maxRows, all.count) : nil
        let group = SettingsUI.group(L("Shared Links"), accessory: deleteAll, rows: rows, footer: footer)
        addSubview(group)
        group.pinEdges(to: self)
        self.group = group
    }

    private func row(_ link: SharedLink) -> NSView {
        // The capture's thumbnail, or a tile with its kind once the capture is gone from history.
        let tile = CardView(fill: Theme.surfaceLine, border: nil, radius: 4)
        tile.wantsLayer = true
        tile.layer?.masksToBounds = true
        let thumbnail = NSImageView()
        thumbnail.setAccessibilityElement(false)
        if let id = link.captureID, let image = store.thumbnail(id) {
            thumbnail.image = image
            thumbnail.imageScaling = .scaleProportionallyUpOrDown
        } else {
            thumbnail.image = NSImage.symbol(link.kind == .recording ? "video" : "photo", size: 13)
            thumbnail.imageScaling = .scaleNone
            thumbnail.contentTintColor = Theme.secondaryText
        }
        tile.addSubview(thumbnail)
        thumbnail.pinEdges(to: tile)
        tile.size(width: 44, height: 30)
        let title = makeLabel(link.title.isEmpty ? link.url.absoluteString : link.title, size: 13, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        // The address comes last: it's the part that can be cut short.
        let detail = makeLabel(Sharing.expiryDescription(link.expiresAt) + " · " + Format.bytes(link.byteCount) + " · " + Self.shortURL(link.url),
                               size: 11.5, color: Theme.mutedText)
        detail.lineBreakMode = .byTruncatingTail
        detail.toolTip = link.url.absoluteString
        let text = NSStackView.vertical([title, detail], spacing: 2)
        for label in [title, detail] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let copy = SymbolButton(symbol: "link", label: L("Copy Link"), style: .plain, side: 26)
        ClosureTarget.shared.register(copy) { Sharing.copyLinkAgain(link) }
        let open = SymbolButton(symbol: "arrow.up.right.square", label: L("Open in Browser"), style: .plain, side: 26)
        ClosureTarget.shared.register(open) { _ = Sharing.openInBrowser(link.url) }
        let delete = SymbolButton(symbol: "trash", label: L("Delete Link"), style: .plain, side: 26)
        ClosureTarget.shared.register(delete) { [weak self] in self?.delete(link) }
        for button in [copy, open, delete] { button.toolTip = button.accessibilityLabel() }
        let stack = NSStackView.horizontal([tile, text, Spacer(), copy, open, delete], spacing: 10)
        return SettingsUI.padded(stack, identifier: "settings.share.link." + link.id, vertical: 8, minHeight: 50)
    }

    /// "share.neatshot.app/AbC123xyz0".
    static func shortURL(_ url: URL) -> String { (url.host ?? "") + url.path }

    private func delete(_ link: SharedLink) {
        guard CaptureUI.confirm(L("Delete this link?"), message: L("The file is removed from NeatShot Cloud, and people who have the link can't open it any more."),
                                confirmTitle: L("Delete Link"), window: window) else { return }
        Sharing.delete(link) { error in error.map(CaptureUI.show) }
    }

    private func deleteAll() {
        let all = links.links
        guard !all.isEmpty, CaptureUI.confirm(L("Delete all %d links?", all.count),
            message: L("The files are removed from NeatShot Cloud, and people who have the links can't open them any more."),
            confirmTitle: L("Delete All"), window: window) else { return }
        var failure: Error?
        let group = DispatchGroup()
        for link in all {
            group.enter()
            Sharing.delete(link) { error in
                if let error { failure = error }
                group.leave()
            }
        }
        group.notify(queue: .main) { failure.map(CaptureUI.show) }
    }
}
