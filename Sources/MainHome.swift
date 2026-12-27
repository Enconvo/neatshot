import Cocoa

/// Home: every way to capture with its shortcut, and the latest captures.
final class HomeViewController: NSViewController, MainPageRefreshable, NSSearchFieldDelegate {
    unowned let main: MainWindowController
    private let searchBox = SearchBox(placeholder: L("Search captures and text"), shortcut: "⌘F")
    var searchField: NSSearchField { searchBox.field }
    // Three lines in Japanese beside the search field in the smallest window.
    private let hint = makeLabel("", size: 13.5, color: Theme.mutedText, lines: 3)
    private let screenshotGrid = MainUI.Grid(minColumnWidth: 150, rowHeight: 148, spacing: 14)
    // Three lists side by side from the default window up; two below that, so Japanese titles keep their room.
    private let groupsGrid = MainUI.Grid(minColumnWidth: 230, rowHeight: 0, spacing: 14)
    private let recentGrid = MainUI.Grid(minColumnWidth: 96, rowHeight: 134, spacing: 12)
    private let recentEmpty = makeLabel("", size: 13, color: Theme.mutedText, lines: 2)
    private let recentAll = ENButton("", style: .link)
    /// For people who updated, until they hide it.
    private let whatsNew = WhatsNewCard()
    /// Whether the What's New rows were made with a recording to open.
    private var whatsNewHasRecording: Bool?
    private var observers: [NSObjectProtocol] = []
    private var displayedShortcuts: [KeyCombo?]?
    private var displayedConflicts: Set<AppAction>?
    private var displayedCaptures: [CaptureEntry]?
    /// The tiles' "2 min. ago" texts: rebuilt when they change, not only when the captures do.
    private var displayedTimes: [String] = []

