import Cocoa

/// Tabs of the editor's right-hand inspector.
enum EditorInspectorTab: Int, CaseIterable {
    case annotate, beautify, info
    var title: String {
        switch self {
        case .annotate: return L("Annotate")
        case .beautify: return L("Beautify")
        case .info: return L("Info")
        }
    }
}

/// Header and footer surfaces of the editor window.
enum EditorColors {
    static let bar = NSColor.dynamic(light: NSColor(hex: 0xF8F8F8), dark: NSColor(hex: 0x272727))
    static let unsaved = NSColor.dynamic(light: NSColor(hex: 0xC76A00), dark: NSColor(hex: 0xF2B26B))
}

/// Gives a view both the UI identifier (used by tests) and the accessibility identifier (used by UI automation).
func editorTag(_ view: NSView, _ identifier: String) {
    view.identifier = NSUserInterfaceItemIdentifier(identifier)
    view.setAccessibilityIdentifier(identifier)
}

/// A filled rectangle that follows light and dark mode.
func editorFill(_ color: NSColor) -> CardView {
    let view = CardView(fill: color, border: nil, radius: 0)
    return view
}

/// Empty space in the header drags the window.
private final class EditorBarView: CardView {
    override var mouseDownCanMoveWindow: Bool { true }
}

/// Keeps a document smaller than the visible area centered.
final class EditorCenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        let frame = document.frame
        if rect.width > frame.width { rect.origin.x = frame.midX - rect.width / 2 }
        if rect.height > frame.height { rect.origin.y = frame.midY - rect.height / 2 }
        return rect
    }
}

/// Underlined tab button of the inspector.
final class EditorTabButton: NSButton {
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            // The underline and weight cross-fade from the old tab to the new one.
            RecordingMotion.crossFade(self, duration: 0.16)
            needsDisplay = true
            setAccessibilityValue(isChosen ? L("Selected") : nil)
        }
    }
    init(_ title: String, target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        self.title = title
        toolTip = title
        self.target = target; self.action = action
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        isBordered = false
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.radioButton)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private var font13: NSFont { Theme.font(13, isChosen ? .semibold : .regular) }
    override var intrinsicContentSize: NSSize {
        let width = (title as NSString).size(withAttributes: [.font: Theme.font(13, .semibold)]).width
        return NSSize(width: ceil(width) + 20, height: 33)
    }
    override func draw(_ dirtyRect: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font13, .foregroundColor: isChosen ? Theme.text : Theme.secondaryText]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2 + 1), withAttributes: attributes)
        if isChosen {
            Theme.brandMark.setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: 2).fill()
        }
    }
}

/// Rounded choice button for presets ("Social 16:9").
final class EditorPillButton: NSButton {
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            needsDisplay = true
            setAccessibilityValue(isChosen ? L("Selected") : nil)
        }
    }
    var dashed = false { didSet { needsDisplay = true } }
    init(_ title: String, target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        self.title = title
        toolTip = title
        self.target = target; self.action = action
        isBordered = false
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var intrinsicContentSize: NSSize {
        NSSize(width: min(240, ceil((title as NSString).size(withAttributes: [.font: Theme.font(12, .semibold)]).width) + 22), height: 28)
    }
    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        (isChosen ? Theme.brandTint : (isHighlighted ? Theme.fill : Theme.card)).setFill(); path.fill()
        (isChosen ? Theme.brandMark : Theme.strongLine).setStroke()
        if dashed { path.setLineDash([3, 2], count: 2, phase: 0) }
        path.lineWidth = 1; path.stroke()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center; paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(12, isChosen || dashed ? .semibold : .regular), .paragraphStyle: paragraph,
                                                         .foregroundColor: isChosen || dashed ? Theme.brandText : Theme.text]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(in: NSRect(x: 11, y: (bounds.height - size.height) / 2, width: max(0, bounds.width - 22), height: size.height), withAttributes: attributes)
    }
}

