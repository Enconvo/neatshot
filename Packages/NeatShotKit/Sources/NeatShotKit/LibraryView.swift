import Cocoa
import Quartz

/// History: every capture grouped by day, with search, filters, sorting, a grid or a list, a select mode
/// for batch actions and an inspector.
/// What the history page needs from the window it's in: NeatShot's main window, or the kit's own history window
/// inside a host app (`HistoryWindowController`).
protocol LibraryHost: AnyObject {
    var store: CaptureStore { get }
    var index: CaptureIndex { get }
    var settings: AppSettings { get }
    var hotKeys: HotKeyManager { get }
}

final class LibraryViewController: NSViewController, MainPageRefreshable, NSCollectionViewDataSource, NSCollectionViewDelegate,
                                   NSCollectionViewDelegateFlowLayout, NSTableViewDataSource, NSTableViewDelegate,
                                   NSSearchFieldDelegate, NSTextFieldDelegate, NSMenuItemValidation,
                                   QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    enum Filter: String, CaseIterable {
        case all, area, window, scrolling, recordings, annotated, text, qr, pinned
        var title: String {
            switch self {
            case .all: return L("All")
            case .area: return L("Areas")
            case .annotated: return L("Annotated")
            case .scrolling: return L("Scrolling")
            case .recordings: return L("Recordings")
            case .window: return L("Windows")
            case .text: return L("Has Text")
            case .qr: return L("QR Codes")
            case .pinned: return L("Pinned")
            }
        }
        /// The filter chips above the captures: every filter, as in the design.
        static let chips: [Filter] = allCases
        /// The kinds of capture the sidebar lists with their counts while History shows.
        static let types: [Filter] = [.area, .window, .scrolling, .recordings, .text, .pinned]
    }

    enum Range: Int, CaseIterable {
        case anyTime, today, week, month
        var title: String {
            switch self {
            case .anyTime: return L("Any Time")
            case .today: return L("Today")
            case .week: return L("Last 7 Days")
            case .month: return L("Last 30 Days")
            }
        }
        func includes(_ date: Date, now: Date = Date()) -> Bool {
            switch self {
            case .anyTime: return true
            case .today: return Calendar.current.isDate(date, inSameDayAs: now)
            case .week: return date >= now.addingTimeInterval(-7 * 86_400)
            case .month: return date >= now.addingTimeInterval(-30 * 86_400)
            }
        }
    }

    enum Sort: String, CaseIterable {
        case newest, oldest, name, size, duration
        var title: String {
            switch self {
            case .newest: return L("Newest First")
            case .oldest: return L("Oldest First")
            case .name: return L("By Name")
            case .size: return L("Largest First")
            case .duration: return L("Longest First")
            }
        }
        /// Orders by time show a header for each day; the others are one list.
        var groupsByDay: Bool { self == .newest || self == .oldest }
    }

    enum ViewMode: String { case grid, list }

    /// The list view's columns. The less important ones hide when the list is narrow.
    enum ListColumn: String, CaseIterable {
        case name, type, size, file, time
        var title: String {
            switch self {
            case .name: return L("Name")
            case .type: return L("Type")
            case .size: return L("Size")
            case .file: return L("File")
            case .time: return L("Time")
            }
        }
    }

    /// A row of the list view: a day header (when grouped by day) or a capture.
    enum ListRow {
        case header(String)
        case entry(CaptureEntry)
        var entry: CaptureEntry? { if case .entry(let entry) = self { return entry }; return nil }
    }

    /// Per-user choices kept between launches, in the settings' defaults.
    enum DefaultsKey {
        static let viewMode = "ENShot.Library.ViewMode"
        static let filter = "ENShot.Library.Filter"
        static let sort = "ENShot.Library.Sort"
    }

    unowned let main: LibraryHost
    var store: CaptureStore { main.store }
    /// The large search box above the captures; its field is `searchField`.
    let searchBox = SearchBox(placeholder: L("Search names, recognized text, QR codes"), height: 42, fontSize: 14, shortcut: "⌘F")
    var searchField: NSSearchField { searchBox.field }
    let collectionView = LibraryCollectionView()
    let tableView = LibraryTableView()
    private(set) var filter: Filter
    private(set) var range: Range = .anyTime
    private(set) var sort: Sort
    private(set) var viewMode: ViewMode
    /// Select mode: clicks add to the selection, and a bar offers batch actions instead of the inspector.
    private(set) var isSelecting = false
    /// Every capture in the store, newest first.
    private(set) var allCount = 0
    private(set) var sections: [(title: String, entries: [CaptureEntry])] = []
    private(set) var rows: [ListRow] = []
    private(set) var visibleCount = 0
    var visibleEntries: [CaptureEntry] { sections.flatMap(\.entries) }
    /// Asks before deleting; tests answer without showing an alert.
    var confirmDeletion: (_ title: String, _ message: String) -> Bool = { CaptureUI.confirm($0, message: $1, confirmTitle: L("Delete")) }
    private var chips: [Filter: LibraryFilterChip] = [:]
    private let countLabel = makeLabel("", size: 13.5, color: Theme.mutedText)
    private let viewToggle = NSSegmentedControl()
    private let selectButton = ENButton(L("Select"), style: .outline)
    private let rangeButton = LibraryMenuButton()
    private let sortButton = LibraryMenuButton()
    private let gridScroll = NSScrollView()
    private let listScroll = NSScrollView()
    /// The list sits in a rounded card, like a table in the design.
    private let listCard = CardView(fill: Theme.surface, border: Theme.surfaceLine, radius: 14)
    private let emptyHolder = NSView()
    private let inspector = LibraryInspector()
    private let inspectorLine = CardView(fill: Theme.surfaceLine, border: nil, radius: 0)
    let batchBar = LibraryBatchBar()
    private var showsEmptyState = false
    private var pinned: Set<UUID> = []
    private var gridWidth: CGFloat = 0
    private var listWidth: CGFloat = 0
    private var columnWidths: [ListColumn: CGFloat] = [:]
    /// The time column shows times under day headers, dates and times otherwise.
    private var timeWidths: (grouped: CGFloat, dated: CGFloat) = (0, 0)
    private var besideInspector: [NSLayoutConstraint] = []
    private var fullWidth: [NSLayoutConstraint] = []
    private var aboveBar: NSLayoutConstraint?
    private var toBottom: NSLayoutConstraint?
    private var updatingSortDescriptors = false
    private var observers: [NSObjectProtocol] = []
    private var baseSections: [(title: String, entries: [CaptureEntry])] = []
    private var baseVersion = -1
    private var baseSort: Sort?
    private var baseLanguage: String?
    private var baseDay: Date?
    private var baseTimeZone: String?
    private var displayedIDs: [UUID] = []
    private var searchOperation: Operation?
    private var searchGeneration = 0
    #if DEBUG
    var isSearchPendingForDiagnostics: Bool { searchOperation != nil }
    #endif

    init(main: LibraryHost) {
        self.main = main
        let defaults = main.settings.defaults
        filter = Filter(rawValue: defaults.string(forKey: DefaultsKey.filter) ?? "") ?? .all
        sort = Sort(rawValue: defaults.string(forKey: DefaultsKey.sort) ?? "") ?? .newest
        viewMode = ViewMode(rawValue: defaults.string(forKey: DefaultsKey.viewMode) ?? "") ?? .grid
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { detach() }

    func detach() {
        // A search finishing later is for a generation that no longer exists.
        searchGeneration += 1
        searchOperation?.cancel()
        searchOperation = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    // MARK: Filtering

    static func matches(_ entry: CaptureEntry, _ filter: Filter, pinned: Set<UUID>) -> Bool {
        switch filter {
        case .all: return true
        // Captures saved before capture kinds were recorded were area captures.
        case .area: return entry.kind == .area || entry.kind == nil
        case .annotated: return entry.isAnnotated
        case .scrolling: return entry.kind == .scrolling
        case .recordings: return entry.isRecording
        case .window: return entry.kind == .window
        case .text: return entry.hasText
        case .qr: return (entry.qrCount ?? 0) > 0
        case .pinned: return pinned.contains(entry.id)
        }
    }

    static func filtered(_ entries: [CaptureEntry], filter: Filter, range: Range, pinned: Set<UUID>, now: Date = Date()) -> [CaptureEntry] {
        entries.filter { range.includes($0.createdAt, now: now) && matches($0, filter, pinned: pinned) }
    }

    /// How many captures of each type the history holds, for the sidebar.
    static func counts(_ entries: [CaptureEntry], pinned: Set<UUID>) -> [Filter: Int] {
        var counts = Dictionary(uniqueKeysWithValues: Filter.types.map { ($0, 0) })
        for entry in entries {
            for filter in Filter.types where matches(entry, filter, pinned: pinned) { counts[filter, default: 0] += 1 }
        }
        return counts
    }

    /// `entries` come newest first, as the history index lists them.
    static func sorted(_ entries: [CaptureEntry], by sort: Sort) -> [CaptureEntry] {
        switch sort {
        case .newest: return entries
        case .oldest: return entries.reversed()
        case .name: return entries.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .size: return entries.sorted { ($0.byteCount ?? 0) > ($1.byteCount ?? 0) }
        // Recordings by length; screenshots after them, newest first.
        case .duration: return entries.enumerated().sorted { a, b in
            let left = a.element.isRecording ? a.element.duration ?? 0 : -1, right = b.element.isRecording ? b.element.duration ?? 0 : -1
            return left != right ? left > right : a.offset < b.offset
        }.map(\.element)
        }
    }

    /// Day sections for the orders by time, otherwise one section without a title.
    static func sections(_ entries: [CaptureEntry], sort: Sort) -> [(title: String, entries: [CaptureEntry])] {
        let ordered = sorted(entries, by: sort)
        if sort.groupsByDay { return groupedByDay(ordered) }
        return ordered.isEmpty ? [] : [("", ordered)]
    }

    static func groupedByDay(_ entries: [CaptureEntry]) -> [(title: String, entries: [CaptureEntry])] {
        // One formatter for every header: making one per day is slow in a long history. Same style as `Format.day`.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: L10n.currentCode)
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        let calendar = Calendar.current
        var result: [(title: String, entries: [CaptureEntry])] = []
        var currentDay: Date?
        for entry in entries {
            let day = calendar.startOfDay(for: entry.createdAt)
            if day != currentDay {
                result.append((formatter.string(from: entry.createdAt), []))
                currentDay = day
            }
            result[result.count - 1].entries.append(entry)
        }
        return result
    }

    /// The list's rows: a header before each titled section, then its captures.
    static func listRows(_ sections: [(title: String, entries: [CaptureEntry])]) -> [ListRow] {
        var rows: [ListRow] = []
        rows.reserveCapacity(sections.reduce(sections.count) { $0 + $1.entries.count })
        for section in sections {
            if !section.title.isEmpty { rows.append(.header(section.title)) }
            rows.append(contentsOf: section.entries.map(ListRow.entry))
        }
        return rows
    }

    /// The duration of a recording ("GIF · 00:06" for a GIF), "Long" for scrolling captures, "QR Code" when a code was found:
    /// the badge of Home's recent captures.
    static func badge(for entry: CaptureEntry) -> Chip? {
        if entry.isRecording {
            let duration = Format.duration(entry.duration ?? 0)
            return Chip(entry.isGIF ? "GIF · " + duration : duration, kind: .hud)
        }
        if entry.kind == .scrolling { return Chip(L("Long"), kind: .hud) }
        if (entry.qrCount ?? 0) > 0 { return Chip(L("QR Code"), kind: .info) }
        return nil
    }

    /// History's label at the top left of a thumbnail: "MP4" or "GIF" for a recording, "Long" for a scrolling capture,
    /// then "QR Code", "Annotated" or "Text" for what was found in or added to a screenshot.
    static func typeBadge(for entry: CaptureEntry) -> String? {
        if entry.isRecording { return entry.mediaBadge }
        if entry.kind == .scrolling { return L("Long") }
        if (entry.qrCount ?? 0) > 0 { return L("QR Code") }
        if entry.isAnnotated { return L("Annotated") }
        if entry.hasText { return L("Text") }
        return nil
    }

    /// A recording's length, at the bottom right of its thumbnail.
    static func durationBadge(for entry: CaptureEntry) -> String? {
        entry.isRecording ? Format.duration(entry.duration ?? 0) : nil
    }

    // MARK: View

    override func loadView() {
        let root = NSView()
        root.identifier = NSUserInterfaceItemIdentifier("main.page.library")
        let margin = MainUI.pageInsets.left
        let title = MainUI.pageTitle(L("History"))
        countLabel.identifier = NSUserInterfaceItemIdentifier("library.count")
        countLabel.font = Theme.digits(13.5)
        let titleRow = NSStackView.horizontal([title, countLabel], spacing: 10)
        titleRow.alignment = .firstBaseline
        searchField.identifier = NSUserInterfaceItemIdentifier("library.search")
        searchField.setAccessibilityLabel(L("Search History"))
        searchField.setAccessibilityHelp(L("Press %@ to search.", "⌘F"))
        searchField.delegate = self
        viewToggle.segmentCount = 2
        viewToggle.trackingMode = .selectOne
        for (segment, symbol, label) in [(0, "square.grid.2x2", L("Grid View")), (1, "list.bullet", L("List View"))] {
            viewToggle.setImage(NSImage.symbol(symbol, size: 13, label: label), forSegment: segment)
            viewToggle.setToolTip(label, forSegment: segment)
            viewToggle.setWidth(32, forSegment: segment)
        }
        viewToggle.target = self
        viewToggle.action = #selector(chooseViewMode)
        viewToggle.identifier = NSUserInterfaceItemIdentifier("library.viewMode")
        viewToggle.setAccessibilityLabel(L("View"))
        selectButton.target = self
        selectButton.action = #selector(toggleSelecting)
        selectButton.identifier = NSUserInterfaceItemIdentifier("library.select")
        let importButton = ENButton(L("Import…"), style: .outline, target: self, action: #selector(importProject))
        importButton.identifier = NSUserInterfaceItemIdentifier("library.import")
        let header = NSStackView.horizontal([titleRow, Spacer(), importButton, selectButton, viewToggle], spacing: 10)

        var chipViews: [NSView] = []
        for filter in Filter.chips {
            let chip = LibraryFilterChip(title: filter.title, target: self, action: #selector(chooseFilter(_:)))
            chip.identifier = NSUserInterfaceItemIdentifier("library.filter." + filter.rawValue)
            chips[filter] = chip
            chipViews.append(chip)
        }
        rangeButton.identifier = NSUserInterfaceItemIdentifier("library.range")
        rangeButton.setAccessibilityLabel(L("Date Range"))
        rangeButton.menuProvider = { [weak self] in self?.rangeMenu() }
        sortButton.identifier = NSUserInterfaceItemIdentifier("library.sort")
        sortButton.setAccessibilityLabel(L("Sort"))
        sortButton.menuProvider = { [weak self] in self?.sortMenu() }
        let filters = LibraryChipFlow()
        filters.items = chipViews
        filters.trailingItems = [rangeButton, sortButton]

        configureGrid()
        configureList()
        emptyHolder.translatesAutoresizingMaskIntoConstraints = false
        let body = NSView()
        listCard.layer?.masksToBounds = true
        listCard.addSubview(listScroll)
        listScroll.pinEdges(to: listCard, insets: NSEdgeInsets(top: 1, left: 1, bottom: 1, right: 1))
        for view in [gridScroll, listCard, emptyHolder] as [NSView] {
            body.addSubview(view)
            // The list card and the empty state line up with the page margin; the grid's sections inset themselves.
            view.pinEdges(to: body, insets: view === gridScroll ? NSEdgeInsets()
                          : NSEdgeInsets(top: 6, left: margin, bottom: MainUI.pageInsets.bottom, right: margin))
        }

        batchBar.selectAllButton.target = self; batchBar.selectAllButton.action = #selector(toggleSelectAll)
        batchBar.copyButton.target = self; batchBar.copyButton.action = #selector(copySelection)
        batchBar.exportButton.target = self; batchBar.exportButton.action = #selector(exportSelection)
        batchBar.deleteButton.target = self; batchBar.deleteButton.action = #selector(deleteSelection)

        // The title, search, filters, grid and list share the page margin of Home, Tutorials and Pins.
        let headerArea = NSStackView.vertical([header], spacing: 0)
        headerArea.edgeInsets = NSEdgeInsets(top: MainUI.pageInsets.top, left: margin, bottom: 16, right: margin)
        let headerLine = CardView(fill: Theme.surfaceLine, border: nil, radius: 0)
        let filterArea = NSStackView.vertical([searchBox, filters], spacing: 14)
        filterArea.edgeInsets = NSEdgeInsets(top: 18, left: margin, bottom: 8, right: margin)
        inspector.controller = self
        for view in [headerArea, headerLine, filterArea, body, inspectorLine, inspector, batchBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            headerArea.topAnchor.constraint(equalTo: root.topAnchor),
            headerArea.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            headerArea.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.widthAnchor.constraint(equalTo: headerArea.widthAnchor, constant: -2 * margin),
            headerLine.topAnchor.constraint(equalTo: headerArea.bottomAnchor),
            headerLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            headerLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            headerLine.heightAnchor.constraint(equalToConstant: 1),
            inspector.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            inspector.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            inspector.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            inspector.widthAnchor.constraint(equalToConstant: 300),
            inspectorLine.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            inspectorLine.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            inspectorLine.trailingAnchor.constraint(equalTo: inspector.leadingAnchor),
            inspectorLine.widthAnchor.constraint(equalToConstant: 1),
            filterArea.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            filterArea.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            searchBox.widthAnchor.constraint(equalTo: filterArea.widthAnchor, constant: -2 * margin),
            filters.widthAnchor.constraint(equalTo: filterArea.widthAnchor, constant: -2 * margin),
            body.topAnchor.constraint(equalTo: filterArea.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            batchBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            batchBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            batchBar.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        // In select mode the inspector gives way to the batch bar and the captures take the whole width.
        besideInspector = [filterArea.trailingAnchor.constraint(equalTo: inspectorLine.leadingAnchor),
                           body.trailingAnchor.constraint(equalTo: inspectorLine.leadingAnchor)]
        fullWidth = [filterArea.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                     body.trailingAnchor.constraint(equalTo: root.trailingAnchor)]
        aboveBar = body.bottomAnchor.constraint(equalTo: batchBar.topAnchor)
        toBottom = body.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        view = root
        applySelectingLayout()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .captureIndexChanged, object: main.index, queue: .main) { [weak self] _ in self?.reloadIfVisible() })
        observers.append(center.addObserver(forName: .pinsChanged, object: nil, queue: .main) { [weak self] _ in self?.reloadIfVisible() })
        reload()
    }

    private func configureGrid() {
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 14
        layout.minimumLineSpacing = 16
        layout.sectionInset = NSEdgeInsets(top: 4, left: MainUI.pageInsets.left, bottom: 18, right: MainUI.pageInsets.right)
        layout.headerReferenceSize = NSSize(width: 0, height: LibrarySectionHeader.height)
        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(LibraryItem.self, forItemWithIdentifier: LibraryItem.identifier)
        collectionView.register(LibrarySectionHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                                withIdentifier: LibrarySectionHeader.identifier)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.setDraggingSourceOperationMask(.copy, forLocal: false)
        collectionView.identifier = NSUserInterfaceItemIdentifier("library.grid")
        collectionView.setAccessibilityLabel(L("Captures"))
        collectionView.onDelete = { [weak self] in self?.deleteSelection() }
        collectionView.onOpen = { [weak self] in self?.openSelection() }
        collectionView.onQuickLook = { [weak self] in self?.toggleQuickLook() }
        collectionView.onEscape = { [weak self] in self?.endSelecting() ?? false }
        collectionView.onSelectAll = { [weak self] in self?.selectionChanged() }
        collectionView.menuProvider = { [weak self] in
            guard let self else { return nil }
            let ids = self.selectedIDs
            return ids.isEmpty ? nil : self.contextMenu(for: ids)
        }
        gridScroll.documentView = collectionView
        gridScroll.hasVerticalScroller = true
        gridScroll.autohidesScrollers = true
        gridScroll.drawsBackground = false
    }

    private func configureList() {
        tableView.style = .plain
        tableView.headerView = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: LibraryHeaderCell.height))
        tableView.rowHeight = LibraryNameCell.rowHeight
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = false
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.floatsGroupRows = true
        tableView.backgroundColor = .clear
        tableView.gridStyleMask = []
        let headerFont = LibraryHeaderCell.font
        for column in ListColumn.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.headerCell = LibraryHeaderCell(column: column)
            tableColumn.title = column.title
            switch column {
            case .name: tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
            case .file, .time: tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: false)
            case .type, .size: break
            }
            // Wide enough for every value and the title with its sort arrow, so nothing is cut off.
            let titleWidth = Self.textWidth(column.title, headerFont) + 28
            switch column {
            case .name: columnWidths[column] = max(titleWidth + LibraryNameCell.inset, 220)
            case .time: timeWidths = (max(titleWidth, Self.timeWidth(dated: false) + LibraryTextCell.padding),
                                      max(titleWidth, Self.timeWidth(dated: true) + LibraryTextCell.padding))
            default: columnWidths[column] = max(titleWidth, Self.contentWidth(column) + LibraryTextCell.padding)
            }
            tableColumn.minWidth = column == .name ? 120 : 40
            tableColumn.width = columnWidths[column] ?? 100
            tableView.addTableColumn(tableColumn)
        }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(openClickedRow)
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)
        tableView.identifier = NSUserInterfaceItemIdentifier("library.list")
        tableView.setAccessibilityLabel(L("Captures"))
        tableView.isSelectableRow = { [weak self] row in self?.listEntry(row) != nil }
        tableView.onDelete = { [weak self] in self?.deleteSelection() }
        tableView.onOpen = { [weak self] in self?.openSelection() }
        tableView.onQuickLook = { [weak self] in self?.toggleQuickLook() }
        tableView.onEscape = { [weak self] in self?.endSelecting() ?? false }
        tableView.menuProvider = { [weak self] in
            guard let self else { return nil }
            let ids = self.selectedIDs
            return ids.isEmpty ? nil : self.contextMenu(for: ids)
        }
        listScroll.documentView = tableView
        listScroll.hasVerticalScroller = true
        listScroll.hasHorizontalScroller = false
        listScroll.autohidesScrollers = true
        listScroll.drawsBackground = false
    }

    static func textWidth(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// The widest value a column shows, measured on samples rather than on every capture.
    private static func contentWidth(_ column: ListColumn) -> CGFloat {
        let font = LibraryTextCell.font(for: column)
        switch column {
        case .name, .time: return 0
        case .type: return [CaptureKind.area, .window, .fullscreen, .scrolling, .imported, .recording].map { textWidth($0.title, font) }.max() ?? 0
        case .size: return textWidth(Format.pixels(88_888, 88_888), font)
        case .file: return max(textWidth(Format.bytes(999_900_000), font), textWidth(Format.bytes(999_900), font))
        }
    }

    /// The widest time (under day headers) or date and time (otherwise) the list shows.
    private static func timeWidth(dated: Bool) -> CGFloat {
        let font = LibraryTextCell.font(for: .time), now = Date(), calendar = Calendar.current
        var samples = [now, now.addingTimeInterval(-86_400), now.addingTimeInterval(-3 * 86_400)]
        for month in [5, 9, 12] {
            if let date = calendar.date(from: DateComponents(year: 2026, month: month, day: 28, hour: 22, minute: 58)) { samples.append(date) }
        }
        return samples.map { textWidth(dated ? Format.dateTime($0) : Format.time($0), font) }.max() ?? 0
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let grid = gridScroll.contentSize.width
        if abs(grid - gridWidth) > 0.5 {
            gridWidth = grid
            collectionView.collectionViewLayout?.invalidateLayout()
        }
        let list = listScroll.contentSize.width
        if abs(list - listWidth) > 0.5 {
            listWidth = list
            layoutColumns()
        }
    }

    /// Hides the least important columns that don't fit, and gives the name the remaining width.
    private func layoutColumns() {
        let available = floor(listScroll.contentSize.width)
        guard available > 0 else { return }
        var visible = ListColumn.allCases
        func needed() -> CGFloat { visible.reduce(0) { $0 + (columnWidths[$1] ?? 0) } }
        for column in [ListColumn.file, .size, .type] where needed() > available { visible.removeAll { $0 == column } }
        for column in ListColumn.allCases {
            guard let tableColumn = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(column.rawValue)) else { continue }
            tableColumn.isHidden = !visible.contains(column)
            if column == .name {
                tableColumn.width = max(tableColumn.minWidth, available - needed() + (columnWidths[.name] ?? 0))
            }
        }
    }

    private func reloadIfVisible() { if view.superview != nil { reload() } }

    // MARK: Data

    /// The selected captures, in the order shown.
    var selectedEntries: [CaptureEntry] {
        switch viewMode {
        case .grid: return collectionView.selectionIndexPaths.sorted().compactMap { entry(at: $0) }
        case .list: return tableView.selectedRowIndexes.compactMap { listEntry($0) }
        }
    }

    var selectedIDs: [UUID] { selectedEntries.map(\.id) }

    private func entry(at indexPath: IndexPath) -> CaptureEntry? {
        guard sections.indices.contains(indexPath.section), sections[indexPath.section].entries.indices.contains(indexPath.item) else { return nil }
        return sections[indexPath.section].entries[indexPath.item]
    }

    private func listEntry(_ row: Int) -> CaptureEntry? { rows.indices.contains(row) ? rows[row].entry : nil }

    func setQuery(_ query: String) {
        _ = view
        searchField.stringValue = query
        reload()
    }

    func setFilter(_ filter: Filter) {
        _ = view
        self.filter = filter
        main.settings.defaults.set(filter.rawValue, forKey: DefaultsKey.filter)
        reload()
    }

    func setRange(_ range: Range) {
        _ = view
        self.range = range
        reload()
    }

    func setSort(_ sort: Sort) {
        _ = view
        guard sort != self.sort else { syncSortDescriptors(); return }
        self.sort = sort
        main.settings.defaults.set(sort.rawValue, forKey: DefaultsKey.sort)
        reload()
    }

    /// Switches between the grid and the list, keeping the selection and the keyboard focus.
    func setViewMode(_ mode: ViewMode) {
        _ = view
        guard mode != viewMode else { return }
        let keep = Set(selectedIDs)
        let hadFocus = view.window?.firstResponder === activeView
        viewMode = mode
        main.settings.defaults.set(mode.rawValue, forKey: DefaultsKey.viewMode)
        updateControls()
        updateVisibility()
        view.layoutSubtreeIfNeeded()
        reloadActiveView(keeping: keep)
        scrollToSelection()
        if hadFocus { view.window?.makeFirstResponder(activeView) }
    }

    private var activeView: NSView { viewMode == .grid ? collectionView : tableView }

    /// Starts or ends select mode. Starting clears the selection, so captures are picked one by one.
    func setSelecting(_ selecting: Bool) {
        _ = view
        guard selecting != isSelecting else { return }
        isSelecting = selecting
        collectionView.togglesOnClick = selecting
        tableView.togglesOnClick = selecting
        if selecting {
            applySelection([])
        } else if selectedEntries.isEmpty, let first = sections.first?.entries.first {
            // Outside select mode a capture is always selected for the inspector.
            applySelection([first.id])
        }
        for item in collectionView.visibleItems() { (item as? LibraryItem)?.showsCheckMark = selecting }
        tableView.enumerateAvailableRowViews { rowView, _ in (rowView.view(atColumn: 0) as? LibraryNameCell)?.showsCheckMark = selecting }
        updateControls()
        applySelectingLayout()
        selectionChanged()
    }

    /// Esc leaves select mode; returns false when there was nothing to end.
    private func endSelecting() -> Bool {
        guard isSelecting else { return false }
        setSelecting(false)
        return true
    }

    private func applySelectingLayout() {
        inspector.isHidden = isSelecting
        inspectorLine.isHidden = isSelecting
        batchBar.isHidden = !isSelecting
        NSLayoutConstraint.deactivate(isSelecting ? besideInspector : fullWidth)
        NSLayoutConstraint.activate(isSelecting ? fullWidth : besideInspector)
        // Deactivate before activating: both at once would pin the body's bottom to two places.
        if isSelecting { toBottom?.isActive = false; aboveBar?.isActive = true } else { aboveBar?.isActive = false; toBottom?.isActive = true }
        view.window?.recalculateKeyViewLoop()
    }

    /// Selects these captures (those that are showing) in the current view.
    func setSelection(_ ids: Set<UUID>) {
        _ = view
        applySelection(ids)
        scrollToSelection()
        selectionChanged()
    }

    func selectAllCaptures() {
        _ = view
        // Both views report the change themselves.
        switch viewMode {
        case .grid: collectionView.selectAll(nil)
        case .list: tableView.selectAll(nil)
        }
    }

    func deselectAllCaptures() {
        _ = view
        applySelection([])
        selectionChanged()
    }

    func reload() {
        searchGeneration += 1
        searchOperation?.cancel()
        searchOperation = nil
        reload(matching: nil)
    }

    private func reload(matching searchResults: [CaptureEntry]?) {
        _ = view
        let keep = Set(selectedIDs)
        let oldPinned = pinned
        pinned = PinManager.shared.pinnedDocumentIDs
        // Cached: searching filters in memory instead of reading every capture's metadata per keystroke.
        let all = main.index.entries()
        allCount = all.count
        let day = Calendar.current.startOfDay(for: Date())
        let timeZone = TimeZone.current.identifier
        let baseChanged = baseVersion != main.index.version || baseSort != sort || baseLanguage != L10n.currentCode
            || baseDay != day || baseTimeZone != timeZone
        if baseChanged {
            baseSections = Self.sections(all, sort: sort)
            baseVersion = main.index.version
            baseSort = sort
            baseLanguage = L10n.currentCode
            baseDay = day
            baseTimeZone = timeZone
        }
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let next: [(title: String, entries: [CaptureEntry])]
        if query.isEmpty && filter == .all && range == .anyTime { next = baseSections }
        else {
            let matching = searchResults ?? (query.isEmpty ? all : main.index.entries(matching: query))
            let wanted = Set(Self.filtered(matching, filter: filter, range: range, pinned: pinned).map(\.id))
            next = baseSections.compactMap { section in
                let entries = section.entries.filter { wanted.contains($0.id) }
                return entries.isEmpty ? nil : (section.title, entries)
            }
        }
        let ids = next.flatMap { $0.entries.map(\.id) }
        // Most typed prefixes keep exactly the same rows. Preserve their views, thumbnails and selection.
        if !baseChanged && pinned == oldPinned && ids == displayedIDs && (isSelecting || !keep.isEmpty || ids.isEmpty) {
            updateControls()
            updateEmptyState(query: query)
            return
        }
        sections = next
        displayedIDs = ids
        rows = Self.listRows(sections)
        visibleCount = sections.reduce(0) { $0 + $1.entries.count }
        let timeWidth = sort.groupsByDay ? timeWidths.grouped : timeWidths.dated
        if columnWidths[.time] != timeWidth {
            columnWidths[.time] = timeWidth
            tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(ListColumn.time.rawValue))?.width = timeWidth
            layoutColumns()
        }
        updateControls()
        updateEmptyState(query: query)
        reloadActiveView(keeping: keep)
    }

    /// Only the view that shows is reloaded; the other one is when it is switched to.
    private func reloadActiveView(keeping keep: Set<UUID>) {
        switch viewMode {
        case .grid: collectionView.reloadData()
        case .list: tableView.reloadData()
        }
        var ids = keep
        // Outside select mode a capture is always selected for the inspector.
        if !isSelecting, !showsSelection(of: keep), let first = sections.first?.entries.first { ids = [first.id] }
        applySelection(ids)
        selectionChanged()
    }

    private func showsSelection(of ids: Set<UUID>) -> Bool {
        !ids.isEmpty && sections.contains { $0.entries.contains { ids.contains($0.id) } }
    }

    private func applySelection(_ ids: Set<UUID>) {
        switch viewMode {
        case .grid:
            var paths = Set<IndexPath>()
            if !ids.isEmpty {
                for (sectionIndex, section) in sections.enumerated() {
                    for (itemIndex, entry) in section.entries.enumerated() where ids.contains(entry.id) {
                        paths.insert(IndexPath(item: itemIndex, section: sectionIndex))
                    }
                }
            }
            collectionView.selectionIndexPaths = paths
        case .list:
            var indexes = IndexSet()
            if !ids.isEmpty {
                for (index, row) in rows.enumerated() where row.entry.map({ ids.contains($0.id) }) == true { indexes.insert(index) }
            }
            tableView.selectRowIndexes(indexes, byExtendingSelection: false)
        }
    }

    private func scrollToSelection() {
        switch viewMode {
        case .grid:
            if let first = collectionView.selectionIndexPaths.min() { collectionView.scrollToItems(at: [first], scrollPosition: .nearestHorizontalEdge) }
        case .list:
            if let first = tableView.selectedRowIndexes.first { tableView.scrollRowToVisible(first) }
        }
    }

    private func updateControls() {
        for (chipFilter, chip) in chips { chip.isChosen = chipFilter == filter }
        rangeButton.title = range.title
        sortButton.title = sort.title
        viewToggle.selectedSegment = viewMode == .grid ? 0 : 1
        countLabel.stringValue = allCount == 1 ? L("1 capture") : L("%d captures", allCount)
        countLabel.isHidden = allCount == 0
        selectButton.title = isSelecting ? L("Done") : L("Select")
        selectButton.style = isSelecting ? .primary : .outline
        syncSortDescriptors()
    }

    private func updateEmptyState(query: String) {
        emptyHolder.subviews.forEach { $0.removeFromSuperview() }
        let empty: EmptyStateView?
        if main.index.isLoading {
            empty = EmptyStateView(symbol: "clock", title: L("Loading…"), message: "", framed: true)
        } else if let error = main.index.loadError {
            empty = EmptyStateView(symbol: "exclamationmark.triangle", title: L("History"), message: error.localizedDescription,
                                      actionTitle: L("Try Again"), target: self, action: #selector(retryLoadingHistory), framed: true)
        } else if allCount == 0 {
            empty = EmptyStateView(symbol: "viewfinder", title: L("No captures yet"),
                                      message: L("Press %@ to take your first one. Captures are saved here automatically and can be searched by the text in them.",
                                                 main.hotKeys.shortcut(for: .captureArea)?.displayString ?? "⌥Z"),
                                      actionTitle: L("Capture Now"), target: self, action: #selector(captureNow), framed: true)
        } else if sections.isEmpty {
            empty = EmptyStateView(symbol: "magnifyingglass", title: L("No matching captures"),
                                      message: query.isEmpty ? L("Nothing matches these filters.") : L("Nothing matches “%@”. Try another word or clear the filters.", query),
                                      actionTitle: L("Clear Search and Filters"), target: self, action: #selector(clearFilters), framed: true)
        } else {
            empty = nil
        }
        showsEmptyState = empty != nil
        updateVisibility()
        if let empty {
            empty.identifier = NSUserInterfaceItemIdentifier(main.index.isLoading ? "library.loading" : "library.empty")
            emptyHolder.addSubview(empty)
            empty.pinEdges(to: emptyHolder)
        }
    }

    @objc private func retryLoadingHistory() { main.index.invalidate(); reload() }

    private func updateVisibility() {
        let gridHidden = showsEmptyState || viewMode != .grid, listHidden = showsEmptyState || viewMode != .list
        guard emptyHolder.isHidden == showsEmptyState || gridScroll.isHidden != gridHidden || listCard.isHidden != listHidden else { return }
        emptyHolder.isHidden = !showsEmptyState
        gridScroll.isHidden = gridHidden
        listCard.isHidden = listHidden
        // Showing and hiding views doesn't update the Tab order by itself.
        view.window?.recalculateKeyViewLoop()
    }

    private func selectionChanged() {
        let selected = selectedEntries
        if isSelecting {
            batchBar.update(selected: selected.count, total: visibleCount)
        } else if selected.count > 1 {
            inspector.showMultiple(selected.count)
        } else if let entry = selected.first {
            inspector.show(entry, store: store, pinned: pinned.contains(entry.id))
        } else {
            inspector.showNothing()
        }
        if viewMode == .list {
            tableView.enumerateAvailableRowViews { rowView, _ in (rowView.view(atColumn: 0) as? LibraryNameCell)?.isChecked = rowView.isSelected }
        }
        // Quick Look follows the selection.
        if isShowingQuickLook, let panel = QLPreviewPanel.shared(), (panel.currentController as AnyObject?) === self { panel.reloadData() }
    }

    // MARK: Quick Look

    /// Space opened Quick Look on the selection, and it hasn't closed since.
    private(set) var isShowingQuickLook = false

    /// Space shows the selected captures in Quick Look, and closes it again. While it shows, the arrow keys still move
    /// the selection, and it shows the captures selected.
    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if isShowingQuickLook, panel.isVisible { panel.orderOut(nil); return }
        guard !selectedIDs.isEmpty else { NSSound.beep(); return }
        isShowingQuickLook = true
        if (panel.currentController as AnyObject?) === self { panel.reloadData() }
        panel.makeKeyAndOrderFront(nil)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { isShowingQuickLook }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
        isShowingQuickLook = false
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { isShowingQuickLook ? selectedEntries.count : 0 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let entries = selectedEntries
        guard isShowingQuickLook, entries.indices.contains(index) else { return nil }
        return QuickLookItem(url: store.fileURL(entries[index].id), title: entries[index].title)
    }

    /// Keys Quick Look leaves alone: the arrows move History's selection under it; Space closes it, as Finder's does.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        switch event.keyCode {
        case 123, 124, 125, 126:
            (viewMode == .grid ? collectionView as NSView : tableView).keyDown(with: event)
            return true
        case 49:
            panel.orderOut(nil)
            return true
        default:
            return false
        }
    }

    /// Quick Look grows out of the capture's thumbnail, or its row in the list.
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect {
        guard let url = item?.previewItemURL, let entry = selectedEntries.first(where: { store.fileURL($0.id) == url }), let window = view.window else { return .zero }
        let source: (view: NSView, rect: NSRect)?
        switch viewMode {
        case .grid:
            let path = collectionView.selectionIndexPaths.first { self.entry(at: $0)?.id == entry.id }
            source = path.flatMap { collectionView.item(at: $0) as? LibraryItem }.map { ($0.thumbnailView, $0.thumbnailView.bounds) }
        case .list:
            let row = rows.firstIndex { $0.entry?.id == entry.id }
            source = row.map { (tableView as NSView, tableView.rect(ofRow: $0)) }
        }
        guard let source, source.view.visibleRect.intersects(source.rect) else { return .zero }
        return window.convertToScreen(source.view.convert(source.rect, to: nil))
    }

    // MARK: Copy

    /// Edit › Copy (⌘C): the selected capture's image, or several as files.
    @objc func copy(_ sender: Any?) {
        guard !selectedIDs.isEmpty else { NSSound.beep(); return }
        copySelection()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copy(_:) as (Any?) -> Void) { return !selectedIDs.isEmpty }
        return true
    }

    // MARK: Grid

    func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].entries.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: LibraryItem.identifier, for: indexPath)
        if let item = item as? LibraryItem, let entry = entry(at: indexPath) {
            item.configure(entry, pinned: pinned.contains(entry.id), dated: !sort.groupsByDay)
            item.showsCheckMark = isSelecting
            item.onOpen = { [weak self] in
                guard let self, !self.isSelecting else { return }
                self.open(entry.id)
            }
            item.onCopy = { [weak self] in self?.copy(entry.id) }
            item.onPin = { [weak self] in self?.pin(entry.id) }
            item.onQuickLook = { [weak self] in
                guard let self, !self.isSelecting else { return }
                self.setSelection([entry.id])
                self.toggleQuickLook()
            }
            // Thumbnails decode in the background; a reused cell only accepts the image it asked for.
            item.thumbnailLoad = ThumbnailLoader.shared.load(store.thumbnailURL(entry.id), version: entry.updatedAt) { [weak item] image in
                guard let item, item.entryID == entry.id else { return }
                item.setThumbnail(image)
            }
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        let header = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: LibrarySectionHeader.identifier, for: indexPath)
        if let header = header as? LibrarySectionHeader {
            let section = sections.indices.contains(indexPath.section) ? sections[indexPath.section] : (title: "", entries: [])
            header.show(section.title, count: section.entries.count)
        }
        return header
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        referenceSizeForHeaderInSection section: Int) -> NSSize {
        // Orders other than by time are one untitled section.
        NSSize(width: 0, height: sections.indices.contains(section) && !sections[section].title.isEmpty ? LibrarySectionHeader.height : 8)
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> NSSize {
        // As many columns of at least 150 pt as fit, but two beside the inspector even in the smallest window; 4:3 thumbnails.
        let spacing: CGFloat = 14, minWidth: CGFloat = 150, narrowWidth: CGFloat = 100
        let width = max(narrowWidth, (collectionView.enclosingScrollView?.contentSize.width ?? collectionView.bounds.width) - MainUI.pageInsets.left - MainUI.pageInsets.right)
        let columns = max(width >= 2 * narrowWidth + spacing ? 2 : 1, Int((width + spacing) / (minWidth + spacing)))
        let itemWidth = floor((width - CGFloat(columns - 1) * spacing) / CGFloat(columns)) - 1
        return NSSize(width: itemWidth, height: LibraryItem.height(forWidth: itemWidth))
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }
    /// Drags deliver a copy named with the file name template, like the quick overlay, not "image.png".
    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        entry(at: indexPath).map { QuickDrag.pasteboardWriter(for: $0.id, store: store, settings: main.settings) }
    }

    // MARK: List

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows.indices.contains(row) && rows[row].entry == nil }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        listEntry(row) == nil ? LibraryGroupCell.rowHeight : LibraryNameCell.rowHeight
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView.makeView(withIdentifier: LibraryRowView.identifier, owner: nil) as? LibraryRowView ?? LibraryRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .header(let title):
            let cell = tableView.makeView(withIdentifier: LibraryGroupCell.identifier, owner: nil) as? LibraryGroupCell ?? LibraryGroupCell()
            cell.label.stringValue = title
            return cell
        case .entry(let entry):
            guard let identifier = tableColumn?.identifier.rawValue, let column = ListColumn(rawValue: identifier) else { return nil }
            guard column != .name else {
                let cell = tableView.makeView(withIdentifier: LibraryNameCell.identifier, owner: nil) as? LibraryNameCell ?? LibraryNameCell()
                cell.configure(entry, pinned: pinned.contains(entry.id))
                cell.showsCheckMark = isSelecting
                cell.isChecked = tableView.isRowSelected(row)
                // The list displays 48 pt thumbnails. Keep Retina pixels without retaining grid-size images per row.
                cell.thumbnailLoad = ThumbnailLoader.shared.load(store.thumbnailURL(entry.id), version: entry.updatedAt, maxPixelSize: 96) { [weak cell] image in
                    guard let cell, cell.entryID == entry.id else { return }
                    cell.thumb.image = image
                }
                return cell
            }
            let cell = tableView.makeView(withIdentifier: LibraryTextCell.identifier, owner: nil) as? LibraryTextCell ?? LibraryTextCell()
            cell.show(value(of: column, for: entry), column: column)
            return cell
        }
    }

    private func value(of column: ListColumn, for entry: CaptureEntry) -> String {
        switch column {
        case .name: return entry.title
        case .type: return (entry.kind ?? .area).title
        case .size: return Format.pixels(entry.pixelWidth, entry.pixelHeight)
        case .file: return entry.byteCount.map(Format.bytes) ?? "–"
        // Under a day header the time is enough.
        case .time: return sort.groupsByDay ? Format.time(entry.createdAt) : Format.dateTime(entry.createdAt)
        }
    }

    /// Day headers can't be selected; clicking one keeps the selection.
    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet {
        let entries = proposedSelectionIndexes.filteredIndexSet { listEntry($0) != nil }
        return entries.isEmpty && !proposedSelectionIndexes.isEmpty ? tableView.selectedRowIndexes : entries
    }

    func tableViewSelectionDidChange(_ notification: Notification) { selectionChanged() }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        listEntry(row).map { QuickDrag.pasteboardWriter(for: $0.id, store: store, settings: main.settings) }
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        tableColumn?.identifier.rawValue == ListColumn.name.rawValue ? listEntry(row)?.title : nil
    }

    /// Column headers sort like the Sort menu: by name, by file size, or by time either way.
    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !updatingSortDescriptors, let descriptor = tableView.sortDescriptors.first else { return }
        switch descriptor.key {
        case ListColumn.name.rawValue?: setSort(.name)
        case ListColumn.file.rawValue?: setSort(.size)
        case ListColumn.time.rawValue?: setSort(descriptor.ascending ? .oldest : .newest)
        default: syncSortDescriptors()
        }
    }

    private func syncSortDescriptors() {
        let descriptor: NSSortDescriptor
        switch sort {
        // No column shows the duration.
        case .duration:
            guard !tableView.sortDescriptors.isEmpty else { return }
            updatingSortDescriptors = true
            tableView.sortDescriptors = []
            updatingSortDescriptors = false
            return
        case .newest: descriptor = NSSortDescriptor(key: ListColumn.time.rawValue, ascending: false)
        case .oldest: descriptor = NSSortDescriptor(key: ListColumn.time.rawValue, ascending: true)
        case .name: descriptor = NSSortDescriptor(key: ListColumn.name.rawValue, ascending: true)
        case .size: descriptor = NSSortDescriptor(key: ListColumn.file.rawValue, ascending: false)
        }
        guard tableView.sortDescriptors != [descriptor] else { return }
        updatingSortDescriptors = true
        tableView.sortDescriptors = [descriptor]
        updatingSortDescriptors = false
    }

    @objc private func openClickedRow() {
        guard !isSelecting, let entry = listEntry(tableView.clickedRow) else { return }
        open(entry.id)
    }

    // MARK: Inspector

    func rename(_ id: UUID, to title: String) {
        do { try store.rename(id, to: title) } catch { CaptureUI.show(error) }
    }

    // MARK: Actions

    private func withDocument(_ id: UUID, _ body: @escaping (CaptureDocument) throws -> Void) {
        store.load(id) { result in
            do { try body(result.get()) } catch { CaptureUI.show(error) }
        }
    }

    /// A screenshot opens in the editor, a recording in the video editor.
    func open(_ id: UUID) { CaptureActions.open(id, store: store) }
    func openSelection() { if let id = selectedIDs.first { open(id) } }

    func copy(_ id: UUID) {
        // The history PNG is the rendering: copied as is, read off the main thread for a large capture.
        let entry = store.entry(id)
        if entry?.isRecording == true { RecordingActions.copyReporting(id, store: store, settings: main.settings); return }
        CaptureActions.copy(id, store: store) { error in
            if let error { CaptureUI.show(error); return }
            Toast.showCopied(entry.map { Format.pixels($0.pixelWidth, $0.pixelHeight) })
        }
    }

    /// Copies files named with the file name template. Copying many or large PNGs takes a while, so the
    /// copies are made in the background and the clipboard is filled when they are ready.
    func copyAsFiles(_ ids: [UUID], completion: (() -> Void)? = nil) {
        guard !ids.isEmpty else { return }
        let store = self.store, settings = main.settings
        let clipboard = ClipboardRequest()
        func next(_ index: Int, urls: [NSURL]) {
            guard clipboard.isCurrent else { completion?(); return }
            guard index < ids.count else {
                do {
                    try clipboard.perform {
                        NSPasteboard.general.clearContents()
                        guard NSPasteboard.general.writeObjects(urls) else { throw CaptureError.imageUnavailable }
                    }
                    Toast.show(ids.count == 1 ? L("Copied as a file") : L("Copied %d files", ids.count), symbol: "doc.on.doc")
                } catch { CaptureUI.show(error) }
                completion?(); return
            }
            let id = ids[index]
            guard let entry = store.entry(id) else { CaptureUI.show(CocoaError(.fileNoSuchFile)); completion?(); return }
            let base = RecordingActions.baseName(entry, settings: settings)
            let prepared: (Result<(url: URL, temporary: Bool), Error>) -> Void = { result in
                switch result {
                case .failure(let error): CaptureUI.show(error); completion?()
                case .success(let file):
                    CaptureWork.run(pixels: 0, title: L("Preparing screenshot…"), background: true, {
                        defer { if file.temporary { try? FileManager.default.removeItem(at: file.url) } }
                        return Result { () throws -> URL in
                            guard let copy = QuickDrag.namedCopy(of: file.url, for: id, base: base, extension: file.url.pathExtension)
                            else { throw CaptureError.imageUnavailable }
                            return copy
                        }
                    }) { copied in
                        switch copied {
                        case .success(let url): next(index + 1, urls: urls + [url as NSURL])
                        case .failure(let error): CaptureUI.show(error); completion?()
                        }
                    }
                }
            }
            if entry.isRecording { RecordingActions.prepareFile(for: id, store: store, completion: prepared) }
            else { prepared(.success((store.imageURL(id), false))) }
        }
        next(0, urls: [])
    }

    func pin(_ id: UUID) {
        withDocument(id) { CaptureActions.pin($0) { error in if let error { CaptureUI.show(error) } } }
    }
    func exportImage(_ id: UUID) {
        let settings = main.settings
        withDocument(id) { try CaptureActions.exportImage($0, settings: settings) }
    }
    func exportProject(_ id: UUID) { withDocument(id) { try CaptureActions.exportProject($0) } }
    func reveal(_ id: UUID) { CaptureActions.revealInFinder(id, store: store) }
    func saveRecordingAs(_ id: UUID) { RecordingActions.saveAs(id, store: store, settings: main.settings) }

    func copyText(_ id: UUID) {
        if CaptureActions.copyText(id, store: store) { Toast.show(L("Text copied"), symbol: "text.quote") }
    }

    /// Asks for a folder, then exports the captures there in the format chosen in Settings.
    func exportImages(_ entries: [CaptureEntry]) {
        guard !entries.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Export")
        panel.message = L("Choose a folder for the exported images.")
        if FileManager.default.fileExists(atPath: main.settings.saveFolder.path) { panel.directoryURL = main.settings.saveFolder }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        export(entries, to: folder)
    }

    /// Writes the captures' images into `folder` in the background, named with the file name template.
    func export(_ entries: [CaptureEntry], to folder: URL, completion: ((Result<[URL], Error>) -> Void)? = nil) {
        let format = main.settings.imageFormat, template = main.settings.filenameTemplate
        let recordingTemplate = main.settings.recordingFilenameTemplate, compression = main.settings.imageCompression
        let sRGB = main.settings.convertsToSRGB
        // The template's {counter}: the images take the next numbers, in order.
        let firstCounter = FileNaming.usesCounter(template) ? main.settings.nextFileCounter : nil
        if let firstCounter { main.settings.nextFileCounter = firstCounter + entries.filter { !$0.isRecording }.count }
        // Read now: the steps below run later, when the main window may be gone.
        let store = self.store
        let finished = MediaWork.begin()
        var jobs = entries.map { (url: store.fileURL($0.id), entry: $0) }
        var temporary: [URL] = []
        let recordingIndices = entries.indices.filter { entries[$0].isRecording }
        var preparationError: Error?
        func write() {
            if let preparationError {
                temporary.forEach { try? FileManager.default.removeItem(at: $0) }
                CaptureUI.show(preparationError)
                completion?(.failure(preparationError)); finished(); return
            }
            let preparedJobs = jobs, temporaryFiles = temporary
            CaptureWork.run(pixels: 0, title: L("Saving screenshot…"), background: true, {
                defer { temporaryFiles.forEach { try? FileManager.default.removeItem(at: $0) } }
                return Result { try Self.exportImages(preparedJobs, to: folder, format: format, template: template, recordingTemplate: recordingTemplate,
                                                      compression: compression, sRGB: sRGB, firstCounter: firstCounter) }
            }) { result in
                switch result {
                case .success(let urls):
                    Toast.show(urls.count == 1 ? L("Exported 1 image") : L("Exported %d images", urls.count), detail: folder.lastPathComponent,
                               symbol: "square.and.arrow.down")
                case .failure(let error): CaptureUI.show(error)
                }
                completion?(result)
                finished()
            }
        }
        // Each edited recording opens a reader and an encoder. Prepare them one at a time rather than
        // exhausting media resources when the selection contains many videos; jobs retain selection order.
        func prepare(_ position: Int) {
            guard position < recordingIndices.count else { write(); return }
            let index = recordingIndices[position]
            RecordingActions.prepareFile(for: entries[index].id, store: store) { prepared in
                switch prepared {
                case .failure(let error): preparationError = error; write()
                case .success(let file):
                    jobs[index].url = file.url
                    if file.temporary { temporary.append(file.url) }
                    // Unchanged files can complete synchronously; keep large batches off the call stack.
                    DispatchQueue.main.async { prepare(position + 1) }
                }
            }
        }
        prepare(0)
    }

    /// Thread-safe. The stored PNG is the capture's rendering, so it is copied as is or re-encoded; never replaces a file.
    /// `compression`: Settings › Compress images automatically, applied to each image (on this background thread).
    /// `sRGB`: Settings › Convert to sRGB. `firstCounter`: the number {counter} gives the first image; the next ones count on.
    static func exportImages(_ jobs: [(url: URL, entry: CaptureEntry)], to folder: URL, format: ImageFormat, template: String,
                             recordingTemplate: String? = nil, compression: ImageCompression? = nil, sRGB: Bool = false,
                             firstCounter: Int? = nil) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var counter = firstCounter
        return try jobs.map { job in
            try autoreleasepool {
                let entry = job.entry
                let number = entry.isRecording ? nil : counter
                if !entry.isRecording { counter = counter.map { $0 + 1 } }
                let base = FileNaming.name(template: entry.isRecording ? recordingTemplate ?? template : template, date: entry.createdAt, app: entry.sourceApp ?? "", title: entry.title,
                                           size: NSSize(width: entry.pixelWidth, height: entry.pixelHeight), counter: number)
                // A recording is exported as its video, as it is.
                if entry.isRecording { return try RecordingActions.copyUnique(job.url, in: folder, base: base, extension: job.url.pathExtension) }
                var data = try Data(contentsOf: job.url)
                if format != .png || sRGB {
                    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CaptureError.imageUnavailable }
                    // A PNG already in sRGB is copied as it is.
                    if format != .png || image.colorSpace?.name != CGColorSpace.sRGB { data = try ImageEncoder.data(from: image, format: format, sRGB: sRGB) }
                }
                if let compression { data = ImageCompressor.compress(data, with: compression).data }
                return try FileNaming.writeUnique(data, in: folder, base: base, extension: format.fileExtension)
            }
        }
    }

    /// Always asks first: the images and their projects can't be recovered.
    func delete(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let recordings = ids.compactMap { store.entry($0) }.filter(\.isRecording).count
        let confirmed = recordings == ids.count
            ? (ids.count == 1
                ? confirmDeletion(L("Delete this recording?"), L("The video will be deleted and can't be recovered. Files you saved or exported aren't affected."))
                : confirmDeletion(L("Delete %d recordings?", ids.count), L("The videos will be deleted and can't be recovered. Files you saved or exported aren't affected.")))
            : ids.count == 1
            ? confirmDeletion(L("Delete this screenshot?"),
                              L("The image and its editable project will be deleted and can't be recovered. Files you exported aren't affected."))
            : confirmDeletion(L("Delete %d screenshots?", ids.count),
                              L("The images and their editable projects will be deleted and can't be recovered. Files you exported aren't affected."))
        guard confirmed else { return }
        do { try store.delete(ids) } catch { CaptureUI.show(error) }
    }

    @objc func deleteSelection() { delete(selectedIDs) }

    /// Copies the image of one capture, or files of several.
    @objc func copySelection() {
        let ids = selectedIDs
        if ids.count == 1 { copy(ids[0]) } else { copyAsFiles(ids) }
    }

    @objc func exportSelection() { exportImages(selectedEntries) }

    func contextMenu(for ids: [UUID]) -> NSMenu {
        let menu = MainUI.ActionMenu()
        if ids.count == 1, let id = ids.first, store.entry(id)?.isRecording == true {
            if RecordingActions.canEdit {
                menu.add(L("Edit & Export…"), symbol: "scissors") { [weak self] in self?.open(id) }
            } else {
                menu.add(L("Play"), symbol: "play") { [weak self] in self?.open(id) }
            }
            menu.add(L("Copy Video"), symbol: "doc.on.doc") { [weak self] in self?.copy(id) }
            if RecordingActions.canMakeGIF {
                menu.add(L("Copy as GIF"), symbol: "photo.stack") { [weak self] in
                    guard let self else { return }
                    RecordingActions.makeGIF(id, save: false, store: self.store, settings: self.main.settings)
                }
            }
            menu.add(L("Save…"), symbol: "square.and.arrow.down") { [weak self] in self?.saveRecordingAs(id) }
            menu.add(L("Show in Finder"), symbol: "folder") { [weak self] in self?.reveal(id) }
            shareItems([id]).forEach(menu.addItem)
            menu.addItem(.separator())
            menu.add(L("Delete…"), symbol: "trash") { [weak self] in self?.delete([id]) }
        } else if ids.count == 1, let id = ids.first {
            menu.add(L("Open in Editor"), symbol: "pencil.and.outline") { [weak self] in self?.open(id) }
            menu.add(L("Copy"), symbol: "doc.on.doc") { [weak self] in self?.copy(id) }
            menu.add(L("Copy as File"), symbol: "doc") { [weak self] in self?.copyAsFiles([id]) }
            menu.add(L("Pin to Screen"), symbol: "pin") { [weak self] in self?.pin(id) }
            menu.add(L("Show in Finder"), symbol: "folder") { [weak self] in self?.reveal(id) }
            menu.add(L("Export Image…"), symbol: "square.and.arrow.down") { [weak self] in self?.exportImage(id) }
            menu.add(L("Export Project…"), symbol: "shippingbox") { [weak self] in self?.exportProject(id) }
            menu.add(L("Print…"), symbol: "printer") { [weak self] in CapturePrint.print(id, store: self?.store ?? .shared, in: self?.view.window) }
            shareItems([id]).forEach(menu.addItem)
            menu.addItem(.separator())
            menu.add(L("Delete…"), symbol: "trash") { [weak self] in self?.delete([id]) }
        } else {
            menu.add(L("Copy as Files"), symbol: "doc.on.doc") { [weak self] in self?.copyAsFiles(ids) }
            menu.add(L("Export…"), symbol: "square.and.arrow.down") { [weak self] in
                guard let self else { return }
                let wanted = Set(ids)
                self.exportImages(self.visibleEntries.filter { wanted.contains($0.id) })
            }
            shareItems(ids).forEach(menu.addItem)
            menu.addItem(.separator())
            menu.add(L("Delete %d Captures…", ids.count), symbol: "trash") { [weak self] in self?.delete(ids) }
        }
        return menu
    }

    /// Copy Link and Share…, from `Sharing`. The popover points where the menu was opened.
    private func shareItems(_ ids: [UUID]) -> [NSMenuItem] {
        let point = view.window.map { view.convert($0.mouseLocationOutsideOfEventStream, from: nil) } ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        return ShareHost.menuItems(for: { ids.map { .capture($0) } }, anchor: { [weak self] in
            self.map { ($0.view, NSRect(x: point.x, y: point.y, width: 1, height: 1)) }
        }, store: store, settings: main.settings)
    }

    private func rangeMenu() -> NSMenu {
        let menu = MainUI.ActionMenu()
        for option in Range.allCases {
            menu.add(option.title) { [weak self] in self?.setRange(option) }.state = option == range ? .on : .off
        }
        return menu
    }

    private func sortMenu() -> NSMenu {
        let menu = MainUI.ActionMenu()
        for option in Sort.allCases {
            menu.add(option.title) { [weak self] in self?.setSort(option) }.state = option == sort ? .on : .off
        }
        return menu
    }

    @objc private func chooseFilter(_ sender: LibraryFilterChip) {
        guard let filter = chips.first(where: { $0.value === sender })?.key else { return }
        setFilter(filter)
    }
    @objc private func chooseViewMode() { setViewMode(viewToggle.selectedSegment == 1 ? .list : .grid) }
    @objc private func toggleSelecting() { setSelecting(!isSelecting) }
    @objc private func toggleSelectAll() {
        if visibleCount > 0, selectedEntries.count == visibleCount { deselectAllCaptures() } else { selectAllCaptures() }
    }
    @objc private func importProject() { OpenImage.showPanel(store: store) }
    /// Edit ▸ Find… (⌘F) goes to the search field, as its hint says.
    override func performTextFinderAction(_ sender: Any?) { view.window?.makeFirstResponder(searchField) }
    @objc private func captureNow() { NeatShotHost.perform(.captureArea) }
    @objc private func clearFilters() {
        searchField.stringValue = ""
        range = .anyTime
        setFilter(.all)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === searchField else { return }
        guard main.index.hasLoaded else { reload(); return }
        searchGeneration += 1
        searchOperation?.cancel()
        let generation = searchGeneration, version = main.index.version
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        searchOperation = main.index.search(query) { [weak self] result in
            guard let self, self.searchGeneration == generation, self.main.index.version == version,
                  self.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
            self.searchOperation = nil
            self.reload(matching: result)
        }
    }
}