    init(main: MainWindowController) {
        self.main = main
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { detach() }

    func detach() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    override func loadView() {
        let title = MainUI.pageTitle(L("Home"))
        searchField.identifier = NSUserInterfaceItemIdentifier("home.search")
        searchField.delegate = self
        searchField.sendsWholeSearchString = true
        searchField.target = self
        searchField.action = #selector(search)
        // 240 pt as in the design; even the smallest window leaves the hint room beside it.
        // Wider when the language needs it for the whole placeholder (Japanese), up to 320 pt.
        let searchWidth = min(320, max(240, searchBox.preferredWidth))
        searchBox.widthAnchor.constraint(equalToConstant: searchWidth).isActive = true
        let titles = NSStackView.vertical([title, hint], spacing: 4)
        hint.widthAnchor.constraint(equalTo: titles.widthAnchor).isActive = true
        hint.setContentCompressionResistancePriority(.defaultLow - 2, for: .horizontal)
        // The titles take the room the search field leaves; the field stays at the trailing edge.
        let header = HomeHeaderView(hint: hint, searchWidth: searchWidth)
        for view in [titles, searchBox] as [NSView] { header.addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            titles.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            titles.topAnchor.constraint(equalTo: header.topAnchor),
            titles.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            searchBox.leadingAnchor.constraint(equalTo: titles.trailingAnchor, constant: 16),
            searchBox.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            searchBox.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            searchBox.topAnchor.constraint(greaterThanOrEqualTo: header.topAnchor)
        ])

        screenshotGrid.maxColumns = 3
        groupsGrid.maxColumns = 3
        recentGrid.maxColumns = 5
        recentAll.target = self; recentAll.action = #selector(showLibrary)
        recentAll.identifier = NSUserInterfaceItemIdentifier("home.allCaptures")
        let recentHeader = NSStackView.horizontal([MainUI.sectionHeader(L("Recent")), Spacer(), recentAll], spacing: 8)

        whatsNew.onHide = { [weak self] in
            guard let self else { return }
            WhatsNew.markSeen(self.main.settings)
            self.whatsNew.isHidden = true
        }
        let stack = NSStackView.vertical([header, whatsNew, MainUI.sectionHeader(L("Screenshot")), screenshotGrid, groupsGrid,
                                          recentHeader, recentGrid, recentEmpty], spacing: 12)
        stack.setCustomSpacing(26, after: header)
        stack.setCustomSpacing(26, after: whatsNew)
        stack.setCustomSpacing(26, after: screenshotGrid)
        stack.setCustomSpacing(26, after: groupsGrid)
        for view in [header, whatsNew, screenshotGrid, groupsGrid, recentHeader, recentGrid] as [NSView] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        view = MainUI.verticalScroll(stack, insets: MainUI.pageInsets)
        view.identifier = NSUserInterfaceItemIdentifier("main.page.home")
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .captureIndexChanged, object: main.index, queue: .main) { [weak self] _ in self?.reloadIfVisible() })
        // Not `.settingsChanged`: it fires on every keystroke in Settings, and nothing here depends on it
        // (shortcuts post `.shortcutsChanged`).
        observers.append(center.addObserver(forName: .shortcutsChanged, object: nil, queue: .main) { [weak self] _ in self?.reloadIfVisible() })
        reload()
    }

    private func reloadIfVisible() { if view.superview != nil { reload() } }


    func reload() {
        _ = view
        let hotKeys = main.hotKeys
        let areaShortcut = hotKeys.unavailable.contains(.captureArea) ? nil : hotKeys.shortcut(for: .captureArea)?.displayString
        hint.attributedStringValue = Self.hint(shortcut: areaShortcut)
        let shortcuts = AppAction.allCases.map { hotKeys.shortcut(for: $0) }
        if displayedShortcuts != shortcuts || displayedConflicts != hotKeys.unavailable {
            screenshotGrid.items = [AppAction.captureArea, .captureWindow, .captureFullscreen].map(screenshotCard)
            groupsGrid.items = makeGroups()
            displayedShortcuts = shortcuts
            displayedConflicts = hotKeys.unavailable
        }
        let entries = main.index.entries()
        whatsNew.isHidden = !WhatsNew.isDue(main.settings)
        if !whatsNew.isHidden {
            let hasRecording = entries.contains(where: \.isRecording)
            if whatsNewHasRecording != hasRecording {
                whatsNew.rows = WhatsNew.items.map { whatsNewRow($0, hasRecording: hasRecording) }
                whatsNewHasRecording = hasRecording
            }
        }
        recentAll.title = L("See all %d", entries.count)
        recentAll.isHidden = entries.isEmpty
        recentGrid.isHidden = entries.isEmpty
        recentEmpty.isHidden = !entries.isEmpty
        recentEmpty.stringValue = areaShortcut.map { L("Your captures will appear here. Press %@ to take the first one.", $0) }
            ?? L("Your captures will appear here.")
        if main.index.isLoading { recentEmpty.stringValue = L("Loading…") }
        else if let error = main.index.loadError { recentEmpty.stringValue = error.localizedDescription }
        let recent = Array(entries.prefix(5))
        let times = recent.map { Format.relative($0.createdAt) }
        if displayedCaptures != recent || displayedTimes != times {
            recentGrid.items = recent.map(makeTile)
            displayedCaptures = recent
            displayedTimes = times
        }
    }

    /// "Press ⌥Z anywhere to capture an area…", the shortcut in the text color.
    static func hint(shortcut: String?) -> NSAttributedString {
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(13.5), .foregroundColor: Theme.mutedText]
        guard let shortcut else { return NSAttributedString(string: L("Everything you capture lands in History."), attributes: attributes) }
        let text = NSMutableAttributedString(string: L("Press %@ anywhere to capture an area. Everything lands in History.", shortcut), attributes: attributes)
        let range = (text.string as NSString).range(of: shortcut)
        if range.location != NSNotFound {
            text.addAttributes([.font: Theme.font(13.5, .semibold), .foregroundColor: Theme.text], range: range)
        }
        return text
    }

    // MARK: Cards

    /// A What's New item, with where it opens on the right.
    private func whatsNewRow(_ item: WhatsNew.Item, hasRecording: Bool) -> HomeActionRow {
        let place: String
        switch item.destination {
        case .history: place = MainPage.library.title
        case .settings: place = L("Settings")
        case .latestRecording: place = hasRecording ? L("Latest Recording") : LibraryViewController.Filter.recordings.title
        }
        let row = HomeActionRow(symbol: item.symbol, title: item.title, subtitle: item.detail,
                                accessory: makeLabel(place, size: 12, weight: .medium, color: Theme.brandText))
        row.identifier = NSUserInterfaceItemIdentifier("home.whatsNew." + item.id)
        row.onClick = { [weak self] _ in
            guard let self else { return }
            Self.openWhatsNew(item.destination, self.main)
        }
        return row
    }

    /// Opens a What's New item's place. Tests replace it to see which was asked for.
    static var openWhatsNew: (WhatsNew.Destination, MainWindowController) -> Void = { destination, main in
        switch destination {
        case .history: main.select(.library)
        case .settings(let section): SettingsWindowController.shared.show(section)
        case .latestRecording:
            if let recording = main.index.entries().first(where: \.isRecording) {
                CaptureActions.open(recording.id, store: main.store)
            } else {
                main.select(.library)
                main.library.setFilter(.recordings)
            }
        }
    }

    /// The big Area, Window and Full Screen cards.
    private func screenshotCard(_ action: AppAction) -> HomeActionCard {
        let primary = action == .captureArea
        let title: String, subtitle: String, symbol: String
        switch action {
        case .captureWindow:
            title = L("Window"); subtitle = L("Click a window to grab it, rounded corners and all."); symbol = "macwindow"
        case .captureFullscreen:
            title = L("Full Screen"); subtitle = L("The whole display under the pointer."); symbol = "display"
        default:
            title = action.title; subtitle = L("Drag over any part of the screen, then mark it up."); symbol = "plus.viewfinder"
        }
        let card = HomeActionCard(symbol: symbol, title: title, subtitle: subtitle,
                                  accessory: shortcutAccessory(action, style: primary ? .onBrand : .window, large: true), primary: primary)
        card.identifier = NSUserInterfaceItemIdentifier("home.action." + action.rawValue)
        card.onClick = { _ in AppActions.perform(action) }
        return card
    }

    /// More Ways, Text & Color and Record.
    private func makeGroups() -> [NSView] {
        let delay = HomeActionRow(symbol: "timer", title: L("Delayed"), subtitle: L("Menus and hover states"),
                                  accessory: KeyCapView(L("3 / 5 / 10 s")))
        delay.identifier = NSUserInterfaceItemIdentifier("home.action.delay")
        delay.onClick = { [weak self] row in self?.showDelayMenu(from: row) }
        let more = HomeActionGroup(title: L("More Ways"), items: [
            actionRow(.captureScrolling, title: L("Scrolling"), subtitle: L("Long pages in one image")),
            delay,
            actionRow(.pinClipboard, title: L("Pin Clipboard"), subtitle: L("Float an image on top"))
        ])
        let text = HomeActionGroup(title: L("Text & Color"), items: [
            actionRow(.captureText, title: L("Copy Text"), subtitle: L("Read text from the screen")),
            actionRow(.pickColor, title: AppAction.pickColor.title, subtitle: L("Hex, RGB and HSL"))
        ])
        let hotKeys = main.hotKeys
        let recording = HomeRecordingCard(shortcut: hotKeys.shortcut(for: .recordScreen)?.displayString,
                                          conflicting: hotKeys.unavailable.contains(.recordScreen))
        recording.identifier = NSUserInterfaceItemIdentifier("home.action.recordScreen")
        let record = HomeActionGroup(title: L("Record"), items: [
            recording, HomeActionGroup.Divider(),
            actionRow(.recordSteps, title: AppAction.recordSteps.title, subtitle: L("Clicks become a tutorial")),
            actionRow(.phone, title: L("Phone"), subtitle: L("Capture an iPhone or iPad screen"))
        ])
        return [more, text, record]
    }

    private func actionRow(_ action: AppAction, title: String, subtitle: String) -> HomeActionRow {
        let row = HomeActionRow(symbol: action.symbolName, title: title, subtitle: subtitle, accessory: shortcutAccessory(action, style: .window, large: false))
        row.identifier = NSUserInterfaceItemIdentifier("home.action." + action.rawValue)
        row.onClick = { _ in AppActions.perform(action) }
        return row
    }

    /// The action's shortcut as a key, a warning when another app holds it, or "No shortcut".
    private func shortcutAccessory(_ action: AppAction, style: KeyCapView.Style, large: Bool) -> NSView {
        Self.shortcutAccessory(main.hotKeys.shortcut(for: action)?.displayString, conflicting: main.hotKeys.unavailable.contains(action),
                               style: style, large: large)
    }

    static func shortcutAccessory(_ shortcut: String?, conflicting: Bool, style: KeyCapView.Style = .window, large: Bool = false) -> NSView {
        if conflicting { return Chip(L("Shortcut in use"), kind: .warning) }
        if let shortcut { return KeyCapView(shortcut, style: style, large: large) }
        return makeLabel(L("No shortcut"), size: 12, color: style == .onBrand ? Theme.onBrand : Theme.mutedText)
    }

    /// Starts a screen recording from Home. Tests replace it to see which format was asked for.
    /// Only starts: while a recording runs, `begin` does nothing rather than stop it.
    static var startRecording: (RecordingFormat) -> Void = { RecordingCoordinator.shared.begin(format: $0) }

    private func showDelayMenu(from row: NSView) {
        let menu = MainUI.ActionMenu()
        for seconds in [3, 5, 10] {
            menu.add(L("Capture in %d Seconds", seconds), symbol: "timer") { AppActions.capture(.area, delay: TimeInterval(seconds)) }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: row.bounds.height + 4), in: row)
    }

    private func makeTile(_ entry: CaptureEntry) -> NSView {
        // A recording has no image.png: its tile shows the poster thumbnail and the History badge (length, GIF), and drags out the video.
        let image = ThumbnailLoader.shared.image(main.store.thumbnailURL(entry.id), version: entry.updatedAt)
        let tile = MainUI.CaptureTile(title: entry.title, meta: Format.relative(entry.createdAt), image: image, badge: LibraryViewController.badge(for: entry))
        tile.fileURL = main.store.fileURL(entry.id)
        let store = main.store, settings = main.settings
        tile.preparePasteboardWriter = { QuickDrag.pasteboardWriter(for: entry.id, store: store, settings: settings) }
        tile.identifier = NSUserInterfaceItemIdentifier("home.recent." + entry.id.uuidString)
        tile.onOpen = { CaptureActions.open(entry.id, store: store) }
        tile.menuProvider = { [weak self] in self?.main.library.contextMenu(for: [entry.id]) }
        return tile
    }

    // MARK: Actions

    @objc private func showLibrary() { main.select(.library) }
    override func performTextFinderAction(_ sender: Any?) { view.window?.makeFirstResponder(searchField) }
    @objc private func search() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        searchField.stringValue = ""
        main.select(.library)
        main.library.setQuery(query)
        main.window?.makeFirstResponder(main.library.searchField)
    }
}

