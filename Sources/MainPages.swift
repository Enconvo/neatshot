import Cocoa

/// Saved step-by-step guides, as rows of cards: only the rows in the viewport have views and decoded covers.
final class TutorialsViewController: NSViewController, MainPageRefreshable, NSTableViewDataSource, NSTableViewDelegate {
    static let minCardWidth: CGFloat = 260
    static let cardSpacing: CGFloat = 16
    static let cardHeight: CGFloat = 262

    unowned let main: MainWindowController
    private let table = NSTableView()
    private let emptyHolder = NSView()
    private let listTitle = MainUI.sectionHeader(L("Your Tutorials"))
    private let scroll: NSScrollView
    private(set) var summaries: [TutorialSummary] = []
    /// Cards in each table row, as many as fit the list's width.
    private(set) var columns = 1
    private var observers: [NSObjectProtocol] = []
    private var hasLoadedSummaries = false
    private var header: PageHeaderView!
    private var recordButton: ENButton!
    private var steps: HowItWorks!
    /// The Record Steps shortcut the page shows; nil until first shown.
    private var shownShortcut: String??

    init(main: MainWindowController) {
        self.main = main
        scroll = NSScrollView()
        super.init(nibName: nil, bundle: nil)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tutorials.column"))
        column.width = 700
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.rowHeight = Self.cardHeight
        table.intercellSpacing = NSSize(width: 0, height: Self.cardSpacing)
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.identifier = NSUserInterfaceItemIdentifier("tutorials.list")
        table.setAccessibilityLabel(L("Tutorials"))
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: PageHeader.margin, bottom: MainUI.pageInsets.bottom, right: PageHeader.margin)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { detach() }

