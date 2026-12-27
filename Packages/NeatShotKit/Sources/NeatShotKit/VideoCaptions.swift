import Cocoa

/// How a recording's captions show in the editor and its exports (`VideoEdit.captions`). The captions themselves are
/// kept beside the recording (`RecordingCaptions`), in its time, so an edit never changes them.
struct VideoCaptionOptions: Codable, Equatable {
    /// Drawn over the preview, and into exports when `burnsIn`.
    var shows = true
    var style = CaptionStyle()
    /// Exports draw the captions into the picture.
    var burnsIn = true
    /// Export… also writes SRT and WebVTT files beside the video it makes.
    var writesFiles = false

    /// Whether an export draws the captions into its frames.
    var drawsInExports: Bool { shows && burnsIn }

    init(shows: Bool = true, style: CaptionStyle = CaptionStyle(), burnsIn: Bool = true, writesFiles: Bool = false) {
        self.shows = shows; self.style = style; self.burnsIn = burnsIn; self.writesFiles = writesFiles
    }

    private enum CodingKeys: String, CodingKey { case shows, style, burnsIn, writesFiles }

    /// Missing or unreadable values read as the defaults.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        shows = (try? values.decodeIfPresent(Bool.self, forKey: .shows)) ?? true
        style = (try? values.decodeIfPresent(CaptionStyle.self, forKey: .style)) ?? CaptionStyle()
        burnsIn = (try? values.decodeIfPresent(Bool.self, forKey: .burnsIn)) ?? true
        writesFiles = (try? values.decodeIfPresent(Bool.self, forKey: .writesFiles)) ?? false
    }
}

/// A library that keeps captions beside its recordings: history does; checks bring their own.
protocol RecordingCaptionLibrary: AnyObject {
    func captions(for id: UUID) -> RecordingCaptions?
    func setCaptions(_ captions: RecordingCaptions?, for id: UUID) throws
}

extension CaptureStore: RecordingCaptionLibrary {}

extension RecordingCaptions {
    /// The captions kept beside the recording at `video` (`captions.json` in its folder); nil without.
    static func beside(_ video: URL) -> RecordingCaptions? { load(from: video.deletingLastPathComponent().appendingPathComponent(fileName)) }
}

/// What the editor makes captions with: speech recognition on this Mac. Checks hand in their own.
struct VideoCaptionMaker {
    /// The languages captions can be made in.
    var languages: () async -> [Locale]
    var availability: (Locale) async -> CaptionTranscriber.Availability
    /// Captions for the recording at the URL, in the language, for a recording of that length; the progress (0…1)
    /// is reported on any thread.
    var transcribe: (URL, Locale, TimeInterval?, @escaping @Sendable (Double) -> Void) async throws -> RecordingCaptions

    static let onDevice = VideoCaptionMaker(
        languages: { await Task.detached(priority: .userInitiated) { await CaptionTranscriber.languages() }.value },
        availability: { await CaptionTranscriber.availability(locale: $0) },
        transcribe: { url, locale, duration, progress in
            try await CaptionTranscriber.transcribe(recording: url, locale: locale, duration: duration, progress: progress)
        })
}

// MARK: - Over the preview

/// The captions over the preview, drawn as an export burns them in (`CaptionRenderer`, over the whole canvas) at the
/// playhead. It only shows: clicks go to the stage under it. Each move of the playhead redraws only where the caption
/// was and is.
final class VideoCaptionOverlay: NSView {
    /// The lines drawn; nil draws none.
    var captions: CaptionRenderer? { didSet { if captions !== oldValue { redrawAll() } } }
    var style = CaptionStyle() { didSet { if style != oldValue { redrawAll() } } }
    /// Seconds of the recording at the playhead.
    var time: TimeInterval = 0 { didSet { if time != oldValue { timeChanged() } } }
    /// Where the caption drawn last is, with room for its shadow.
    private var drawn: NSRect?
    private var spokenLine: Int?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(L("Captions"))
        RecUI.identify(self, "video.captions.overlay")
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isOpaque: Bool { false }
    override var isHidden: Bool { didSet { if isHidden != oldValue { redrawAll() } } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { redrawAll() }
    }

    /// The caption shown at the playhead, and where it's drawn.
    private func shown() -> (line: Int, room: NSRect)? {
        guard !isHidden, let layout = captions?.layout(at: time, in: bounds, style: style) else { return nil }
        let margin = (layout.fontSize * 0.7 + 2).rounded(.up)
        return (layout.line, layout.pill.insetBy(dx: -margin, dy: -margin).integral)
    }