/// One of the three big capture cards on Home: icon, title, shortcut and explanation. Capture Area is brand blue.
final class HomeActionCard: MainUI.ClickableCard, GridSizing {
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    private let accessory: NSView
    private let primary: Bool

    init(symbol: String, title: String, subtitle: String, accessory: NSView, primary: Bool) {
        self.primary = primary
        self.accessory = accessory
        // Two lines when the smallest window leaves little room beside the shortcut.
        titleLabel = makeLabel(title, size: 16, weight: .semibold, color: primary ? Theme.onBrand : Theme.text, lines: 2)
        // Japanese and German explanations need a third or fourth line in narrow cards.
        // White on the blue card: the design's 86 % white falls under 4.5:1 there.
        subtitleLabel = makeLabel(subtitle, size: 12.5, color: primary ? Theme.onBrand : Theme.mutedText, lines: 4)
        super.init(frame: .zero)
        radius = 16
        if primary {
            fill = Theme.brand
            hoverFill = Theme.brandHover
            border = .clear
            wantsLayer = true
            layer?.masksToBounds = false
            layer?.shadowOffset = NSSize(width: 0, height: -8)
            layer?.shadowRadius = 11
            layer?.shadowOpacity = 1
        } else {
            fill = Theme.surface
            hoverFill = Theme.surfaceHover
            border = Theme.surfaceLine
        }
        let icon = primary ? IconTile(symbol: symbol, side: 40, radius: 11, symbolSize: 19, fill: NSColor(white: 1, alpha: 0.18), tint: Theme.onBrand)
            : IconTile(symbol: symbol, side: 40, radius: 11, symbolSize: 19, fill: Theme.brandTint, tint: Theme.brandText)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let titleRow = NSStackView.horizontal([titleLabel, Spacer(), accessory], spacing: 8)
        let stack = NSStackView.vertical([icon, titleRow, subtitleLabel], spacing: 4)
        stack.setCustomSpacing(22, after: icon)
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18).withPriority(.init(999)),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            titleRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            subtitleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        subtitleLabel.preferredMaxLayoutWidth = 200
        // VoiceOver reads the shortcut, or that there is none, with the mode, as the card shows them.
        let accessoryText = (accessory as? KeyCapView)?.text ?? (accessory as? NSTextField)?.stringValue
        setAccessibilityLabel(accessoryText.map { title + ", " + $0 } ?? title)
        setAccessibilityHelp(subtitle)
        toolTip = subtitle
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        // Let the title and explanation wrap to the card's current width, before this pass measures them.
        // Only when they change: setting them invalidates the labels and would add a layout pass on every resize step.
        let subtitleWidth = max(80, bounds.width - 36), titleWidth = titleWidth(forWidth: bounds.width)
        if subtitleLabel.preferredMaxLayoutWidth != subtitleWidth { subtitleLabel.preferredMaxLayoutWidth = subtitleWidth }
        if titleLabel.preferredMaxLayoutWidth != titleWidth { titleLabel.preferredMaxLayoutWidth = titleWidth }
        super.layout()
        if primary {
            layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
            effectiveAppearance.performAsCurrentDrawingAppearance { layer?.shadowColor = Theme.brandGlow.cgColor }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Padding, icon, title row and as many lines of explanation as the text needs at this width.
    func gridHeight(forWidth width: CGFloat) -> CGFloat {
        let textBounds = NSRect(x: 0, y: 0, width: max(80, width - 36), height: 1_000)
        let subtitle = subtitleLabel.cell?.cellSize(forBounds: textBounds).height ?? 34
        let title = titleLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: titleWidth(forWidth: width), height: 1_000)).height ?? 20
        let titleRow = max(title, accessory.intrinsicContentSize.height)
        return 18 + 40 + 22 + titleRow + 4 + subtitle + 18
    }

    /// The title row is title, spacer and shortcut, 8 pt apart.
    private func titleWidth(forWidth width: CGFloat) -> CGFloat { max(40, width - 36 - 16 - accessory.intrinsicContentSize.width) }
}