    func detach() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    override func loadView() {
        let root = NSView()
        root.identifier = NSUserInterfaceItemIdentifier("main.page.tutorials")
        let record = ENButton(L("Record Steps"), style: .primary, symbol: "circle.fill", target: self, action: #selector(record))
        record.identifier = NSUserInterfaceItemIdentifier("tutorials.record")
        let open = ENButton(L("Open Guide File…"), style: .secondary, target: self, action: #selector(openFile))
        open.identifier = NSUserInterfaceItemIdentifier("tutorials.open")
        let header = PageHeaderView(title: L("Tutorials"), subtitle: L("Step-by-step guides made from your clicks."), actions: [open, record])
        let steps = HowItWorks(steps: [
            (L("Start recording"), L("Use the button above")),
            (L("Click through the task"), L("Each click becomes a numbered step")),
            (L("Edit and export"), L("HTML, Markdown or PDF"))
        ])
        self.header = header; recordButton = record; self.steps = steps
        for view in [header, steps, listTitle, scroll, emptyHolder] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        let margin = PageHeader.margin
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: PageHeader.top),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),
            steps.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 22),
            steps.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            steps.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            listTitle.topAnchor.constraint(equalTo: steps.bottomAnchor, constant: 22),
            listTitle.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: listTitle.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            emptyHolder.topAnchor.constraint(equalTo: steps.bottomAnchor, constant: 22),
            emptyHolder.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            emptyHolder.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            emptyHolder.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -MainUI.pageInsets.bottom)
        ])
        view = root
        observers.append(NotificationCenter.default.addObserver(forName: .tutorialChanged, object: nil, queue: .main) { [weak self] _ in
            self?.main.forgetTutorialSummaries()
            if self?.view.superview != nil { self?.reload() }
        })
        // A shortcut changed in Settings while this page is open.
        observers.append(NotificationCenter.default.addObserver(forName: .shortcutsChanged, object: nil, queue: .main) { [weak self] _ in
            if self?.view.superview != nil { self?.refreshShortcut() }
        })
        reload()
    }

    /// The Record Steps shortcut, on the button and in the first step.
    private func refreshShortcut() {
        let shortcut = main.hotKeys.shortcut(for: .recordSteps)?.displayString
        guard shownShortcut != .some(shortcut) else { return }
        shownShortcut = .some(shortcut)
        recordButton.shortcutHint = shortcut
        steps.setDetail(shortcut.map { L("Press %@ or the button above", $0) } ?? L("Use the button above"), at: 0)
        header.actionsChanged()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let count = Self.columns(for: scroll.frame.width - scroll.contentInsets.left - scroll.contentInsets.right)
        guard count != columns else { return }
        columns = count
        table.reloadData()
    }

    static func columns(for width: CGFloat) -> Int { max(1, Int((width + cardSpacing) / (minCardWidth + cardSpacing))) }

    /// The table row that shows the guide's card.
    func row(of id: UUID) -> Int? { summaries.firstIndex { $0.id == id }.map { $0 / columns } }

    func reload() {
        _ = view
        refreshShortcut()
        let next = main.tutorialSummaries
        guard !hasLoadedSummaries || summaries != next else { return }
        hasLoadedSummaries = true
        summaries = next
        table.reloadData()
        emptyHolder.subviews.forEach { $0.removeFromSuperview() }
        emptyHolder.isHidden = !summaries.isEmpty
        scroll.isHidden = summaries.isEmpty
        listTitle.isHidden = summaries.isEmpty
        if summaries.isEmpty {
            let empty = EmptyStateView(symbol: "list.number", title: L("No tutorials yet"),
                                       message: L("Start recording, then click through the task. NeatShot captures each click and numbers it for you."),
                                       actionTitle: L("Record Steps"), target: self, action: #selector(record), framed: true)
            empty.identifier = NSUserInterfaceItemIdentifier("tutorials.empty")
            emptyHolder.addSubview(empty)
            empty.pinEdges(to: emptyHolder)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { (summaries.count + columns - 1) / columns }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let start = row * columns
        guard summaries.indices.contains(start) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("tutorials.cell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? TutorialRowCell ?? TutorialRowCell()
        cell.identifier = identifier
        let slice = Array(summaries[start..<min(start + columns, summaries.count)])
        if cell.summaries != slice || cell.columns != columns {
            cell.columns = columns
            cell.summaries = slice
            cell.cards = slice.map(makeCard)
        }
        return cell
    }

    private func makeCard(_ summary: TutorialSummary) -> NSView {
        let card = MainUI.ClickableCard()
        card.radius = 14
        card.fill = Theme.surface; card.hoverFill = Theme.surfaceHover; card.border = Theme.surfaceLine
        card.identifier = NSUserInterfaceItemIdentifier("tutorials.row." + summary.id.uuidString)
        // The cover is the guide's first step; it sits inside the card's border, with the card's top corners.
        let cover = ThumbnailView(radius: 13)
        cover.showsBorder = false
        cover.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        cover.image = TutorialLibrary.thumbnail(summary.id, in: main.tutorialsDirectory)
        // The card is the one button VoiceOver reads; its picture adds nothing to the title.
        cover.setAccessibilityElement(false)
        let stepCount = summary.stepCount == 1 ? L("1 step") : L("%d steps", summary.stepCount)
        let badge = OverlayBadge(stepCount)
        let title = makeLabel(summary.title, size: 14.5, weight: .semibold)
        let meta = makeLabel(L("Edited %@ · Recorded %@", Format.relative(summary.updatedAt, midSentence: true), Format.day(summary.createdAt, midSentence: true)),
                             size: 12, color: Theme.mutedText)
        card.setAccessibilityLabel([summary.title, stepCount, meta.stringValue].joined(separator: ", "))
        let text = NSStackView.vertical([title, meta], spacing: 4)
        let open = ENButton(L("Open"), style: .tinted)
        open.identifier = NSUserInterfaceItemIdentifier("tutorials.row.open")
        let delete = SymbolButton(symbol: "trash", label: L("Delete Tutorial"), style: .plain, side: 30)
        delete.toolTip = L("Delete Tutorial")
        delete.identifier = NSUserInterfaceItemIdentifier("tutorials.row.delete")
        let buttons = NSStackView.horizontal([open, Spacer(), delete], spacing: 8)
        for view in [cover, text, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(view)
        }
        cover.addSubview(badge)
        NSLayoutConstraint.activate([
            cover.topAnchor.constraint(equalTo: card.topAnchor, constant: 1),
            cover.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 1),
            cover.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -1).withPriority(.init(999)),
            cover.heightAnchor.constraint(equalToConstant: 150),
            badge.trailingAnchor.constraint(equalTo: cover.trailingAnchor, constant: -10),
            badge.bottomAnchor.constraint(equalTo: cover.bottomAnchor, constant: -10),
            text.topAnchor.constraint(equalTo: cover.bottomAnchor, constant: 14),
            text.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            text.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16).withPriority(.init(999)),
            title.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor),
            meta.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor),
            buttons.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            buttons.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12).withPriority(.init(999)),
            buttons.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])
        let directory = main.tutorialsDirectory
        let openGuide = { do { TutorialEditorWindow.open(try TutorialLibrary.load(summary.id, in: directory)) } catch { CaptureUI.show(error) } }
        let deleteGuide = {
            guard CaptureUI.confirm(L("Delete “%@”?", summary.title), message: L("The tutorial and its screenshots will be deleted. Exported files aren't affected."),
                                    confirmTitle: L("Delete")) else { return }
            do { try TutorialLibrary.delete(summary.id, in: directory) } catch { CaptureUI.show(error) }
        }
        card.onClick = { _ in openGuide() }
        ClosureTarget.shared.register(open) { openGuide() }
        ClosureTarget.shared.register(delete) { deleteGuide() }
        // The card is one VoiceOver button; its Delete button inside is offered as an action of the card.
        card.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: L("Delete Tutorial")) { deleteGuide(); return true }])
        return card
    }

    @objc private func record() { AppActions.perform(.recordSteps) }
    @objc private func openFile() { TutorialEditorWindow.openSaved() }
}

