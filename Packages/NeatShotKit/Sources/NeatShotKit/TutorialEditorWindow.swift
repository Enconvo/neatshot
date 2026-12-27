import Cocoa

private let stepDragType = NSPasteboard.PasteboardType("com.lionheart.enshot.tutorial-step")

/// Edits a recorded guide: step order, titles, notes, markers and redactions, then exports it.
final class TutorialEditorWindow: WorkWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSTextViewDelegate {
    private static var editors: [UUID: TutorialEditorWindow] = [:]
    static var hasUnsavedChanges: Bool { editors.values.contains { $0.hasUnsavedChanges } }
    private(set) var guide: TutorialDocument
    private(set) var selected = 0
    private var lastSaved: Date?
    private var saveTimer: Timer?
    private var hasUnsavedChanges = false
    /// Counts edits, so a background save only clears `hasUnsavedChanges` if nothing changed meanwhile.
    private var editVersion = 0
    private var exporting = false
    private let undo = UndoManager()
    /// Typing in a field is one undo step, registered at its first change.
    private var typingOpen = false
    private var reloadingTable = false
    /// Text editing registers its undo here as whole-guide snapshots, so the fields' own undo is off.
    private lazy var fieldEditor: NSTextView = {
        let editor = NSTextView()
        editor.isFieldEditor = true
        editor.allowsUndo = false
        return editor
    }()
    /// Where autosave writes; tests point this at a temporary folder.
    var saveDirectory = TutorialDocument.directory

    private let titleField = NSTextField()
    private let subtitle = makeLabel("", size: 12, color: Theme.secondaryText)
    private let continueButton = ENButton(L("Continue Recording"), style: .secondary, symbol: "record.circle")
    private let redactButton = ENButton(L("Redact"), style: .secondary, symbol: "eye.slash")
    private let exportButton = ENButton(L("Export"), style: .primary, symbol: "square.and.arrow.up")

    private let table = TutorialStepTable()
    private let emptyList = makeLabel(L("No steps"), size: 12, color: Theme.secondaryText)

    private let previousButton = ENButton(L("Previous"), style: .secondary, size: .small, symbol: "chevron.left")
    private let position = makeLabel("", size: 12, color: Theme.secondaryText)
    private let nextButton = ENButton(L("Next"), style: .secondary, size: .small, symbol: "chevron.right")
    private let editScreenshotButton = ENButton(L("Edit Screenshot"), style: .secondary, size: .small)
    private let mergeButton = ENButton(L("Merge with Next"), style: .secondary, size: .small)
    private let deleteButton = ENButton(L("Delete"), style: .danger, size: .small)
    private let canvas = TutorialStepCanvas()
    private let emptyCanvas = EmptyStateView(symbol: "list.number", title: L("This guide has no steps"),
                                             message: L("Continue recording to add steps."))

    private let stepTitle = NSTextField()
    private let notes = NSTextView()
    private let appValue = makeLabel("", size: 12, lines: 2)
    private let clickValue = makeLabel("", size: 12)
    private let timeValue = makeLabel("", size: 12)
    private var swatches: [SwatchButton] = []
    private let moveMarkerButton = ENButton(L("Move Marker"), style: .secondary, size: .small)
    private let redactionCount = makeLabel("", size: 12, color: Theme.secondaryText)
    private let removeRedactions = ENButton(L("Remove All"), style: .link, size: .small)
    private let inspector = NSStackView()

    private var popover: NSPopover?

    /// Shows `guide`. An editor that is already open keeps its own, newer copy unless `reload`
    /// (the recorder handing back a guide with new steps).
    @discardableResult
    static func open(_ guide: TutorialDocument, reload: Bool = false) -> TutorialEditorWindow? {
        // The recorder is still adding to this guide; editing it too would lose one side's changes.
        if !reload, StepRecorder.shared.isRecording, StepRecorder.shared.guide.id == guide.id {
            Toast.show(L("A recording is already in progress"), symbol: "record.circle"); return nil
        }
        let editor: TutorialEditorWindow
        if let existing = editors[guide.id] { if reload { existing.reload(guide) }; editor = existing }
        else { editor = TutorialEditorWindow(guide: guide); editors[guide.id] = editor }
        editor.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        editor.window?.makeKeyAndOrderFront(nil)
        return editor
    }

    /// Keeps a recording whose final write failed in an editor, so cancelling Quit never loses the in-memory guide.
    static func openUnsaved(_ guide: TutorialDocument) {
        open(guide, reload: true)?.scheduleSave()
    }

