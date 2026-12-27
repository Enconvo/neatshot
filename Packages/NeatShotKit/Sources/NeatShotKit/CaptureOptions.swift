import Cocoa

extension AppSettings {
    /// An area capture finishes when the mouse is released, as CleanShot's instant mode; ⌥ held at release keeps
    /// the selection to annotate it first. Off by default.
    var captureOnRelease: Bool {
        get { defaults.object(forKey: "ENShot.CaptureOnRelease") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "ENShot.CaptureOnRelease"); NotificationCenter.default.post(name: .settingsChanged, object: self) }
    }

    /// Window captures, from window mode or a window clicked in area mode, keep the system shadow on transparency.
    /// On by default, as the website shows them.
    var windowCaptureShadow: Bool {
        get { defaults.object(forKey: "ENShot.WindowShadow") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "ENShot.WindowShadow"); NotificationCenter.default.post(name: .settingsChanged, object: self) }
    }

    /// Seconds Self-Timer Capture counts down: 3, 5 or 10.
    static let selfTimerDelays: [TimeInterval] = [3, 5, 10]
    var selfTimerDelay: TimeInterval {
        get {
            let seconds = defaults.object(forKey: "ENShot.SelfTimerDelay") as? Double ?? 5
            return Self.selfTimerDelays.contains(seconds) ? seconds : 5
        }
        set { defaults.set(newValue, forKey: "ENShot.SelfTimerDelay"); NotificationCenter.default.post(name: .settingsChanged, object: self) }
    }

    /// Finder's desktop icons are left out of screenshots, as the screen recording can leave them out. Off by default.
    var hidesDesktopIconsInScreenshots: Bool {
        get { defaults.object(forKey: "ENShot.HideDesktopIcons") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "ENShot.HideDesktopIcons"); NotificationCenter.default.post(name: .settingsChanged, object: self) }
    }

    /// Capture Text copies the recognized text at once, with a notice, instead of opening the Recognized Text window.
    /// Off by default.
    var copiesTextAtOnce: Bool {
        get { defaults.object(forKey: "ENShot.CopyTextAtOnce") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "ENShot.CopyTextAtOnce"); NotificationCenter.default.post(name: .settingsChanged, object: self) }
    }

    /// Two lines through the pointer, across the display, while nothing is selected yet. Off by default.
    var showsCrosshair: Bool {
        get { defaults.object(forKey: "ENShot.ShowCrosshair") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "ENShot.ShowCrosshair"); NotificationCenter.default.post(name: .settingsChanged, object: self) }
    }

    /// The number the file name template's {counter} gives the next saved screenshot, from 1. Kept across launches;
    /// it changes with every numbered save, so no `.settingsChanged`.
    var nextFileCounter: Int {
        get { max(1, defaults.integer(forKey: "ENShot.FileCounter")) }
        set { defaults.set(max(1, newValue), forKey: "ENShot.FileCounter") }
    }

    /// Uses up `number` (shown as the next one) for a file saved as `name`, when the name still has it.
    func useFileCounter(_ number: Int?, savedAs name: String) {
        guard let number, number == nextFileCounter, FileNaming.contains(number, in: name) else { return }
        nextFileCounter = number + 1
    }

    /// Save and automatic saving ask for the file's name first. Off by default.
    var asksForFileName: Bool {
        get { defaults.object(forKey: "ENShot.AskForFileName") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "ENShot.AskForFileName"); NotificationCenter.default.post(name: .settingsChanged, object: self) }
    }

    /// The area last selected in the overlay, in screen coordinates, for Capture Previous Area and the overlay's
    /// Last Area. Kept across launches; not a preference, so no `.settingsChanged`.
    var lastCaptureArea: NSRect? {
        get {
            guard let text = defaults.string(forKey: "ENShot.LastCaptureArea") else { return nil }
            let rect = NSRectFromString(text)
            let values = [rect.minX, rect.minY, rect.width, rect.height]
            guard values.allSatisfy(\.isFinite), rect.width >= 1, rect.height >= 1 else { return nil }
            return rect
        }
        set { defaults.set(newValue.map(NSStringFromRect), forKey: "ENShot.LastCaptureArea") }
    }
}