/// One row of tutorial cards, laid out like the columns of a grid.
private final class TutorialRowCell: NSView {
    var summaries: [TutorialSummary] = []
    var columns = 1
    var cards: [NSView] = [] {
        didSet {
            oldValue.forEach { $0.removeFromSuperview() }
            cards.forEach { $0.translatesAutoresizingMaskIntoConstraints = true; addSubview($0) }
            needsLayout = true
        }
    }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let spacing = TutorialsViewController.cardSpacing
        let width = floor((bounds.width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
        for (index, card) in cards.enumerated() {
            card.frame = NSRect(x: CGFloat(index) * (width + spacing), y: 0, width: width, height: bounds.height)
        }
    }
}

/// The three steps of making a guide, numbered, in one card.
private final class HowItWorks: CardView {
    private var details: [NSTextField] = []

    init(steps: [(title: String, detail: String)]) {
        super.init(frame: .zero)
        fillColor = Theme.surface; borderColor = Theme.surfaceLine; cornerRadius = 14
        identifier = NSUserInterfaceItemIdentifier("tutorials.howItWorks")
        let cells = steps.enumerated().map { step -> NSView in
            let (cell, detail) = Self.step(step.offset + 1, step.element.title, step.element.detail)
            details.append(detail)
            return cell
        }
        let row = NSStackView(views: cells)
        row.orientation = .horizontal
        row.spacing = 0
        row.distribution = .fillEqually
        row.alignment = .top
        addSubview(row)
        row.pinEdges(to: self)
        for cell in cells.dropFirst() {
            let line = CardView(fill: Theme.surfaceLine, border: nil, radius: 0)
            addSubview(line)
            NSLayoutConstraint.activate([line.widthAnchor.constraint(equalToConstant: 1), line.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                                         line.topAnchor.constraint(equalTo: topAnchor), line.bottomAnchor.constraint(equalTo: bottomAnchor)])
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("How it works"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setDetail(_ text: String, at index: Int) { details[index].stringValue = text }

    private static func step(_ number: Int, _ title: String, _ detail: String) -> (NSView, NSTextField) {
        let circle = CardView(fill: Theme.brandTint, border: nil, radius: 15)
        circle.size(width: 30, height: 30)
        let digit = makeLabel(String(number), size: 13, weight: .bold, color: Theme.brandText)
        digit.font = Theme.digits(13, .bold)
        digit.translatesAutoresizingMaskIntoConstraints = false
        circle.addSubview(digit)
        NSLayoutConstraint.activate([digit.centerXAnchor.constraint(equalTo: circle.centerXAnchor), digit.centerYAnchor.constraint(equalTo: circle.centerYAnchor)])
        let titleLabel = makeLabel(title, size: 13.5, weight: .semibold, lines: 0)
        let detailLabel = makeLabel(detail, size: 12, color: Theme.mutedText, lines: 0)
        let text = NSStackView.vertical([titleLabel, detailLabel], spacing: 2)
        let stack = NSStackView.horizontal([circle, text], spacing: 12)
        let cell = NSView()
        cell.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        stack.pinEdges(to: cell, insets: NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18))
        // Read as "1, Start recording, Press … or the button above".
        circle.setAccessibilityElement(true)
        circle.setAccessibilityRole(.staticText)
        circle.setAccessibilityLabel(String(number))
        return (cell, detailLabel)
    }
}

/// A short white label on a dark pill, over a picture (a guide's step count).
private final class OverlayBadge: NSView {
    init(_ text: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        let label = makeLabel(text, size: 11, weight: .semibold, color: .white)
        addSubview(label)
        label.pinEdges(to: self, insets: NSEdgeInsets(top: 3, left: 8, bottom: 3, right: 8))
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor(white: 0, alpha: 0.62).cgColor
    }
}

/// Images pinned above other windows.
final class PinsViewController: NSViewController, MainPageRefreshable {
    unowned let main: MainWindowController
    private let grid = MainUI.Grid(minColumnWidth: TutorialsViewController.minCardWidth, rowHeight: 268, spacing: TutorialsViewController.cardSpacing)
    private let emptyHolder = NSView()
    private let scroll: NSScrollView
    private let unlockAll = ENButton(L("Unlock All"), style: .secondary)
    private var pinClipboardButton: ENButton!
    private let closeAll = ENButton(L("Close All"), style: .danger)
    private var header: PageHeaderView!
    private var observers: [NSObjectProtocol] = []

    init(main: MainWindowController) {
        self.main = main
        scroll = MainUI.verticalScroll(grid, insets: NSEdgeInsets(top: 0, left: PageHeader.margin, bottom: MainUI.pageInsets.bottom, right: PageHeader.margin))
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { detach() }

    func detach() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    override func loadView() {
        let root = NSView()
        root.identifier = NSUserInterfaceItemIdentifier("main.page.pins")
        let pinClipboard = ENButton(L("Pin Clipboard Image"), style: .primary, symbol: "pin", target: self, action: #selector(pinClipboard))
        pinClipboard.identifier = NSUserInterfaceItemIdentifier("pins.pinClipboard")
        pinClipboardButton = pinClipboard
        unlockAll.target = self; unlockAll.action = #selector(unlock)
        unlockAll.identifier = NSUserInterfaceItemIdentifier("pins.unlockAll")
        closeAll.target = self; closeAll.action = #selector(close)
        closeAll.identifier = NSUserInterfaceItemIdentifier("pins.closeAll")
        header = PageHeaderView(title: L("Pins on Screen"), subtitle: L("Pins float above other windows. Lock one to click through it."),
                                     actions: [unlockAll, closeAll, pinClipboard])
        for view in [header, scroll, emptyHolder] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        let margin = PageHeader.margin
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: PageHeader.top),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 22),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            emptyHolder.topAnchor.constraint(equalTo: scroll.topAnchor),
            emptyHolder.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            emptyHolder.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            emptyHolder.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -MainUI.pageInsets.bottom)
        ])
        view = root
        // Pins change from their own windows; the shortcut in Settings; a pinned capture's title in History.
        for (name, object) in [(Notification.Name.pinsChanged, nil), (.shortcutsChanged, nil), (.captureIndexChanged, main.index as AnyObject?)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] note in
                guard let self, self.view.superview != nil else { return }
                // Captures come and go all day; only a pinned one's title is shown here.
                if note.name == .captureIndexChanged, PinManager.shared.pinnedDocumentIDs.isEmpty { return }
                self.reload()
            })
        }
        reload()
    }

    func reload() {
        _ = view
        let pins = PinManager.shared.controllers
        // Titles of pinned captures, from the history already in memory.
        let pinned = Set(pins.compactMap(\.documentID))
        let titles = pinned.isEmpty ? [:] : Dictionary(main.index.entries().filter { pinned.contains($0.id) }.map { ($0.id, $0.title) }) { first, _ in first }
        grid.items = pins.isEmpty ? [] : pins.map { makeCard($0, title: $0.documentID.flatMap { titles[$0] }) } + [makeAnotherTile()]
        pinClipboardButton.shortcutHint = main.hotKeys.shortcut(for: .pinClipboard)?.displayString
        unlockAll.isHidden = PinManager.shared.lockedCount == 0
        closeAll.isHidden = pins.isEmpty
        header.actionsChanged()
        emptyHolder.subviews.forEach { $0.removeFromSuperview() }
        emptyHolder.isHidden = !pins.isEmpty
        scroll.isHidden = pins.isEmpty
        if pins.isEmpty {
            let empty = EmptyStateView(symbol: "pin", title: L("No pins on screen"),
                                       message: L("Pin a capture to keep it above other windows while you work, or pin the image on your clipboard."),
                                       actionTitle: L("Pin Clipboard Image"), target: self, action: #selector(pinClipboard), framed: true)
            empty.identifier = NSUserInterfaceItemIdentifier("pins.empty")
            emptyHolder.addSubview(empty)
            empty.pinEdges(to: emptyHolder)
        }
    }

    private func makeCard(_ pin: PinWindowController, title: String?) -> NSView {
        let card = CardView(fill: Theme.surface, border: Theme.surfaceLine, radius: 14)
        let preview = PinPreview(image: pin.image, opacity: pin.opacity)
        preview.identifier = NSUserInterfaceItemIdentifier("pins.card.preview")
        var chips: [NSView] = []
        if pin.isLocked { chips.append(Chip(L("Locked"), kind: .warning)) }
        if pin.opacity < 0.99 { chips.append(Chip(L("Opacity %d%%", Int((pin.opacity * 100).rounded())), kind: .neutral)) }
        let chipRow = NSStackView.horizontal(chips, spacing: 6)
        let name = title?.isEmpty == false ? title! : L("Pinned image")
        let titleLabel = makeLabel(name, size: 14, weight: .semibold)
        let size = makeLabel(Format.pixels(pin.image.size), size: 12, color: Theme.mutedText)
        size.font = Theme.digits(12)
        size.setContentCompressionResistancePriority(.required, for: .horizontal)
        let titleRow = NSStackView.horizontal([titleLabel, Spacer(), size], spacing: 8)
        let show = ENButton(L("Show"), style: .tinted)
        let lock = ENButton(pin.isLocked ? L("Unlock") : L("Lock"), style: .outline)
        lock.toolTip = L("A locked pin lets clicks pass through to the window below.")
        let close = ENButton(L("Close"), style: .dangerText)
        show.identifier = NSUserInterfaceItemIdentifier("pins.card.show")
        lock.identifier = NSUserInterfaceItemIdentifier("pins.card.lock")
        close.identifier = NSUserInterfaceItemIdentifier("pins.card.close")
        ClosureTarget.shared.register(show) { [weak pin] in pin?.reveal() }
        ClosureTarget.shared.register(lock) { [weak pin] in pin.map { $0.isLocked.toggle() } }
        ClosureTarget.shared.register(close) { [weak pin] in pin?.closePin() }
        let buttons = NSStackView.horizontal([show, lock, Spacer(), close], spacing: 8)
        for view in [preview, titleRow, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(view)
        }
        preview.addSubview(chipRow)
        chipRow.translatesAutoresizingMaskIntoConstraints = false
        // VoiceOver says which pin "Show", "Lock" and "Close" belong to.
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel(name + ", " + Format.pixels(pin.image.size))
        // Fixed preview and title rows, so the buttons line up across cards with and without chips. Trailing edges give way
        // before the grid sets the card's first frame.
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: card.topAnchor, constant: 1),
            preview.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 1),
            preview.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -1).withPriority(.init(999)),
            preview.heightAnchor.constraint(equalToConstant: 180),
            chipRow.topAnchor.constraint(equalTo: preview.topAnchor, constant: 10),
            chipRow.leadingAnchor.constraint(equalTo: preview.leadingAnchor, constant: 10),
            titleRow.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 12),
            titleRow.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            titleRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16).withPriority(.init(999)),
            buttons.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            buttons.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12).withPriority(.init(999)),
            buttons.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])
        return card
    }

    /// How to add a pin, after the cards.
    private func makeAnotherTile() -> NSView {
        let tile = DashedOutline(radius: 14)
        tile.identifier = NSUserInterfaceItemIdentifier("pins.another")
        let shortcut = main.hotKeys.shortcut(for: .pinClipboard)?.displayString
        let title = makeLabel(L("Pin another capture"), size: 13.5, weight: .semibold)
        let detail = makeLabel(shortcut.map { L("Choose Pin to Screen in the capture overlay or in History, or copy an image and press %@.", $0) }
                               ?? L("Choose Pin to Screen in the capture overlay or in History, or copy an image and choose Pin Clipboard Image."),
                               size: 12, color: Theme.mutedText, lines: 4)
        detail.alignment = .center
        detail.preferredMaxLayoutWidth = 220
        let stack = NSStackView.vertical([title, detail], spacing: 8, alignment: .centerX)
        stack.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: tile.centerXAnchor), stack.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: tile.leadingAnchor, constant: 20),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 220)
        ])
        return tile
    }

    @objc private func pinClipboard() { PinManager.shared.pinClipboard() }
    @objc private func unlock() { PinManager.shared.unlockAll() }
    @objc private func close() { PinManager.shared.closeAll() }
}