/// A row of a Home list: icon tile, title, one-line explanation and shortcut. The whole row is a button.
final class HomeActionRow: MainUI.ClickableCard, GridSizing {
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    private let accessory: NSView

    init(symbol: String, title: String, subtitle: String, accessory: NSView) {
        self.accessory = accessory
        titleLabel = makeLabel(title, size: 13.5, weight: .semibold, lines: 2)
        // One line in English; Japanese and German may need two or three at narrow widths.
        subtitleLabel = makeLabel(subtitle, size: 12, color: Theme.mutedText, lines: 3)
        super.init(frame: .zero)
        radius = 9
        fill = .clear
        hoverFill = Theme.surfaceHover
        border = .clear
        let icon = IconTile(symbol: symbol)
        let text = NSStackView.vertical([titleLabel, subtitleLabel], spacing: 1)
        for view in [icon, text, accessory] as [NSView] { addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: accessory.leadingAnchor, constant: -12).withPriority(.init(999)),
            accessory.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).withPriority(.init(999)),
            accessory.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        let accessoryText = (accessory as? KeyCapView)?.text ?? (accessory as? NSTextField)?.stringValue
        setAccessibilityLabel(accessoryText.map { title + ", " + $0 } ?? title)
        setAccessibilityHelp(subtitle)
        toolTip = subtitle
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func textWidth(forWidth width: CGFloat) -> CGFloat {
        max(60, width - 10 - 32 - 12 - 12 - accessory.intrinsicContentSize.width - 10)
    }