/// The crosshair lines of `AppSettings.showsCrosshair`, across the overlay's display through the pointer. Each is
/// one pixel of white between one-pixel dark edges, so it shows on light and dark screens alike.
final class OverlayCrosshair: NSView {
    /// Under the white lines, so where they cross stays white.
    private let edges = [CALayer(), CALayer()]
    private let lines = [CALayer(), CALayer()]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for edge in edges { edge.backgroundColor = NSColor(white: 0, alpha: 0.45).cgColor; layer?.addSublayer(edge) }
        for line in lines { line.backgroundColor = NSColor(white: 1, alpha: 0.9).cgColor; layer?.addSublayer(line) }
        isHidden = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Through `point` (this view's coordinates), on the pixel grid of `scale` pixels a point; nil hides the lines.
    func show(at point: NSPoint?, scale: CGFloat) {
        isHidden = point == nil
        guard let point else { return }
        let scale = max(1, scale), pixel = 1 / scale
        let x = (point.x * scale).rounded(.down) / scale, y = (point.y * scale).rounded(.down) / scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edges[0].frame = CGRect(x: x - pixel, y: 0, width: pixel * 3, height: bounds.height)
        lines[0].frame = CGRect(x: x, y: 0, width: pixel, height: bounds.height)
        edges[1].frame = CGRect(x: 0, y: y - pixel, width: bounds.width, height: pixel * 3)
        lines[1].frame = CGRect(x: 0, y: y, width: bounds.width, height: pixel)
        CATransaction.commit()
    }

    #if DEBUG
    /// The white vertical and horizontal line, nil while hidden.
    var linesForTesting: (vertical: CGRect, horizontal: CGRect)? { isHidden ? nil : (lines[0].frame, lines[1].frame) }
    #endif
}

enum PreviousArea {
    /// The display showing most of `area`, and the part of `area` on it, when at least 10 points square is left
    /// (a display may have gone or moved since).
    static func locate(_ area: NSRect, on screens: [NSRect]) -> (display: NSRect, area: NSRect)? {
        let best = screens.map { ($0, $0.intersection(area)) }.max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }
        guard let (display, visible) = best, visible.width >= 10, visible.height >= 10 else { return nil }
        return (display, visible)
    }

    /// The pixels under `area` (screen coordinates) in `image`, a capture of the display at `display`.
    static func crop(_ image: CGImage, display: NSRect, area: NSRect) -> CGImage? {
        let scale = CGFloat(image.width) / display.width
        guard scale > 0 else { return nil }
        // Image rows run top down; whole pixels, as the overlay's crop.
        let local = area.offsetBy(dx: -display.minX, dy: -display.minY)
        let pixels = CGRect(x: local.minX * scale, y: (display.height - local.maxY) * scale, width: local.width * scale, height: local.height * scale)
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard pixels.width >= 1, pixels.height >= 1 else { return nil }
        return image.cropping(to: pixels)
    }
}

enum WindowCapture {
    /// `frozen`, a window clicked in area mode, with the live capture of that window in place of the frozen pixels:
    /// its rounded corners on transparency, and its shadow when it was asked for. Annotations and the pointer move
    /// with the window inside the shadow. Nil when the window in `image` can't be lined up with them. `shape`: where the
    /// window is in its shadow, when it came with one; the document keeps it, to turn the shadow off later.
    static func selection(_ frozen: CaptureSelection, replacingWith image: CGImage, scale: CGFloat, shape: Shape? = nil) -> CaptureSelection? {
        guard scale > 0 else { return nil }
        let size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        var offset = NSPoint.zero
        if abs(size.width - frozen.logicalSize.width) > 1 || abs(size.height - frozen.logicalSize.height) > 1 {
            // The shadow around it: where the window itself is, unless nothing is drawn on it anyway.
            if let body = shape?.body ?? opaqueBody(of: image), abs(body.width / scale - frozen.logicalSize.width) <= 2,
               abs(body.height / scale - frozen.logicalSize.height) <= 2 {
                // Pixel rows run top down; selection coordinates bottom up.
                offset = NSPoint(x: body.minX / scale, y: (CGFloat(image.height) - body.maxY) / scale)
            } else if !frozen.annotations.isEmpty || frozen.cursor != nil {
                return nil
            }
        }
        var selection = CaptureSelection(image: image, logicalSize: size, annotations: frozen.annotations.map { $0.translated(x: offset.x, y: offset.y) },
                                         title: frozen.title, kind: .window, sourceApp: frozen.sourceApp,
                                         cursor: frozen.cursor.map { CursorSnapshot(image: $0.image, frame: $0.frame.offsetBy(dx: offset.x, dy: offset.y)) })
        selection.windowID = frozen.windowID
        selection.skipsAutoBeautify = frozen.skipsAutoBeautify
        selection.windowShadow = shape?.shadow(imageHeight: image.height, scale: scale)
        return selection
    }