// MARK: - Grid pieces

/// Moves a click to ⌘-click, so in select mode a click adds a capture to the selection or removes it.
private func togglingClick(_ event: NSEvent) -> NSEvent {
    guard !event.modifierFlags.contains(.shift), !event.modifierFlags.contains(.command) else { return event }
    return NSEvent.mouseEvent(with: event.type, location: event.locationInWindow, modifierFlags: event.modifierFlags.union(.command),
                              timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                              eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure) ?? event
}

final class LibraryCollectionView: NSCollectionView {
    var onDelete: (() -> Void)?
    var onOpen: (() -> Void)?
    var onQuickLook: (() -> Void)?
    /// Returns false when Esc had nothing to do.
    var onEscape: (() -> Bool)?
    var menuProvider: (() -> NSMenu?)?
    /// Edit ▸ Select All (⌘A) doesn't tell the delegate, so the selection's owner hears it here.
    var onSelectAll: (() -> Void)?
    var togglesOnClick = false

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: onDelete?()
        case 36, 76: onOpen?()
        case 49 where event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty: onQuickLook?()
        case 53: if onEscape?() != true { super.keyDown(with: event) }
        default: super.keyDown(with: event)
        }
    }

    override func selectAll(_ sender: Any?) {
        super.selectAll(sender)
        onSelectAll?()
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: togglesOnClick ? togglingClick(event) : event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let indexPath = indexPathForItem(at: point) else { return nil }
        if !selectionIndexPaths.contains(indexPath) {
            selectionIndexPaths = togglesOnClick ? selectionIndexPaths.union([indexPath]) : [indexPath]
            delegate?.collectionView?(self, didSelectItemsAt: [indexPath])
        }
        return menuProvider?()
    }
}