    private func timeChanged() {
        let now = shown()
        if let drawn { setNeedsDisplay(drawn) }
        if let room = now?.room { setNeedsDisplay(room) }
        drawn = now?.room
        speak(now?.line)
    }

    private func redrawAll() {
        needsDisplay = true
        let now = shown()
        drawn = now?.room
        speak(now?.line)
    }

    /// VoiceOver reads the line at the playhead.
    private func speak(_ line: Int?) {
        guard line != spokenLine else { return }
        spokenLine = line
        setAccessibilityValue(line.flatMap { captions?.lines.indices.contains($0) == true ? captions?.lines[$0].text : nil } ?? "")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let captions, let context = NSGraphicsContext.current?.cgContext else { return }
        captions.draw(at: time, in: context, rect: bounds, style: style)
    }
}

// MARK: - In the Sound tab

/// The Sound tab's captions: made on this Mac from the microphone in the language chosen, whether and how they show,
/// and their lines, each of which can be gone to, changed or removed.
final class VideoCaptionsPane: NSStackView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    enum State: Equatable {
        /// Finding out whether captions can be made in the language.
        case checking
        case ready(CaptionTranscriber.Availability)
        /// The recording has no microphone to hear.
        case noMicrophone
        /// Making them, 0 to 1; `downloading` while the speech model comes down first.
        case making(Double, downloading: Bool)
        case failed(String)
    }

    var onMake: (() -> Void)?
    var onCancel: (() -> Void)?
    var onLanguage: ((Locale) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onShow: ((Bool) -> Void)?
    /// The style, and whether the drag goes on.
    var onStyle: ((CaptionStyle, Bool) -> Void)?
    /// A line chosen in the list, by its index in the captions.
    var onSelectLine: ((Int) -> Void)?
    var onText: ((Int, String) -> Void)?
    var onRemoveLine: ((Int) -> Void)?
    var onRemoveAll: (() -> Void)?

    private(set) var state = State.checking
    private var languages: [Locale] = []
    private var lines: [CaptionLine] = []
    /// Lines whose sound the edit cuts or speeds up, which the video leaves out.
    private var cut: [Bool] = []
    private var heights: [CGFloat] = []
    private var style = CaptionStyle()
    private var currentLine: Int?
    /// The list's selection is being set to follow the playhead, not chosen.
    private var following = false

    private let divider = VideoEditorDivider()
    private let title = VideoInspector.caption(L("Captions"))
    private let languagePopup = NSPopUpButton()
    private let makeButton = ENButton(L("Make Captions"), style: .secondary, symbol: "captions.bubble")
    private let progress = NSProgressIndicator()
    private let cancelButton = ENButton(L("Cancel"), style: .secondary, size: .small)
    private lazy var progressRow = NSStackView.horizontal([progress, cancelButton], spacing: 10)
    private let statusNote = VideoInspector.note("")
    private let settingsButton = ENButton(L("Open System Settings"), style: .link)
    private let showSwitch = NSSwitch()
    private lazy var showRow = NSStackView.horizontal([makeLabel(L("Show Captions"), size: 13), Spacer(), showSwitch], spacing: 8)
    private let sizeRow = VideoSliderRow(L("Text Size"), range: CaptionStyle.sizes, identifier: "video.captions.size") {
        "\(Int(($0 / CaptionStyle().size * 100).rounded()))%"
    }
    private lazy var positionControl = VideoInspector.segmented([L("Bottom"), L("Top")], identifier: "video.captions.position", label: L("Position")) { [weak self] index in
        guard let self else { return }
        self.style.position = index == 1 ? .top : .bottom
        self.onStyle?(self.style, false)
    }
    private lazy var backgroundControl = VideoInspector.segmented([L("Dark"), L("Light")], identifier: "video.captions.background", label: L("Background")) { [weak self] index in
        guard let self else { return }
        self.style.appearance = index == 1 ? .light : .dark
        self.onStyle?(self.style, false)
    }
    private let highlightBox = NSButton(checkboxWithTitle: L("Highlight Each Word as It's Said"), target: nil, action: nil)
    private let styleStack = NSStackView()
    private let linesTitle = VideoInspector.caption(L("Lines"))
    private let linesCount = makeLabel("", size: 12, color: Theme.secondaryText)
    private let table = VideoCaptionTable()
    private let tableScroll = NSScrollView()
    private let linesNote = VideoInspector.note(L("Click a line to go to it, and click it again to change its words. Lines the video cuts are dimmed."))
    private let removeAllButton = ENButton(L("Remove Captions"), style: .link)
    private let linesStack = NSStackView()

    /// The list's height at most: about eight lines. Fewer lines make it shorter.
    static let listHeight: CGFloat = 264
    private lazy var listHeight = tableScroll.heightAnchor.constraint(equalToConstant: Self.listHeight)
    private static let textFont = Theme.font(12)

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        orientation = .vertical
        alignment = .leading
        spacing = 12
        languagePopup.font = Theme.font(13)
        languagePopup.setAccessibilityLabel(L("Caption Language"))
        languagePopup.toolTip = L("The language spoken in the recording")
        RecUI.identify(languagePopup, "video.captions.language")
        ClosureTarget.shared.register(languagePopup) { [weak self] in
            guard let self, self.languages.indices.contains(self.languagePopup.indexOfSelectedItem) else { return }
            self.onLanguage?(self.languages[self.languagePopup.indexOfSelectedItem])
        }
        makeButton.toolTip = L("Hears the microphone on this Mac and writes down what's said")
        RecUI.identify(makeButton, "video.captions.make")
        ClosureTarget.shared.register(makeButton) { [weak self] in self?.onMake?() }
        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.controlSize = .small
        progress.setAccessibilityLabel(L("Making Captions"))
        RecUI.identify(progress, "video.captions.progress")
        RecUI.identify(cancelButton, "video.captions.cancel")
        ClosureTarget.shared.register(cancelButton) { [weak self] in self?.onCancel?() }
        RecUI.identify(statusNote, "video.captions.status")
        RecUI.identify(settingsButton, "video.captions.settings")
        ClosureTarget.shared.register(settingsButton) { [weak self] in self?.onOpenSettings?() }

        showSwitch.setAccessibilityLabel(L("Show Captions"))
        RecUI.identify(showSwitch, "video.captions.show")
        ClosureTarget.shared.register(showSwitch) { [weak self] in
            guard let self else { return }
            self.onShow?(self.showSwitch.state == .on)
        }
        sizeRow.onChange = { [weak self] value, continuous in
            guard let self else { return }
            self.style.size = value
            self.onStyle?(self.style, continuous)
        }
        highlightBox.font = Theme.font(13)
        RecUI.identify(highlightBox, "video.captions.highlight")
        ClosureTarget.shared.register(highlightBox) { [weak self] in
            guard let self else { return }
            self.style.highlightsWords = self.highlightBox.state == .on
            self.onStyle?(self.style, false)
        }
        let placement = NSStackView.horizontal([VideoInspector.group(L("Position"), [positionControl], spacing: 6),
                                                VideoInspector.group(L("Background"), [backgroundControl], spacing: 6)], spacing: 12, alignment: .top)
        placement.distribution = .fillEqually
        styleStack.orientation = .vertical
        styleStack.alignment = .leading
        styleStack.spacing = 14
        for view in [showRow, sizeRow, placement, highlightBox] as [NSView] {
            styleStack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: styleStack.widthAnchor).isActive = true
        }

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("line"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsEmptySelection = true
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(L("Caption Lines"))
        RecUI.identify(table, "video.captions.lines")
        table.onDelete = { [weak self] row in self?.onRemoveLine?(row) }
        table.onEdit = { [weak self] row in self?.editLine(row) }
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.autohidesScrollers = true
        tableScroll.drawsBackground = true
        tableScroll.backgroundColor = VideoEditorStyle.raised
        tableScroll.borderType = .noBorder
        tableScroll.wantsLayer = true
        tableScroll.layer?.cornerRadius = 8
        tableScroll.layer?.masksToBounds = true
        tableScroll.translatesAutoresizingMaskIntoConstraints = false
        listHeight.isActive = true
        RecUI.identify(linesNote, "video.captions.linesNote")
        RecUI.identify(removeAllButton, "video.captions.removeAll")
        ClosureTarget.shared.register(removeAllButton) { [weak self] in self?.onRemoveAll?() }
        linesCount.font = Theme.mono(12)
        linesCount.setContentCompressionResistancePriority(.required, for: .horizontal)
        RecUI.identify(linesCount, "video.captions.count")
        let linesHeader = NSStackView.horizontal([linesTitle, Spacer(), linesCount], spacing: 8)
        linesStack.orientation = .vertical
        linesStack.alignment = .leading
        linesStack.spacing = 8
        for view in [linesHeader, tableScroll, linesNote, removeAllButton] as [NSView] { linesStack.addArrangedSubview(view) }
        for view in [linesHeader, tableScroll, linesNote] as [NSView] { view.widthAnchor.constraint(equalTo: linesStack.widthAnchor).isActive = true }
        linesStack.setCustomSpacing(10, after: linesNote)

        // The note and its button together, so the space after them is the same with the button or without.
        let status = NSStackView.vertical([statusNote, settingsButton], spacing: 6)
        statusNote.widthAnchor.constraint(equalTo: status.widthAnchor).isActive = true
        for view in [divider, title, languagePopup, makeButton, progressRow, status, styleStack, linesStack] as [NSView] {
            addArrangedSubview(view)
        }
        for view in [divider, languagePopup, makeButton, progressRow, status, styleStack, linesStack] as [NSView] {
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        setCustomSpacing(18, after: divider)
        setCustomSpacing(8, after: title)
        setCustomSpacing(20, after: status)
        setCustomSpacing(20, after: styleStack)
        refresh(state: .checking)
        refresh(captions: nil, options: VideoCaptionOptions(), cut: [])
    }

    // MARK: Refresh

    /// The languages to choose from, and the one chosen.
    func setLanguages(_ languages: [Locale], chosen: Locale?) {
        if languages.map({ $0.identifier }) != self.languages.map({ $0.identifier }) {
            self.languages = languages
            languagePopup.removeAllItems()
            languagePopup.addItems(withTitles: languages.map(Self.name))
        }
        if let chosen, let index = languages.firstIndex(where: { $0.identifier == chosen.identifier }) { languagePopup.selectItem(at: index) }
        refresh(state: state)
    }

    /// A language's name in NeatShot's own language: "English (United Kingdom)".
    static func name(_ locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    private var chosenName: String {
        languages.indices.contains(languagePopup.indexOfSelectedItem) ? Self.name(languages[languagePopup.indexOfSelectedItem]) : ""
    }

    func refresh(state: State) {
        self.state = state
        var note = L("Made on this Mac from the microphone. Nothing is uploaded.")
        var warns = false, canMake = true, opensSettings = false, making = false
        switch state {
        case .checking:
            break
        case .ready(.ready):
            break
        case .ready(.needsModel):
            note = L("Made on this Mac. The first time, NeatShot downloads the speech model for %@.", chosenName)
        case .ready(.needsPermission):
            note = L("Made on this Mac. The first time, NeatShot asks to use Speech Recognition.")
        case .ready(.denied):
            note = L("Speech Recognition is turned off for NeatShot. Turn it on in System Settings › Privacy & Security › Speech Recognition.")
            warns = true; canMake = false; opensSettings = true
        case .ready(.unsupportedLanguage):
            note = L("Captions can't be made in %@ on this Mac. Choose another language.", chosenName)
            warns = true; canMake = false
        case .ready(.unavailable):
            note = L("Speech recognition isn't available on this Mac.")
            canMake = false
        case .noMicrophone:
            note = CaptionError.noMicrophone.localizedDescription
            canMake = false
        case .making(let done, let downloading):
            making = true
            note = downloading ? L("Downloading the speech model…") : L("Making captions… %d%%", Int((min(max(done, 0), 1) * 100).rounded(.down)))
            progress.doubleValue = min(max(done, 0), 1)
        case .failed(let message):
            note = message
            warns = true
        }
        statusNote.stringValue = note
        statusNote.textColor = warns ? Theme.warningText : Theme.secondaryText
        makeButton.isHidden = making
        makeButton.isEnabled = canMake
        progressRow.isHidden = !making
        settingsButton.isHidden = !opensSettings
        let unavailable = state == .ready(.unavailable) || state == .noMicrophone
        languagePopup.isHidden = unavailable
        languagePopup.isEnabled = !making && !languages.isEmpty
    }

    /// The captions' lines and how they show. `cut` says, for each line, whether the edit leaves its sound out.
    func refresh(captions: RecordingCaptions?, options: VideoCaptionOptions, cut: [Bool]) {
        let lines = captions?.lines ?? []
        let has = !lines.isEmpty
        makeButton.title = captions == nil ? L("Make Captions") : L("Make Captions Again")
        styleStack.isHidden = !has
        linesStack.isHidden = !has
        style = options.style
        showSwitch.state = options.shows ? .on : .off
        sizeRow.set(options.style.size)
        positionControl.selectedSegment = options.style.position == .top ? 1 : 0
        backgroundControl.selectedSegment = options.style.appearance == .light ? 1 : 0
        highlightBox.state = options.style.highlightsWords ? .on : .off
        for control in [positionControl, backgroundControl, highlightBox] as [NSControl] { control.isEnabled = options.shows }
        sizeRow.isEnabled = options.shows
        let flags = cut.count == lines.count ? cut : Array(repeating: false, count: lines.count)
        let kept = flags.filter { !$0 }.count
        linesCount.stringValue = kept == lines.count ? "\(lines.count)" : L("%d of %d", kept, lines.count)
        linesCount.setAccessibilityLabel(L("%d lines", lines.count))
        if lines != self.lines {
            self.lines = lines
            self.cut = flags
            heights = lines.map { height(of: $0.text) }
            fitList()
            currentLine = nil
            table.reloadData()
        } else if flags != self.cut {
            self.cut = flags
            let visible = table.rows(in: table.visibleRect)
            if visible.length > 0 { table.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)), columnIndexes: [0]) }
        }
    }

    /// Picks out the line at the playhead (nil between lines), without going to it; not while a line is being changed.
    func showCurrentLine(_ index: Int?) {
        guard index != currentLine, !isEditingLine else { return }
        currentLine = index
        following = true
        if let index, lines.indices.contains(index) {
            table.selectRowIndexes([index], byExtendingSelection: false)
            table.scrollRowToVisible(index)
        } else {
            table.deselectAll(nil)
        }
        following = false
    }

    private var isEditingLine: Bool {
        guard let editor = window?.firstResponder as? NSTextView, let field = editor.delegate as? NSTextField else { return false }
        return field.isDescendant(of: table)
    }

    /// Scrolls the Sound tab down to the list of lines.
    func revealLines() {
        guard !linesStack.isHidden else { return }
        window?.contentView?.layoutSubtreeIfNeeded()
        tableScroll.scrollToVisible(tableScroll.bounds)
    }

    /// Starts changing a line's words.
    func editLine(_ row: Int) {
        guard lines.indices.contains(row) else { return }
        table.scrollRowToVisible(row)
        guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? VideoCaptionLineCell else { return }
        window?.makeFirstResponder(cell.text)
    }

    /// As tall as the lines, up to `listHeight`.
    private func fitList() {
        listHeight.constant = min(Self.listHeight, max(56, heights.reduce(0, +) + 2))
    }

    private var textWidth: CGFloat {
        let width = table.bounds.width > 0 ? table.bounds.width : 276
        return max(60, width - VideoCaptionLineCell.textInset)
    }

    private func height(of text: String) -> CGFloat {
        let bounds = (text as NSString).boundingRect(with: NSSize(width: textWidth - 4, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                     attributes: [.font: Self.textFont])
        return max(28, ceil(bounds.height) + 12)
    }

    // MARK: List

    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { heights.indices.contains(row) ? heights[row] : 28 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("captionLine")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? VideoCaptionLineCell ?? {
            let made = VideoCaptionLineCell()
            made.identifier = identifier
            made.text.delegate = self
            made.onRemove = { [weak self, weak made] in
                guard let self, let made else { return }
                let row = self.table.row(for: made)
                if row >= 0 { self.onRemoveLine?(row) }
            }
            return made
        }()
        guard lines.indices.contains(row) else { return cell }
        let line = lines[row]
        cell.show(time: line.start, text: line.text, cut: cut.indices.contains(row) && cut[row], font: Self.textFont)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !following, table.selectedRow >= 0 else { return }
        currentLine = table.selectedRow
        onSelectLine?(table.selectedRow)
    }

    func tableViewColumnDidResize(_ notification: Notification) {
        let fitted = lines.map { height(of: $0.text) }
        guard fitted != heights else { return }
        heights = fitted
        fitList()
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<lines.count))
    }

    // MARK: Changing a line

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        let row = table.row(for: field)
        guard lines.indices.contains(row) else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != lines[row].text else { return }
        onText?(row, text)
    }

    /// Esc puts the line's words back; Return keeps the change.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)), let field = control as? NSTextField else { return false }
        let row = table.row(for: field)
        if lines.indices.contains(row) { field.stringValue = lines[row].text }
        field.abortEditing()
        window?.makeFirstResponder(table)
        return true
    }

    #if DEBUG
    var statusForTesting: String { statusNote.stringValue }
    var showsSettingsButtonForTesting: Bool { !settingsButton.isHidden }
    var canMakeForTesting: Bool { !makeButton.isHidden && makeButton.isEnabled }
    var makeTitleForTesting: String { makeButton.title }
    var showsLinesForTesting: Bool { !linesStack.isHidden }
    var languagesForTesting: [String] { languages.map(\.identifier) }
    var chosenLanguageForTesting: String? {
        languages.indices.contains(languagePopup.indexOfSelectedItem) ? languages[languagePopup.indexOfSelectedItem].identifier : nil
    }
    var tableForTesting: NSTableView { table }
    func chooseLanguageForTesting(_ index: Int) {
        languagePopup.selectItem(at: index)
        if languages.indices.contains(index) { onLanguage?(languages[index]) }
    }
    func setShownForTesting(_ on: Bool) { showSwitch.state = on ? .on : .off; onShow?(on) }
    func setStyleForTesting(_ style: CaptionStyle) { self.style = style; onStyle?(style, false) }
    #endif
}