    override func layout() {
        // Before this pass measures the labels.
        let width = textWidth(forWidth: bounds.width)
        for label in [titleLabel, subtitleLabel] where label.preferredMaxLayoutWidth != width { label.preferredMaxLayoutWidth = width }
        super.layout()
    }

    func gridHeight(forWidth width: CGFloat) -> CGFloat {
        let textBounds = NSRect(x: 0, y: 0, width: textWidth(forWidth: width), height: 1_000)
        let subtitle = subtitleLabel.cell?.cellSize(forBounds: textBounds).height ?? 16
        let title = titleLabel.cell?.cellSize(forBounds: textBounds).height ?? 18
        return max(52, 8 + title + 1 + subtitle + 8)
    }
}

/// A titled list on Home ("More Ways", "Text & Color", "Record"): an uppercase heading over a card of rows.
/// The rows keep their own heights; a shorter list leaves room below rather than stretching.
final class HomeActionGroup: NSView, GridSizing {
    /// The line between Record Screen and Record Steps.
    final class Divider: NSView, GridSizing {
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() { layer?.backgroundColor = Theme.surfaceLine.cgColor }
        func gridHeight(forWidth width: CGFloat) -> CGFloat { 1 }
    }

    private let header: NSTextField
    private let card = CardView(fill: Theme.surface, border: Theme.surfaceLine, radius: 14)
    private let items: [GridSizing]
    private static let headerGap: CGFloat = 10, padding: CGFloat = 6