    /// What a capture of a window with its shadow, `squeezed` into the window's own size (`window`, pixels), calls for.
    enum ShadowPlan: Equatable {
        /// Nothing around the window: it came without a shadow, at its size.
        case whole
        /// The window and its shadow at this size put the window at its true size.
        case capture(CGSize)
        /// The window can't be told apart from its shadow.
        case unknown
    }

    static func shadowPlan(for squeezed: CGImage, window: CGSize) -> ShadowPlan {
        guard let body = opaqueBody(of: squeezed), body.width >= 1, body.height >= 1 else { return .unknown }
        let size = CGSize(width: squeezed.width, height: squeezed.height)
        guard size.width - body.width > 2 || size.height - body.height > 2 else { return .whole }
        let pixels = CGSize(width: (size.width * window.width / body.width).rounded(), height: (size.height * window.height / body.height).rounded())
        // A shadow is tens of points around the window; anything far larger means the window wasn't what was measured.
        guard pixels.width >= window.width, pixels.height >= window.height,
              pixels.width <= window.width * 1.5 + 400, pixels.height <= window.height * 1.5 + 400 else { return .unknown }
        return .capture(pixels)
    }

    /// The window in a capture of it with its shadow, in pixels: where it is from the top left, and its corners' radius.
    struct Shape: Equatable {
        var body: CGRect
        var radius: CGFloat

        /// As the document keeps it: points, from the bottom left of an image `height` pixels high.
        func shadow(imageHeight height: Int, scale: CGFloat) -> WindowShadow {
            WindowShadow(window: CGRect(x: body.minX / scale, y: (CGFloat(height) - body.maxY) / scale, width: body.width / scale, height: body.height / scale),
                         radius: radius / scale)
        }
    }

    /// `image` shows the window at its true size, `window` pixels (±2).
    static func showsWindow(_ image: CGImage, at window: CGSize) -> Bool { shape(of: image, at: window) != nil }

    /// The window's shape in `image`, when it's there at its true size, `window` pixels (±2).
    static func shape(of image: CGImage, at window: CGSize) -> Shape? {
        guard let shape = shape(of: image), abs(shape.body.width - window.width) <= 2, abs(shape.body.height - window.height) <= 2 else { return nil }
        return shape
    }

    /// The window inside its shadow, in pixels from the top left: where the middle row and column turn opaque.
    static func opaqueBody(of image: CGImage) -> CGRect? { shape(of: image)?.body }

    /// The window inside its shadow: where the middle row and column turn opaque, and how far in from each corner along
    /// its diagonal the window starts, which on a round corner is (1 - 1/√2) of its radius.
    static func shape(of image: CGImage) -> Shape? {
        let width = image.width, height = image.height
        guard width > 2, height > 2,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        // Memory rows run top down.
        func opaque(_ x: Int, _ y: Int) -> Bool { pixels[(y * width + x) * 4 + 3] >= 250 }
        let row = height / 2, column = width / 2
        guard let left = (0..<width).first(where: { opaque($0, row) }), let right = (0..<width).last(where: { opaque($0, row) }),
              let top = (0..<height).first(where: { opaque(column, $0) }), let bottom = (0..<height).last(where: { opaque(column, $0) }) else { return nil }
        let reach = min(right - left, bottom - top) / 2
        func inset(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int) -> Int { (0...reach).first { opaque(x + dx * $0, y + dy * $0) } ?? 0 }
        let insets = [inset(left, top, 1, 1), inset(right, top, -1, 1), inset(left, bottom, 1, -1), inset(right, bottom, -1, -1)]
        // The roundest corner. A pixel is opaque once all of it is inside the curve, so this is never less than the
        // radius: shadow left in a corner would show, where a corner cut a fraction of a pixel rounder doesn't.
        let radius = CGFloat(insets.max() ?? 0) / (1 - 1 / 2.squareRoot())
        return Shape(body: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1), radius: radius)
    }
}