/// The list of lines: ⌫ removes the chosen one and Return changes its words; other plain keys go on to the editor
/// (Space plays).
private final class VideoCaptionTable: NSTableView {
    var onDelete: ((Int) -> Void)?
    var onEdit: ((Int) -> Void)?

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        if plain, [51, 117].contains(event.keyCode), selectedRow >= 0 { onDelete?(selectedRow); return }
        if plain, [36, 76].contains(event.keyCode), selectedRow >= 0 { onEdit?(selectedRow); return }
        // Up and down, Home, End and the page keys move through the list.
        if !plain || [125, 126, 115, 119, 116, 121].contains(event.keyCode) { super.keyDown(with: event); return }
        if let next = nextResponder { next.keyDown(with: event) } else { super.keyDown(with: event) }
    }
}

/// A line in the list: when it starts, its words (changed in place) and a button that removes it.
final class VideoCaptionLineCell: NSTableCellView {
    let time = makeLabel("", size: 11, color: Theme.secondaryText)
    let text = NSTextField(wrappingLabelWithString: "")
    let remove = SymbolButton(symbol: "xmark", label: L("Remove Line"), style: .toolbar, side: 20)
    var onRemove: (() -> Void)?

    /// How much narrower than the row its words are.
    static let textInset: CGFloat = 8 + 48 + 6 + 4 + 20 + 6