final class LibraryItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("LibraryItem")
    /// A 4:3 thumbnail inside the selection ring's 3 pt margin, then the title and "W × H · time".
    static func height(forWidth width: CGFloat) -> CGFloat { round((width - 6) * 3 / 4) + 3 + 46 }
    var onOpen: (() -> Void)?
    var onCopy: (() -> Void)?
    var onPin: (() -> Void)?
    var onQuickLook: (() -> Void)?
    private(set) var entryID: UUID?
    /// The pending thumbnail decode; cancelled when the cell shows another capture.
    var thumbnailLoad: Operation?
    var showsCheckMark = false {
        didSet {
            checkMark.isHidden = !showsCheckMark
            if showsCheckMark { showActions(false) }
        }
    }
    private let thumb = ThumbnailView(radius: 10)
    /// Where Quick Look grows from.
    var thumbnailView: NSView { thumb }
    private let ring = CardView(fill: nil, border: Theme.brandMark, radius: 12)
    private let checkMark = LibraryCheckMark()
    private let badge = LibraryThumbBadge()
    private let durationBadge = LibraryThumbBadge()
    private let titleLabel = makeLabel("", size: 12.5, weight: .semibold)
    private let metaLabel = makeLabel("", size: 11.5, color: Theme.mutedText)
    /// Copy, Edit and Pin over the thumbnail while the pointer is on it; made on the first hover, so scrolling stays cheap.
    private var actions: NSStackView?
    private var pinAction: NSButton?
    private var badgeBeforeActions: NSLayoutConstraint?
    private(set) var isRecording = false

    deinit { thumbnailLoad?.cancel() }

    override func loadView() {
        let root = LibraryItemView()
        root.item = self
        ring.borderWidth = 2
        ring.isHidden = true
        checkMark.isHidden = true
        badge.isHidden = true
        durationBadge.isHidden = true
        // The item is the accessibility element; its picture would only repeat it.
        thumb.setAccessibilityElement(false)
        metaLabel.font = Theme.digits(11.5)
        titleLabel.lineBreakMode = .byTruncatingTail
        for subview in [ring, thumb, badge, durationBadge, checkMark, titleLabel, metaLabel] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            thumb.topAnchor.constraint(equalTo: root.topAnchor, constant: 3),
            thumb.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 3),
            thumb.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -3),
            thumb.heightAnchor.constraint(equalTo: thumb.widthAnchor, multiplier: 3.0 / 4.0),
            ring.topAnchor.constraint(equalTo: thumb.topAnchor, constant: -2),
            ring.leadingAnchor.constraint(equalTo: thumb.leadingAnchor, constant: -2),
            ring.trailingAnchor.constraint(equalTo: thumb.trailingAnchor, constant: 2),
            ring.bottomAnchor.constraint(equalTo: thumb.bottomAnchor, constant: 2),
            badge.topAnchor.constraint(equalTo: thumb.topAnchor, constant: 8),
            badge.leadingAnchor.constraint(equalTo: thumb.leadingAnchor, constant: 8),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: thumb.trailingAnchor, constant: -8),
            durationBadge.bottomAnchor.constraint(equalTo: thumb.bottomAnchor, constant: -8),
            durationBadge.trailingAnchor.constraint(equalTo: thumb.trailingAnchor, constant: -8),
            // In select mode the check box takes the corner the hover actions use.
            checkMark.topAnchor.constraint(equalTo: thumb.topAnchor, constant: 8),
            checkMark.trailingAnchor.constraint(equalTo: thumb.trailingAnchor, constant: -8),
            titleLabel.topAnchor.constraint(equalTo: thumb.bottomAnchor, constant: 8),
            titleLabel.leadingAnchor.constraint(equalTo: thumb.leadingAnchor, constant: 2),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: thumb.trailingAnchor, constant: -2),
            metaLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            metaLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: thumb.trailingAnchor, constant: -2)
        ])
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view = root
    }

    func configure(_ entry: CaptureEntry, pinned: Bool, dated: Bool = false) {
        thumbnailLoad?.cancel()
        thumbnailLoad = nil
        if entryID != entry.id { thumb.image = nil }
        entryID = entry.id
        isRecording = entry.isRecording
        // A recording on show may be opened next: the editor's drawing is readied, once a launch.
        if isRecording { RecordingServices.warmUpEditor() }
        titleLabel.stringValue = entry.title
        var meta: [String] = []
        if entry.pixelWidth > 0, entry.pixelHeight > 0 { meta.append(Format.pixels(entry.pixelWidth, entry.pixelHeight)) }
        // Under a day header the time is enough.
        meta.append(dated ? Format.dateTime(entry.createdAt) : Format.time(entry.createdAt))
        metaLabel.stringValue = meta.joined(separator: " · ")
        let type = LibraryViewController.typeBadge(for: entry), duration = LibraryViewController.durationBadge(for: entry)
        badge.text = type ?? ""
        badge.isHidden = type == nil
        durationBadge.text = duration ?? ""
        durationBadge.isHidden = duration == nil
        // Redrawn for each capture, so a Reduce Transparency change reaches reused cells too.
        badge.needsDisplay = true
        durationBadge.needsDisplay = true
        // VoiceOver hears what the badges and the old details line said.
        var spoken = [entry.title] + meta
        if entry.isRecording {
            spoken.append(RecordingActions.details(entry, size: false))
        } else {
            if entry.kind == .scrolling { spoken.append(L("Long")) }
            if (entry.qrCount ?? 0) > 0 { spoken.append(L("QR Code")) }
            if entry.isAnnotated { spoken.append(L("Annotated")) }
        }
        if let frames = entry.frameCount, frames > 1 { spoken.append(L("%d frames", frames)) }
        if pinned { spoken.append(L("Pinned")) }
        view.setAccessibilityLabel(spoken.joined(separator: ", "))
        view.identifier = NSUserInterfaceItemIdentifier("library.item." + entry.id.uuidString)
        view.toolTip = Format.pixels(entry.pixelWidth, entry.pixelHeight) + " · " + Format.dateTime(entry.createdAt)
        updateActionTitles()
    }

    func setThumbnail(_ image: NSImage?) { thumb.image = image }

    /// The hover actions for VoiceOver, which never hovers: Copy, Edit, (for a screenshot) Pin to Screen, and Quick Look,
    /// which Space gives everyone else.
    var accessibilityActions: [NSAccessibilityCustomAction] {
        guard entryID != nil, !showsCheckMark else { return [] }
        var actions = [NSAccessibilityCustomAction(name: isRecording ? L("Copy Video") : L("Copy")) { [weak self] in self?.onCopy?(); return true },
                       NSAccessibilityCustomAction(name: isRecording ? (RecordingActions.canEdit ? L("Edit & Export…") : L("Play")) : L("Edit")) { [weak self] in self?.onOpen?(); return true }]
        if !isRecording { actions.append(NSAccessibilityCustomAction(name: L("Pin to Screen")) { [weak self] in self?.onPin?(); return true }) }
        actions.append(NSAccessibilityCustomAction(name: L("Quick Look")) { [weak self] in self?.onQuickLook?(); return true })
        return actions
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailLoad?.cancel()
        thumbnailLoad = nil
        thumb.image = nil
        entryID = nil
        onOpen = nil
        onCopy = nil
        onPin = nil
        onQuickLook = nil
        showActions(false)
    }

    override var isSelected: Bool {
        didSet {
            ring.isHidden = !isSelected
            checkMark.isChecked = isSelected
            view.setAccessibilitySelected(isSelected)
        }
    }

    /// The hover actions; a recording can't be pinned, so it shows Copy and Edit only.
    func showActions(_ show: Bool) {
        guard show, !showsCheckMark, entryID != nil else {
            actions?.isHidden = true
            badgeBeforeActions?.isActive = false
            return
        }
        if actions == nil { makeActions() }
        updateActionTitles()
        // Picks up a Reduce Transparency change made since the buttons last showed.
        actions?.arrangedSubviews.forEach { $0.needsDisplay = true }
        actions?.isHidden = false
        badgeBeforeActions?.isActive = true
    }

    private func makeActions() {
        let copy = LibraryHoverButton(symbol: "doc.on.doc", label: L("Copy"), target: self, action: #selector(copyCapture))
        let edit = LibraryHoverButton(symbol: "pencil", label: L("Edit"), target: self, action: #selector(editCapture))
        let pin = LibraryHoverButton(symbol: "pin", label: L("Pin to Screen"), target: self, action: #selector(pinCapture))
        copy.identifier = NSUserInterfaceItemIdentifier("library.item.copy")
        edit.identifier = NSUserInterfaceItemIdentifier("library.item.edit")
        pin.identifier = NSUserInterfaceItemIdentifier("library.item.pin")
        let stack = NSStackView.horizontal([copy, edit, pin], spacing: 4)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack, positioned: .below, relativeTo: checkMark)
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo: thumb.topAnchor, constant: 8),
                                     stack.trailingAnchor.constraint(equalTo: thumb.trailingAnchor, constant: -8)])
        // In a narrow cell the type badge gives way to the buttons instead of sliding under them.
        badgeBeforeActions = badge.trailingAnchor.constraint(lessThanOrEqualTo: stack.leadingAnchor, constant: -4)
        actions = stack
        pinAction = pin
    }

    private func updateActionTitles() {
        guard let actions else { return }
        let copy = actions.arrangedSubviews.first as? LibraryHoverButton
        copy?.label = isRecording ? L("Copy Video") : L("Copy")
        let edit = actions.arrangedSubviews.dropFirst().first as? LibraryHoverButton
        edit?.label = isRecording ? L("Edit & Export…") : L("Edit")
        edit?.isHidden = isRecording && !RecordingActions.canEdit
        pinAction?.isHidden = isRecording
    }

    @objc private func copyCapture() { onCopy?() }
    @objc private func editCapture() { onOpen?() }
    @objc private func pinCapture() { onPin?() }
}

