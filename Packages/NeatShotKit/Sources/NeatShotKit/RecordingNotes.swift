import Cocoa

// Speaker notes: what to say, in a window beside what is being recorded, scrolling by itself while recording. The
// window is left out of the video (every capture excepts it, see RecordingCoordinator.excludedWindows) and from other
// apps' screen sharing, and what is typed into it is never shown or noted as a keystroke.

/// The notes and how they look, kept between recordings.
struct RecordingNotes: Codable, Equatable {
    var text = ""
    /// 1…10: how fast the notes scroll while recording, a tenth of a line a second for each step.
    var speed = 4
    var fontSize: CGFloat = 22
    /// Shown while a recording is set up and made.
    var isShown = false
    /// Where the window was last, in screen coordinates.
    var frame: CGRect?

    static let speeds = 1...10
    static let fontSizes: ClosedRange<CGFloat> = 14...48
    static let fontStep: CGFloat = 2
    /// A line's height as a multiple of the font size (the system font's own, with the notes' line spacing).
    static let lineHeight: CGFloat = 1.3
    static let defaultSize = CGSize(width: 440, height: 220)
    static let minimumSize = CGSize(width: 340, height: 160)

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        text = try values.decodeIfPresent(String.self, forKey: .text) ?? ""
        speed = try values.decodeIfPresent(Int.self, forKey: .speed) ?? 4
        fontSize = try values.decodeIfPresent(CGFloat.self, forKey: .fontSize) ?? 22
        isShown = try values.decodeIfPresent(Bool.self, forKey: .isShown) ?? false
        frame = try values.decodeIfPresent(CGRect.self, forKey: .frame)
    }

    func validated() -> RecordingNotes {
        var notes = self
        notes.speed = min(max(speed, Self.speeds.lowerBound), Self.speeds.upperBound)
        notes.fontSize = fontSize.isFinite ? min(max(fontSize, Self.fontSizes.lowerBound), Self.fontSizes.upperBound) : 22
        if let frame, ![frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite)
            || frame.width < Self.minimumSize.width || frame.height < Self.minimumSize.height {
            notes.frame = nil
        }
        return notes
    }

    /// How far the notes scroll in a second while recording, in points.
    var pointsPerSecond: CGFloat { fontSize * Self.lineHeight * CGFloat(speed) / 10 }

    /// Where the window opens: where it was, while that is still on a screen; else at the top of `visible` (the screen's
    /// visible frame), centered, near where a camera usually is.
    static func frame(saved: CGRect?, visible: CGRect, screens: [CGRect]) -> CGRect {
        if let saved, screens.contains(where: { screen in
            let shown = screen.intersection(saved)
            return !shown.isNull && shown.width >= 120 && shown.height >= 60
        }) {
            return saved
        }
        let size = CGSize(width: min(defaultSize.width, visible.width - 32), height: min(defaultSize.height, visible.height - 32))
        return CGRect(x: round(visible.midX - size.width / 2), y: round(visible.maxY - 16 - size.height), width: size.width, height: size.height)
    }
}

extension AppSettings {
    /// The speaker notes, their look and whether they're shown.
    var recordingNotes: RecordingNotes {
        get {
            defaults.data(forKey: "ENShot.RecordingNotes").flatMap { try? JSONDecoder().decode(RecordingNotes.self, from: $0) }?.validated()
                ?? RecordingNotes()
        }
        set { defaults.set(try? JSONEncoder().encode(newValue.validated()), forKey: "ENShot.RecordingNotes") }
    }
}

/// Can be typed into without bringing NeatShot forward, so the app being recorded stays the active one.
private final class RecordingNotesPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The notes' window: a dark panel with the notes in large type and, under them, their size and scrolling speed.
final class RecordingNotesWindow: NSObject, NSTextViewDelegate, NSWindowDelegate {
    let window: NSPanel
    /// Laid out in full (TextKit 1), so how far the notes can scroll is known exactly, not estimated as they scroll.
    let textView = NSTextView(usingTextLayoutManager: false)
    private let settings: AppSettings
    private(set) var notes: RecordingNotes
    private let scrollView = NSScrollView()
    private let placeholder = makeLabel(L("Write what you'll say. It scrolls by itself while you record."), size: 15,
                                        color: RecordingBarStyle.muted, lines: 3)
    private let hint = makeLabel(L("Not in the video"), size: 11, color: RecordingBarStyle.muted)
    private let hintIcon = NSImageView()
    let speedLabel = makeLabel("", size: 12, weight: .semibold, color: RecordingBarStyle.secondary)
    let smaller: OverlayHUDButton
    let larger: OverlayHUDButton
    let slower: OverlayHUDButton
    let faster: OverlayHUDButton
    let toTop: OverlayHUDButton
    /// The close button was pressed: the notes are turned off.
    var onClose: (() -> Void)?
    /// Esc while typing: the keyboard goes back to what had it (the selection while setting up).
    var onDoneTyping: (() -> Void)?
    /// Scrolls on while true: while recording, not paused.
    var isScrolling = false { didSet { if isScrolling != oldValue { scrollingChanged() } } }
    /// The clock the scrolling follows.
    var now: () -> CFTimeInterval = CACurrentMediaTime
    private var timer: Timer?
    private var lastTick: CFTimeInterval?
    /// Where the scrolling has got to, finer than the clip view keeps it.
    private var offset: CGFloat = 0
    private var saveWork: DispatchWorkItem?
    private static let barHeight: CGFloat = 36, titleHeight: CGFloat = 28

