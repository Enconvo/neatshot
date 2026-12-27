import Cocoa

extension AppSettings {
    /// The What's New edition Home showed until it was hidden, or the one the first-run guide already covered.
    var whatsNewSeen: String? {
        get { defaults.string(forKey: "ENShot.WhatsNewSeen") }
        set { defaults.set(newValue, forKey: "ENShot.WhatsNewSeen") }
    }
}

/// What's new for people who updated: a card on Home until they hide it, once for each edition. A new install never
/// shows it: the first-run guide covers the same ground and marks the edition seen.
enum WhatsNew {
    /// Changed with `items` when a release has news. A release without news keeps it, so the card doesn't come back.
    static let edition = "1.3"

    enum Destination: Equatable {
        case history
        case settings(SettingsSection)
        /// The newest recording in the video editor, or History's recordings when there is none yet.
        case latestRecording
    }

    struct Item {
        let id: String, symbol: String, title: String, detail: String, destination: Destination
    }

    static var items: [Item] {
        var result: [Item] = []
        if Sharing.isLinkSharingEnabled {
            result.append(Item(id: "copyLink", symbol: "link", title: L("Copy Link"),
                               detail: L("Share a capture as a link that lasts a day."), destination: .history))
        }
        result += [
            Item(id: "spokenLabels", symbol: "waveform", title: L("Spoken Labels"),
                 detail: L("Draw a shape and say what it's for. Your words become its label."), destination: .settings(.annotation)),
            Item(id: "captions", symbol: "captions.bubble", title: L("Captions"),
                 detail: L("Made from your voice in the video editor."), destination: .latestRecording),
            Item(id: "videoEditor", symbol: "film", title: L("Video Editor"),
                 detail: L("Motion blur, masks, and a camera bubble you can move after recording."), destination: .latestRecording)
        ]
        return result
    }

    /// Only for someone who set NeatShot up before this edition and hasn't hidden it.
    static func isDue(_ settings: AppSettings) -> Bool { settings.onboardingCompleted && settings.whatsNewSeen != edition }

    static func markSeen(_ settings: AppSettings) { settings.whatsNewSeen = edition }
}

/// Home's What's New card: a heading with a Hide button over the items, two side by side where they fit.
final class WhatsNewCard: CardView {
    private let grid = MainUI.Grid(minColumnWidth: 280, rowHeight: 0, spacing: 4)
    private let hideButton = SymbolButton(symbol: "xmark", label: L("Hide"), style: .plain, side: 26)
    var onHide: (() -> Void)?

    init() {
        super.init(frame: .zero)
        fillColor = Theme.surface
        borderColor = Theme.surfaceLine
        cornerRadius = 14
        identifier = NSUserInterfaceItemIdentifier("home.whatsNew")
        let icon = IconTile(symbol: "sparkles", side: 28, radius: 7, symbolSize: 13, fill: Theme.brandTint, tint: Theme.brandText)
        let title = makeLabel(L("What's New in NeatShot"), size: 14, weight: .semibold, lines: 2)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hideButton.target = self
        hideButton.action = #selector(hide)
        hideButton.toolTip = L("Hide")
        hideButton.identifier = NSUserInterfaceItemIdentifier("home.whatsNew.hide")
        let header = NSStackView.horizontal([icon, title, Spacer(), hideButton], spacing: 10)
        header.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
        grid.maxColumns = 2
        let stack = NSStackView.vertical([header, grid], spacing: 8)
        for view in [header, grid] as [NSView] { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        addSubview(stack)
        stack.pinEdges(to: self, insets: NSEdgeInsets(top: 12, left: 8, bottom: 8, right: 10))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("What's New in NeatShot"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The items, each a row that opens where it is.
    var rows: [NSView] {
        get { grid.items }
        set { grid.items = newValue }
    }

    @objc private func hide() { onHide?() }
}