/// Capture Text without the window: the text goes to the clipboard and a notice says so; NeatShot stays in the background.
enum InstantText {
    private static let queue = DispatchQueue(label: "com.lionheart.enshort.instant-text", qos: .userInitiated)

    /// What is copied: the text, as Copy All Text in the window copies it; QR codes when there's no text.
    static func text(of result: CaptureRecognitionResult, keepLineBreaks: Bool) -> String {
        let text = result.joinedText(keepLineBreaks: keepLineBreaks)
        return text.isEmpty ? result.qrCodes.joined(separator: "\n") : text
    }

    /// What Text Copied's Show and Open Link do; checks look instead.
    static var showWindow: (NSImage) -> Void = { OCRWindowController.shared.recognizeAndShow(image: $0) }
    static var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// "3 lines", or "42 characters" for a single line.
    static func copiedDetail(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.count
        return lines > 1 ? L("%d lines", lines) : L("%d characters", text.count)
    }

    /// The first QR code's web link that can be opened safely (`RecognizedCode.url`), for Open Link.
    static func link(in result: CaptureRecognitionResult) -> URL? { result.codes.lazy.compactMap(\.url).first }

    /// `clipboard`: taken when the capture was made, so something copied meanwhile isn't replaced. `completion` gets what
    /// was copied (nil: nothing). `showing`: the selection as the Recognized Text window shows it, for the toast's Show.
    static func copy(_ image: CGImage, settings: AppSettings = .shared, clipboard: ClipboardRequest, showing: NSImage? = nil,
                     completion: ((String?) -> Void)? = nil) {
        // Read here: the choices' titles are localized, which isn't safe on the recognition queue.
        let choices = OCRLanguageChoice.all, index = settings.ocrLanguageChoice
        let languages = (choices.indices.contains(index) ? choices[index].languages : nil) ?? L10n.recognitionLanguages
        let keepLineBreaks = settings.ocrKeepsLineBreaks
        queue.async {
            let outcome = Result { try CaptureRecognition.recognize(image, languages: languages) }
            DispatchQueue.main.async {
                guard case .success(let result) = outcome else {
                    var advice: String?
                    if case .failure(let error) = outcome { advice = (error as? RecognitionError)?.advice }
                    Toast.show(L("Couldn't recognize text"),
                               detail: advice ?? L("Try again, or turn off Copy recognized text at once in Settings to use the window."),
                               symbol: "text.magnifyingglass")
                    completion?(nil)
                    return
                }
                let text = Self.text(of: result, keepLineBreaks: keepLineBreaks)
                guard !text.isEmpty else {
                    Toast.show(L("No text recognized"), detail: L("Select an area with text or a QR code in it."), symbol: "text.magnifyingglass")
                    completion?(nil)
                    return
                }
                do {
                    try clipboard.perform {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                } catch {
                    // Something newer was copied while the text was recognized.
                    completion?(nil)
                    return
                }
                // Show opens the window with the whole result; a QR code's web link can be opened from here too.
                let picture = showing ?? NSImage(cgImage: image, size: .zero)
                var actions = [NoticeAction(title: L("Show"), handler: { showWindow(picture) })]
                if let url = link(in: result) { actions.append(NoticeAction(title: L("Open Link"), handler: { openLink(url) })) }
                Toast.show(L("Text Copied"), detail: copiedDetail(text), symbol: "text.quote", actions: actions)
                completion?(text)
            }
        }
    }
}

/// What Ask for a name was answered with.
enum FileNameAnswer: Equatable {
    /// Save, as this.
    case name(String)
    /// Cancel: no file, and the capture stays in History.
    case keep
    /// Discard: no file, and the capture is deleted.
    case discard
}

/// Settings › Ask for a name: a small panel asking what a screenshot's file is called, the template's name selected to
/// type over. NeatShot stays in the background and nothing waits for the answer: the panel takes the keyboard as the
/// capture overlay does, and the app in front has it back when it closes. One question at a time; the others wait.
final class FileNamePrompt: NSObject, NSWindowDelegate {
    static let shared = FileNamePrompt()
    private var waiting: [(suggested: String, folder: URL, discardable: Bool, answer: (FileNameAnswer) -> Void)] = []
    private var answer: ((FileNameAnswer) -> Void)?
    private var panel: FileNamePanel?
    private var field: NSTextField?
    private var discardButton: ENButton?