    static func prepareAllForQuit(_ completion: @escaping (Bool) -> Void) {
        let open = Array(editors.values)
        guard !open.isEmpty else { completion(true); return }
        var left = open.count, allowed = true
        for editor in open {
            editor.prepareForQuit { saved in
                allowed = allowed && saved; left -= 1
                if left == 0 { completion(allowed) }
            }
        }
    }

    static func openSaved() {
        let panel = NSOpenPanel()
        panel.directoryURL = TutorialDocument.directory
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.init(filenameExtension: "enshotguide") ?? .data]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { open(try guideForOpening(url)) } catch { CaptureUI.show(error) }
    }

    /// Reads a guide file. Autosave writes to the library by id, so a copy from elsewhere whose id
    /// is already in the library (or open) gets a new id instead of replacing that guide.
    static func guideForOpening(_ url: URL, library: URL = TutorialDocument.directory) throws -> TutorialDocument {
        var guide = try TutorialDocument.read(url)
        let saved = TutorialLibrary.url(guide.id, in: library)
        if url.resolvingSymlinksInPath() != saved.resolvingSymlinksInPath(),
           editors[guide.id] != nil || FileManager.default.fileExists(atPath: saved.path) {
            guide.id = UUID()
        }
        return guide
    }

    init(guide: TutorialDocument) {
        self.guide = guide
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 720),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 900, height: 580)
        window.setFrameAutosaveName("ENShot.TutorialEditor")
        super.init(window: window)
        window.delegate = self
        window.title = guide.title.isEmpty ? L("Guide") : guide.title
        build(in: window)
        if window.frame.origin == .zero { window.center() }
        reloadAll()
        lastSaved = FileManager.default.fileExists(atPath: guide.fileURL.path) ? Date() : nil
        updateSubtitle()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Layout

    private func build(in window: NSWindow) {
        let root = TutorialEditorRootView()
        root.onUndo = { [weak self] redo in self?.performUndo(redo: redo) }
        window.contentView = root

        // Header
        let header = TutorialPaneView(fill: Theme.sidebar, edges: [.minY])
        titleField.font = Theme.font(14, .bold)
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.focusRingType = .none
        titleField.placeholderString = L("Guide name")
        titleField.lineBreakMode = .byTruncatingTail
        titleField.delegate = self
        titleField.setAccessibilityLabel(L("Guide name"))
        RecUI.identify(titleField, "tutorial.title")
        let titles = NSStackView.vertical([titleField, subtitle], spacing: 1)
        titleField.widthAnchor.constraint(equalToConstant: 320).isActive = true
        for (button, id, action) in [(continueButton, "tutorial.continue", #selector(continueRecording)),
                                     (redactButton, "tutorial.redact", #selector(toggleRedact)),
                                     (exportButton, "tutorial.export", #selector(showExport))] {
            button.target = self; button.action = action
            RecUI.identify(button, id)
        }
        let headerRow = NSStackView.horizontal([titles, Spacer(), continueButton, redactButton, exportButton], spacing: 8)
        header.addSubview(headerRow)
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 84),
            headerRow.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            headerRow.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            header.heightAnchor.constraint(equalToConstant: 56)
        ])

        // Step list
        let sidebar = TutorialPaneView(fill: Theme.sidebar, edges: [.maxX])
        let listTitle = makeLabel(L("Steps"), size: 12, weight: .bold, color: Theme.secondaryText)
        let listHint = makeLabel(L("Drag to reorder"), size: 12, color: Theme.secondaryText)
        let listHeader = NSStackView.horizontal([listTitle, Spacer(), listHint], spacing: 8)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("step"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 52
        table.intercellSpacing = NSSize(width: 0, height: 4)
        table.backgroundColor = .clear
        table.style = .plain
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self; table.delegate = self
        table.registerForDraggedTypes([stepDragType])
        table.draggingDestinationFeedbackStyle = .gap
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.onDelete = { [weak self] in self?.deleteStep() }
        table.onMove = { [weak self] offset in self?.moveSelected(by: offset) }
        table.menuProvider = { [weak self] row in self?.stepMenu(for: row) }
        table.setAccessibilityLabel(L("Steps"))
        RecUI.identify(table, "tutorial.steps")
        let listScroll = NSScrollView()
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.documentView = table
        // Start in the step list (arrows move between steps), not with the guide's name selected for typing.
        window.initialFirstResponder = table
        // "No steps" sits under the header, where the first step would be, not at the bottom of the empty list.
        let emptyRow = NSStackView.horizontal([emptyList], spacing: 0)
        emptyRow.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 0, right: 6)
        let list = NSStackView.vertical([listHeader, emptyRow, listScroll], spacing: 6)
        for view in [listHeader, listScroll] { view.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true }
        listHeader.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        listScroll.setContentHuggingPriority(.init(1), for: .vertical)
        sidebar.addSubview(list)
        list.pinEdges(to: sidebar, insets: NSEdgeInsets(top: 12, left: 10, bottom: 10, right: 10))
        sidebar.widthAnchor.constraint(equalToConstant: 260).isActive = true

        // Current step
        let center = TutorialPaneView(fill: Theme.canvas)
        for (button, id, action) in [(previousButton, "tutorial.previous", #selector(previousStep)), (nextButton, "tutorial.next", #selector(nextStep)),
                                     (editScreenshotButton, "tutorial.editScreenshot", #selector(editScreenshotClicked)),
                                     (mergeButton, "tutorial.merge", #selector(mergeWithNext)), (deleteButton, "tutorial.delete", #selector(deleteStep))] {
            button.target = self; button.action = action
            RecUI.identify(button, id)
        }
        position.font = Theme.mono(12)
        // "5 / 7" must not be the first thing squeezed out when the buttons are long (ja, zh-Hant).
        position.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let toolbar = NSStackView.horizontal([previousButton, position, nextButton, Spacer(), editScreenshotButton, mergeButton, deleteButton], spacing: 8)
        canvas.onCommit = { [weak self] step in self?.commitCanvas(step) }
        canvas.onNavigate = { [weak self] offset in self?.select(self.map { $0.selected + offset } ?? 0) }
        canvas.onModeChange = { [weak self] _ in self?.updateModeButtons() }
        RecUI.identify(canvas, "tutorial.canvas")
        let stage = NSView()
        stage.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(canvas); canvas.pinEdges(to: stage)
        stage.addSubview(emptyCanvas)
        emptyCanvas.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([emptyCanvas.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
                                     emptyCanvas.centerYAnchor.constraint(equalTo: stage.centerYAnchor)])
        let centerStack = NSStackView.vertical([toolbar, stage], spacing: 10)
        for view in [toolbar, stage] { view.widthAnchor.constraint(equalTo: centerStack.widthAnchor).isActive = true }
        stage.setContentHuggingPriority(.init(1), for: .vertical)
        stage.setContentCompressionResistancePriority(.init(1), for: .vertical)
        center.addSubview(centerStack)
        centerStack.pinEdges(to: center, insets: NSEdgeInsets(top: 16, left: 20, bottom: 8, right: 20))

        // Inspector
        let detail = TutorialPaneView(fill: Theme.card, edges: [.minX])
        stepTitle.font = Theme.font(13)
        stepTitle.placeholderString = L("Step title")
        stepTitle.bezelStyle = .roundedBezel
        stepTitle.delegate = self
        stepTitle.setAccessibilityLabel(L("Step title"))
        RecUI.identify(stepTitle, "tutorial.stepTitle")
        notes.font = Theme.font(13)
        notes.isRichText = false
        notes.allowsUndo = false
        notes.textContainerInset = NSSize(width: 6, height: 7)
        notes.delegate = self
        notes.isVerticallyResizable = true
        notes.autoresizingMask = [.width]
        notes.textContainer?.widthTracksTextView = true
        notes.setAccessibilityLabel(L("Notes"))
        RecUI.identify(notes, "tutorial.notes")
        let notesScroll = NSScrollView()
        notesScroll.documentView = notes
        notesScroll.hasVerticalScroller = true
        notesScroll.autohidesScrollers = true
        notesScroll.borderType = .bezelBorder
        notesScroll.size(height: 104)
        let grid = NSGridView(views: [
            [makeLabel(L("App"), size: 12, color: Theme.secondaryText), appValue],
            [makeLabel(L("Click"), size: 12, color: Theme.secondaryText), clickValue],
            [makeLabel(L("Time"), size: 12, color: Theme.secondaryText), timeValue]
        ])
        grid.rowSpacing = 8; grid.columnSpacing = 8
        grid.column(at: 0).width = 64
        clickValue.font = Theme.mono(12)
        appValue.preferredMaxLayoutWidth = 180

        swatches = TutorialStyle.markerColors.enumerated().map { index, entry in
            let swatch = SwatchButton(color: entry.color, name: entry.name, side: 22, target: self, action: #selector(chooseMarkerColor(_:)))
            swatch.tag = index
            RecUI.identify(swatch, "tutorial.marker.\(index)")
            return swatch
        }
        moveMarkerButton.target = self; moveMarkerButton.action = #selector(moveMarker)
        RecUI.identify(moveMarkerButton, "tutorial.moveMarker")
        let markerRow = NSStackView.horizontal(swatches + [Spacer(), moveMarkerButton], spacing: 8)
        removeRedactions.target = self; removeRedactions.action = #selector(removeAllRedactions)
        RecUI.identify(removeRedactions, "tutorial.removeRedactions")
        let redactionRow = NSStackView.horizontal([redactionCount, Spacer(), removeRedactions], spacing: 8)

        inspector.orientation = .vertical
        inspector.alignment = .leading
        inspector.spacing = 6
        func section(_ title: String, _ content: NSView, after spacing: CGFloat = 16) {
            let label = makeLabel(title, size: 12, color: Theme.secondaryText)
            inspector.addArrangedSubview(label)
            inspector.addArrangedSubview(content)
            content.widthAnchor.constraint(equalTo: inspector.widthAnchor).isActive = true
            inspector.setCustomSpacing(spacing, after: content)
        }
        section(L("Step title"), stepTitle)
        section(L("Notes"), notesScroll)
        inspector.addArrangedSubview(grid)
        inspector.setCustomSpacing(18, after: grid)
        section(L("Click marker"), markerRow, after: 18)
        section(L("Redactions"), redactionRow)
        detail.addSubview(inspector)
        inspector.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            inspector.topAnchor.constraint(equalTo: detail.topAnchor, constant: 18),
            inspector.leadingAnchor.constraint(equalTo: detail.leadingAnchor, constant: 20),
            inspector.trailingAnchor.constraint(equalTo: detail.trailingAnchor, constant: -20),
            detail.widthAnchor.constraint(equalToConstant: 300)
        ])

        let body = NSStackView.horizontal([sidebar, center, detail], spacing: 0, alignment: .top)
        for view in [sidebar, center, detail] { view.heightAnchor.constraint(equalTo: body.heightAnchor).isActive = true }
        center.setContentHuggingPriority(.init(1), for: .horizontal)
        let stack = NSStackView.vertical([header, body], spacing: 0)
        for view in [header, body] { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        body.setContentHuggingPriority(.init(1), for: .vertical)
        root.addSubview(stack)
        stack.pinEdges(to: root)
    }

    // MARK: State → UI

    private var currentStep: TutorialStep? { guide.steps.indices.contains(selected) ? guide.steps[selected] : nil }

    /// Shows a guide saved elsewhere, e.g. after "Continue Recording" added steps.
    private func reload(_ guide: TutorialDocument) {
        saveTimer?.invalidate(); saveTimer = nil
        window?.makeFirstResponder(nil)
        let previousCount = self.guide.steps.count
        self.guide = guide
        undo.removeAllActions()
        typingOpen = false
        hasUnsavedChanges = false
        lastSaved = Date()
        // Continue at the first new step.
        selected = guide.steps.count > previousCount && previousCount > 0 ? previousCount : min(selected, max(0, guide.steps.count - 1))
        reloadAll()
    }

    private func reloadAll() {
        if titleField.currentEditor() == nil { titleField.stringValue = guide.title }
        window?.title = guide.title.isEmpty ? L("Guide") : guide.title
        table.reloadData()
        if guide.steps.isEmpty { selected = 0 } else { selected = min(selected, guide.steps.count - 1) }
        reloadingTable = true
        if !guide.steps.isEmpty { table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false) }
        reloadingTable = false
        table.scrollRowToVisible(selected)
        showStep()
        updateSubtitle()
        for swatch in swatches { swatch.isChosen = swatch.color.hexString == guide.markerNSColor.hexString }
    }

    private func showStep() {
        let step = currentStep
        let count = guide.steps.count
        emptyList.superview?.isHidden = count > 0
        emptyCanvas.isHidden = count > 0
        canvas.isHidden = count == 0
        canvas.markerColor = guide.markerNSColor
        canvas.number = selected + 1
        canvas.nearbySteps = [selected + 1, selected - 1].filter { guide.steps.indices.contains($0) }.map { guide.steps[$0] }
        canvas.step = step
        position.stringValue = count == 0 ? "0 / 0" : "\(selected + 1) / \(count)"
        position.setAccessibilityLabel(L("Step %d of %d", count == 0 ? 0 : selected + 1, count))
        previousButton.isEnabled = selected > 0
        nextButton.isEnabled = selected < count - 1
        mergeButton.isEnabled = selected < count - 1
        deleteButton.isEnabled = step != nil
        editScreenshotButton.isEnabled = step != nil
        redactButton.isEnabled = step != nil
        moveMarkerButton.isEnabled = step != nil
        stepTitle.isEnabled = step != nil
        notes.isEditable = step != nil
        if stepTitle.currentEditor() == nil { stepTitle.stringValue = step?.title ?? "" }
        if window?.firstResponder !== notes { notes.string = step?.note ?? "" }
        appValue.stringValue = step?.sourceDescription ?? "—"
        clickValue.stringValue = step?.clickDescription ?? "—"
        if let step, let start = guide.steps.map(\.createdAt).min() {
            timeValue.stringValue = Format.duration(step.createdAt.timeIntervalSince(start))
        } else { timeValue.stringValue = "—" }
        let redactions = step?.redactions.count ?? 0
        redactionCount.stringValue = redactions == 0 ? L("None") : (redactions == 1 ? L("1 area") : L("%d areas", redactions))
        removeRedactions.isEnabled = redactions > 0
        updateModeButtons()
    }

    private func updateModeButtons() {
        let redacting = canvas.mode == .redact
        redactButton.title = redacting ? L("Done Redacting") : L("Redact")
        redactButton.style = redacting ? .primary : .secondary
        redactButton.setAccessibilityValue(redacting ? L("On") : L("Off"))
        moveMarkerButton.style = canvas.mode == .placeMarker ? .primary : .secondary
    }

    private func updateSubtitle() {
        let steps = guide.steps.count == 1 ? L("1 step") : L("%d steps", guide.steps.count)
        if hasUnsavedChanges { subtitle.stringValue = L("%@ · Saving…", steps) }
        else if let lastSaved { subtitle.stringValue = L("%@ · Autosaved %@", steps, Format.time(lastSaved)) }
        else { subtitle.stringValue = steps }
    }

    private func reloadRow(_ index: Int) {
        guard guide.steps.indices.contains(index) else { return }
        table.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: IndexSet(integer: 0))
    }

    // MARK: Editing

    /// Applies an undoable change to the guide and autosaves it.
    private func change(_ name: String, select newSelection: Int? = nil, _ edit: (inout TutorialDocument) -> Void) {
        typingOpen = false
        let before = guide, beforeSelection = selected
        edit(&guide)
        registerUndo(name, guide: before, selection: beforeSelection)
        if let newSelection { selected = newSelection }
        reloadAll()
        scheduleSave()
    }

    private func registerUndo(_ name: String, guide previous: TutorialDocument, selection: Int) {
        undo.registerUndo(withTarget: self) { editor in
            editor.window?.makeFirstResponder(nil)
            editor.typingOpen = false
            let current = editor.guide, currentSelection = editor.selected
            editor.guide = previous
            editor.selected = selection
            editor.registerUndo(name, guide: current, selection: currentSelection)
            editor.canvas.mode = .normal
            editor.reloadAll()
            editor.scheduleSave()
        }
        undo.setActionName(name)
    }

    private func scheduleSave() {
        hasUnsavedChanges = true
        editVersion += 1
        updateSubtitle()
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in self?.saveInBackground() }
    }

    /// Autosave: encoding every screenshot takes long enough to stall typing, so it happens off the main thread.
    private func saveInBackground() {
        saveTimer?.invalidate(); saveTimer = nil
        guard hasUnsavedChanges else { return }
        let snapshot = guide, directory = saveDirectory, version = editVersion
        TutorialDocument.saveQueue.async { [weak self] in
            let result = Result { try snapshot.save(in: directory) }
            DispatchQueue.main.async { self?.didSave(result, version: version) }
        }
    }

    private func didSave(_ result: Result<Void, Error>, version: Int) {
        switch result {
        case .success:
            lastSaved = Date()
            if version == editVersion { hasUnsavedChanges = false }
            updateSubtitle()
        case .failure(let error):
            CaptureUI.show(error)
        }
    }

    /// Saves before the window closes or the recorder takes the guide, after any autosave being written.
    @discardableResult
    private func saveNow() -> Bool {
        saveTimer?.invalidate(); saveTimer = nil
        guard hasUnsavedChanges else { return true }
        // Let an autosave that is being written finish first, so it can't land after this one.
        TutorialDocument.saveQueue.sync {}
        do {
            try guide.save(in: saveDirectory)
            hasUnsavedChanges = false
            lastSaved = Date()
            updateSubtitle()
            return true
        } catch {
            CaptureUI.show(error)
            return false
        }
    }

    /// Unlike willTerminate, this can refuse Quit when saving fails, and it leaves the main queue free while
    /// earlier autosaves finish. Edits arriving during this write remain dirty and also cancel Quit.
    func prepareForQuit(_ completion: @escaping (Bool) -> Void) {
        commitFields()
        saveTimer?.invalidate(); saveTimer = nil
        let snapshot = guide, directory = saveDirectory, version = editVersion, needsSave = hasUnsavedChanges
        TutorialDocument.saveQueue.async {
            let result = Result { if needsSave { try snapshot.save(in: directory) } }
            DispatchQueue.main.async {
                if needsSave { self.didSave(result, version: version) }
                switch result {
                case .success: completion(!self.hasUnsavedChanges)
                case .failure: completion(false)
                }
            }
        }
    }

    /// The canvas only moves the marker and edits redactions; its copy of the step may have an older
    /// title or note, so only those two change.
    private func commitCanvas(_ step: TutorialStep) {
        guard let index = guide.steps.firstIndex(where: { $0.id == step.id }) else { return }
        let name = step.redactions != guide.steps[index].redactions ? L("Redact") : L("Move Marker")
        change(name) {
            $0.steps[index].clickPoint = step.clickPoint
            $0.steps[index].redactions = step.redactions
        }
        reloadRow(index)
    }

    func select(_ index: Int) {
        guard guide.steps.indices.contains(index) else { return }
        window?.makeFirstResponder(nil)
        canvas.mode = .normal
        let previous = selected
        selected = index
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
        showStep()
        reloadRow(previous); reloadRow(index)
    }

    @objc private func previousStep() { select(selected - 1) }
    @objc private func nextStep() { select(selected + 1) }

    @objc func mergeWithNext() {
        guard selected < guide.steps.count - 1 else { return }
        let index = selected
        change(L("Merge with Next")) { $0.mergeStep(at: index) }
        Toast.show(L("Steps merged"), detail: L("The next step's title was added to the notes."), symbol: "arrow.triangle.merge")
    }

    @objc func deleteStep() {
        guard currentStep != nil else { return }
        let index = selected
        change(L("Delete Step"), select: max(0, min(index, guide.steps.count - 2))) { $0.deleteStep(at: index) }
    }

    @objc private func toggleRedact() {
        guard currentStep != nil else { return }
        canvas.mode = canvas.mode == .redact ? .normal : .redact
        window?.makeFirstResponder(canvas)
    }

    @objc private func moveMarker() {
        guard currentStep != nil else { return }
        canvas.mode = canvas.mode == .placeMarker ? .normal : .placeMarker
        window?.makeFirstResponder(canvas)
    }

    @objc private func removeAllRedactions() {
        guard let step = currentStep, !step.redactions.isEmpty else { return }
        let index = selected
        change(L("Remove Redactions")) { $0.steps[index].redactions = [] }
        reloadRow(index)
    }

    @objc private func chooseMarkerColor(_ sender: SwatchButton) {
        let hex = TutorialStyle.markerColors[sender.tag].color.hexString
        guard hex != guide.markerColor else { reloadAll(); return }
        change(L("Marker Color")) { $0.markerColor = hex }
    }

    // MARK: Step screenshots

    @objc private func editScreenshotClicked() { editScreenshot() }

    /// Opens the step's screenshot in the image editor as the step shows it: redactions included, without the marker.
    /// Save there puts the edited screenshot back into this step, as one undoable change; nothing goes to history.
    /// A step whose screenshot is already open brings that editor to the front. `opened` gets the editor (at once
    /// for a screenshot that isn't large).
    func editScreenshot(opened: ((ProjectEditorController) -> Void)? = nil) {
        guard let step = currentStep else { return }
        let guideID = guide.id, stepID = step.id, directory = saveDirectory
        let id = Self.screenshotDocumentID(guide: guideID, step: stepID)
        if let editor = ProjectEditorController.showOpenEditor(id) { opened?(editor); return }
        let title = step.title.isEmpty ? L("Step %d", selected + 1) : step.title, saveTitle = L("Save to Guide")
        // Burning in the redactions and encoding a large screenshot take a while; the work may not call L().
        CaptureWork.run(pixels: step.pixelCount, title: L("Preparing screenshot…"), {
            Result { () throws -> CaptureDocument in
                var document = try CaptureDocument(image: step.redactedImage(), logicalSize: step.logicalSize, title: title, sourceApp: step.appName)
                document.id = id
                document.createdAt = step.createdAt
                document.kind = nil
                return document
            }
        }) { result in
            switch result {
            case .success(let document):
                // Only ids are kept: the step is found again when saving, wherever its guide is by then.
                let editor = ProjectEditorController.open(document, saveTitle: saveTitle) { edited, png in
                    try Self.replaceScreenshot(of: stepID, in: guideID, directory: directory, with: edited, png: png)
                }
                opened?(editor)
            case .failure(let error): CaptureUI.show(error)
            }
        }
    }

    /// The image editor's document for a step: the same step of the same guide always gets the same id, so asking
    /// again finds its open editor, while a copy of the guide (same steps, new guide id) gets its own. Version and
    /// variant bits cancel out, so the id can't be one of history's random ones.
    static func screenshotDocumentID(guide: UUID, step: UUID) -> UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        withUnsafeBytes(of: guide.uuid) { a in withUnsafeBytes(of: step.uuid) { b in for i in 0..<16 { bytes[i] = a[i] ^ b[i] } } }
        return NSUUID(uuidBytes: bytes) as UUID
    }

    /// Puts a screenshot saved in the image editor into step `stepID` of guide `guideID`: through the guide's open
    /// editor, else into its saved file in `directory`. Throws, so the image editor keeps the changes, when the step or
    /// the guide is gone, and while the guide is being recorded (the recorder's copy would replace this change).
    static func replaceScreenshot(of stepID: UUID, in guideID: UUID, directory: URL, with edited: CaptureDocument, png: Data) throws {
        if StepRecorder.shared.isRecording, StepRecorder.shared.guide.id == guideID { throw TutorialScreenshotError.recording }
        if let editor = editors[guideID] { try editor.replaceScreenshot(of: stepID, with: edited, png: png); return }
        // Closed meanwhile: closing saved it, and no editor will write it again until it is opened.
        TutorialDocument.saveQueue.sync {}
        guard var guide = try? TutorialLibrary.load(guideID, in: directory),
              let index = guide.steps.firstIndex(where: { $0.id == stepID }) else { throw TutorialScreenshotError.stepMissing }
        guide.steps[index] = try guide.steps[index].replacingScreenshot(with: edited, png: png)
        try guide.save(in: directory)
        Toast.show(L("Saved to “%@”", guide.title.isEmpty ? L("Guide") : guide.title), symbol: "checkmark.circle")
    }

    /// One undoable change, autosaved like any other.
    private func replaceScreenshot(of stepID: UUID, with edited: CaptureDocument, png: Data) throws {
        guard let index = guide.steps.firstIndex(where: { $0.id == stepID }) else { throw TutorialScreenshotError.stepMissing }
        let step = try guide.steps[index].replacingScreenshot(with: edited, png: png)
        change(L("Edit Screenshot")) { $0.steps[index] = step }
    }

    @objc private func continueRecording() {
        guard !StepRecorder.shared.isRecording else {
            Toast.show(L("A recording is already in progress"), symbol: "record.circle"); return
        }
        commitFields()
        guard saveNow() else { return }
        StepRecorder.shared.start(appendingTo: guide)
        if StepRecorder.shared.isRecording { window?.orderOut(nil) }
    }

    // MARK: Export

    @objc private func showExport() {
        commitFields()
        if let popover, popover.isShown { popover.close(); return }
        guard !exporting else { return }
        let controller = TutorialExportViewController(guide: guide)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        controller.onCancel = { [weak popover] in popover?.close() }
        controller.onExport = { [weak self, weak popover] format, options in
            popover?.close()
            self?.export(format: format, options: options)
        }
        self.popover = popover
        popover.show(relativeTo: exportButton.bounds, of: exportButton, preferredEdge: .maxY)
    }

    /// The export's suggested name: the title is anyone's text (an opened file's), so it goes through FileNaming like
    /// capture names do: no separators, control or direction-changing characters, no leading dot.
    var fileBaseName: String {
        let name = FileNaming.name(template: "{title}", title: guide.title)
        return guide.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L("Guide") : name
    }

    func export(format: TutorialExportOptions.Format, options: TutorialExportOptions) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        switch format {
        case .html: panel.nameFieldStringValue = fileBaseName + ".html"; panel.allowedContentTypes = [.html]
        case .markdown: panel.nameFieldStringValue = fileBaseName; panel.message = L("Markdown exports a folder with README.md and an images folder.")
        case .pdf: panel.nameFieldStringValue = fileBaseName + ".pdf"; panel.allowedContentTypes = [.pdf]
        }
        let guide = self.guide
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.setExporting(true)
            let finished = MediaWork.begin()
            // Rendering every screenshot takes seconds for long guides; the window stays responsive.
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result {
                    switch format {
                    case .html: try guide.html(options: options).write(to: url, atomically: true, encoding: .utf8)
                    case .markdown: try guide.exportMarkdown(to: url, options: options)
                    case .pdf: try guide.exportPDF(to: url, options: options)
                    }
                }
                DispatchQueue.main.async {
                    defer { finished() }
                    self?.setExporting(false)
                    switch result {
                    case .success:
                        Toast.show(L("Guide exported"), detail: url.lastPathComponent, symbol: "checkmark.circle")
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    case .failure(let error): CaptureUI.show(error)
                    }
                }
            }
        }
    }

    private func setExporting(_ exporting: Bool) {
        self.exporting = exporting
        exportButton.isEnabled = !exporting
        exportButton.title = exporting ? L("Exporting…") : L("Export")
    }

    // MARK: Text

    private func commitFields() {
        guard let window else { return }
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor { window.endEditing(for: nil) }
    }

    /// Ends text editing first so the restored guide shows in every field.
    private func performUndo(redo: Bool) {
        window?.makeFirstResponder(nil)
        typingOpen = false
        if redo { if undo.canRedo { undo.redo() } } else if undo.canUndo { undo.undo() }
    }

    private func beginTyping() {
        guard !typingOpen else { return }
        registerUndo(L("Typing"), guide: guide, selection: selected)
        typingOpen = true
    }

    func controlTextDidEndEditing(_ obj: Notification) { typingOpen = false }
    func textDidEndEditing(_ notification: Notification) { typingOpen = false }

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        client is NSTextField ? fieldEditor : nil
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        beginTyping()
        if field === titleField {
            guide.title = field.stringValue
            window?.title = guide.title.isEmpty ? L("Guide") : guide.title
        } else if field === stepTitle, guide.steps.indices.contains(selected) {
            guide.steps[selected].title = field.stringValue
            reloadRow(selected)
            canvas.step = guide.steps[selected]
        }
        scheduleSave()
    }

    func textDidChange(_ notification: Notification) {
        guard notification.object as? NSTextView === notes, guide.steps.indices.contains(selected) else { return }
        beginTyping()
        guide.steps[selected].note = notes.string
        scheduleSave()
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { guide.steps.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { TutorialStepRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("tutorial.step")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? TutorialStepCell ?? {
            let cell = TutorialStepCell(frame: .zero); cell.identifier = id; return cell
        }()
        cell.configure(index: row, step: guide.steps[row], color: guide.markerNSColor, selected: row == selected)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard !reloadingTable, row >= 0, row != selected else { return }
        let previous = selected
        window?.makeFirstResponder(table)
        canvas.mode = .normal
        selected = row
        showStep()
        reloadRow(previous); reloadRow(row)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: stepDragType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === table else { return [] }
        if operation == .on { tableView.setDropRow(row, dropOperation: .above) }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let string = info.draggingPasteboard.pasteboardItems?.first?.string(forType: stepDragType), let source = Int(string) else { return false }
        return moveStep(from: source, toRow: row)
    }

    /// Moves the selected step up (-1) or down (1).
    func moveSelected(by offset: Int) {
        let destination = selected + offset
        guard guide.steps.indices.contains(selected), guide.steps.indices.contains(destination) else { return }
        moveStep(from: selected, toRow: offset > 0 ? destination + 1 : destination)
    }

    /// Reordering, merging and deleting for a step, also reachable without dragging (VoiceOver, keyboard).
    func stepMenu(for row: Int) -> NSMenu {
        if row != selected { select(row) }
        let menu = NSMenu(title: L("Steps"))
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = [], enabled: Bool) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        let count = guide.steps.count
        let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
        add(L("Move Up"), #selector(moveStepUp), key: up, modifiers: [.command, .option], enabled: row > 0)
        add(L("Move Down"), #selector(moveStepDown), key: down, modifiers: [.command, .option], enabled: row < count - 1)
        menu.addItem(.separator())
        add(L("Merge with Next"), #selector(mergeWithNext), enabled: row < count - 1)
        add(L("Delete Step"), #selector(deleteStep), key: "\u{8}", enabled: true)
        return menu
    }

    @objc private func moveStepUp() { moveSelected(by: -1) }
    @objc private func moveStepDown() { moveSelected(by: 1) }

    /// `row` is a table drop position (0…count), as in "insert above this row".
    @discardableResult
    func moveStep(from source: Int, toRow row: Int) -> Bool {
        let destination = source < row ? row - 1 : row
        guard guide.steps.indices.contains(source), guide.steps.indices.contains(destination), source != destination else { return false }
        let selectedID = currentStep?.id
        change(L("Reorder Steps")) { $0.moveStep(from: source, to: destination) }
        if let selectedID, let index = guide.steps.firstIndex(where: { $0.id == selectedID }) { select(index) }
        return true
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        commitFields()
        popover?.close()
        if hasUnsavedChanges { return saveNow() }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        if hasUnsavedChanges { saveNow() }
        saveTimer?.invalidate(); saveTimer = nil
        Self.editors.removeValue(forKey: guide.id)
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { undo }
}

/// Routes ⌘Z / ⇧⌘Z to the editor, which works without an Edit menu.
final class TutorialEditorRootView: NSView {
    var onUndo: ((_ redo: Bool) -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.charactersIgnoringModifiers?.lowercased() == "z", flags.contains(.command), let onUndo {
            onUndo(flags.contains(.shift))
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