    init(settings: AppSettings, screen: NSScreen?) {
        self.settings = settings
        notes = settings.recordingNotes
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = RecordingNotes.frame(saved: notes.frame, visible: visible, screens: NSScreen.screens.map(\.visibleFrame))
        window = RecordingNotesPanel(contentRect: frame, styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
        func button(_ symbol: String, _ label: String, _ id: String) -> OverlayHUDButton {
            let button = OverlayHUDButton(kind: .icon, symbol: symbol, label: label, identifier: id)
            button.animatesStates = true
            button.toolTip = label
            return button
        }
        smaller = button("textformat.size.smaller", L("Smaller Text"), "rec.notes.smaller")
        larger = button("textformat.size.larger", L("Larger Text"), "rec.notes.larger")
        slower = button("tortoise", L("Scroll Slower"), "rec.notes.slower")
        faster = button("hare", L("Scroll Faster"), "rec.notes.faster")
        toTop = button("arrow.up.to.line", L("Back to the Top"), "rec.notes.top")
        super.init()
        window.setFrame(frame, display: false)
        window.title = L("Speaker Notes")
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isMovableByWindowBackground = true
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = RecSurfaceStyle.popoverFill
        window.hasShadow = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.minSize = RecordingNotes.minimumSize
        // Other apps' screen sharing leaves it out too; NeatShot's own captures except it by its number.
        window.sharingType = .none
        window.delegate = self
        build()
        applyFont()
        textView.string = notes.text
        placeholder.isHidden = !notes.text.isEmpty
        updateControls()
    }

    private func build() {
        guard let content = window.contentView else { return }
        content.setOverlayIdentifier("rec.notes")
        let bounds = content.bounds, bar = Self.barHeight
        scrollView.frame = NSRect(x: 16, y: bar, width: bounds.width - 32, height: bounds.height - bar - Self.titleHeight)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        textView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
        textView.minSize = NSSize(width: 0, height: scrollView.contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 0, height: 6)
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.textColor = RecordingBarStyle.text
        textView.insertionPointColor = .white
        textView.delegate = self
        textView.setAccessibilityLabel(L("Speaker Notes"))
        textView.setOverlayIdentifier("rec.notes.text")
        scrollView.documentView = textView
        content.addSubview(scrollView)

        placeholder.frame = NSRect(x: 16, y: bounds.height - Self.titleHeight - 6 - 60, width: bounds.width - 32, height: 60)
        placeholder.autoresizingMask = [.width, .minYMargin]
        placeholder.alignment = .left
        content.addSubview(placeholder)

        // The bar: what the window is for, then the type size and scrolling speed.
        hintIcon.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        hintIcon.contentTintColor = RecordingBarStyle.muted
        hintIcon.frame = NSRect(x: 16, y: (bar - 14) / 2, width: 16, height: 14)
        hintIcon.autoresizingMask = [.maxXMargin, .maxYMargin]
        content.addSubview(hintIcon)
        hint.setOverlayIdentifier("rec.notes.hint")
        content.addSubview(hint)

        var x = bounds.width - 10
        let size = NSSize(width: 28, height: 26)
        func place(_ view: NSView, width: CGFloat, gap: CGFloat = 0) {
            x -= width
            view.frame = NSRect(x: x, y: (bar - size.height) / 2, width: width, height: size.height)
            view.autoresizingMask = [.minXMargin, .maxYMargin]
            content.addSubview(view)
            x -= gap
        }
        place(toTop, width: size.width, gap: 8)
        place(faster, width: size.width)
        speedLabel.alignment = .center
        speedLabel.setOverlayIdentifier("rec.notes.speed")
        place(speedLabel, width: 22)
        speedLabel.frame.origin.y = (bar - 16) / 2
        speedLabel.frame.size.height = 16
        place(slower, width: size.width, gap: 8)
        place(larger, width: size.width)
        place(smaller, width: size.width)
        hint.frame = NSRect(x: 36, y: (bar - 15) / 2, width: max(0, x - 8 - 36), height: 15)
        hint.autoresizingMask = [.width, .maxYMargin]

        smaller.target = self; smaller.action = #selector(makeSmaller)
        larger.target = self; larger.action = #selector(makeLarger)
        slower.target = self; slower.action = #selector(scrollSlower)
        faster.target = self; faster.action = #selector(scrollFaster)
        toTop.target = self; toTop.action = #selector(backToTop)
    }

    /// Where the notes are scrolled to, in points from their top.
    var scrollOffset: CGFloat { scrollView.contentView.bounds.origin.y }
    var maximumOffset: CGFloat { max(0, textView.frame.height - scrollView.contentView.bounds.height) }
    /// The notes are being typed into: they stay where they are, and the keys aren't the recorded app's.
    var isTyping: Bool { hasKeyboard && window.firstResponder === textView }
    /// The notes window has the keyboard: what is typed goes into it, not to the recorded app.
    var hasKeyboard: Bool {
        #if DEBUG
        if let keyForTesting { return keyForTesting }
        #endif
        return window.isKeyWindow
    }
    #if DEBUG
    /// Where the system won't make the window key (another app has the keyboard on the test machine), what it would be.
    var keyForTesting: Bool?
    #endif

    func show(level: NSWindow.Level) {
        window.level = level
        window.orderFrontRegardless()
    }

    func close() {
        isScrolling = false
        saveNow()
        window.delegate = nil
        window.orderOut(nil)
        window.close()
    }

    // MARK: Scrolling

    private func scrollingChanged() {
        timer?.invalidate(); timer = nil
        lastTick = nil
        offset = scrollOffset
        guard isScrolling else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let time = now()
        defer { lastTick = time }
        guard let lastTick else { return }
        // A stall (the Mac asleep) doesn't jump ahead.
        advance(by: min(0.1, max(0, time - lastTick)))
    }

    /// Scrolls on by `seconds` at the notes' speed, up to their end; not while they're typed into.
    func advance(by seconds: CFTimeInterval) {
        guard !isTyping else { return }
        let clip = scrollView.contentView
        // Scrolled by hand meanwhile (the wheel, the scroll bar), the notes go on from there.
        if abs(clip.bounds.origin.y - offset) > 1 { offset = clip.bounds.origin.y }
        offset = min(maximumOffset, offset + notes.pointsPerSecond * CGFloat(seconds))
        clip.scroll(to: NSPoint(x: 0, y: offset))
        scrollView.reflectScrolledClipView(clip)
    }

    @objc func backToTop() {
        offset = 0
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: Size and speed

    @objc func makeSmaller() { change { $0.fontSize -= RecordingNotes.fontStep } }
    @objc func makeLarger() { change { $0.fontSize += RecordingNotes.fontStep } }
    @objc func scrollSlower() { change { $0.speed -= 1 } }
    @objc func scrollFaster() { change { $0.speed += 1 } }

    private func change(_ edit: (inout RecordingNotes) -> Void) {
        let old = notes
        edit(&notes)
        notes = notes.validated()
        guard notes != old else { return NSSound.beep() }
        if notes.fontSize != old.fontSize { applyFont() }
        updateControls()
        saveNow()
    }

    private func applyFont() {
        let font = Theme.font(notes.fontSize, .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.1
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: RecordingBarStyle.text, .paragraphStyle: paragraph]
        textView.font = font
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = attributes
        if let storage = textView.textStorage, storage.length > 0 {
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
        placeholder.font = Theme.font(min(notes.fontSize, 17))
    }

    private func updateControls() {
        speedLabel.stringValue = "\(notes.speed)"
        speedLabel.setAccessibilityLabel(L("Scroll speed %d", notes.speed))
        smaller.isEnabled = notes.fontSize > RecordingNotes.fontSizes.lowerBound
        larger.isEnabled = notes.fontSize < RecordingNotes.fontSizes.upperBound
        slower.isEnabled = notes.speed > RecordingNotes.speeds.lowerBound
        faster.isEnabled = notes.speed < RecordingNotes.speeds.upperBound
    }

    // MARK: Saving

    func textDidChange(_ notification: Notification) {
        notes.text = textView.string
        placeholder.isHidden = !notes.text.isEmpty
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        window.makeFirstResponder(nil)
        onDoneTyping?()
        return true
    }

    func saveNow() {
        saveWork?.cancel(); saveWork = nil
        var saved = settings.recordingNotes
        saved.text = notes.text
        saved.speed = notes.speed
        saved.fontSize = notes.fontSize
        saved.frame = window.frame
        settings.recordingNotes = saved
    }

    func windowDidMove(_ notification: Notification) { saveNow() }
    func windowDidEndLiveResize(_ notification: Notification) { saveNow() }

    /// The close button turns the notes off; the coordinator then closes the window, once this click is done.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        DispatchQueue.main.async { [weak self] in self?.onClose?() }
        return false
    }
}