final class LibraryItemView: NSView {
    weak var item: LibraryItem?
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2 { item?.onOpen?() }
    }
    override func mouseEntered(with event: NSEvent) { item?.showActions(true) }
    override func mouseExited(with event: NSEvent) { item?.showActions(false) }
    // Made when VoiceOver asks, not for every cell while scrolling.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? { item?.accessibilityActions }
}

/// A round white button over a thumbnail, for Copy, Edit and Pin on hover. It stays out of the Tab order:
/// the same actions are in the inspector and the context menu.
final class LibraryHoverButton: NSButton {
    var label: String {
        didSet { toolTip = label; setAccessibilityLabel(label) }
    }

    init(symbol: String, label: String, target: AnyObject, action: Selector) {
        self.label = label
        super.init(frame: .zero)
        image = NSImage.symbol(symbol, size: 13, weight: .medium, label: label)?.tinted(NSColor(hex: 0x15171C))
        imagePosition = .imageOnly
        isBordered = false
        refusesFirstResponder = true
        self.target = target
        self.action = action
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 1.5
        layer?.shadowOffset = NSSize(width: 0, height: -1)
        translatesAutoresizingMaskIntoConstraints = false
        size(width: 28, height: 28)
        toolTip = label
        setAccessibilityLabel(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }
    // Read on every update (each time the buttons show), so a Reduce Transparency change applies without rebuilding the cell.
    override func updateLayer() { layer?.backgroundColor = NSColor(white: 1, alpha: Theme.reducesTransparency ? 1 : 0.94).cgColor }
}

/// White text on a dark translucent pill over a thumbnail: the type at the top left, a recording's length at the bottom right.
final class LibraryThumbBadge: NSView {
    private static let font = Theme.digits(10.5, .semibold)
    var text = "" {
        didSet {
            guard text != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        setContentHuggingPriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: LibraryViewController.textWidth(text, Self.font) + 12, height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        // Opaque enough to keep white text readable over a white screenshot.
        NSColor(white: 0, alpha: Theme.reducesTransparency ? 0.78 : 0.62).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}

/// The round check box on captures in select mode: brand blue with a white check when selected.
final class LibraryCheckMark: NSView {
    var isChecked = false { didSet { if isChecked != oldValue { needsDisplay = true } } }

    init(side: CGFloat = 20) {
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        size(width: side, height: side)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
        if isChecked {
            Theme.brand.setFill()
            circle.fill()
            let check = NSBezierPath()
            check.move(to: NSPoint(x: bounds.width * 0.28, y: bounds.height * 0.52))
            check.line(to: NSPoint(x: bounds.width * 0.44, y: bounds.height * 0.34))
            check.line(to: NSPoint(x: bounds.width * 0.73, y: bounds.height * 0.66))
            check.lineWidth = 2
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            Theme.onBrand.setStroke()
            check.stroke()
        } else {
            NSColor(white: 1, alpha: 0.88).setFill()
            circle.fill()
            NSColor(white: 0, alpha: 0.4).setStroke()
            circle.lineWidth = 1.5
            circle.stroke()
        }
    }
}

/// "Today · 5": a day and how many captures it holds, over its part of the grid.
final class LibrarySectionHeader: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("LibrarySectionHeader")
    static let height: CGFloat = 32
    let label = makeLabel("", size: 13, weight: .semibold)
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: MainUI.pageInsets.left + 3),
                                     label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -MainUI.pageInsets.right),
                                     label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)])
        label.setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ title: String, count: Int) {
        guard !title.isEmpty else { label.stringValue = ""; return }
        let text = NSMutableAttributedString(string: title, attributes: [.font: Theme.font(13, .semibold), .foregroundColor: Theme.text])
        text.append(NSAttributedString(string: " · \(count)", attributes: [.font: Theme.digits(13), .foregroundColor: Theme.mutedText]))
        label.attributedStringValue = text
        label.setAccessibilityLabel(title + ", " + (count == 1 ? L("1 capture") : L("%d captures", count)))
    }
}