    init(title: String, items: [GridSizing]) {
        header = MainUI.sectionHeader(title)
        self.items = items
        super.init(frame: .zero)
        header.translatesAutoresizingMaskIntoConstraints = true
        card.translatesAutoresizingMaskIntoConstraints = true
        addSubview(header)
        addSubview(card)
        for item in items {
            item.translatesAutoresizingMaskIntoConstraints = true
            // Not zero before the first layout, so the rows' inner constraints hold.
            item.frame = NSRect(x: 0, y: 0, width: 240, height: 52)
            card.addSubview(item)
        }
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    private func cardHeight(forWidth width: CGFloat) -> CGFloat {
        let inner = width - Self.padding * 2
        return items.reduce(Self.padding * 2) { $0 + ceil($1.gridHeight(forWidth: inner)) }
    }

    override func layout() {
        super.layout()
        let headerHeight = ceil(header.intrinsicContentSize.height)
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        card.frame = NSRect(x: 0, y: headerHeight + Self.headerGap, width: bounds.width, height: cardHeight(forWidth: bounds.width))
        // CardView isn't flipped: lay the rows out from its top.
        let inner = bounds.width - Self.padding * 2
        var top = card.frame.height - Self.padding
        for item in items {
            let height = ceil(item.gridHeight(forWidth: inner))
            top -= height
            // The divider keeps the design's 10 pt inset from the card's sides.
            let inset: CGFloat = item is Divider ? 10 : 0
            item.frame = NSRect(x: Self.padding + inset, y: top, width: inner - inset * 2, height: height)
        }
    }

    func gridHeight(forWidth width: CGFloat) -> CGFloat {
        ceil(header.intrinsicContentSize.height) + Self.headerGap + cardHeight(forWidth: width)
    }
}

/// Screen recording on Home: what it records, its shortcut, and Video / GIF.
/// Not one big button like the rows: it holds two, which Tab and VoiceOver reach on their own.
final class HomeRecordingCard: NSView, GridSizing {
    private let titleLabel = makeLabel(L("Record Screen"), size: 13.5, weight: .semibold, lines: 2)
    private let subtitleLabel = makeLabel(L("Area, window or display"), size: 12, color: Theme.mutedText, lines: 3)
    private let accessory: NSView
    let videoButton = ENButton(L("Video"), style: .record, symbol: "circle.fill")
    let gifButton = ENButton(L("GIF"), style: .outline)