/// A pin's image on a stage, faded to the pin's opacity and lifted by a shadow.
private final class PinPreview: NSView {
    private let image: NSImage
    private let opacity: CGFloat

    init(image: NSImage, opacity: CGFloat) {
        self.image = image; self.opacity = opacity
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Pinned image"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        PageHeader.stage.setFill()
        bounds.fill()
        guard image.size.width > 0, image.size.height > 0 else { return }
        let box = NSSize(width: bounds.width * 0.72, height: bounds.height * 0.70)
        let scale = min(box.width / image.size.width, box.height / image.size.height)
        let size = NSSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))
        let rect = NSRect(x: round(bounds.midX - size.width / 2), y: round(bounds.midY - size.height / 2), width: size.width, height: size.height)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.18)
        shadow.shadowBlurRadius = 24
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        shadow.set()
        NSColor(white: 0, alpha: opacity).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        PageHeader.stage.setFill()
        rect.fill()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: opacity)
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 0, alpha: 0.06).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// A rounded dashed outline, like a framed empty state's, around the "pin another" tile.
private final class DashedOutline: NSView {
    private let radius: CGFloat
    init(radius: CGFloat) {
        self.radius = radius
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: radius, yRadius: radius)
        path.lineWidth = 1.5
        path.setLineDash([6, 4], count: 2, phase: 0)
        Theme.surfaceLine.setStroke()
        path.stroke()
    }
}