// MARK: - List pieces

final class LibraryTableView: NSTableView {
    var onDelete: (() -> Void)?
    var onOpen: (() -> Void)?
    var onQuickLook: (() -> Void)?
    /// Returns false when Esc had nothing to do.
    var onEscape: (() -> Bool)?
    var menuProvider: (() -> NSMenu?)?
    /// Day headers can't be selected.
    var isSelectableRow: ((Int) -> Bool)?
    var togglesOnClick = false

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: onDelete?()
        case 36, 76: onOpen?()
        case 49 where event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty: onQuickLook?()
        case 53: if onEscape?() != true { super.keyDown(with: event) }
        case 125, 126: moveSelection(by: event.keyCode == 125 ? 1 : -1, extending: event.modifierFlags.contains(.shift))
        default: super.keyDown(with: event)
        }
    }

    /// Up and Down step over the day headers.
    func moveSelection(by step: Int, extending: Bool) {
        let start = step > 0 ? (selectedRowIndexes.last ?? -1) : (selectedRowIndexes.first ?? numberOfRows)
        var row = start + step
        while row >= 0, row < numberOfRows, isSelectableRow?(row) == false { row += step }
        guard row >= 0, row < numberOfRows else { return }
        selectRowIndexes([row], byExtendingSelection: extending)
        scrollRowToVisible(row)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: togglesOnClick ? togglingClick(event) : event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, isSelectableRow?(row) != false else { return nil }
        if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: togglesOnClick) }
        return menuProvider?()
    }
}

