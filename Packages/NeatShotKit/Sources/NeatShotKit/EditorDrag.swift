import Cocoa

/// Drag beside Copy and Export: the finished image dragged out of the editor, into Finder, Mail or a chat.
/// Pressing it starts the rendering (`CaptureActions.dragFileJob`), so the file is usually written before the drag
/// ends; the receiving app gets its URL when it asks for it, at the drop.
final class EditorDragHandle: NSView, NSDraggingSource {
    /// The document as it is now; nil drags nothing.
    var document: () -> CaptureDocument? = { nil }
    /// Holds `go` until the spoken labels being transcribed land (true), as Copy does, or returns false at once.
    var waitForLabels: ((@escaping () -> Void) -> Bool)?
    /// What the canvas shows of it, for the image under the pointer.
    var preview: () -> NSImage? = { nil }
    let button = ENButton(L("Drag"), style: .secondary, symbol: "hand.draw")
    /// The last drag's file. Kept until the next press: the receiving app may ask for it until the drop is done.
    private(set) var file: EditorDragFile?
    /// Where the press was, until the drag starts or the mouse goes up.
    private var pressedAt: NSPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        button.target = self; button.action = #selector(explain)
        button.toolTip = L("Drag the image into another app")
        button.setAccessibilityHelp(L("Drag the image into another app"))
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        button.pinEdges(to: self)
        editorTag(button, "editor.drag")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // The button draws and speaks; the handle takes the mouse, which the button would track as a click.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    // In the title bar, a drag would move the window instead.
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard document() != nil else { return }
        let file = EditorDragFile { [weak self] in self?.document().map { CaptureActions.dragFileJob($0) } }
        self.file = file
        // A label still being transcribed lands in the file, unless the drop comes first: that starts it as it is.
        if waitForLabels?({ [weak file] in file?.start() }) != true { file.start() }
        pressedAt = event.locationInWindow
        button.highlight(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressedAt, let file,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 3 else { return }
        pressedAt = nil
        button.highlight(false)
        QuickDrag.begin(from: self, event: event, writer: file.pasteboardItem, image: preview(), source: self)
    }

    override func mouseUp(with event: NSEvent) {
        button.highlight(false)
        guard pressedAt != nil else { return }
        pressedAt = nil
        explain()
    }

    /// A click, or VoiceOver's press: what the handle is for.
    @objc private func explain() {
        Toast.show(L("Drag the image into another app"), symbol: "hand.draw")
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

/// A drag's file: rendered on a queue of its own from `start()`, or from when the receiving app asks for it, and its
/// URL handed over once it's written.
final class EditorDragFile: NSObject, NSPasteboardItemDataProvider {
    private static let queue = DispatchQueue(label: "com.lionheart.enshort.editor-drag", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let written = DispatchGroup()
    private let lock = NSLock()
    private var outcome: Result<URL, Error>?
    /// Makes the job from the document as it is then (main thread); nil until started, and once started.
    private var make: (() -> (() throws -> URL)?)?
    /// What the drag carries: a file URL, given when the receiving app asks for it.
    let pasteboardItem = NSPasteboardItem()

    init(_ make: @escaping () -> (() throws -> URL)?) {
        self.make = make
        super.init()
        pasteboardItem.setDataProvider(self, forTypes: [.fileURL])
        written.enter()
    }

    /// Renders from the document as it is now. Main thread; only the first call does anything.
    func start() {
        guard let make else { return }
        self.make = nil
        guard let job = make() else { finish(.failure(CaptureError.imageUnavailable)); return }
        Self.queue.async { [self] in finish(Result { try job() }) }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.withLock { outcome = result }
        written.leave()
    }

    /// The file, started now if it wasn't (main thread), waiting at most `timeout` for it; nil when it couldn't be made.
    func url(waiting timeout: TimeInterval = 60) -> URL? {
        start()
        guard written.wait(timeout: .now() + timeout) == .success else { return nil }
        return lock.withLock { try? outcome?.get() }
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if let url = url() { item.setString(url.absoluteString, forType: type); return }
        // The drop gets nothing; say why.
        let failure = lock.withLock { () -> Error? in
            if case .failure(let error) = outcome { return error }
            return nil
        }
        DispatchQueue.main.async { CaptureUI.show(failure ?? CaptureError.imageUnavailable) }
    }
}