/// The title, one-line description and actions at the top of the Tutorials and Pins pages.
/// Metrics and colors shared by the Tutorials and Pins pages.
private enum PageHeader {
    static let margin = MainUI.pageInsets.left
    static let top = MainUI.pageInsets.top
    /// Behind a pin's image: a step down from the card.
    static let stage = NSColor.dynamic(light: NSColor(hex: 0xF1F3F6), dark: NSColor(hex: 0x1A1D23))
}

/// The title with the page's actions on its right, or under it when they don't fit beside it; then the subtitle
/// across the full width, wrapping rather than being cut off in a narrow window or a long language.
private final class PageHeaderView: NSView {
    private let title: NSTextField
    private let actions: NSStackView
    private let subtitle: NSTextField
    private var height: CGFloat = 0

    init(title text: String, subtitle subtitleText: String, actions views: [NSView]) {
        title = MainUI.pageTitle(text)
        actions = NSStackView.horizontal(views, spacing: 10)
        subtitle = makeLabel(subtitleText, size: 13.5, color: Theme.mutedText, lines: 0)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        for view in [title, actions, subtitle] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        // Never narrower than its buttons: a frame-sized stack can't squeeze them, so a smaller frame breaks its constraints.
        actions.frame.size = actions.fittingSize
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    /// After an action is shown or hidden.
    func actionsChanged() {
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }

    override func layout() {
        super.layout()
        let width = bounds.width
        // Text starts at the labels' alignment rects, on the page margin like every other page's title.
        let titleSize = title.alignmentRect(forFrame: NSRect(origin: .zero, size: title.fittingSize)).size, actionsSize = actions.fittingSize
        var y: CGFloat = 0
        if titleSize.width + 16 + actionsSize.width <= width {
            let row = max(titleSize.height, actionsSize.height)
            title.frame = title.frame(forAlignmentRect: NSRect(x: 0, y: (row - titleSize.height) / 2, width: titleSize.width, height: titleSize.height))
            actions.frame = NSRect(x: width - actionsSize.width, y: (row - actionsSize.height) / 2, width: actionsSize.width, height: actionsSize.height)
            y = row
        } else {
            title.frame = title.frame(forAlignmentRect: NSRect(x: 0, y: 0, width: min(titleSize.width, width), height: titleSize.height))
            actions.frame = NSRect(x: 0, y: titleSize.height + 10, width: actionsSize.width, height: actionsSize.height)
            y = actions.frame.maxY
        }
        subtitle.preferredMaxLayoutWidth = width
        let subtitleHeight = ceil(subtitle.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 0)
        subtitle.frame = subtitle.frame(forAlignmentRect: NSRect(x: 0, y: y + 4, width: width, height: subtitleHeight))
        let total = subtitle.alignmentRect(forFrame: subtitle.frame).maxY
        if abs(total - height) > 0.5 {
            height = total
            invalidateIntrinsicContentSize()
        }
    }
}