/// Selection in the brand's light tint, with the text keeping its colors.
final class LibraryRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("LibraryRowView")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func drawSelection(in dirtyRect: NSRect) {
        MainUI.selectedRow.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 3), xRadius: 6, yRadius: 6).fill()
    }
    override func drawBackground(in dirtyRect: NSRect) {
        // Day headers float over the rows while scrolling, so they need a solid background.
        if isGroupRowStyle {
            Theme.surface.setFill()
            bounds.fill()
        }
        // A hairline under each row, like the table in the design.
        Theme.surfaceLine.setFill()
        NSRect(x: 0, y: isFlipped ? bounds.maxY - 1 : 0, width: bounds.width, height: 1).fill()
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// Thumbnail, name and details of a capture in the list.
final class LibraryNameCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("LibraryNameCell")
    static let rowHeight: CGFloat = 48
    /// The card's inner margin, which the Name header lines up with.
    static let inset: CGFloat = 14
    let thumb = ThumbnailView(radius: 5)
    private let checkMark = LibraryCheckMark(side: 18)
    private let titleLabel = makeLabel("", size: 13, weight: .semibold)
    private let detailLabel = makeLabel("", size: 11, color: Theme.mutedText)
    private(set) var entryID: UUID?
    var thumbnailLoad: Operation?
    var showsCheckMark = false { didSet { checkMark.isHidden = !showsCheckMark } }
    var isChecked = false { didSet { checkMark.isChecked = isChecked } }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        thumb.size(width: 48, height: 32)
        thumb.setAccessibilityElement(false)
        checkMark.isHidden = true
        let text = NSStackView.vertical([titleLabel, detailLabel], spacing: 1)
        let stack = NSStackView.horizontal([checkMark, thumb, text], spacing: 10)
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        textField = titleLabel
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { thumbnailLoad?.cancel() }

    func configure(_ entry: CaptureEntry, pinned: Bool) {
        thumbnailLoad?.cancel()
        thumbnailLoad = nil
        if entryID != entry.id { thumb.image = nil }
        entryID = entry.id
        titleLabel.stringValue = entry.title
        var details: [String] = []
        if entry.isRecording {
            details.append(RecordingActions.details(entry, size: false))
            RecordingServices.warmUpEditor()   // as in the grid
        }
        if let app = entry.sourceApp, !app.isEmpty { details.append(app) }
        if let frames = entry.frameCount, frames > 1 { details.append(L("%d frames", frames)) }
        if entry.isAnnotated { details.append(L("Annotated")) }
        if (entry.qrCount ?? 0) > 0 { details.append(L("QR Code")) }
        if pinned { details.append(L("Pinned")) }
        detailLabel.stringValue = details.joined(separator: " · ")
        detailLabel.isHidden = details.isEmpty
        toolTip = Format.pixels(entry.pixelWidth, entry.pixelHeight) + " · " + Format.dateTime(entry.createdAt)
    }
}