/// ⌘S saves wherever the focus is: canvas, title fields, a text annotation or the layer list.
private final class EditorWindow: NSWindow {
    var onSave: (() -> Void)?
    /// ⌘P: the app has no File menu.
    var onPrint: (() -> Void)?
    /// ⌘+ (or ⌘=), ⌘−, ⌘0 for Actual Size and ⌘9 to fit, as in Preview and NeatShot's pins.
    var onZoom: ((EditorZoomKey) -> Void)?
    var onInsertImage: ((_ capture: Bool) -> Void)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers.subtracting(.shift) == .command, attachedSheet == nil,
           event.charactersIgnoringModifiers?.lowercased() == "i", let onInsertImage {
            onInsertImage(modifiers.contains(.shift)); return true
        }
        if modifiers == .command, attachedSheet == nil {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "s": onSave?(); return true
            case "p": onPrint?(); return true
            default: break
            }
        }
        // ⌘+ is ⌘⇧= on most layouts.
        if modifiers.subtracting(.shift) == .command, attachedSheet == nil, let onZoom {
            switch event.charactersIgnoringModifiers {
            case "=", "+": onZoom(.zoomIn); return true
            case "-": onZoom(.zoomOut); return true
            case "0": onZoom(.actualSize); return true
            case "9": onZoom(.fit); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

enum EditorZoomKey { case zoomIn, zoomOut, actualSize, fit }

final class ProjectEditorController: WorkWindowController, NSWindowDelegate {
    private var isClosed = false
    private var insertionRequest: UUID?
    static var captureImage: (@escaping (Result<CaptureDocument?, Error>) -> Void) -> Bool = {
        ScreenshotCoordinator.shared.captureForInsertion($0)
    }
    private static var editors: [UUID: ProjectEditorController] = [:]
    let canvas: ProjectCanvasView
    /// Called on the main thread when a save finished successfully, and only then, with the document as saved;
    /// also when the editor was closed while it was written.
    var onSaved: ((CaptureDocument) -> Void)?
    /// nil saves to history. Set for a document that isn't a capture of its own (a tutorial step's screenshot):
    /// Save renders it and hands the PNG here instead, which keeps it or throws to leave the changes unsaved.
    private let writeBack: ((CaptureDocument, Data) throws -> Void)?
    private(set) var inspectorTab: EditorInspectorTab = .annotate
    private(set) var isDirty = false
    /// Counts changes, so a save that finishes after more changes were made doesn't mark them saved.
    private var changeVersion = 0
    /// `changeVersion` of the newest save still being written, if any.
    private var savingVersion: Int?
    /// These very changes are being written: Save has nothing to add, and the footer says "Saving…".
    private var isSavingChanges: Bool { isDirty && savingVersion == changeVersion }
    /// Close once the save being written finishes ("Save" when closing, or closing during ⌘S).
    private var closesAfterSave = false
    /// The title as last saved, to tell a rename made here from one made in history.
    private var savedTitle: String
    /// The history the document is in; nil while it isn't in one (never saved, or deleted there since).
    private var historyStore: CaptureStore?
    private var fitsToWindow = true
    private var observers: [NSObjectProtocol] = []

    private let scroll = NSScrollView()
    private let titleField = NSTextField()
    private lazy var titleWidth = titleField.widthAnchor.constraint(equalToConstant: 160)
    private let dirtyDot = CardView(fill: EditorColors.unsaved, border: nil, radius: 3.5)
    private let toolStrip = CardView(fill: Theme.card, border: Theme.line, radius: 9)
    private var toolButtons: [AnnotationTool: SymbolButton] = [:]
    private var selectButton: SymbolButton!
    private var cropButton: SymbolButton!
    private var undoButton: SymbolButton!
    private var redoButton: SymbolButton!
    private let saveButton = ENButton(L("Save Changes"), style: .primary)
    /// Drag, beside Copy: the image dragged into another app.
    let dragHandle = EditorDragHandle()
    private let compareControl = NSSegmentedControl(labels: [L("Original"), L("Beautified")], trackingMode: .selectOne, target: nil, action: nil)
    private let zoomLabel = NSButton(title: "100%", target: nil, action: nil)
    private let hintLabel = makeLabel("", size: 12, color: Theme.secondaryText)
    private let sizeLabel = makeLabel("", size: 12, color: Theme.secondaryText)
    private let countLabel = makeLabel("", size: 12, color: Theme.secondaryText)
    private let statusDot = CardView(fill: EditorColors.unsaved, border: nil, radius: 3.5)
    private let statusLabel = makeLabel("", size: 12, weight: .semibold, color: Theme.warningText)
    private var tabButtons: [EditorTabButton] = []
    private let annotatePane: EditorAnnotatePane
    /// Built the first time their tab is shown: most edits never leave Annotate, and both panes cost a fifth of opening.
    private lazy var beautifyPane: EditorBeautifyPane = installPane(EditorBeautifyPane(canvas: canvas), "editor.pane.beautify")
    private lazy var infoPane: EditorInfoPane = {
        let pane = installPane(EditorInfoPane(canvas: canvas), "editor.pane.info")
        pane.isHistoryCapture = writeBack == nil
        pane.onRename = { [weak self] title in self?.rename(title) }
        return pane
    }()
    private var builtPanes: Set<EditorInspectorTab> = [.annotate]
    /// Speak After Each Shape: the tool strip's mic, and the labels said after each shape (`SpokenLabels`).
    private lazy var spokenLabels = SpokenLabelController(canvas: canvas)
    private var inspectorView: NSView!
    private var inspectorTabLine: NSView!

    static func open(_ document: CaptureDocument, inspector: EditorInspectorTab) {
        let editor = present(document.id) { ProjectEditorController(document: document) }
        editor.selectInspector(inspector)
    }

    static func open(_ document: CaptureDocument) { present(document.id) { ProjectEditorController(document: document) } }

    /// A delivery that could not be saved or copied still owns its pixels, and closing must ask to save them.
    @discardableResult
    static func openUnsaved(_ document: CaptureDocument) -> ProjectEditorController {
        let editor = present(document.id) { ProjectEditorController(document: document) }
        editor.documentChanged()
        return editor
    }

    /// Opens a document that isn't a capture in history, such as a tutorial step's screenshot. Nothing is written to
    /// history: Save renders the image (in the background when it is large) and hands the PNG to `writeBack` on the main
    /// thread, which keeps it or throws (its step was deleted meanwhile), leaving the changes unsaved. `saveTitle` says
    /// where Save puts them. An editor already open for `document.id` comes to the front instead.
    @discardableResult
    static func open(_ document: CaptureDocument, saveTitle: String, writeBack: @escaping (CaptureDocument, Data) throws -> Void) -> ProjectEditorController {
        present(document.id) { ProjectEditorController(document: document, saveTitle: saveTitle, writeBack: writeBack) }
    }

    /// Brings the editor open for document `id` to the front; nil when there is none.
    static func showOpenEditor(_ id: UUID) -> ProjectEditorController? {
        guard let editor = editors[id] else { return nil }
        return present(id) { editor }
    }

    @discardableResult
    private static func present(_ id: UUID, make: () -> ProjectEditorController) -> ProjectEditorController {
        let editor = editors[id] ?? make()
        editors[id] = editor
        editor.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        editor.window?.makeKeyAndOrderFront(nil)
        editor.window?.makeFirstResponder(editor.canvas)
        return editor
    }

    #if DEBUG
    /// How long the parts of the last editor's opening took, in milliseconds.
    static var openPartsForTesting: [(part: String, ms: Double)] = []
    #endif

    init(document: CaptureDocument, saveTitle: String? = nil, writeBack: ((CaptureDocument, Data) throws -> Void)? = nil) {
        #if DEBUG
        var lap = CFAbsoluteTimeGetCurrent()
        Self.openPartsForTesting = []
        func mark(_ part: String) {
            let now = CFAbsoluteTimeGetCurrent()
            Self.openPartsForTesting.append((part, (now - lap) * 1000)); lap = now
        }
        #else
        func mark(_ part: String) {}
        #endif
        canvas = ProjectCanvasView(document: document)
        mark("canvas")
        self.writeBack = writeBack
        savedTitle = document.title
        historyStore = writeBack == nil && CaptureStore.shared.entry(document.id) != nil ? CaptureStore.shared : nil
        mark("history entry")
        annotatePane = EditorAnnotatePane(canvas: canvas)
        mark("annotate pane")
        if let saveTitle { saveButton.title = saveTitle }
        let window = EditorWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 780),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // An empty unified toolbar makes the title bar as tall as the header, so the
        // window buttons line up with it; the header itself lives in the content view.
        window.toolbar = NSToolbar(identifier: "ENShot.Editor")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.title = document.title
        window.minSize = NSSize(width: 1000, height: 560)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.center()
        super.init(window: window)
        mark("window")
        window.delegate = self
        window.onSave = { [weak self] in self?.saveChanges() }
        window.onPrint = { [weak self] in self?.printImage() }
        window.onInsertImage = { [weak self] capture in
            if capture { self?.insertScreenshot() } else { self?.annotatePane.addImageChosen() }
        }
        annotatePane.onCaptureImage = { [weak self] in self?.insertScreenshot() }
        window.onZoom = { [weak self] key in
            switch key {
            case .zoomIn: self?.zoomIn()
            case .zoomOut: self?.zoomOut()
            case .actualSize: self?.zoomActualSize()
            case .fit: self?.zoomFit()
            }
        }
        buildLayout(in: window)
        mark("views")
        wireCanvas()
        window.initialFirstResponder = canvas
        window.contentView?.layoutSubtreeIfNeeded()
        mark("layout")
        zoomToFit()
        mark("fit")
        refreshAll()
        mark("refresh")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    // MARK: Layout

    private func buildLayout(in window: NSWindow) {
        let root = editorFill(Theme.card)
        window.contentView = root

        let header = buildHeader()
        let footer = buildFooter()
        let canvasArea = buildCanvasArea()
        let inspector = buildInspector()
        let headerLine = editorFill(Theme.line), footerLine = editorFill(Theme.line), inspectorLine = editorFill(Theme.line)
        for view in [header, headerLine, canvasArea, inspectorLine, inspector, footerLine, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 52),
            headerLine.topAnchor.constraint(equalTo: header.bottomAnchor),
            headerLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            headerLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            headerLine.heightAnchor.constraint(equalToConstant: 1),
            canvasArea.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            canvasArea.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvasArea.bottomAnchor.constraint(equalTo: footerLine.topAnchor),
            inspectorLine.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            inspectorLine.bottomAnchor.constraint(equalTo: footerLine.topAnchor),
            inspectorLine.leadingAnchor.constraint(equalTo: canvasArea.trailingAnchor),
            inspectorLine.widthAnchor.constraint(equalToConstant: 1),
            inspector.topAnchor.constraint(equalTo: headerLine.bottomAnchor),
            inspector.bottomAnchor.constraint(equalTo: footerLine.topAnchor),
            inspector.leadingAnchor.constraint(equalTo: inspectorLine.trailingAnchor),
            inspector.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            inspector.widthAnchor.constraint(equalToConstant: 300),
            footerLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerLine.heightAnchor.constraint(equalToConstant: 1),
            footerLine.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 32)
        ])
    }

    private func buildHeader() -> NSView {
        let header = EditorBarView(fill: EditorColors.bar, border: nil, radius: 0)

        titleField.stringValue = canvas.document.title
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.focusRingType = .none
        titleField.font = Theme.font(13, .semibold)
        titleField.textColor = Theme.text
        titleField.lineBreakMode = .byTruncatingTail
        titleField.cell?.isScrollable = true
        titleField.placeholderString = L("Project Name")
        titleField.setAccessibilityLabel(L("Project Name"))
        titleField.target = self; titleField.action = #selector(titleEdited)
        titleField.cell?.sendsActionOnEndEditing = true
        // A step's screenshot is named in its guide; a name typed here would go nowhere.
        titleField.isEditable = writeBack == nil
        titleField.isSelectable = writeBack == nil
        editorTag(titleField, "editor.title")
        titleWidth.isActive = true
        dirtyDot.size(width: 7, height: 7)
        dirtyDot.toolTip = L("Unsaved changes")

        selectButton = SymbolButton(symbol: "cursorarrow", label: L("Select %@", "V"), side: 30, target: self, action: #selector(chooseSelect))
        editorTag(selectButton, "editor.tool.select")
        var strip: [NSView] = [selectButton, divider()]
        for tool in AnnotationTool.toolbarOrder {
            let button = SymbolButton(symbol: tool.symbolName, label: tool.tooltip, side: 30, target: self, action: #selector(chooseTool(_:)))
            button.tag = tool.rawValue
            editorTag(button, "editor.tool." + String(describing: tool))
            toolButtons[tool] = button
            strip.append(button)
        }
        cropButton = SymbolButton(symbol: "crop", label: L("Crop %@", "C"), side: 30, target: self, action: #selector(chooseCrop))
        editorTag(cropButton, "editor.tool.crop")
        strip += [divider(), cropButton, divider(), spokenLabels.toggleButton]
        editorTag(spokenLabels.toggleButton.button, "editor.tool.speak")
        for case let button as SymbolButton in strip { button.animatesStates = true }
        let toolStack = NSStackView.horizontal(strip, spacing: 2)
        toolStack.setAccessibilityRole(.toolbar)
        toolStack.setAccessibilityLabel(L("Annotation tools"))
        toolStrip.addSubview(toolStack)
        toolStack.pinEdges(to: toolStrip, insets: NSEdgeInsets(top: 3, left: 3, bottom: 3, right: 3))

        compareControl.target = self; compareControl.action = #selector(compareChanged)
        compareControl.selectedSegment = 1
        compareControl.font = Theme.font(12)
        editorTag(compareControl, "editor.compare")
        compareControl.setAccessibilityLabel(L("Preview"))

        undoButton = SymbolButton(symbol: "arrow.uturn.backward", label: L("Undo %@", "⌘Z"), side: 30, target: self, action: #selector(undoChange))
        redoButton = SymbolButton(symbol: "arrow.uturn.forward", label: L("Redo %@", "⇧⌘Z"), side: 30, target: self, action: #selector(redoChange))
        editorTag(undoButton, "editor.undo"); editorTag(redoButton, "editor.redo")
        undoButton.animatesStates = true; redoButton.animatesStates = true
        let copy = ENButton(L("Copy"), style: .secondary, target: self, action: #selector(copyImage))
        let export = ENButton(L("Export"), style: .secondary, symbol: "square.and.arrow.up", target: self, action: #selector(showExportMenu(_:)))
        saveButton.target = self; saveButton.action = #selector(saveChanges)
        editorTag(copy, "editor.copy"); editorTag(export, "editor.export"); editorTag(saveButton, "editor.save")
        saveButton.toolTip = "⌘S"

        let titleGroup = NSStackView.horizontal([titleField, dirtyDot], spacing: 6)
        dragHandle.document = { [weak self] in
            self?.canvas.finishTextEditing()
            return self?.canvas.document
        }
        dragHandle.preview = { [weak self] in self?.canvas.exportPreview() }
        dragHandle.waitForLabels = { [weak self] go in self?.spokenLabels.deferUntilLabelsLand(go) == true }
        let actions = NSStackView.horizontal([undoButton, redoButton, dragHandle, copy, export, saveButton], spacing: 6)
        for view in [titleGroup, toolStrip, compareControl, actions] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        let centered = toolStrip.centerXAnchor.constraint(equalTo: header.centerXAnchor, constant: -40)
        centered.priority = .defaultLow
        NSLayoutConstraint.activate([
            titleGroup.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 84),
            titleGroup.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            toolStrip.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            toolStrip.leadingAnchor.constraint(greaterThanOrEqualTo: titleGroup.trailingAnchor, constant: 12),
            toolStrip.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -12),
            centered,
            compareControl.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            compareControl.trailingAnchor.constraint(equalTo: actions.leadingAnchor, constant: -12),
            actions.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            actions.centerYAnchor.constraint(equalTo: header.centerYAnchor)
        ])
        return header
    }

    private func divider() -> NSView {
        let line = editorFill(Theme.line)
        line.size(width: 1, height: 18)
        let holder = NSView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(line)
        NSLayoutConstraint.activate([
            holder.widthAnchor.constraint(equalToConstant: 7), holder.heightAnchor.constraint(equalToConstant: 28),
            line.centerXAnchor.constraint(equalTo: holder.centerXAnchor), line.centerYAnchor.constraint(equalTo: holder.centerYAnchor)
        ])
        return holder
    }

    private func buildCanvasArea() -> NSView {
        let area = editorFill(Theme.canvas)
        scroll.contentView = EditorCenteringClipView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.05
        scroll.maxMagnification = 8
        scroll.documentView = canvas
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.postsFrameChangedNotifications = true
        canvas.wantsLayer = true
        canvas.shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.16)
            shadow.shadowBlurRadius = 18
            shadow.shadowOffset = NSSize(width: 0, height: -6)
            return shadow
        }()
        area.addSubview(scroll)
        scroll.pinEdges(to: area)

        let zoomCard = CardView(fill: Theme.card, border: Theme.line, radius: 8)
        zoomCard.shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.08); shadow.shadowBlurRadius = 8; shadow.shadowOffset = NSSize(width: 0, height: -3)
            return shadow
        }()
        let zoomOut = SymbolButton(symbol: "minus", label: L("Zoom Out"), style: .toolbar, side: 26, target: self, action: #selector(zoomOut))
        let zoomIn = SymbolButton(symbol: "plus", label: L("Zoom In"), style: .toolbar, side: 26, target: self, action: #selector(zoomIn))
        zoomOut.pointSize = 11; zoomIn.pointSize = 11
        zoomOut.toolTip = L("Zoom Out (⌘−)"); zoomIn.toolTip = L("Zoom In (⌘+)")
        zoomOut.animatesStates = true; zoomIn.animatesStates = true
        zoomLabel.isBordered = false
        zoomLabel.font = Theme.mono(12)
        zoomLabel.target = self; zoomLabel.action = #selector(zoomActualSize)
        zoomLabel.toolTip = L("Actual Size (⌘0)")
        zoomLabel.setAccessibilityLabel(L("Zoom level"))
        zoomLabel.widthAnchor.constraint(equalToConstant: 46).isActive = true
        let fit = ENButton(L("Fit"), style: .link, size: .small, target: self, action: #selector(zoomFit))
        fit.toolTip = L("Fit to Window (⌘9)")
        editorTag(zoomOut, "editor.zoom.out"); editorTag(zoomIn, "editor.zoom.in"); editorTag(zoomLabel, "editor.zoom.reset"); editorTag(fit, "editor.zoom.fit")
        let line = editorFill(Theme.line); line.size(width: 1, height: 16)
        let zoomStack = NSStackView.horizontal([zoomOut, zoomLabel, zoomIn, line, fit], spacing: 2)
        zoomStack.setCustomSpacing(8, after: zoomIn)
        zoomStack.setCustomSpacing(10, after: line)
        zoomCard.addSubview(zoomStack)
        zoomStack.pinEdges(to: zoomCard, insets: NSEdgeInsets(top: 2, left: 4, bottom: 2, right: 12))
        area.addSubview(zoomCard)
        hintLabel.alignment = .center
        // Layer-backed, so a new hint cross-fades in.
        hintLabel.wantsLayer = true
        editorTag(hintLabel, "editor.hint")
        area.addSubview(hintLabel)
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            zoomCard.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: 16),
            zoomCard.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -16),
            zoomCard.heightAnchor.constraint(equalToConstant: 30),
            hintLabel.centerYAnchor.constraint(equalTo: zoomCard.centerYAnchor),
            hintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: zoomCard.trailingAnchor, constant: 12),
            hintLabel.trailingAnchor.constraint(lessThanOrEqualTo: area.trailingAnchor, constant: -16)
        ])
        // Centered when it fits; a long hint (narrow window, longer languages) moves right before it truncates.
        let centered = hintLabel.centerXAnchor.constraint(equalTo: area.centerXAnchor)
        centered.priority = .init(200)
        centered.isActive = true
        return area
    }

    private func buildInspector() -> NSView {
        let inspector = editorFill(Theme.card)
        tabButtons = EditorInspectorTab.allCases.map { tab in
            let button = EditorTabButton(tab.title, target: self, action: #selector(tabClicked(_:)))
            button.tag = tab.rawValue
            editorTag(button, ["editor.tab.annotate", "editor.tab.beautify", "editor.tab.info"][tab.rawValue])
            return button
        }
        let tabs = NSStackView.horizontal(tabButtons, spacing: 4, alignment: .bottom)
        tabs.setAccessibilityRole(.tabGroup)
        tabs.setAccessibilityLabel(L("Inspector"))
        let tabLine = editorFill(Theme.line)
        editorTag(annotatePane, "editor.pane.annotate")
        for view in [tabs, tabLine] {
            view.translatesAutoresizingMaskIntoConstraints = false
            inspector.addSubview(view)
        }
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: inspector.topAnchor, constant: 8),
            tabs.leadingAnchor.constraint(equalTo: inspector.leadingAnchor, constant: 14),
            tabLine.topAnchor.constraint(equalTo: tabs.bottomAnchor),
            tabLine.leadingAnchor.constraint(equalTo: inspector.leadingAnchor),
            tabLine.trailingAnchor.constraint(equalTo: inspector.trailingAnchor),
            tabLine.heightAnchor.constraint(equalToConstant: 1)
        ])
        inspectorView = inspector
        inspectorTabLine = tabLine
        installPane(annotatePane, "editor.pane.annotate")
        return inspector
    }

    /// Adds an inspector pane under the tabs.
    @discardableResult
    private func installPane<Pane: NSView>(_ pane: Pane, _ identifier: String) -> Pane {
        editorTag(pane, identifier)
        pane.translatesAutoresizingMaskIntoConstraints = false
        inspectorView.addSubview(pane)
        NSLayoutConstraint.activate([
            pane.topAnchor.constraint(equalTo: inspectorTabLine.bottomAnchor),
            pane.leadingAnchor.constraint(equalTo: inspectorView.leadingAnchor),
            pane.trailingAnchor.constraint(equalTo: inspectorView.trailingAnchor),
            pane.bottomAnchor.constraint(equalTo: inspectorView.bottomAnchor)
        ])
        return pane
    }

    private func buildFooter() -> NSView {
        let footer = EditorBarView(fill: EditorColors.bar, border: nil, radius: 0)
        sizeLabel.font = Theme.mono(12)
        statusDot.size(width: 7, height: 7)
        let status = NSStackView.horizontal([statusDot, statusLabel], spacing: 6)
        editorTag(status, "editor.status")
        let shortcuts = makeLabel(L("1–7 Color · [ ] Size · ⌘D Duplicate · ⌫ Delete Selection"), size: 12, color: Theme.secondaryText)
        let stack = NSStackView.horizontal([sizeLabel, countLabel, status, Spacer(), shortcuts], spacing: 16)
        footer.addSubview(stack)
        stack.pinEdges(to: footer, insets: NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 16))
        return footer
    }

    private func wireCanvas() {
        canvas.onChange = { [weak self] in self?.documentChanged() }
        canvas.onStateChange = { [weak self] in self?.refreshState() }
        canvas.onToolChange = { [weak self] _ in self?.refreshState() }
        canvas.onSave = { [weak self] in self?.saveChanges() }
        canvas.onCopy = { [weak self] in self?.copyImage() }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            self?.updateZoomLabel()
        })
        observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: scroll, queue: .main) { [weak self] _ in
            guard let self, self.fitsToWindow else { return }
            self.zoomToFit()
        })
        canvas.postsFrameChangedNotifications = true
        observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: canvas, queue: .main) { [weak self] _ in
            // Crop and background change the canvas size; keep it fitted unless the user zoomed.
            guard let self, self.fitsToWindow else { return }
            self.zoomToFit()
        })
        observers.append(center.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification, object: scroll, queue: .main) { [weak self] _ in
            self?.fitsToWindow = false
        })
        observers.append(center.addObserver(forName: .captureStoreChanged, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            if let store = note.object as? CaptureStore, self.wasDeleted(from: store, changed: note.userInfo?["changedIDs"] as? [UUID]) {
                // Nothing here is left to keep. Unsaved changes stay open: Save puts the capture back in history.
                if !self.isDirty { self.window?.close(); return }
            }
            // While a save is written, this may be that save landing, not a rename: its title is the one being saved,
            // which a newer title typed here must not give way to. `finishSave` adopts what history committed.
            if let store = note.object as? CaptureStore, store === CaptureStore.shared, self.savingVersion == nil { self.adoptRename(from: store) }
            if self.inspectorTab == .info { self.infoPane.refresh() }
        })
    }

    /// True once, when the document was just deleted from the history it was in.
    private func wasDeleted(from store: CaptureStore, changed: [UUID]?) -> Bool {
        let id = canvas.document.id
        guard store === historyStore, savingVersion == nil, changed?.contains(id) == true, store.entry(id) == nil else { return false }
        historyStore = nil
        return true
    }

    /// A rename in history is adopted unless the title was also changed here, so a later save doesn't revert it.
    private func adoptRename(from store: CaptureStore) {
        guard let title = store.entry(canvas.document.id)?.title, title != savedTitle else { return }
        if canvas.document.title == savedTitle {
            canvas.updateTitle(title, notify: false)
            refreshFooter()
            if inspectorTab == .info { infoPane.refresh() }
        }
        savedTitle = title
    }

    // MARK: Refresh

    private func refreshAll() {
        refreshState()
        refreshFooter()
        selectInspector(inspectorTab)
    }

    private func documentChanged() {
        changeVersion += 1
        isDirty = true
        window?.isDocumentEdited = true
        refreshFooter()
        refreshState()
        switch inspectorTab {
        case .annotate: break
        case .beautify: beautifyPane.refresh()
        case .info: infoPane.refresh()
        }
    }

    private func refreshState() {
        selectButton.isSelectedState = canvas.tool == nil && !canvas.isCropping
        cropButton.isSelectedState = canvas.isCropping
        for (tool, button) in toolButtons { button.isSelectedState = canvas.tool == tool }
        undoButton.isEnabled = canvas.canUndo
        redoButton.isEnabled = canvas.canRedo
        dirtyDot.isHidden = !isDirty
        if inspectorTab == .annotate { annotatePane.refresh() }
        refreshHint()
    }

    private func refreshHint() {
        let hint: String
        if inspectorTab == .beautify, canvas.document.beautify?.enabled == true {
            hint = L("Export size %@ px · original unchanged", Format.pixels(canvas.document.exportPixelSize))
        } else if canvas.isEditingText {
            hint = L("Editing text · Enter for a new line · Esc to finish")
        } else if canvas.isCropping {
            hint = L("Drag to crop · ⌘ skips the guides · Enter to apply · ⌫ to reset")
        } else if let tool = canvas.tool {
            switch tool {
            case .text: hint = L("Click to add text")
            case .step: hint = L("Click to add the next step number")
            case .highlighter where canvas.snapsHighlighterToText: hint = L("Drag along a line of text to mark it · Hold ⌘ to draw freely")
            default: hint = L("Drag to draw · Shift keeps straight lines and squares")
            }
        } else {
            hint = L("Click to select · Drag to move · Double-click text to edit")
        }
        guard hint != hintLabel.stringValue else { return }
        RecordingMotion.crossFade(hintLabel, duration: 0.16)
        hintLabel.stringValue = hint
    }

    private func refreshFooter() {
        let document = canvas.document
        sizeLabel.stringValue = Format.pixels(document.exportPixelSize) + " px · " + String(format: "%gx", (document.scale * 10).rounded() / 10)
        countLabel.stringValue = document.annotations.count == 1 ? L("1 annotation") : L("%d annotations", document.annotations.count)
        statusDot.fillColor = isDirty ? EditorColors.unsaved : Theme.success
        // A large capture takes seconds to write; until then it isn't saved, but Save has nothing more to do.
        statusLabel.stringValue = isSavingChanges ? L("Saving…") : (isDirty ? L("Unsaved changes") : L("Saved"))
        statusLabel.textColor = isSavingChanges ? Theme.secondaryText : (isDirty ? Theme.warningText : Theme.successText)
        saveButton.isEnabled = !isSavingChanges
        dirtyDot.isHidden = !isDirty
        window?.title = document.title
        if titleField.currentEditor() == nil { titleField.stringValue = document.title }
        // Fit the title so the unsaved dot sits right after it.
        let textWidth = (document.title as NSString).size(withAttributes: [.font: Theme.font(13, .semibold)]).width
        titleWidth.constant = min(240, max(80, ceil(textWidth) + 12))
        refreshHint()
    }

    // MARK: Inspector

    func selectInspector(_ tab: EditorInspectorTab) {
        // Switching tabs cross-fades the panes and the header's tools (Reduce Motion keeps the fade).
        if tab != inspectorTab {
            RecordingMotion.crossFade(inspectorView, duration: 0.18)
            if let header = toolStrip.superview { header.wantsLayer = true; RecordingMotion.crossFade(header, duration: 0.18) }
        }
        inspectorTab = tab
        for button in tabButtons { button.isChosen = button.tag == tab.rawValue }
        builtPanes.insert(tab)
        annotatePane.isHidden = tab != .annotate
        if builtPanes.contains(.beautify) { beautifyPane.isHidden = tab != .beautify }
        if builtPanes.contains(.info) { infoPane.isHidden = tab != .info }
        toolStrip.isHidden = tab == .beautify
        compareControl.isHidden = tab != .beautify
        if tab != .beautify, !canvas.previewsBeautify {
            canvas.previewsBeautify = true
            compareControl.selectedSegment = 1
        }
        switch tab {
        case .annotate: annotatePane.refresh()
        case .beautify:
            canvas.finishTextEditing()
            canvas.isCropping = false
            canvas.select(nil)
            beautifyPane.refresh()
        case .info: infoPane.refresh()
        }
        refreshHint()
    }

    @objc private func tabClicked(_ sender: EditorTabButton) {
        selectInspector(EditorInspectorTab(rawValue: sender.tag) ?? .annotate)
    }

    // MARK: Tools

    @objc private func chooseSelect() { canvas.isCropping = false; canvas.tool = nil; focusCanvas() }
    @objc private func chooseCrop() { canvas.isCropping.toggle(); focusCanvas() }
    @objc private func chooseTool(_ sender: SymbolButton) {
        canvas.choose(AnnotationTool(rawValue: sender.tag))
        focusCanvas()
    }
    @objc private func compareChanged() { canvas.previewsBeautify = compareControl.selectedSegment == 1 }
    private func focusCanvas() { if !canvas.isEditingText { window?.makeFirstResponder(canvas) } }

    @objc private func undoChange() { canvas.undo(); refreshState() }
    @objc private func redoChange() { canvas.redo(); refreshState() }

    // MARK: Zoom

    private static let zoomSteps: [CGFloat] = [0.1, 0.25, 0.33, 0.5, 0.67, 0.75, 0.9, 1, 1.25, 1.5, 2, 3, 4, 6, 8]

    private func setZoom(_ value: CGFloat) {
        let clamped = max(scroll.minMagnification, min(scroll.maxMagnification, value))
        let center = NSPoint(x: scroll.contentView.bounds.midX, y: scroll.contentView.bounds.midY)
        scroll.setMagnification(clamped, centeredAt: center)
        updateZoomLabel()
        canvas.needsDisplay = true
    }

    func zoomToFit() {
        let available = scroll.frame.size
        let size = canvas.frame.size
        guard available.width > 80, available.height > 80, size.width > 0, size.height > 0 else { return }
        let value = min(1, (available.width - 64) / size.width, (available.height - 104) / size.height)
        setZoom(max(0.05, value))
    }

    private func updateZoomLabel() { zoomLabel.title = "\(Int((scroll.magnification * 100).rounded()))%" }

    @objc private func zoomIn() {
        fitsToWindow = false
        setZoom(Self.zoomSteps.first { $0 > scroll.magnification + 0.001 } ?? scroll.maxMagnification)
    }
    @objc private func zoomOut() {
        fitsToWindow = false
        setZoom(Self.zoomSteps.last { $0 < scroll.magnification - 0.001 } ?? scroll.minMagnification)
    }
    @objc private func zoomActualSize() { fitsToWindow = false; setZoom(1) }
    @objc private func zoomFit() { fitsToWindow = true; zoomToFit() }

    // MARK: Actions

    @objc private func titleEdited() { rename(titleField.stringValue) }

    private func rename(_ title: String) {
        canvas.updateTitle(title)
        titleField.stringValue = canvas.document.title
        window?.makeFirstResponder(canvas)
    }

    @objc private func copyImage() {
        if spokenLabels.deferUntilLabelsLand({ [weak self] in self?.copyImage() }) { return }
        canvas.finishTextEditing()
        // A large capture renders and encodes in the background.
        let document = canvas.document
        CaptureActions.copy(document) { error in
            if let error { CaptureUI.show(error) } else { Toast.showCopied(Format.pixels(document.exportPixelSize)) }
        }
    }

    @objc private func showExportMenu(_ sender: NSButton) {
        canvas.finishTextEditing()
        let menu = NSMenu()
        for (title, action, key) in [(L("Export Image…"), #selector(exportImage), ""), (L("Export Project…"), #selector(exportProject), ""),
                                     (L("Pin to Screen"), #selector(pinImage), ""), (L("Print…"), #selector(printImage), "p")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        // A spoken label still being transcribed lands first, as before Copy, Export, Pin and Save.
        ShareHost.menuItems(for: { [weak self] in self.map { [$0.shareItem] } ?? [] },
                          anchor: { [weak sender] in sender.map { ($0, $0.bounds) } },
                          prepare: { [weak self] go in if self?.spokenLabels.deferUntilLabelsLand(go) != true { go() } }).forEach(menu.addItem)
        if CaptureStore.shared.entry(canvas.document.id) != nil {
            menu.addItem(.separator())
            let reveal = NSMenuItem(title: L("Show in Finder"), action: #selector(revealInFinder), keyEquivalent: "")
            reveal.target = self
            menu.addItem(reveal)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    /// What Share and Copy Link send: the history capture when it's saved here unchanged, so a live link is copied
    /// again instead of uploading again; otherwise the document as it is now.
    var shareItem: ShareItem {
        let document = canvas.document
        guard !isDirty, writeBack == nil, historyStore?.entry(document.id) != nil else { return .document(document) }
        return .capture(document.id)
    }

    @objc private func exportImage() {
        if spokenLabels.deferUntilLabelsLand({ [weak self] in self?.exportImage() }) { return }
        do { try CaptureActions.exportImage(canvas.document) } catch { CaptureUI.show(error) }
    }
    @objc private func exportProject() {
        if spokenLabels.deferUntilLabelsLand({ [weak self] in self?.exportProject() }) { return }
        do { try CaptureActions.exportProject(canvas.document) } catch { CaptureUI.show(error) }
    }
    @objc private func pinImage() {
        if spokenLabels.deferUntilLabelsLand({ [weak self] in self?.pinImage() }) { return }
        CaptureActions.pin(canvas.document) { $0.map(CaptureUI.show) }
    }
    @objc private func revealInFinder() { CaptureActions.revealInFinder(canvas.document.id) }
    /// Print… and ⌘P: the image as it's exported, a long one over pages (`CapturePrint`).
    @objc func printImage() {
        commitEditing()
        if spokenLabels.deferUntilLabelsLand({ [weak self] in self?.printImage() }) { return }
        CapturePrint.print(canvas.document, in: window)
    }

    /// Saves to history, or for an editor opened with `writeBack`, hands it the rendered image. A large capture is
    /// rendered and written in the background (see `CaptureWork`), so the changes count as saved, and a close asked for
    /// meanwhile happens, only once it is written, and only if nothing changed since. `completion` (main thread) says
    /// whether it was saved; for a small capture it runs before this returns. Returns false when saving already
    /// failed. Quitting waits for a save being written.
    @discardableResult
    func save(to store: CaptureStore = .shared, completion: ((Bool) -> Void)? = nil) -> Bool {
        // ⌘S works from the canvas's text, the header and the Info tab.
        commitEditing()
        let document = canvas.document, version = changeVersion
        savingVersion = version
        var failed = false
        // Taken now: whoever opened the editor hears of the save also when the editor was closed while it was written.
        let onSaved = self.onSaved
        let finish: (Error?) -> Void = { [weak self] error in
            if let error { failed = true; CaptureUI.show(error) }
            self?.finishSave(document, version: version, store: store, failed: error != nil)
            if error == nil { onSaved?(document) }
            completion?(error == nil)
        }
        if let writeBack {
            CaptureWork.run(document, title: L("Saving screenshot…"), { Result { () throws -> Data in try document.validate(); return try document.renderedPNG() } }) { rendered in
                do { try writeBack(document, rendered.get()); finish(nil) } catch { finish(error) }
            }
        } else {
            store.save(document, completion: finish)
        }
        refreshFooter()
        return !failed
    }

    private func finishSave(_ document: CaptureDocument, version: Int, store: CaptureStore, failed: Bool) {
        if savingVersion == version { savingVersion = nil }
        // A newer save still being written decides about closing, and adopts what history committed.
        let newest = savingVersion == nil
        if failed {
            if newest {
                closesAfterSave = false
                if writeBack == nil { adoptRename(from: store) }
            }
        } else {
            if writeBack == nil {
                historyStore = store
                // A rename in history asked for while this save was written won (see `CaptureStore.rename`): show it
                // here too, unless the title was changed here since.
                let committed = store.entry(document.id)?.title ?? document.title
                if committed != document.title, canvas.document.title == document.title { canvas.updateTitle(committed, notify: false) }
                savedTitle = committed
            }
            if version == changeVersion {
                isDirty = false
                window?.isDocumentEdited = false
            } else if newest {
                // Changed while it was written: those changes are still unsaved, and the window stays open for them.
                closesAfterSave = false
            }
        }
        refreshFooter()
        refreshState()
        if closesAfterSave, !isDirty {
            closesAfterSave = false
            window?.close()
        }
    }

    /// ⌘S and the Save button. Changes already being written aren't rendered and written again.
    @objc private func saveChanges() {
        guard !isSavingChanges else { return }
        if spokenLabels.deferUntilLabelsLand({ [weak self] in self?.saveChanges() }) { return }
        save()
    }

    /// "Save" when closing: closes once the changes are written.
    func saveAndClose(to store: CaptureStore = .shared) {
        closesAfterSave = true
        save(to: store)
    }

    /// Commits text still being typed on the canvas or in a title field, so it counts as a change.
    private func commitEditing() {
        canvas.finishTextEditing()
        if let window, window.firstResponder is NSText { window.makeFirstResponder(canvas) }
    }

    /// Whether an editor has changes that aren't saved, e.g. because saving failed while NeatShot was quitting.
    static var hasUnsavedChanges: Bool { editors.values.contains { $0.isDirty } }

    // MARK: Window

    private func unsavedChangesAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = L("Save changes to “%@”?", canvas.document.title)
        alert.informativeText = L("Your changes will be lost if you don't save them.")
        alert.addButton(withTitle: L("Save"))
        alert.addButton(withTitle: L("Don't Save"))
        alert.addButton(withTitle: L("Cancel"))
        alert.buttons[1].hasDestructiveAction = true
        alert.buttons[1].keyEquivalent = "d"
        alert.buttons[1].keyEquivalentModifierMask = .command
        return alert
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // A second ⌘W while the question is showing must not stack another sheet.
        guard sender.attachedSheet == nil else { return false }
        // A name still being typed in the header is a change too; closing used to drop it without asking.
        commitEditing()
        guard isDirty else { return true }
        // These very changes are being written (⌘S on a large capture): close once they are.
        if isSavingChanges {
            closesAfterSave = true
            return false
        }
        unsavedChangesAlert().beginSheetModal(for: sender) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn: self.saveAndClose()
            case .alertSecondButtonReturn: self.isDirty = false; sender.close()
            default: break
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        isClosed = true
        insertionRequest = nil
        spokenLabels.end()
        // The shared color panel must not keep sending to (or keep alive) this editor's panes.
        annotatePane.releaseColorPanel()
        if builtPanes.contains(.beautify) { beautifyPane.releaseColorPanel() }
        Self.editors.removeValue(forKey: canvas.document.id)
    }

    /// Hides only this editor while selecting. Completion returns to this same document, including on cancel.
    func insertScreenshot() {
        guard !isClosed, insertionRequest == nil, let window, window.attachedSheet == nil else { return }
        commitEditing()
        let request = UUID()
        insertionRequest = request
        AppWindows.shared.prepareToHideTemporarily(window)
        window.orderOut(nil)
        let receive: (Result<CaptureDocument?, Error>) -> Void = { [weak self] result in
            guard let self, self.insertionRequest == request, !self.isClosed else { return }
            switch result {
            case .success(let document?):
                CaptureWork.run(document, title: L("Preparing screenshot…"), {
                    Result { try document.annotations.isEmpty ? document.basePNG : document.renderedPNG() }
                }) { [weak self] rendered in
                    guard let self, self.insertionRequest == request, !self.isClosed else { return }
                    do {
                        let data = try rendered.get()
                        guard let layer = ImageLayer.layerData(from: data), self.canvas.addImages([layer]) else { throw CaptureError.imageUnavailable }
                    } catch { CaptureUI.show(error) }
                    self.finishInsertion()
                }
            case .success(nil): self.finishInsertion()
            case .failure(let error): CaptureUI.show(error); self.finishInsertion()
            }
        }
        if !Self.captureImage(receive) { receive(.success(nil)) }
    }

    private func finishInsertion() {
        insertionRequest = nil
        AppWindows.shared.prepareToShow(window)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(canvas)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Asks about every editor with unsaved changes before the app quits. Returns false when the user cancels
    /// quitting (or a save fails at once). A large capture's save is still being written when this returns: quitting
    /// waits for `CaptureWork`, then checks `hasUnsavedChanges` in case it failed.
    static func reviewUnsavedChangesBeforeQuit() -> Bool {
        var discarded: [ProjectEditorController] = []
        for editor in editors.values {
            editor.commitEditing()
            guard editor.isDirty, let window = editor.window else { continue }
            // Already being written (⌘S on a large capture); quitting waits for it.
            if editor.isSavingChanges { continue }
            window.makeKeyAndOrderFront(nil)
            // An open "Save changes?" sheet already asks; let the user answer it first.
            if window.attachedSheet != nil { return false }
            switch editor.unsavedChangesAlert().runModal() {
            case .alertFirstButtonReturn: if !editor.save() { return false }
            case .alertSecondButtonReturn: discarded.append(editor)
            default: return false
            }
        }
        // Only once quitting goes ahead: when it is cancelled, those editors stay open with their changes, still unsaved.
        discarded.forEach { $0.isDirty = false }
        return true
    }
}
