import Cocoa

/// What a Share action sends.
enum ShareItem {
    /// A history capture: a screenshot's image, or a recording with its saved edit (the pointer, a trim) drawn in.
    case capture(UUID)
    /// The screenshot editor's current rendering.
    case document(CaptureDocument)
    /// A pinned image, and the history capture it shows, if any.
    case image(NSImage, title: String, captureID: UUID?)
    /// A file made only once the person chose to share it: the video editor's export, in its own settings. `make`
    /// hands over a temporary file (the share removes it), on the main thread.
    case exported(title: String, captureID: UUID?, make: (@escaping (Result<URL, Error>) -> Void) -> Void)

    /// The history capture it shows, if any: where its upload progress is shown.
    var captureID: UUID? {
        switch self {
        case .capture(let id): return id
        case .document(let document): return document.id
        case .image(_, _, let id), .exported(_, let id, _): return id
        }
    }
}

/// A small pill for a capture's card or row while its link uploads: how far it is, hidden otherwise. It follows
/// `ShareHost.progressChanged` for `captureID`, which the card or row sets, and changes when it shows another capture.
final class ShareUploadBadge: NSView {
    var captureID: UUID? { didSet { if captureID != oldValue { refresh() } } }
    /// Where a card laid out by frames puts it: 104 wide, its bar giving way, centered under `top`.
    static func frame(centeredAt x: CGFloat, top: CGFloat) -> NSRect { NSRect(x: (x - 52).rounded(), y: top - 22, width: 104, height: 22) }
    private let bar = ProgressLine()
    private let percent = makeLabel("", size: 11, weight: .medium, color: Theme.hudText)
    private var observer: NSObjectProtocol?

    #if DEBUG
    var fractionForTesting: Double? { isHidden ? nil : Double(bar.fraction) }
    var percentForTesting: String { percent.stringValue }
    #endif

    init(captureID: UUID? = nil) {
        self.captureID = captureID
        // At a card's size from the start: a card laid out by frames adds it before its first layout, and at zero
        // width its row couldn't fit (12 constraints broken on every launch, from the quick overlay's two badges).
        super.init(frame: Self.frame(centeredAt: 52, top: 22))
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("share.upload.badge")
        let background = HUDView()
        background.cornerRadius = 11
        addSubview(background)
        background.pinEdges(to: self)
        let icon = NSImageView(image: NSImage.symbol("link", size: 10, weight: .bold) ?? NSImage())
        icon.contentTintColor = Theme.hudText
        icon.setAccessibilityElement(false)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 3).isActive = true
        // In a narrow cell the bar gives way, down to a stub, rather than the badge overflowing.
        let width = bar.widthAnchor.constraint(equalToConstant: 44)
        width.priority = .defaultLow
        width.isActive = true
        bar.widthAnchor.constraint(greaterThanOrEqualToConstant: 12).isActive = true
        bar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        percent.font = Theme.digits(11)
        percent.alignment = .right
        percent.widthAnchor.constraint(equalToConstant: 30).isActive = true
        percent.setAccessibilityElement(false)
        let row = NSStackView.horizontal([icon, bar, percent], spacing: 6)
        background.addSubview(row)
        row.pinEdges(to: background, insets: NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 7))
        heightAnchor.constraint(equalToConstant: 22).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        observer = NotificationCenter.default.addObserver(forName: ShareHost.progressChanged, object: nil, queue: .main) { [weak self] note in
            guard let self, let id = note.userInfo?["captureID"] as? UUID, id == self.captureID else { return }
            self.refresh()
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    private func refresh() {
        let fraction = captureID.flatMap(ShareHost.uploadProgress)
        isHidden = fraction == nil
        guard let fraction else { return }
        bar.fraction = CGFloat(fraction)
        percent.stringValue = fraction > 0 ? "\(Int((fraction * 100).rounded(.down)))%" : ""
        setAccessibilityLabel(fraction > 0 ? L("Uploading…") : L("Preparing to share…"))
        setAccessibilityValue(percent.stringValue)
    }
}