/// One value of a capture in the list: type, size, file size or time.
final class LibraryTextCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("LibraryTextCell")
    static let padding: CGFloat = 20
    private let label = makeLabel("", size: 12, color: Theme.mutedText)

    static func font(for column: LibraryViewController.ListColumn) -> NSFont {
        column == .type ? Theme.font(12) : Theme.digits(12)
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        textField = label
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ text: String, column: LibraryViewController.ListColumn) {
        label.stringValue = text
        label.font = Self.font(for: column)
    }
}

/// A day header in the list.
final class LibraryGroupCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("LibraryGroupCell")
    static let rowHeight: CGFloat = 32
    let label = makeLabel("", size: 12, weight: .semibold, color: Theme.mutedText)

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: LibraryNameCell.inset),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7)
        ])
        label.setAccessibilityRole(.staticText)
        textField = label
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A column title of the list: small secondary text on the card, a hairline below, and the sort arrow.
final class LibraryHeaderCell: NSTableHeaderCell {
    static let height: CGFloat = 34
    static let font = Theme.font(12, .medium)
    private let column: LibraryViewController.ListColumn

    init(column: LibraryViewController.ListColumn) {
        self.column = column
        super.init(textCell: column.title)
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        Theme.surface.setFill()
        cellFrame.fill()
        Theme.surfaceLine.setFill()
        NSRect(x: cellFrame.minX, y: controlView.isFlipped ? cellFrame.maxY - 1 : cellFrame.minY, width: cellFrame.width, height: 1).fill()
        drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        // Titles line up with the values below them.
        let inset = column == .name ? LibraryNameCell.inset : 6
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: Theme.mutedText]
        let size = (stringValue as NSString).size(withAttributes: attributes)
        (stringValue as NSString).draw(at: NSPoint(x: cellFrame.minX + inset, y: cellFrame.midY - size.height / 2), withAttributes: attributes)
        guard let tableView = (controlView as? NSTableHeaderView)?.tableView,
              let descriptor = tableView.sortDescriptors.first, descriptor.key == column.rawValue else { return }
        drawSortIndicator(withFrame: NSRect(x: cellFrame.minX + inset + ceil(size.width), y: cellFrame.minY, width: 20, height: cellFrame.height),
                          in: controlView, ascending: descriptor.ascending, priority: 0)
    }
}

// MARK: - Filters and batch actions

/// Lays chips out left to right and wraps them onto more lines when the page is narrow. The trailing
/// items stay together at the right: on the last line of chips when they fit there, else on a line of their own.
final class LibraryChipFlow: NSView {
    var spacing: CGFloat = 8
    /// The trailing items pad themselves, so they sit closer together than the chips.
    var trailingSpacing: CGFloat = 0
    var items: [NSView] = [] { didSet { replace(oldValue, with: items) } }
    var trailingItems: [NSView] = [] { didSet { replace(oldValue, with: trailingItems) } }
    private var contentHeight: CGFloat = 30

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: contentHeight) }

    private func replace(_ old: [NSView], with new: [NSView]) {
        old.forEach { $0.removeFromSuperview() }
        for item in new {
            item.translatesAutoresizingMaskIntoConstraints = true
            addSubview(item)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for item in items {
            let size = item.intrinsicContentSize
            if x > 0, x + size.width > bounds.width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            item.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        let sizes = trailingItems.map(\.intrinsicContentSize)
        if !sizes.isEmpty {
            let width = sizes.reduce(0) { $0 + $1.width } + trailingSpacing * CGFloat(sizes.count - 1)
            if x > 0, x + width > bounds.width {
                y += lineHeight + spacing
                lineHeight = 0
            }
            lineHeight = max(lineHeight, sizes.map(\.height).max() ?? 0)
            var trailingX = max(0, bounds.width - width)
            for (item, size) in zip(trailingItems, sizes) {
                item.frame = NSRect(x: trailingX, y: y + (lineHeight - size.height) / 2, width: size.width, height: size.height)
                trailingX += size.width + trailingSpacing
            }
        }
        let height = max(30, y + lineHeight)
        if abs(height - contentHeight) > 0.5 {
            contentHeight = height
            invalidateIntrinsicContentSize()
        }
    }
}

/// Capsule filter toggle: brand blue when chosen, outlined otherwise.
final class LibraryFilterChip: NSButton {
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            needsDisplay = true
            invalidateIntrinsicContentSize()
            superview?.needsLayout = true
            setAccessibilityValue(isChosen ? L("Selected") : nil)
        }
    }
    private var hovering = false

    init(title: String, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        setButtonType(.momentaryPushIn)
        translatesAutoresizingMaskIntoConstraints = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var titleFont: NSFont { Theme.font(12.5, isChosen ? .semibold : .medium) }
    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil((title as NSString).size(withAttributes: [.font: titleFont]).width) + 26, height: 30)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2 - 0.5, yRadius: bounds.height / 2 - 0.5)
        if isChosen {
            (hovering ? Theme.brandHover : Theme.brand).setFill(); path.fill()
        } else {
            (hovering ? Theme.surfaceHover : Theme.surface).setFill(); path.fill()
            Theme.surfaceLine.setStroke(); path.lineWidth = 1; path.stroke()
        }
        let color: NSColor = isChosen ? Theme.onBrand : Theme.text
        let attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: color]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}

/// A borderless button showing its value and a chevron, like "Any Time ⌄" in the design; it opens a menu.
final class LibraryMenuButton: NSButton {
    var menuProvider: (() -> NSMenu?)?
    private var hovering = false
    private static let titleFont = Theme.font(12.5)
    private static let chevron = NSImage.symbol("chevron.down", size: 9, weight: .semibold)

    init() {
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryPushIn)
        translatesAutoresizingMaskIntoConstraints = false
        target = self
        action = #selector(showMenu)
        // Opens on mouse down, like a pop-up button.
        sendAction(on: [.leftMouseDown])
        setAccessibilityRole(.popUpButton)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var title: String {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
            superview?.needsLayout = true
            setAccessibilityValue(title)
        }
    }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize {
        let chevronWidth = Self.chevron?.size.width ?? 9
        return NSSize(width: LibraryViewController.textWidth(title, Self.titleFont) + 5 + chevronWidth + 20, height: 30)
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        if hovering || isHighlighted {
            Theme.keyFill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        let color = hovering || isHighlighted ? Theme.text : Theme.mutedText
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.titleFont, .foregroundColor: color]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: 10, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        if let chevron = Self.chevron {
            chevron.tinted(color).draw(in: NSRect(x: 10 + ceil(size.width) + 5, y: (bounds.height - chevron.size.height) / 2,
                                                       width: chevron.size.width, height: chevron.size.height))
        }
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill() }

    @objc private func showMenu() {
        guard let menu = menuProvider?() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.height + 4 : -4), in: self)
    }
}

/// Batch actions for the captures picked in select mode, along the bottom of History.
final class LibraryBatchBar: NSView {
    let countLabel = makeLabel("", size: 13, weight: .semibold)
    let selectAllButton = ENButton(L("Select All"), style: .link)
    let copyButton = ENButton(L("Copy"), style: .secondary, symbol: "doc.on.doc")
    let exportButton = ENButton(L("Export…"), style: .secondary, symbol: "square.and.arrow.down")
    let deleteButton = ENButton(L("Delete…"), style: .danger, symbol: "trash")

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        identifier = NSUserInterfaceItemIdentifier("library.batch")
        countLabel.identifier = NSUserInterfaceItemIdentifier("library.batch.count")
        countLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        selectAllButton.identifier = NSUserInterfaceItemIdentifier("library.batch.selectAll")
        copyButton.identifier = NSUserInterfaceItemIdentifier("library.batch.copy")
        exportButton.identifier = NSUserInterfaceItemIdentifier("library.batch.export")
        deleteButton.identifier = NSUserInterfaceItemIdentifier("library.batch.delete")
        let line = CardView(fill: Theme.surfaceLine, border: nil, radius: 0)
        let stack = NSStackView.horizontal([countLabel, selectAllButton, Spacer(), copyButton, exportButton, deleteButton], spacing: 10)
        stack.setCustomSpacing(14, after: countLabel)
        for view in [line, stack] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: topAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        update(selected: 0, total: 0)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.surface.cgColor }

    func update(selected: Int, total: Int) {
        countLabel.stringValue = L("%d selected", selected)
        setAccessibilityLabel(countLabel.stringValue)
        selectAllButton.title = total > 0 && selected == total ? L("Deselect All") : L("Select All")
        selectAllButton.isEnabled = total > 0
        for button in [copyButton, exportButton, deleteButton] { button.isEnabled = selected > 0 }
    }
}

// MARK: - Inspector

/// Content host inside `LibraryInspector`'s scroll view; updates detail-value wrapping widths before subviews lay out
/// whenever the visible width changes (including when a 17 pt legacy scroll bar appears or hides).
private final class InspectorContentView: NSView {
    var onLayout: ((CGFloat) -> Void)?
    override func layout() {
        onLayout?(bounds.width)
        super.layout()
    }
}