    init() {
        super.init(frame: .zero)
        time.font = Theme.mono(11)
        time.alignment = .left
        text.isEditable = true
        text.isSelectable = true
        text.isBordered = false
        text.drawsBackground = false
        text.maximumNumberOfLines = 0
        text.lineBreakMode = .byWordWrapping
        text.cell?.wraps = true
        text.cell?.isScrollable = false
        text.textColor = Theme.text
        text.setAccessibilityLabel(L("Caption Words"))
        textField = text
        remove.pointSize = 10
        ClosureTarget.shared.register(remove) { [weak self] in self?.onRemove?() }
        for view in [time, text, remove] as [NSView] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            time.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            time.widthAnchor.constraint(equalToConstant: 48),
            time.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            text.leadingAnchor.constraint(equalTo: time.trailingAnchor, constant: 6),
            text.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            text.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -4),
            text.trailingAnchor.constraint(equalTo: remove.leadingAnchor, constant: -4),
            remove.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            remove.topAnchor.constraint(equalTo: topAnchor, constant: 4)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(time start: TimeInterval, text words: String, cut: Bool, font: NSFont) {
        // "0:01.5", as the ruler counts.
        time.stringValue = VideoEditorFormat.rulerLabel(start, step: 0.1)
        text.font = font
        text.stringValue = words
        text.preferredMaxLayoutWidth = max(40, bounds.width - Self.textInset)
        alphaValue = cut ? 0.45 : 1
        toolTip = cut ? L("The video leaves this line out: its sound is cut or sped up.") : nil
        setAccessibilityLabel(VideoEditorFormat.clock(start, digits: 1) + ", " + words)
    }

    override func layout() {
        super.layout()
        let width = max(40, bounds.width - Self.textInset)
        if text.preferredMaxLayoutWidth != width { text.preferredMaxLayoutWidth = width }
    }
}