    /// `discardable`: a capture just taken, which Discard (⌘D) throws away, as CleanShot's does.
    static func ask(suggested: String, folder: URL, discardable: Bool = false, answer: @escaping (FileNameAnswer) -> Void) {
        shared.waiting.append((suggested, folder, discardable, answer))
        shared.showNext()
    }

    private func showNext() {
        guard answer == nil, !waiting.isEmpty else { return }
        let question = waiting.removeFirst()
        answer = question.answer
        let panel = FileNamePanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 150),
                                  styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = L("Name This Screenshot")
        panel.level = .modalPanel
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.finish(.keep) }

        let place = FileManager.default.displayName(atPath: question.folder.path)
        let note = makeLabel(question.discardable ? L("It's saved in “%@”. Cancel keeps it in History without saving a file, and Discard deletes it.", place)
                                                  : L("It's saved in “%@”. Cancel keeps it in History without saving a file.", place),
                             size: 12, color: Theme.secondaryText, lines: 3)
        let field = NSTextField(string: question.suggested)
        // Emptied, it still saves under the suggestion.
        field.placeholderString = question.suggested
        field.identifier = NSUserInterfaceItemIdentifier("capture.fileName")
        field.setAccessibilityLabel(L("File name"))
        field.lineBreakMode = .byTruncatingMiddle
        field.target = self
        field.action = #selector(save)
        // Return saves; editing that ends any other way (the panel going, the field selected again) answers nothing.
        field.cell?.sendsActionOnEndEditing = false
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 340).isActive = true
        let cancel = ENButton(L("Cancel"), style: .secondary, target: self, action: #selector(cancel))
        cancel.identifier = NSUserInterfaceItemIdentifier("capture.fileName.cancel")
        let save = ENButton(L("Save"), style: .primary, target: self, action: #selector(save))
        save.identifier = NSUserInterfaceItemIdentifier("capture.fileName.save")
        var row: [NSView] = [Spacer(), cancel, save]
        if question.discardable {
            // At the leading edge, apart from the other two, as Don't Save is.
            let discard = ENButton(L("Discard"), style: .dangerText, target: self, action: #selector(discard))
            discard.identifier = NSUserInterfaceItemIdentifier("capture.fileName.discard")
            discard.keyEquivalent = "d"
            discard.keyEquivalentModifierMask = .command
            row.insert(discard, at: 0)
            discardButton = discard
        }
        let buttons = NSStackView.horizontal(row, spacing: 8)
        let content = NSStackView.vertical([note, field, buttons], spacing: 12, alignment: .trailing)
        note.widthAnchor.constraint(equalTo: field.widthAnchor).isActive = true
        buttons.widthAnchor.constraint(equalTo: field.widthAnchor).isActive = true
        content.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 18, right: 20)
        panel.contentView = content
        panel.setContentSize(content.fittingSize)

        // Where the pointer is: on the display of the capture just taken.
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: (visible.midX - panel.frame.width / 2).rounded(), y: (visible.minY + visible.height * 0.62).rounded()))
        }
        self.panel = panel
        self.field = field
        // On the next turn, once the capture overlay that had the keyboard has left the screen: ordered out after the
        // panel took the keyboard, it would hand it back to the app in front. NeatShot isn't active, so the panel is put
        // in front regardless, above other apps' floating windows.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel === panel else { return }
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(field)
            // In the editing just begun: selectText(_:) would end it and begin another.
            field.currentEditor()?.selectAll(nil)
        }
    }

    @objc private func save() {
        guard let field else { return }
        let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        finish(.name(typed.isEmpty ? field.placeholderString ?? "" : typed))
    }
    @objc private func cancel() { finish(.keep) }
    @objc private func discard() { finish(.discard) }

    private func finish(_ reply: FileNameAnswer) {
        guard let answer else { return }
        self.answer = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
        field = nil
        discardButton = nil
        answer(reply)
        showNext()
    }

    func windowWillClose(_ notification: Notification) { finish(.keep) }

    #if DEBUG
    var panelForTesting: NSPanel? { panel }
    var fieldForTesting: NSTextField? { field }
    var discardForTesting: NSButton? { discardButton }
    #endif
}

/// Takes the keyboard without making NeatShot active; Esc and the close button cancel.
private final class FileNamePanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