/// Details and actions for the selected capture.
final class LibraryInspector: NSView, NSTextFieldDelegate {
    weak var controller: LibraryViewController?
    private let preview = LibraryPreview()
    private let nameField = NSTextField()
    private let info = NSGridView()
    private let textBox = CardView(fill: Theme.windowBackground, border: Theme.surfaceLine, radius: 10)
    private let textLabel = makeLabel("", size: 12, lines: 10, selectable: true)
    private let copyTextButton = ENButton(L("Copy All"), style: .link, size: .small)
    private let content = InspectorContentView()
    private let single = NSStackView()
    private let multiple = NSStackView()
    private let multipleTitle = makeLabel("", size: 15, weight: .bold)
    private let multipleDelete = ENButton("", style: .danger)
    private let nothing = makeLabel(L("Select a capture to see its details."), size: 13, color: Theme.mutedText, lines: 3)
    private var scrollView: NSScrollView!
    private var clipObserver: NSObjectProtocol?
    private static let horizontalInsets: CGFloat = 40
    private static let infoLabelColumnWidth: CGFloat = 76
    private var currentID: UUID?
    private var currentVersion: Date?
    private var currentTitle = ""
    private var previewLoad: Operation?
    private var currentIsRecording = false
    private let caption = makeLabel("", size: 12, color: Theme.mutedText)
    private var textHeader: NSView!
    private var editButton: ENButton!
    private var copyButton: ENButton!
    private var pinButton: ENButton!
    private var actionGrid: NSGridView!
    /// Larger captures (long scrolling ones) keep the stored thumbnail rather than decoding every pixel.
    static let previewPixelLimit = 40_000_000

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        identifier = NSUserInterfaceItemIdentifier("library.inspector")
        setAccessibilityElement(false)
        setAccessibilityLabel(L("Capture Details"))
        preview.size(height: 160)
        caption.stringValue = L("Drag the preview to deliver a PNG")
        caption.alignment = .center
        nameField.font = Theme.font(13)
        nameField.delegate = self
        nameField.identifier = NSUserInterfaceItemIdentifier("library.inspector.name")
        nameField.setAccessibilityLabel(L("Name"))
        nameField.lineBreakMode = .byTruncatingTail
        nameField.cell?.sendsActionOnEndEditing = true
        let nameLabel = MainUI.sectionHeader(L("Name"))
        info.rowSpacing = 8
        info.columnSpacing = 10
        textBox.addSubview(textLabel)
        textLabel.pinEdges(to: textBox, insets: NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10))
        textLabel.font = Theme.font(12)
        textLabel.textColor = Theme.text
        copyTextButton.identifier = NSUserInterfaceItemIdentifier("library.inspector.copyText")
        copyTextButton.target = self; copyTextButton.action = #selector(copyText)
        textHeader = NSStackView.horizontal([MainUI.sectionHeader(L("Recognized Text")), Spacer(), copyTextButton], spacing: 8)

        let edit = ENButton(L("Continue Editing"), style: .primary, target: self, action: #selector(edit))
        edit.identifier = NSUserInterfaceItemIdentifier("library.inspector.edit")
        editButton = edit
        copyButton = button(L("Copy"), "library.inspector.copy", #selector(copyImage))
        pinButton = button(L("Pin to Screen"), "library.inspector.pin", #selector(pin))
        actionGrid = NSGridView(views: [
            [copyButton, pinButton],
            [button(L("Copy as File"), "library.inspector.copyFile", #selector(copyFile)), button(L("Show in Finder"), "library.inspector.reveal", #selector(reveal))],
            [button(L("Export Image…"), "library.inspector.exportImage", #selector(exportImage)), button(L("Export Project…"), "library.inspector.exportProject", #selector(exportProject))]
        ])
        actionGrid.rowSpacing = 8
        actionGrid.columnSpacing = 8
        actionGrid.column(at: 0).xPlacement = .fill
        actionGrid.column(at: 1).xPlacement = .fill
        let delete = ENButton(L("Delete"), style: .danger, target: self, action: #selector(deleteCapture))
        delete.identifier = NSUserInterfaceItemIdentifier("library.inspector.delete")

        single.orientation = .vertical
        single.alignment = .leading
        single.spacing = 12
        for view in [preview, caption, nameLabel, nameField, info, textHeader, textBox, edit, actionGrid, delete] as [NSView] {
            single.addArrangedSubview(view)
        }
        single.setCustomSpacing(4, after: nameLabel)
        single.setCustomSpacing(6, after: textHeader)
        single.setCustomSpacing(16, after: textBox)
        single.setCustomSpacing(8, after: edit)
        single.setCustomSpacing(8, after: actionGrid)
        for view in [preview, caption, nameField, info, textHeader, textBox, edit, actionGrid, delete] as [NSView] {
            view.widthAnchor.constraint(equalTo: single.widthAnchor).isActive = true
        }

        let copyFiles = ENButton(L("Copy as Files"), style: .secondary, target: self, action: #selector(copyFiles))
        copyFiles.identifier = NSUserInterfaceItemIdentifier("library.inspector.copyFiles")
        multipleDelete.target = self; multipleDelete.action = #selector(deleteSelected)
        multipleDelete.identifier = NSUserInterfaceItemIdentifier("library.inspector.deleteSelected")
        let hint = makeLabel(L("Drag the selection to deliver all files at once."), size: 12, color: Theme.mutedText, lines: 3)
        multiple.orientation = .vertical
        multiple.alignment = .leading
        multiple.spacing = 10
        for view in [multipleTitle, hint, copyFiles, multipleDelete] as [NSView] { multiple.addArrangedSubview(view) }
        for view in [copyFiles, multipleDelete, hint] as [NSView] { view.widthAnchor.constraint(equalTo: multiple.widthAnchor).isActive = true }

        nothing.alignment = .center
        content.translatesAutoresizingMaskIntoConstraints = false
        content.onLayout = { [weak self] width in self?.updateInfoValueWidths(contentWidth: width) }
        for view in [single, multiple, nothing] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                                         view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                                         view.topAnchor.constraint(equalTo: content.topAnchor)])
        }
        NSLayoutConstraint.activate([content.bottomAnchor.constraint(greaterThanOrEqualTo: single.bottomAnchor)])
        let scroll = MainUI.verticalScroll(content, insets: NSEdgeInsets(top: 16, left: 20, bottom: 24, right: 20))
        scroll.contentView.postsFrameChangedNotifications = true
        scrollView = scroll
        clipObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.updateInfoValueWidths(contentWidth: self.scrollView.contentView.bounds.width - Self.horizontalInsets)
        }
        addSubview(scroll)
        scroll.pinEdges(to: self)
        showNothing()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { clipObserver.map(NotificationCenter.default.removeObserver) }

    private func infoValueWidth(forContentWidth contentWidth: CGFloat) -> CGFloat {
        guard contentWidth > 0 else { return 0 }
        return max(1, floor(contentWidth - Self.infoLabelColumnWidth - info.columnSpacing))
    }

    private func updateInfoValueWidths(contentWidth: CGFloat) {
        guard info.numberOfColumns > 1 else { return }
        let width = infoValueWidth(forContentWidth: contentWidth)
        guard width > 0 else { return }
        for rowIndex in 0..<info.numberOfRows {
            guard let label = info.row(at: rowIndex).cell(at: 1).contentView as? NSTextField else { continue }
            if abs(label.preferredMaxLayoutWidth - width) > 0.5 {
                label.preferredMaxLayoutWidth = width
                label.invalidateIntrinsicContentSize()
            }
        }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.surface.cgColor }

    private func button(_ title: String, _ identifier: String, _ action: Selector) -> ENButton {
        let button = ENButton(title, style: .secondary, size: .small, target: self, action: action)
        button.identifier = NSUserInterfaceItemIdentifier(identifier)
        return button
    }

    func show(_ entry: CaptureEntry, store: CaptureStore, pinned: Bool) {
        single.isHidden = false; multiple.isHidden = true; nothing.isHidden = true
        let changed = currentID != entry.id
        let previewChanged = changed || currentVersion != entry.updatedAt
        currentID = entry.id
        currentVersion = entry.updatedAt
        currentTitle = entry.title
        if previewChanged { loadPreview(entry, store: store) }
        preview.fileURL = store.fileURL(entry.id)
        let settings = controller?.main.settings ?? .shared
        showKind(recording: entry.isRecording)
        preview.preparePasteboardWriter = { QuickDrag.pasteboardWriter(for: entry.id, store: store, settings: settings) }
        preview.onOpen = { [weak self] in self?.controller?.open(entry.id) }
        if nameField.currentEditor() == nil || changed { nameField.stringValue = entry.title }
        var rows = entry.isRecording ? Self.recordingRows(entry, pinned: pinned) : []
        if !entry.isRecording {
            rows.append((L("Size"), Format.pixels(entry.pixelWidth, entry.pixelHeight) + " px"))
            rows.append((L("Type"), (entry.kind ?? .area).title + (pinned ? " · " + L("Pinned") : "")))
            if let app = entry.sourceApp, !app.isEmpty { rows.append((L("Source"), app)) }
            rows.append((L("Time"), Format.dateTime(entry.createdAt)))
            if let bytes = entry.byteCount { rows.append((L("File"), L("PNG %@ · editable project", Format.bytes(bytes)))) }
            if let frames = entry.frameCount, frames > 1 { rows.append((L("Frames"), "\(frames)")) }
            let annotations = entry.annotationCount ?? 0
            rows.append((L("Annotations"), annotations > 0 ? L("%d, still editable", annotations) : L("None")))
            if let qr = entry.qrCount, qr > 0 { rows.append((L("QR Codes"), "\(qr)")) }
        }
        // NSGridView.removeRow keeps the row's views as subviews, so remove them too.
        while info.numberOfRows > 0 {
            let row = info.row(at: 0)
            let views = (0..<row.numberOfCells).compactMap { row.cell(at: $0).contentView }
            info.removeRow(at: 0)
            views.forEach { $0.removeFromSuperview() }
        }
        let availableContentWidth = scrollView.contentView.bounds.width > 0
            ? scrollView.contentView.bounds.width - Self.horizontalInsets
            : content.bounds.width
        let valueWidth = infoValueWidth(forContentWidth: availableContentWidth)
        for (title, value) in rows {
            let valueLabel = makeLabel(value, size: 12, lines: 0, selectable: true)
            valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            if valueWidth > 0 { valueLabel.preferredMaxLayoutWidth = valueWidth }
            info.addRow(with: [makeLabel(title, size: 12, color: Theme.mutedText), valueLabel])
        }
        if info.numberOfColumns > 0 { info.column(at: 0).width = Self.infoLabelColumnWidth }
        if info.numberOfColumns > 1 { info.column(at: 1).xPlacement = .fill }
        let text = entry.recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
        textLabel.stringValue = text.isEmpty ? L("No text was found in this capture.") : text
        textLabel.textColor = text.isEmpty ? Theme.mutedText : Theme.text
        copyTextButton.isEnabled = !text.isEmpty
    }

    /// The details of a recording: duration, size, frame rate, sound, source, time and file.
    static func recordingRows(_ entry: CaptureEntry, pinned: Bool) -> [(String, String)] {
        var rows: [(String, String)] = [(L("Duration"), Format.duration(entry.duration ?? 0))]
        if entry.pixelWidth > 0, entry.pixelHeight > 0 { rows.append((L("Size"), Format.pixels(entry.pixelWidth, entry.pixelHeight) + " px")) }
        rows.append((L("Type"), CaptureKind.recording.title + (pinned ? " · " + L("Pinned") : "")))
        if let fps = entry.framesPerSecond, fps > 0 { rows.append((L("Frame Rate"), L("%@ fps", fps.formatted(.number.precision(.fractionLength(0...1)))))) }
        if !entry.isGIF {
            var tracks: [String] = []
            if entry.hasMicrophone == true { tracks.append(L("Microphone")) }
            if entry.hasSystemAudio == true { tracks.append(L("System Sound")) }
            rows.append((L("Sound"), tracks.isEmpty ? L("None") : tracks.joined(separator: ", ")))
        }
        if let edit = entry.videoEdit, edit.start > 0 || edit.end != nil {
            rows.append((L("Trimmed"), Format.duration(edit.start) + " – " + Format.duration(edit.end ?? entry.duration ?? 0)))
        }
        if let app = entry.sourceApp, !app.isEmpty { rows.append((L("Source"), app)) }
        rows.append((L("Time"), Format.dateTime(entry.createdAt)))
        if let bytes = entry.byteCount { rows.append((L("File"), entry.mediaBadge + " " + Format.bytes(bytes))) }
        return rows
    }

    /// A recording has no recognized text, can't be pinned and has no project; its actions are about the video.
    private func showKind(recording: Bool) {
        guard recording != currentIsRecording else { return }
        currentIsRecording = recording
        caption.stringValue = recording ? L("Drag the preview to deliver the video") : L("Drag the preview to deliver a PNG")
        preview.toolTip = recording ? (RecordingActions.canEdit ? L("Drag to deliver the video. Double-click to edit.") : L("Drag the preview to deliver the video"))
            : L("Drag to deliver a PNG. Double-click to edit.")
        editButton.title = recording ? (RecordingActions.canEdit ? L("Edit & Export…") : L("Play")) : L("Continue Editing")
        copyButton.title = recording ? L("Copy Video") : L("Copy")
        pinButton.title = recording ? L("Save…") : L("Pin to Screen")
        textHeader.isHidden = recording
        textBox.isHidden = recording
        actionGrid.row(at: 2).isHidden = recording
    }

    /// Shows the small stored thumbnail at once, then a sharper copy decoded in the background.
    /// Never decodes the full-size PNG on the main thread: a long capture can be hundreds of megapixels.
    private func loadPreview(_ entry: CaptureEntry, store: CaptureStore) {
        previewLoad?.cancel()
        previewLoad = nil
        preview.image = ThumbnailLoader.shared.image(store.thumbnailURL(entry.id), version: entry.updatedAt)
        // A recording's poster is its thumbnail; there is no PNG.
        guard !entry.isRecording, entry.pixelWidth * entry.pixelHeight <= Self.previewPixelLimit else { return }
        let id = entry.id, version = entry.updatedAt
        previewLoad = ThumbnailLoader.shared.load(store.imageURL(id), version: version, maxPixelSize: 720) { [weak self] image in
            guard let self, let image, self.currentID == id, self.currentVersion == version else { return }
            self.preview.image = image
        }
    }

    func showMultiple(_ count: Int) {
        single.isHidden = true; multiple.isHidden = false; nothing.isHidden = true
        previewLoad?.cancel()
        currentID = nil
        multipleTitle.stringValue = L("%d captures selected", count)
        multipleDelete.title = L("Delete %d Captures…", count)
    }

    func showNothing() {
        single.isHidden = true; multiple.isHidden = true; nothing.isHidden = false
        previewLoad?.cancel()
        currentID = nil
    }

    /// Renames the capture shown here (not whatever is selected by the time editing ends),
    /// and only when the name really changed: renaming re-reads and re-saves the whole project.
    func controlTextDidEndEditing(_ obj: Notification) {
        guard let id = currentID else { return }
        let title = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { nameField.stringValue = currentTitle; return }
        guard title != currentTitle else { return }
        currentTitle = title
        controller?.rename(id, to: title)
    }

    @objc private func edit() { currentID.map { controller?.open($0) } }
    @objc private func copyImage() { currentID.map { controller?.copy($0) } }
    @objc private func pin() {
        guard let id = currentID else { return }
        if currentIsRecording { controller?.saveRecordingAs(id) } else { controller?.pin(id) }
    }
    @objc private func copyFile() { currentID.map { controller?.copyAsFiles([$0]) } }
    @objc private func reveal() { currentID.map { controller?.reveal($0) } }
    @objc private func exportImage() { currentID.map { controller?.exportImage($0) } }
    @objc private func exportProject() { currentID.map { controller?.exportProject($0) } }
    @objc private func copyText() { currentID.map { controller?.copyText($0) } }
    @objc private func deleteCapture() { currentID.map { controller?.delete([$0]) } }
    @objc private func copyFiles() { controller.map { $0.copyAsFiles($0.selectedIDs) } }
    @objc private func deleteSelected() { controller?.deleteSelection() }
}

/// Large preview that drags out as the capture's PNG file.
final class LibraryPreview: NSView, NSDraggingSource {
    var image: NSImage? { didSet { thumbnail.image = image } }
    var fileURL: URL?
    /// Provides a nicely named copy right before a drag starts.
    var preparePasteboardWriter: (() -> NSPasteboardWriting?)?
    var onOpen: (() -> Void)?
    private let thumbnail = ThumbnailView(radius: 10)
    private var downPoint: NSPoint?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        thumbnail.fitsInside = true
        // This view is the image VoiceOver reads ("Preview"); the thumbnail inside would be a second, unnamed one.
        thumbnail.setAccessibilityElement(false)
        addSubview(thumbnail)
        thumbnail.pinEdges(to: self)
        identifier = NSUserInterfaceItemIdentifier("library.inspector.preview")
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Preview"))
        toolTip = L("Drag to deliver a PNG. Double-click to edit.")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        if event.clickCount == 2 { downPoint = nil; onOpen?() }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let downPoint, hypot(event.locationInWindow.x - downPoint.x, event.locationInWindow.y - downPoint.y) > 4,
              let writer = preparePasteboardWriter?() ?? fileURL.map({ $0 as NSURL }) else { return }
        self.downPoint = nil
        let item = NSDraggingItem(pasteboardWriter: writer)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    override func mouseUp(with event: NSEvent) { downPoint = nil }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}