    init(shortcut: String?, conflicting: Bool) {
        accessory = HomeViewController.shortcutAccessory(shortcut, conflicting: conflicting)
        super.init(frame: .zero)
        let icon = IconTile(symbol: "video", fill: Theme.recordTint, tint: Theme.recordMark)
        videoButton.identifier = NSUserInterfaceItemIdentifier("home.record.video")
        gifButton.identifier = NSUserInterfaceItemIdentifier("home.record.gif")
        videoButton.setAccessibilityLabel(L("Record Video"))
        gifButton.setAccessibilityLabel(L("Record GIF"))
        ClosureTarget.shared.register(videoButton) { HomeViewController.startRecording(.video) }
        ClosureTarget.shared.register(gifButton) { HomeViewController.startRecording(.gif) }
        if let shortcut, !conflicting { videoButton.toolTip = shortcut }
        let text = NSStackView.vertical([titleLabel, subtitleLabel], spacing: 1)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let top = NSStackView.horizontal([icon, text, Spacer(), accessory], spacing: 12)
        let buttons = NSStackView.horizontal([videoButton, gifButton], spacing: 8)
        buttons.distribution = .fillEqually
        for view in [top, buttons] as [NSView] { addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            top.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).withPriority(.init(999)),
            top.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            buttons.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10).withPriority(.init(999)),
            buttons.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(titleLabel.stringValue)
        setAccessibilityHelp(subtitleLabel.stringValue)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    private func textWidth(forWidth width: CGFloat) -> CGFloat {
        // Icon, text, spacer and shortcut are 12 pt apart.
        max(60, width - 10 - 32 - 12 * 3 - accessory.intrinsicContentSize.width - 10)
    }

    override func layout() {
        // Before this pass measures the labels.
        let width = textWidth(forWidth: bounds.width)
        for label in [titleLabel, subtitleLabel] where label.preferredMaxLayoutWidth != width { label.preferredMaxLayoutWidth = width }
        super.layout()
    }

    /// The icon row (as tall as the text needs), 10 pt, then the buttons.
    func gridHeight(forWidth width: CGFloat) -> CGFloat {
        let textBounds = NSRect(x: 0, y: 0, width: textWidth(forWidth: width), height: 1_000)
        let subtitle = subtitleLabel.cell?.cellSize(forBounds: textBounds).height ?? 16
        let text = (titleLabel.cell?.cellSize(forBounds: textBounds).height ?? 18) + 1 + subtitle
        let top = max(32, text)
        let buttons = max(videoButton.intrinsicContentSize.height, gifButton.intrinsicContentSize.height)
        return 10 + top + 10 + buttons + 12
    }
}

/// Home's header: the title and hint, which wraps to the room the fixed-width search field leaves.
private final class HomeHeaderView: NSView {
    private let hint: NSTextField
    private let searchWidth: CGFloat

    init(hint: NSTextField, searchWidth: CGFloat) {
        self.hint = hint
        self.searchWidth = searchWidth
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        // From this view's width alone, so setting it can't feed back into the layout it depends on.
        let width = max(80, bounds.width - searchWidth - 16)
        if hint.preferredMaxLayoutWidth != width { hint.preferredMaxLayoutWidth = width }
        super.layout()
    }
}
