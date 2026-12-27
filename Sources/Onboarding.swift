import Cocoa
import Carbon

/// First-run guide: welcome, Screen Recording, the optional permissions, shortcuts, a first capture, a look at the
/// other features, done.
/// It saves its step as it goes and picks up there when macOS (Quit & Reopen) or Restart NeatShot relaunches the app.
/// Once finished, skipped or closed it doesn't come back by itself; Settings › General shows it again.
final class OnboardingWindowController: WorkWindowController, NSWindowDelegate {
    static let shared = OnboardingWindowController()
    static let stepCount = OnboardingStep.allCases.count
    /// The second permission step: each switch turns on one feature, and everything else works without it.
    static let optionalPermissions: [Permission] = [.eventControl, .microphone, .camera, .inputMonitoring]
    /// The shortcuts the guide shows; the others are in Settings.
    static let shownShortcuts: [AppAction] = [.captureArea, .captureWindow, .captureFullscreen, .captureScrolling, .recordScreen]

    let settings: AppSettings
    let hotKeys: HotKeyManager
    let store: CaptureStore
    let system: OnboardingSystem
    /// Runs after the guide is completed or skipped; shows the main window by default.
    var onFinish: (() -> Void)?
    /// How long a permission step shows its switch turned on before it moves on by itself.
    var autoAdvanceDelay: TimeInterval = 1.2
    private(set) var progress = OnboardingProgress()
    var currentStep: OnboardingStep { progress.step }
    /// The step's position, from 0.
    var step: Int { progress.step.index }
    /// One line at the top of the step: a switch that came on, or what changed while NeatShot was closed.
    private(set) var notice: String?
    /// The capture taken on the Try It step, shown there.
    private(set) var firstCapture: UUID?
    /// The switches as last read.
    private var granted: Set<Permission> = []
    /// The macOS screenshot shortcuts as last read; again whenever NeatShot comes back to the front.
    private var systemShortcuts: [SystemScreenshotShortcut]
    private let stepList = NSStackView()
    private let content = NSView()
    private var page: NSView?
    private var observers: [NSObjectProtocol] = []
    private var pollTimer: Timer?
    private var advanceWork: DispatchWorkItem?
    /// Switches that came on while their step was showing, as the page is rebuilt.
    private var justTurnedOn: Set<Permission> = []
    /// The page is being rebuilt for the capture that just arrived, whose check springs in.
    private var celebrating = false

    init(settings: AppSettings = .shared, hotKeys: HotKeyManager = .shared, store: CaptureStore = .shared, system: OnboardingSystem = .live) {
        self.settings = settings
        self.hotKeys = hotKeys
        self.store = store
        self.system = system
        systemShortcuts = system.screenshotShortcuts()
        // The design's size; Japanese and German steps need all of it.
        let window = OnboardingWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
                                      styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = L("Welcome to NeatShot")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        // Each step is rebuilt; Tab must reach the controls of the step that is showing.
        window.autorecalculatesKeyViewLoop = true
        window.center()
        super.init(window: window)
        window.delegate = self
        buildLayout(in: window)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .permissionsChanged, object: nil, queue: .main) { [weak self] _ in self?.permissionsChanged() })
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            // Back from System Settings: a switch or a macOS screenshot shortcut may have changed there.
            guard let self else { return }
            self.system.refresh()
            self.permissionsChanged()
            let shortcuts = self.system.screenshotShortcuts()
            guard shortcuts != self.systemShortcuts else { return }
            self.systemShortcuts = shortcuts
            self.refreshSidebar()
            if self.progress.step == .shortcuts, !self.isRecordingShortcut { self.rebuildPage() }
        })
        observers.append(center.addObserver(forName: .shortcutsChanged, object: hotKeys, queue: .main) { [weak self] _ in
            guard let self, !self.isRecordingShortcut else { return }
            self.refreshSidebar()
            if self.progress.step == .shortcuts || self.progress.step == .tryCapture { self.rebuildPage() }
        })
        observers.append(center.addObserver(forName: .captureCompleted, object: nil, queue: .main) { [weak self] note in
            self?.captureCompleted(note.object as? UUID)
        })
        progress = savedProgress() ?? OnboardingProgress()
        readPermissions()
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        pollTimer?.invalidate()
    }

    /// Opens the guide where it was left. While it is unfinished that is the saved step, also after a relaunch;
    /// once finished, Settings shows it from the start.
    func show() {
        if window?.isVisible != true {
            resume()
            window?.center()
        }
        startWatching()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Reads the saved step and every switch again: one may have been turned on while NeatShot was closed (Screen
    /// Recording only counts after macOS reopens the app). A permission step whose permissions are all on now moves
    /// on; one still off stays, never asking again by itself, with Skip for Now beside it.
    func resume() {
        advanceWork?.cancel()
        let saved = savedProgress()
        progress = saved ?? OnboardingProgress()
        readPermissions()
        var step = progress.step
        while isSatisfied(step), let following = step.next { step = following }
        var notice: String?
        if let saved {
            let turnedOn = Permission.allCases.filter { granted.contains($0) && !saved.granted.contains($0.storageName) }
            if !turnedOn.isEmpty { notice = L("Welcome back. %@", Self.turnedOnText(turnedOn)) }
        }
        open(step, notice: notice, force: true)
    }

    func goTo(_ index: Int) { open(OnboardingStep.allCases[max(0, min(Self.stepCount - 1, index))]) }

    func goTo(_ step: OnboardingStep) { open(step) }

    @objc func next() {
        if progress.step == .screenRecording, !granted.contains(.screenRecording) { progress.skippedScreenRecording = true }
        if let following = progress.step.next { open(following) } else { finish() }
    }

    @objc func back() {
        if let previous = progress.step.previous { open(previous) }
    }

    /// Marks the guide as done. Every choice can be changed later in Settings.
    @objc func finish() {
        stopWatching()
        markCompleted()
        window?.orderOut(nil)
        AppWindows.shared.refresh()
        if let onFinish { onFinish() } else { MainWindowController.shared.show(.home) }
    }

    /// Closing the guide counts as "later": the app stays usable from the menu bar. Only a close the user asks for
    /// comes here, never quitting (Quit & Reopen, Restart NeatShot), which keeps the step for the next launch.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        stopWatching()
        markCompleted()
        return true
    }

    /// The guide won't open by itself again. The first time, it also covered what Home's What's New would say, so
    /// a new install never shows that card; a guide shown again from Settings leaves it.
    private func markCompleted() {
        if !settings.onboardingCompleted { WhatsNew.markSeen(settings) }
        settings.onboardingCompleted = true
        OnboardingProgress.clear(in: settings.defaults)
    }

    func windowDidResignKey(_ notification: Notification) { stopShortcutRecording() }

    private var isRecordingShortcut: Bool {
        (page?.allSubviews.contains { ($0 as? ShortcutRecorderButton)?.isRecording == true }) ?? false
    }

    /// Global shortcuts stay paused while a recorder listens, so never leave one listening.
    private func stopShortcutRecording() {
        page?.allSubviews.compactMap { $0 as? ShortcutRecorderButton }.forEach { $0.stopRecording() }
    }

    // MARK: State

    /// The saved progress, unless the guide was finished (Settings shows it again from the start).
    private func savedProgress() -> OnboardingProgress? {
        settings.onboardingCompleted ? nil : OnboardingProgress.load(from: settings.defaults)
    }

    /// Saved on every change, so a relaunch at any moment finds the step. Shown again after finishing, there is
    /// nothing to resume.
    private func save() {
        guard !settings.onboardingCompleted else { return }
        progress.granted = Set(granted.map(\.storageName))
        progress.save(to: settings.defaults)
    }

    private func readPermissions() { granted = Set(Permission.allCases.filter(system.isGranted)) }

    private func isSatisfied(_ step: OnboardingStep) -> Bool {
        switch step {
        case .screenRecording: return granted.contains(.screenRecording)
        case .permissions: return Self.optionalPermissions.allSatisfy(granted.contains)
        default: return false
        }
    }

    private static func turnedOnText(_ permissions: [Permission]) -> String {
        let names = permissions.map(Permissions.name)
        return names.count == 1 ? L("%@ is on.", names[0]) : L("Now on: %@.", names.joined(separator: L(", ")))
    }

    private func open(_ step: OnboardingStep, notice: String? = nil, force: Bool = false) {
        let moved = step != progress.step
        let direction = step.index > progress.step.index ? 1 : -1
        advanceWork?.cancel()
        advanceWork = nil
        progress.step = step
        self.notice = notice
        save()
        rebuild()
        if moved { animatePage(direction: direction) }
        if moved || force {
            let title = L("Step %d of %d", step.index + 1, Self.stepCount) + ", " + step.title
            announce(notice.map { $0 + " " + title } ?? title)
        }
    }

    /// While the guide is open the switches are read every second, so a change in System Settings shows at once.
    private func startWatching() {
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.window?.isVisible == true else { return }
            self.system.refresh()
            self.permissionsChanged()
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopWatching() {
        pollTimer?.invalidate()
        pollTimer = nil
        advanceWork?.cancel()
        advanceWork = nil
    }

    /// A switch changed, in System Settings or in a prompt. A permission step whose permissions are now all on shows
    /// it for a moment, then moves on by itself; coming back to a step that is already done doesn't.
    private func permissionsChanged() {
        let before = granted
        readPermissions()
        guard granted != before else { return }
        let turnedOn = Permission.allCases.filter { granted.contains($0) && !before.contains($0) }
        save()
        refreshSidebar()
        if progress.step.showsPermissions {
            notice = turnedOn.isEmpty ? nil : Self.turnedOnText(turnedOn)
            // Their switches are drawn off, then flip on.
            justTurnedOn = Set(turnedOn)
            rebuildPage()
            justTurnedOn = []
        }
        if !turnedOn.isEmpty { announce(Self.turnedOnText(turnedOn)) }
        let step = progress.step
        let relevant = step == .screenRecording ? turnedOn.contains(.screenRecording) : turnedOn.contains { Self.optionalPermissions.contains($0) }
        guard isSatisfied(step), relevant, let following = step.next else { return }
        advanceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.progress.step == step else { return }
            self.open(following)
        }
        advanceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + autoAdvanceDelay, execute: work)
    }

    /// The Try It step shows the capture it was waiting for.
    private func captureCompleted(_ id: UUID?) {
        guard progress.step == .tryCapture, window?.isVisible == true else { return }
        progress.captured = true
        firstCapture = id
        save()
        refreshSidebar()
        celebrating = true
        rebuildPage()
        celebrating = false
        animatePage(direction: 0)
        announce(L("Nice, that's your first capture!"))
        // Above the app the capture was taken in, without taking its focus.
        window?.orderFront(nil)
    }

    private func announce(_ text: String) {
        guard let window, window.isVisible else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    @objc private func restartNow() {
        save()
        system.relaunch()
    }

    /// Where the Screen Recording switch is, named as this version of macOS names it.
    var screenRecordingPath: String {
        system.isMacOS15OrLater()
            ? L("System Settings › Privacy & Security › Screen & System Audio Recording")
            : L("System Settings › Privacy & Security › Screen Recording")
    }

    /// What the permission's button does now.
    func permissionAction(_ permission: Permission) -> OnboardingPermissionAction {
        PermissionPrompt.action(permission, settings: settings, system: system)
    }

    private func request(_ permission: Permission) {
        progress.requested.insert(permission.storageName)
        save()
        PermissionPrompt.ask(permission, settings: settings, system: system)
        rebuildPage()
    }

    // MARK: Layout

    private func buildLayout(in window: NSWindow) {
        let root = CardView(fill: MainUI.settingsBackground, border: nil, radius: 0)
        window.contentView = root
        let aside = CardView(fill: MainUI.settingsSidebar, border: nil, radius: 0)
        let divider = CardView(fill: Theme.surfaceLine, border: nil, radius: 0)
        let logo = OnboardingAppIcon(side: 56, radius: 14)
        let title = makeLabel(L("Welcome to NeatShot"), size: 22, weight: .bold)
        let intro = makeLabel(L("A few quick steps and you're ready to capture. You can change everything later in Settings."),
                              size: 13, color: Theme.mutedText, lines: 4)
        intro.preferredMaxLayoutWidth = 264
        stepList.orientation = .vertical
        stepList.alignment = .leading
        // The rows touch, so the line between their badges runs unbroken.
        stepList.spacing = 0
        stepList.setAccessibilityElement(true)
        stepList.setAccessibilityRole(.list)
        stepList.setAccessibilityLabel(L("Setup Steps"))
        let later = ENButton(L("Set Up Later and Start Using NeatShot"), style: .link, target: self, action: #selector(finish))
        later.identifier = NSUserInterfaceItemIdentifier("onboarding.later")
        let top = NSStackView.vertical([logo, title, intro, stepList], spacing: 12)
        top.setCustomSpacing(20, after: intro)
        stepList.widthAnchor.constraint(equalTo: top.widthAnchor).isActive = true
        content.translatesAutoresizingMaskIntoConstraints = false
        content.wantsLayer = true
        for view in [aside, divider, content] as [NSView] { root.addSubview(view) }
        for view in [top, later] as [NSView] { aside.addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            aside.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            aside.topAnchor.constraint(equalTo: root.topAnchor),
            aside.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            aside.widthAnchor.constraint(equalToConstant: 320),
            top.topAnchor.constraint(equalTo: aside.topAnchor, constant: 52),
            top.leadingAnchor.constraint(equalTo: aside.leadingAnchor, constant: 24),
            top.trailingAnchor.constraint(equalTo: aside.trailingAnchor, constant: -24),
            later.leadingAnchor.constraint(equalTo: aside.leadingAnchor, constant: 22),
            later.bottomAnchor.constraint(equalTo: aside.bottomAnchor, constant: -22),
            divider.leadingAnchor.constraint(equalTo: aside.trailingAnchor),
            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            content.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
    }

    /// Width of a step's content: the window less the sidebar and margins.
    private static let bodyWidth: CGFloat = 551

    private var areaShortcut: KeyCombo? { hotKeys.shortcut(for: .captureArea) }

    private func rebuild() {
        refreshSidebar()
        rebuildPage()
    }

    /// A step's state in the sidebar: what it says under its title and how its badge looks.
    private func status(of step: OnboardingStep) -> (text: String?, color: NSColor, badge: OnboardingStepBadge.State) {
        let visited = step.index < progress.step.index
        let plain: OnboardingStepBadge.State = step == progress.step ? .current : (visited ? .done : .todo)
        switch step {
        case .welcome, .tour, .done:
            return (nil, Theme.mutedText, plain)
        case .screenRecording:
            if granted.contains(.screenRecording) { return (L("On"), Theme.successText, step == progress.step ? .current : .done) }
            if progress.skippedScreenRecording && step != progress.step { return (L("Off · skipped"), Theme.warningText, .attention) }
            return (L("Required"), Theme.warningText, plain == .done ? .attention : plain)
        case .permissions:
            let on = Self.optionalPermissions.filter(granted.contains).count
            return (L("%d of %d on", on, Self.optionalPermissions.count), Theme.mutedText, plain)
        case .shortcuts:
            if !shortcutProblems().isEmpty { return (L("Needs attention"), Theme.warningText, step == progress.step ? .current : .attention) }
            return (areaShortcut.map { L("Currently %@", $0.displayString) } ?? L("Not Set"), Theme.mutedText, plain)
        case .captureStyle:
            return (settings.captureOnRelease ? L("Capture at once") : L("Adjust first"), Theme.mutedText, plain)
        case .tryCapture:
            if progress.captured { return (L("Done"), Theme.successText, step == progress.step ? .current : .done) }
            return (L("Not yet"), Theme.mutedText, plain == .done ? .todo : plain)
        }
    }

    private func refreshSidebar() {
        stepList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for step in OnboardingStep.allCases {
            let status = status(of: step)
            let row = OnboardingStepRow(number: step.index + 1, title: step.title, status: status.text, statusColor: status.color,
                                        badge: status.badge, current: step == progress.step)
            // The line to the step before and after, in the brand color as far as the guide got.
            row.lineAbove = step.previous.map { _ in step.index <= progress.step.index ? Theme.brandMark : Theme.strongLine }
            row.lineBelow = step.next.map { $0.index <= progress.step.index ? Theme.brandMark : Theme.strongLine }
            row.onClick = { [weak self] _ in self?.open(step) }
            row.identifier = NSUserInterfaceItemIdentifier("onboarding.step.\(step.index + 1)")
            stepList.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stepList.widthAnchor).isActive = true
        }
    }

    private func rebuildPage() {
        stopShortcutRecording()
        page?.removeFromSuperview()
        let header = MainUI.sectionHeader(L("Step %d of %d", progress.step.index + 1, Self.stepCount))
        header.identifier = NSUserInterfaceItemIdentifier("onboarding.header")
        var body: [NSView]
        switch progress.step {
        case .welcome: body = welcomeStep()
        case .screenRecording: body = screenRecordingStep()
        case .permissions: body = permissionsStep()
        case .shortcuts: body = shortcutStep()
        case .captureStyle: body = captureStyleStep()
        case .tryCapture: body = tryStep()
        case .tour: body = tourStep()
        case .done: body = doneStep()
        }
        if let notice { body.insert(noticeView(notice), at: 0) }
        let stack = NSStackView.vertical([header] + body, spacing: 20)
        stack.setCustomSpacing(10, after: header)
        // Cards and text fill the step's width, as in the design; rows of buttons keep their natural width.
        for view in body {
            let isButtonRow = (view as? NSStackView)?.orientation == .horizontal
            (isButtonRow ? view.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor) : view.widthAnchor.constraint(equalTo: stack.widthAnchor)).isActive = true
        }
        // Long translations scroll rather than run under the buttons.
        let scroll = MainUI.verticalScroll(stack, insets: NSEdgeInsets(top: 48, left: 44, bottom: 20, right: 44))
        let footer = footerBar()
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        // Its layer slides as the step changes.
        container.wantsLayer = true
        for view in [scroll, footer] as [NSView] { container.addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),
            footer.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 44),
            footer.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -44),
            footer.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -26)
        ])
        content.addSubview(container)
        container.pinEdges(to: content)
        page = container
    }

    /// Where the guide is, then Back (Esc) and the way forward (Return when it is the step's main action).
    private func footerBar() -> NSView {
        var buttons: [NSView] = [OnboardingProgressDots(count: Self.stepCount, current: progress.step.index), Spacer()]
        if progress.step.previous != nil {
            let back = ENButton(L("Back"), style: .secondary, size: .large, target: self, action: #selector(back))
            back.identifier = NSUserInterfaceItemIdentifier("onboarding.back")
            back.keyEquivalent = "\u{1b}"
            back.shortcutHint = "esc"
            buttons.append(back)
        }
        let forward: ENButton
        switch progress.step {
        case .welcome: forward = ENButton(L("Get Started"), style: .primary, size: .large, target: self, action: #selector(next))
        case .screenRecording where !granted.contains(.screenRecording):
            forward = ENButton(L("Skip for Now"), style: .secondary, size: .large, target: self, action: #selector(next))
        case .done: forward = ENButton(L("Start Using NeatShot"), style: .primary, size: .large, target: self, action: #selector(next))
        default: forward = ENButton(L("Continue"), style: .primary, size: .large, target: self, action: #selector(next))
        }
        forward.identifier = NSUserInterfaceItemIdentifier(forward.style == .primary ? "onboarding.next" : "onboarding.skip")
        if forward.style == .primary {
            forward.keyEquivalent = "\r"
            forward.shortcutHint = "↩"
        }
        buttons.append(forward)
        return NSStackView.horizontal(buttons, spacing: 10)
    }

    /// The new step slides in a little from the side it comes from while the old one fades; with Reduce Motion it
    /// simply appears. `direction`: 1 forward, -1 back, 0 the same step changing (a fade alone).
    private func animatePage(direction: Int) {
        // A fade still running belongs to the step before. (A layer keeps its transition under this key.)
        content.layer?.removeAnimation(forKey: kCATransition)
        guard !Motion.isReduced, window?.isVisible == true, let layer = content.layer else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.24
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: kCATransition)
        guard direction != 0, let pageLayer = page?.layer else { return }
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = CGFloat(direction) * 22
        slide.toValue = 0
        slide.duration = 0.36
        slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
        pageLayer.add(slide, forKey: "onboarding.slide")
    }

    #if DEBUG
    /// The animations running on the page and anything in it (tests).
    var pageAnimationKeys: [String] {
        let layers = [content.layer] + ([page].compactMap { $0 } + (page?.allSubviews ?? [])).map(\.layer)
        return layers.compactMap { $0?.animationKeys() }.flatMap { $0 }
    }
    #endif

    // MARK: Pieces

    private func titleBlock(_ title: String, _ text: String) -> NSView {
        let titleLabel = makeLabel(title, size: 26, weight: .bold, lines: 2)
        // Tracked in a little, like the main window's page titles.
        titleLabel.attributedStringValue = NSAttributedString(string: title, attributes: [.font: Theme.font(26, .bold), .foregroundColor: Theme.text, .kern: -0.4])
        let textLabel = makeLabel(text, size: 13.5, color: Theme.mutedText, lines: 5)
        titleLabel.preferredMaxLayoutWidth = Self.bodyWidth
        textLabel.preferredMaxLayoutWidth = Self.bodyWidth
        return NSStackView.vertical([titleLabel, textLabel], spacing: 8)
    }

    /// Text that fills the width of the stack it is in, growing in height rather than clipping.
    private func fillingText(_ labels: [NSTextField], spacing: CGFloat = 2) -> NSStackView {
        let stack = NSStackView.vertical(labels, spacing: spacing)
        for label in labels { label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        stack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        stack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return stack
    }

    private func noticeView(_ text: String) -> NSView {
        let card = CardView(fill: Theme.readyTint, border: nil, radius: 10)
        card.identifier = NSUserInterfaceItemIdentifier("onboarding.notice")
        let icon = NSImageView(image: NSImage.symbol("checkmark.circle.fill", size: 14) ?? NSImage())
        icon.contentTintColor = Theme.readyMark
        icon.setAccessibilityElement(false)
        let label = makeLabel(text, size: 13, weight: .medium, color: Theme.successText, lines: 3)
        let row = NSStackView.horizontal([icon, fillingText([label])], spacing: 8)
        card.addSubview(row)
        row.pinEdges(to: card, insets: NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12))
        return card
    }

    /// What doesn't work without a switch, said plainly beside Skip, with an optional button at the end.
    private func warningLine(_ text: String, identifier: String, action: NSView? = nil) -> NSView {
        let icon = NSImageView(image: NSImage.symbol("exclamationmark.triangle.fill", size: 12) ?? NSImage())
        icon.contentTintColor = Theme.attentionMark
        icon.setAccessibilityElement(false)
        let label = makeLabel(text, size: 12.5, color: Theme.warningText, lines: 3)
        label.identifier = NSUserInterfaceItemIdentifier(identifier)
        let row = NSStackView.horizontal([icon, fillingText([label])] + (action.map { [$0] } ?? []), spacing: 8)
        // A line of text, not a row of buttons: it fills the width.
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        row.pinEdges(to: container)
        return container
    }

    /// Restart NeatShot with what it is for. macOS turns some switches on only for the next launch.
    private func restartCard(_ text: String) -> NSView {
        let card = CardView(fill: Theme.surface, border: Theme.surfaceLine, radius: Theme.radiusLarge)
        card.identifier = NSUserInterfaceItemIdentifier("onboarding.restartCard")
        let tile = IconTile(symbol: "arrow.clockwise", side: 28, radius: 8, symbolSize: 13, fill: Theme.brandTint, tint: Theme.brandText)
        let label = makeLabel(text, size: 12.5, color: Theme.mutedText, lines: 0)
        let restart = ENButton(L("Restart NeatShot"), style: .secondary, size: .small, target: self, action: #selector(restartNow))
        restart.identifier = NSUserInterfaceItemIdentifier("onboarding.restart")
        let row = NSStackView.horizontal([tile, fillingText([label]), restart], spacing: 12)
        card.addSubview(row)
        row.pinEdges(to: card, insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
        return card
    }

    /// The permission's icon, green while its switch is on. VoiceOver reads it as On or Off.
    private func statusTile(_ permission: Permission, on: Bool, identifier: String) -> NSView {
        let symbol: String
        switch permission {
        case .microphone: symbol = "mic.fill"
        case .camera: symbol = "video.fill"
        case .inputMonitoring: symbol = "keyboard"
        default: symbol = "cursorarrow.motionlines"
        }
        let tile = IconTile(symbol: symbol, side: 32, radius: 9, symbolSize: 14,
                            fill: on ? Theme.readyTint : Theme.tileFill, tint: on ? Theme.readyMark : Theme.mutedText)
        tile.identifier = NSUserInterfaceItemIdentifier(identifier)
        tile.setAccessibilityElement(true)
        tile.setAccessibilityRole(.staticText)
        tile.setAccessibilityLabel(on ? L("On") : L("Off"))
        return tile
    }

    /// A small picture of the System Settings switch the user has to turn on.
    private func settingsMock(path: String, on: Bool) -> NSView {
        let card = CardView(fill: Theme.surface, border: Theme.surfaceLine, radius: 12)
        let strip = CardView(fill: Theme.surfaceHover, border: nil, radius: 0)
        let pathLabel = makeLabel(path, size: 12, color: Theme.mutedText)
        strip.addSubview(pathLabel)
        pathLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([pathLabel.leadingAnchor.constraint(equalTo: strip.leadingAnchor, constant: 14),
                                     pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: strip.trailingAnchor, constant: -14),
                                     pathLabel.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
                                     strip.heightAnchor.constraint(equalToConstant: 34)])
        let icon = OnboardingAppIcon(side: 28, radius: 7)
        let hint = makeLabel(on ? L("Already on") : L("Turn this on"), size: 12, color: on ? Theme.successText : Theme.mutedText)
        let toggle = OnboardingSwitchPicture(on: on, flipsOn: on && justTurnedOn.contains(.screenRecording))
        let row = NSStackView.horizontal([icon, makeLabel("NeatShot", size: 13, weight: .semibold), Spacer(), hint, toggle], spacing: 12)
        let stack = NSStackView.vertical([strip, SettingsUI.padded(row, vertical: 10)], spacing: 0)
        strip.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        card.addSubview(stack)
        stack.pinEdges(to: card)
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.image)
        card.setAccessibilityLabel(path + ", " + (on ? L("Already on") : L("Turn this on")))
        return card
    }

    // MARK: Steps

    private func welcomeStep() -> [NSView] {
        let hero = OnboardingArt(.welcome, height: 200)
        hero.identifier = NSUserInterfaceItemIdentifier("onboarding.hero")
        // What the next steps are, numbered like the sidebar.
        let plan = [L("Allow screen access"), L("Check your shortcuts"), L("Take a first capture")].enumerated().map { index, text -> NSView in
            let number = makeLabel("\(index + 1)", size: 11, weight: .bold, color: Theme.brandText)
            number.font = Theme.digits(11, .bold)
            number.alignment = .center
            let dot = CardView(fill: Theme.brandTint, border: nil, radius: 10)
            dot.addSubview(number)
            number.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([number.centerXAnchor.constraint(equalTo: dot.centerXAnchor), number.centerYAnchor.constraint(equalTo: dot.centerYAnchor)])
            dot.size(width: 20, height: 20)
            dot.setAccessibilityElement(false)
            let pill = CardView(fill: Theme.surface, border: Theme.surfaceLine, radius: 16)
            let row = NSStackView.horizontal([dot, makeLabel(text, size: 12.5, weight: .medium)], spacing: 8)
            pill.addSubview(row)
            row.pinEdges(to: pill, insets: NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 13))
            return pill
        }
        let privacyIcon = NSImageView(image: NSImage.symbol("lock.fill", size: 11) ?? NSImage())
        privacyIcon.contentTintColor = Theme.mutedText
        privacyIcon.setAccessibilityElement(false)
        let privacy = NSStackView.horizontal([privacyIcon, makeLabel(L("Captures stay on this Mac unless you share them."), size: 12, color: Theme.mutedText)], spacing: 6)
        return [
            hero,
            titleBlock(L("Let's get NeatShot ready"),
                       L("About a minute: allow screen access, check your shortcuts and take a first capture. You can skip anything and change it later in Settings.")),
            NSStackView.horizontal(plan, spacing: 8),
            privacy
        ]
    }

    private func screenRecordingStep() -> [NSView] {
        let on = granted.contains(.screenRecording)
        let open = ENButton(L("Open System Settings"), style: on ? .secondary : .primary)
        open.identifier = NSUserInterfaceItemIdentifier("onboarding.openSettings")
        ClosureTarget.shared.register(open) { [weak self] in self?.request(.screenRecording) }
        // The step's main action while the switch is off; Skip for Now has no key.
        if !on { open.keyEquivalent = "\r" }
        let chip = Chip(on ? L("On") : L("Not detected yet"), kind: on ? .success : .warning, size: 12)
        chip.identifier = NSUserInterfaceItemIdentifier("onboarding.status")
        var views: [NSView] = [
            titleBlock(L("Allow Screen Recording"),
                       L("NeatShot needs to see your screen to capture it. Captures stay on this Mac unless you share them.")),
            settingsMock(path: screenRecordingPath, on: on),
            NSStackView.horizontal([open, chip], spacing: 10)
        ]
        if !on {
            views.append(restartCard(L("After you turn it on, macOS asks to quit and reopen NeatShot. Choose Quit & Reopen, or restart from here. This guide picks up where you left off.")))
            views.append(warningLine(L("Without it, captures show only the desktop background and screen recordings can't start."),
                                     identifier: "onboarding.screenWarning"))
        }
        return views
    }

    private func permissionsStep() -> [NSView] {
        func row(_ permission: Permission, reason: String) -> NSView {
            let on = granted.contains(permission)
            let identifier = "onboarding.permission." + permission.storageName
            let text = fillingText([makeLabel(Permissions.name(permission), size: 13.5, weight: .medium, lines: 0),
                                    makeLabel(reason, size: 12, color: Theme.mutedText, lines: 0)])
            let control: NSView
            if on {
                control = Chip(L("On"), kind: .success, size: 12)
            } else {
                let button = SettingsUI.button(L("Turn On…"), style: .secondary, identifier: identifier) { [weak self] in self?.request(permission) }
                button.setAccessibilityLabel(L("Turn On…") + " " + Permissions.name(permission))
                control = button
            }
            let line = NSStackView.horizontal([statusTile(permission, on: on, identifier: identifier + ".status"), text, Spacer(), control], spacing: 14)
            return SettingsUI.padded(line, identifier: identifier + ".row", vertical: 11, minHeight: 56)
        }
        // Accessibility on macOS 14–26, Device Control and Data Access from macOS 27.
        var views: [NSView] = [
            titleBlock(L("A few optional permissions"),
                       L("Each one is only for the features it lists. Skip any you don't need; everything else works without them, and Settings › Permissions has them all.")),
            SettingsUI.group(L("Scrolling Capture"), rows: [
                row(.eventControl, reason: L("Lets scrolling capture scroll the page for you. NeatShot never records what you type."))
            ]),
            // The microphone and camera are for more than recordings.
            SettingsUI.group(L("Recording, Spoken Labels and Phones"), rows: [
                row(.microphone, reason: L("Records your voice with a screen recording, and hears spoken labels for shapes.")),
                row(.camera, reason: L("Shows you in a camera bubble while recording, and shows an iPhone or iPad you connect.")),
                row(.inputMonitoring, reason: L("Shows the keys you press in a recording. Never while you type a password."))
            ])
        ]
        // Input Monitoring, like Screen Recording, may only come on after NeatShot restarts.
        let waiting = Self.optionalPermissions.contains { progress.requested.contains($0.storageName) && !granted.contains($0) }
        if waiting {
            views.append(restartCard(L("Turned one on and it still shows as off? Some switches only take effect after a restart. This guide picks up where you left off.")))
        }
        return views
    }

    /// Shown shortcuts that won't reach NeatShot: macOS keeps the keys for its screenshots, or another app took them.
    private func shortcutProblems() -> [AppAction: String] {
        var problems: [AppAction: String] = [:]
        for action in Self.shownShortcuts {
            guard let combo = hotKeys.shortcut(for: action) else { continue }
            if let clash = SystemScreenshotShortcut.clash(combo, in: systemShortcuts) {
                problems[action] = clash
            } else if hotKeys.unavailable.contains(action) {
                problems[action] = L("Another app uses this shortcut, so it may not work. Choose different keys.")
            }
        }
        return problems
    }

    private func shortcutStep() -> [NSView] {
        let problems = shortcutProblems()
        let rows = Self.shownShortcuts.map { action -> NSView in
            let recorder = ShortcutRecorderButton(action: action, hotKeys: hotKeys)
            recorder.onChange = { [weak self] in self?.rebuild() }
            let tile = IconTile(symbol: action.symbolName, side: 28, radius: 7, symbolSize: 13)
            var labels = [makeLabel(action.title, size: 13.5, weight: .medium, lines: 2)]
            if let problem = problems[action] {
                let warning = makeLabel(problem, size: 12, color: Theme.warningText, lines: 0)
                warning.identifier = NSUserInterfaceItemIdentifier("onboarding.shortcut.warning." + action.rawValue)
                labels.append(warning)
            }
            let line = NSStackView.horizontal([tile, fillingText(labels), Spacer(), recorder], spacing: 12)
            return SettingsUI.padded(line, identifier: "onboarding.shortcutRow." + action.rawValue, vertical: 6, minHeight: 44)
        }
        let restore = ENButton(L("Restore Defaults"), style: .link, size: .small)
        restore.identifier = NSUserInterfaceItemIdentifier("onboarding.shortcuts.restore")
        ClosureTarget.shared.register(restore) { [weak self] in
            self?.hotKeys.resetToDefaults()
            self?.rebuild()
        }

        // The macOS screenshot shortcuts, which only the user can turn off.
        let systemRow = SystemScreenshotShortcut.overview(systemShortcuts, prefix: "onboarding") { [weak self] in
            self?.system.open(SystemScreenshotShortcut.settingsURL)
        }
        return [
            titleBlock(L("Your capture shortcuts"),
                       L("They work in every app. Click one and press new keys; Delete removes it.")),
            SettingsUI.group(L("Shortcuts"), accessory: restore, rows: rows),
            SettingsUI.group(L("macOS Screenshot Shortcuts"), rows: [systemRow])
        ]
    }

    /// What finishing a selection does, chosen before the first capture: capture at once or adjust first, as CleanShot
    /// asks, and the same for Capture Text. Each card is the setting itself, saved as it is clicked; the defaults
    /// stay unless one is chosen.
    private func captureStyleStep() -> [NSView] {
        let settings = self.settings
        func choices(_ name: String, title: String, accessory: NSView? = nil, chosen: Int,
                     _ options: [(symbol: String, title: String, detail: String)], choose: @escaping (Int) -> Void) -> NSView {
            let cards = options.enumerated().map { index, option -> OnboardingChoiceCard in
                let card = OnboardingChoiceCard(symbol: option.symbol, title: option.title, detail: option.detail, chosen: index == chosen)
                card.identifier = NSUserInterfaceItemIdentifier("onboarding.style.\(name).\(index)")
                return card
            }
            let row = NSStackView.horizontal(cards, spacing: 12)
            row.distribution = .fillEqually
            row.alignment = .top
            cards[0].heightAnchor.constraint(equalTo: cards[1].heightAnchor).isActive = true
            for (index, card) in cards.enumerated() {
                card.onClick = { [weak self, weak row] picked in
                    for case let other as OnboardingChoiceCard in row?.arrangedSubviews ?? [] { other.isChosen = other === picked }
                    choose(index)
                    self?.refreshSidebar()
                }
            }
            // VoiceOver reads the two cards as one choice under its heading.
            row.setAccessibilityElement(true)
            row.setAccessibilityRole(.radioGroup)
            row.setAccessibilityLabel(title)
            row.identifier = NSUserInterfaceItemIdentifier("onboarding.style." + name)
            var headerViews: [NSView] = [MainUI.sectionHeader(title)]
            if let accessory { headerViews += [Spacer(), accessory] }
            let header = NSStackView.horizontal(headerViews, spacing: 8, alignment: .centerY)
            header.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
            let group = NSStackView.vertical([header, row], spacing: 8)
            for view in [header, row] { view.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true }
            return group
        }
        let area = choices("area", title: L("After selecting an area"), chosen: settings.captureOnRelease ? 1 : 0, [
            ("crop", L("Adjust first"), L("Move, resize or mark up the selection, then press Enter.")),
            ("bolt", L("Capture at once"), L("It's captured when you let go. Hold ⌥ as you let go to mark it up first."))
        ]) { settings.captureOnRelease = $0 == 1 }
        let textKeys = hotKeys.shortcut(for: .captureText).map { combo -> NSView in
            let key = KeyCapView(combo.displayString)
            key.setAccessibilityLabel(L("%@ shortcut", AppAction.captureText.title) + ", " + combo.displayString)
            return key
        }
        let text = choices("text", title: AppAction.captureText.title, accessory: textKeys, chosen: settings.copiesTextAtOnce ? 1 : 0, [
            ("doc.text.magnifyingglass", L("Show the text first"), L("The Recognized Text window opens, so you can check it before copying.")),
            ("doc.on.clipboard", L("Copy at once"), L("The text goes straight to the clipboard, and a notice tells you."))
        ]) { settings.copiesTextAtOnce = $0 == 1 }
        return [
            titleBlock(L("How do you like to capture?"),
                       L("Choose what happens when you finish selecting. You can change both later in Settings › Capture.")),
            area, text
        ]
    }

    private func tryStep() -> [NSView] {
        let settings = self.settings
        var views: [NSView] = []
        if let combo = areaShortcut {
            let text = settings.captureOnRelease
                ? L("Press %@ anywhere and drag over what you need. It's captured when you let go.", combo.displayString)
                : L("Press %@ anywhere, drag over what you need, then press Enter or ⌘C.", combo.displayString)
            views.append(titleBlock(L("Take your first capture"), text))
        } else {
            views.append(titleBlock(L("Take your first capture"),
                                    L("Capture Area has no shortcut now. Click Capture Now, or go back and give it one.")))
        }

        // The keys to press while it waits, then the capture itself as soon as it is in History.
        let stage = OnboardingStage(done: progress.captured)
        let inside: NSView
        if progress.captured {
            stage.identifier = NSUserInterfaceItemIdentifier("onboarding.try.success")
            let detail = settings.copyAfterCapture ? L("It's on the clipboard and in History.") : L("It's in History.")
            let text = NSStackView.vertical([makeLabel(L("Nice, that's your first capture!"), size: 17, weight: .semibold, color: Theme.successText, lines: 2),
                                             makeLabel(detail, size: 13, color: Theme.successText, lines: 2)], spacing: 4)
            let check = OnboardingCheckBadge(side: 30, pops: celebrating)
            let picture: NSView
            if let id = firstCapture, let image = store.thumbnail(id) {
                let thumbnail = ThumbnailView(radius: 8)
                thumbnail.image = image
                thumbnail.accessibilityText = store.entry(id)?.title ?? L("Your first capture")
                thumbnail.size(width: 160, height: 100)
                // The check sits on the capture's corner.
                let holder = NSView()
                holder.translatesAutoresizingMaskIntoConstraints = false
                for view in [thumbnail, check] as [NSView] { holder.addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
                NSLayoutConstraint.activate([
                    thumbnail.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                    thumbnail.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                    thumbnail.topAnchor.constraint(equalTo: holder.topAnchor, constant: 10),
                    thumbnail.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -10),
                    check.centerXAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: -2),
                    check.centerYAnchor.constraint(equalTo: thumbnail.topAnchor, constant: 2)
                ])
                picture = holder
            } else {
                picture = check
            }
            inside = NSStackView.horizontal([picture, text], spacing: 22)
        } else {
            stage.identifier = NSUserInterfaceItemIdentifier("onboarding.try.waiting")
            var status: [NSView] = []
            // A turning spinner is motion; with Reduce Motion the words say it.
            if !Motion.isReduced {
                let spinner = NSProgressIndicator()
                spinner.style = .spinning
                spinner.controlSize = .small
                spinner.isDisplayedWhenStopped = false
                spinner.startAnimation(nil)
                spinner.setAccessibilityElement(false)
                status.append(spinner)
            }
            status.append(makeLabel(L("Waiting for your capture…"), size: 13.5, weight: .semibold))
            let now = SettingsUI.button(L("Capture Now"), identifier: "onboarding.captureNow") { [weak self] in self?.system.captureArea() }
            var column: [NSView] = areaShortcut.map { [OnboardingKeys(combo: $0)] } ?? []
            column += [NSStackView.horizontal(status, spacing: 8),
                       makeLabel(L("It shows here as soon as you take it."), size: 12.5, color: Theme.mutedText), now]
            let stack = NSStackView.vertical(column, spacing: 8)
            stack.alignment = .centerX
            if column.count == 4 { stack.setCustomSpacing(18, after: column[0]) }
            stack.setCustomSpacing(14, after: column[column.count - 2])
            inside = stack
        }
        stage.addSubview(inside)
        inside.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            inside.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            inside.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            inside.topAnchor.constraint(greaterThanOrEqualTo: stage.topAnchor, constant: 22),
            inside.leadingAnchor.constraint(greaterThanOrEqualTo: stage.leadingAnchor, constant: 22),
            stage.heightAnchor.constraint(greaterThanOrEqualToConstant: 188)
        ])
        views.append(stage)

        if !granted.contains(.screenRecording) {
            let allow = SettingsUI.button(L("Turn On…"), identifier: "onboarding.try.allow") { [weak self] in self?.open(.screenRecording) }
            allow.setAccessibilityLabel(L("Turn On…") + " " + Permissions.name(.screenRecording))
            views.append(warningLine(L("Screen Recording is off, so a capture shows only the desktop background."),
                                     identifier: "onboarding.try.screenWarning", action: allow))
        }
        views.append(SettingsUI.group(L("After each capture"), rows: [
            SettingsUI.checkbox(L("Copy to clipboard"), identifier: "onboarding.copy", isOn: settings.copyAfterCapture) { [weak self] on in
                settings.copyAfterCapture = on
                // The success card says where the capture went.
                if self?.progress.captured == true { self?.rebuildPage() }
            },
            SettingsUI.checkbox(L("Show the quick overlay to edit, pin or drag the capture"), identifier: "onboarding.overlay", isOn: settings.showQuickOverlay) { settings.showQuickOverlay = $0 },
            SettingsUI.checkbox(L("Open the editor right away"), identifier: "onboarding.edit", isOn: settings.openEditorAfterCapture) { settings.openEditorAfterCapture = $0 }
        ], footer: L("Every capture is also kept in History.")))
        return views
    }

    /// What else NeatShot does, a card each with a picture and the shortcut where there is one. Continue skips it.
    private func tourStep() -> [NSView] {
        func keys(_ actions: [(AppAction, String?)]) -> [NSView] {
            actions.compactMap { item -> NSView? in
                let (action, label) = item
                guard let combo = hotKeys.shortcut(for: action) else { return nil }
                let key = KeyCapView(combo.displayString, large: true)
                key.setAccessibilityLabel(L("%@ shortcut", action.title) + ", " + combo.displayString)
                guard let label else { return key }
                let name = makeLabel(label, size: 12, color: Theme.mutedText)
                // A word or two; the row has room, and a stack would otherwise squeeze it.
                name.setContentCompressionResistancePriority(.required, for: .horizontal)
                return NSStackView.horizontal([name, key], spacing: 6)
            }
        }
        func card(_ name: String, _ art: OnboardingArt.Kind, wide: Bool = false, title: String, detail: String,
                  keys: [NSView] = [], note: String? = nil) -> CardView {
            let card = CardView(fill: Theme.surface, border: Theme.surfaceLine, radius: 14)
            card.identifier = NSUserInterfaceItemIdentifier("onboarding.tour." + name)
            card.setAccessibilityElement(true)
            card.setAccessibilityRole(.group)
            card.setAccessibilityLabel(title)
            let lines = [makeLabel(title, size: 13.5, weight: .semibold, lines: 2), makeLabel(detail, size: 12, color: Theme.mutedText, lines: 3)]
            let text = fillingText(lines, spacing: 3)
            // The shortcut, or where the feature is when it has none.
            let bottom = keys.isEmpty ? (note.map { [makeLabel($0, size: 12, weight: .medium, color: Theme.mutedText)] } ?? []) : keys
            if !bottom.isEmpty {
                text.addArrangedSubview(NSStackView.horizontal(bottom + [Spacer()], spacing: 12))
                text.setCustomSpacing(8, after: lines[1])
            }
            let row = NSStackView.horizontal([OnboardingArt(art, width: wide ? 114 : 64, height: 54), text], spacing: 12)
            row.alignment = .top
            card.addSubview(row)
            row.translatesAutoresizingMaskIntoConstraints = false
            // As short as its content; a card beside a taller one grows to match it.
            let hug = card.heightAnchor.constraint(equalToConstant: 0)
            hug.priority = NSLayoutConstraint.Priority(200)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
                row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 11),
                row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
                row.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -10),
                hug
            ])
            return card
        }
        func pair(_ first: CardView, _ second: CardView) -> NSView {
            let row = NSStackView.horizontal([first, second], spacing: 8)
            row.distribution = .fillEqually
            row.alignment = .top
            first.heightAnchor.constraint(equalTo: second.heightAnchor).isActive = true
            return row
        }
        let grid = NSStackView.vertical([
            card("capture", .capture, wide: true, title: L("Capture any part of the screen"),
                 detail: L("Drag over an area, click a window, or capture a scrolling page."),
                 keys: keys([(.captureArea, L("Area")), (.captureWindow, L("Window")), (.captureScrolling, L("Scrolling"))])),
            pair(card("annotate", .annotate, title: L("Mark up and beautify"), detail: L("Arrows, text, blur, and labels you speak."),
                      keys: keys([(.editLastCapture, nil)]), note: L("From the quick overlay")),
                 card("text", .text, title: L("Copy text and QR codes"), detail: L("Select any area. It's read on this Mac."),
                      keys: keys([(.captureText, nil)]))),
            pair(card("record", .record, title: L("Record with auto zoom"), detail: L("Clicks become smooth zooms in the editor."),
                      keys: keys([(.recordScreen, nil)])),
                 card("pin", .pin, title: L("Pin it on top"), detail: L("Float a capture or copied image on top."),
                      keys: keys([(.pinClipboard, nil)]))),
            // A capture is shared from History (and from pins, the quick overlay and the editor), so sharing has
            // History's card; a row more wouldn't fit the window.
            pair(card("history", .history, title: L("Search and share"), detail: L("Find captures by name, app or text. Share a link that lasts a day."),
                      keys: keys([(.openHistory, nil)]), note: L("Press ⌘F in History")),
                 card("phone", .phone, title: L("Capture your phone"), detail: L("iPhone, iPad or Android, live on your Mac."),
                      keys: keys([(.phone, nil)])))
        ], spacing: 8)
        for row in grid.arrangedSubviews { row.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true }
        grid.identifier = NSUserInterfaceItemIdentifier("onboarding.tour")
        return [titleBlock(L("There's more to NeatShot"), L("A quick look at the rest. You can change these shortcuts in Settings.")), grid]
    }

    private func doneStep() -> [NSView] {
        func row(_ title: String, detail: String?, control: NSView, identifier: String) -> NSView {
            var labels = [makeLabel(title, size: 13.5, weight: .medium, lines: 2)]
            if let detail { labels.append(makeLabel(detail, size: 12, color: Theme.mutedText, lines: 0)) }
            return SettingsUI.padded(NSStackView.horizontal([fillingText(labels), Spacer(), control], spacing: 14), identifier: identifier, vertical: 10, minHeight: 50)
        }
        let screenOn = granted.contains(.screenRecording)
        let screenControl: NSView
        if screenOn {
            screenControl = Chip(L("On"), kind: .success, size: 12)
        } else {
            let allow = SettingsUI.button(L("Turn On…"), style: .primary, identifier: "onboarding.done.screen") { [weak self] in self?.open(.screenRecording) }
            allow.setAccessibilityLabel(L("Turn On…") + " " + Permissions.name(.screenRecording))
            screenControl = allow
        }
        let optionalOn = Self.optionalPermissions.filter(granted.contains).count
        let shortcut: NSView = areaShortcut.map { KeyCapView($0.displayString, large: true) as NSView } ?? Chip(L("Not Set"), kind: .neutral, size: 12)
        let summary = SettingsUI.group(L("Your Setup"), rows: [
            row(Permissions.name(.screenRecording), detail: screenOn ? nil : L("Off. Captures show only the desktop background until you turn it on."),
                control: screenControl, identifier: "onboarding.done.screenRow"),
            row(L("Optional Permissions"), detail: nil, control: Chip(L("%d of %d on", optionalOn, Self.optionalPermissions.count), kind: .neutral, size: 12),
                identifier: "onboarding.done.permissionsRow"),
            row(AppAction.captureArea.title, detail: nil, control: shortcut, identifier: "onboarding.done.shortcutRow"),
            row(L("First capture"), detail: nil, control: Chip(progress.captured ? L("Done") : L("Not yet"), kind: progress.captured ? .success : .neutral, size: 12),
                identifier: "onboarding.done.captureRow")
        ], footer: L("Everything here is in Settings, and Settings › General can show this guide again."))
        let text = areaShortcut.map { L("NeatShot lives in the menu bar. Press %@ anytime to capture; everything else is in the menu bar icon.", $0.displayString) }
            ?? L("NeatShot lives in the menu bar. Click its icon to capture, record or open History.")
        let menuBar = OnboardingArt(.menuBar, height: 70)
        menuBar.identifier = NSUserInterfaceItemIdentifier("onboarding.menuBar")
        return [menuBar, titleBlock(L("You're all set"), text), summary]
    }
}

/// Keys reach a shortcut recorder that is listening before the Return and Esc of the guide's buttons.
private final class OnboardingWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let recorder = firstResponder as? ShortcutRecorderButton, recorder.isRecording { return recorder.performKeyEquivalent(with: event) }
        return super.performKeyEquivalent(with: event)
    }
}

/// One answer on the Capture Style step: a card that reads and works as a radio button, its dot filled when chosen.
private final class OnboardingChoiceCard: MainUI.ClickableCard {
    var isChosen: Bool { didSet { if isChosen != oldValue { update() } } }
    private let tile: IconTile

    init(symbol: String, title: String, detail: String, chosen: Bool) {
        isChosen = chosen
        tile = IconTile(symbol: symbol, side: 28, radius: 7, symbolSize: 13)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        radius = 12
        let lines = [makeLabel(title, size: 13.5, weight: .semibold, lines: 2), makeLabel(detail, size: 12, color: Theme.mutedText, lines: 0)]
        let text = NSStackView.vertical(lines, spacing: 3)
        for label in lines { label.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true }
        let stack = NSStackView.vertical([tile, text], spacing: 10)
        text.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        // As short as its content; the card beside a taller one grows to match it.
        let hug = heightAnchor.constraint(equalToConstant: 0)
        hug.priority = NSLayoutConstraint.Priority(200)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -13),
            hug
        ])
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(title)
        setAccessibilityHelp(detail)
        update()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func update() {
        fill = isChosen ? Theme.brandTint : Theme.surface
        hoverFill = isChosen ? Theme.brandTint : Theme.tileFill
        border = isChosen ? Theme.brandMark : Theme.surfaceLine
        tile.fill = isChosen ? Theme.surface : Theme.tileFill
        tile.tint = isChosen ? Theme.brandText : Theme.mutedText
        // A radio button's value is 1 when chosen: VoiceOver then says "selected" in the user's language.
        setAccessibilityValue(NSNumber(value: isChosen ? 1 : 0))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // The radio dot, level with the icon in the top corner.
        let side: CGFloat = 16, top: CGFloat = 18
        let dot = NSRect(x: bounds.maxX - 14 - side, y: isFlipped ? top : bounds.maxY - top - side, width: side, height: side)
        if isChosen {
            Theme.brand.setFill(); NSBezierPath(ovalIn: dot).fill()
            Theme.onBrand.setFill(); NSBezierPath(ovalIn: dot.insetBy(dx: 5, dy: 5)).fill()
        } else {
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.75, dy: 0.75))
            ring.lineWidth = 1.5
            Theme.strongLine.setStroke(); ring.stroke()
        }
    }
}

/// One of the steps in the onboarding sidebar: its badge on the line that joins the steps, its title and state.
private final class OnboardingStepRow: MainUI.ClickableCard {
    var lineAbove: NSColor? { didSet { needsDisplay = true } }
    var lineBelow: NSColor? { didSet { needsDisplay = true } }
    private let badge: OnboardingStepBadge

    init(number: Int, title: String, status: String?, statusColor: NSColor, badge state: OnboardingStepBadge.State, current: Bool) {
        badge = OnboardingStepBadge(number: number, state: state)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        radius = 10
        fill = current ? Theme.surface : .clear
        hoverFill = current ? Theme.surface : MainUI.hoveredRow
        border = .clear
        heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        let titleLabel = makeLabel(title, size: 13, weight: current ? .semibold : .medium, color: state == .todo ? Theme.mutedText : Theme.text, lines: 2)
        var text: [NSView] = [titleLabel]
        if let status { text.append(makeLabel(status, size: 11.5, color: statusColor)) }
        let stack = NSStackView.horizontal([badge, NSStackView.vertical(text, spacing: 1), Spacer()], spacing: 12)
        addSubview(stack)
        stack.pinEdges(to: self, insets: NSEdgeInsets(top: 7, left: 9, bottom: 7, right: 10))
        setAccessibilityLabel(status.map { L("Step %d: %@, %@", number, title, $0) } ?? L("Step %d: %@", number, title))
        if current { setAccessibilityValue(L("Current step")) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let mark = badge.convert(badge.bounds, to: self)
        let gap: CGFloat = 4
        // The parts of the line above and below the badge, whichever way up the view is.
        let upper = isFlipped ? (bounds.minY, mark.minY - gap) : (mark.maxY + gap, bounds.maxY)
        let lower = isFlipped ? (mark.maxY + gap, bounds.maxY) : (bounds.minY, mark.minY - gap)
        for (color, span) in [(lineAbove, upper), (lineBelow, lower)] {
            guard let color, span.1 > span.0 else { continue }
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: mark.midX - 0.75, y: span.0, width: 1.5, height: span.1 - span.0), xRadius: 0.75, yRadius: 0.75).fill()
        }
    }
}

private final class OnboardingStepBadge: NSView {
    /// `attention`: passed without what it needs (Screen Recording skipped, a shortcut macOS keeps).
    enum State { case todo, current, done, attention }
    private let number: Int, state: State
    init(number: Int, state: State) {
        self.number = number; self.state = state
        super.init(frame: .zero)
        size(width: 26, height: 26)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) {
        let circle = bounds.insetBy(dx: 3, dy: 3)
        func glyph(_ name: String, _ color: NSColor) {
            guard let image = NSImage.symbol(name, size: 10, weight: .bold)?.tinted(color) else { return }
            image.draw(in: NSRect(x: bounds.midX - image.size.width / 2, y: bounds.midY - image.size.height / 2, width: image.size.width, height: image.size.height))
        }
        func number(_ color: NSColor) {
            let attributes: [NSAttributedString.Key: Any] = [.font: Theme.digits(11, .bold), .foregroundColor: color]
            let text = "\(self.number)" as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
        }
        switch state {
        case .done:
            Theme.brand.setFill(); NSBezierPath(ovalIn: circle).fill()
            glyph("checkmark", Theme.onBrand)
        case .current:
            // A soft ring around the filled badge marks where the guide is.
            Theme.brand.withAlphaComponent(0.18).setFill(); NSBezierPath(ovalIn: bounds).fill()
            Theme.brand.setFill(); NSBezierPath(ovalIn: circle).fill()
            number(Theme.onBrand)
        case .attention:
            Theme.attentionTint.setFill(); NSBezierPath(ovalIn: circle).fill()
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 0.75, dy: 0.75))
            ring.lineWidth = 1.5
            Theme.attentionMark.setStroke(); ring.stroke()
            glyph("exclamationmark", Theme.attentionMark)
        case .todo:
            let path = NSBezierPath(ovalIn: circle.insetBy(dx: 0.75, dy: 0.75))
            path.lineWidth = 1.5
            Theme.strongLine.setStroke(); path.stroke()
            number(Theme.mutedText)
        }
    }
}

/// Where the guide is, at the bottom of each step: a dot per step, the current one drawn long. The header and the
/// sidebar say it in words, so VoiceOver skips it.
private final class OnboardingProgressDots: NSView {
    private let count: Int, current: Int
    private static let dot: CGFloat = 6, long: CGFloat = 20, gap: CGFloat = 6
    init(count: Int, current: Int) {
        self.count = count; self.current = current
        super.init(frame: .zero)
        size(width: CGFloat(count - 1) * (Self.dot + Self.gap) + Self.long, height: Self.dot)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        for index in 0..<count {
            let width = index == current ? Self.long : Self.dot
            (index == current ? Theme.brandMark : index < current ? Theme.brandMark.withAlphaComponent(0.4) : Theme.strongLine).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: 0, width: width, height: Self.dot), xRadius: Self.dot / 2, yRadius: Self.dot / 2).fill()
            x += width + Self.gap
        }
    }
}

/// The capture shortcut drawn as large keys on the Try It step. VoiceOver reads it as the shortcut.
private final class OnboardingKeys: NSStackView {
    init(combo: KeyCombo) {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 10
        // "⌃⌥⇧⌘" come first, one character each; the rest is the key ("Z", "F5", "Space").
        let text = combo.displayString
        let modifiers = text.prefix { "⌃⌥⇧⌘".contains($0) }
        let keys = modifiers.map(String.init) + [String(text.dropFirst(modifiers.count))]
        for key in keys { addArrangedSubview(OnboardingKeyCap(key)) }
        identifier = NSUserInterfaceItemIdentifier("onboarding.try.keys")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(L("%@ shortcut", AppAction.captureArea.title) + ", " + text)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class OnboardingKeyCap: NSView {
    private let text: String
    private var font: NSFont { Theme.font(text.count > 2 ? 15 : 22, .semibold) }
    init(_ text: String) {
        self.text = text
        super.init(frame: .zero)
        let width = (text as NSString).size(withAttributes: [.font: Theme.font(text.count > 2 ? 15 : 22, .semibold)]).width
        size(width: max(54, ceil(width) + 30), height: 54)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        // The key's darker side shows below its face, like a key on a keyboard.
        Theme.surfaceLine.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
        let face = NSRect(x: rect.minX, y: rect.minY + 3, width: rect.width, height: rect.height - 3)
        let path = NSBezierPath(roundedRect: face, xRadius: 10, yRadius: 10)
        Theme.surface.setFill(); path.fill()
        Theme.surfaceLine.setStroke(); path.lineWidth = 1; path.stroke()
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.text]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: face.midX - size.width / 2, y: face.midY - size.height / 2), withAttributes: attributes)
    }
}

/// The Try It area: a dotted surface while it waits for a capture, green once it has one.
private final class OnboardingStage: CardView {
    private let done: Bool
    init(done: Bool) {
        self.done = done
        super.init(frame: .zero)
        fillColor = done ? Theme.readyTint : Theme.surface
        borderColor = done ? nil : Theme.surfaceLine
        cornerRadius = 16
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    // Drawn rather than a layer's color, for the dots.
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: cornerRadius, yRadius: cornerRadius)
        fillColor?.setFill()
        path.fill()
        if !done {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            Theme.brandMark.withAlphaComponent(0.12).setFill()
            for x in stride(from: CGFloat(12), to: bounds.width, by: 16) {
                for y in stride(from: CGFloat(12), to: bounds.height, by: 16) { NSBezierPath(ovalIn: NSRect(x: x, y: y, width: 1.6, height: 1.6)).fill() }
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        if let borderColor {
            borderColor.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }
}

/// A green check that springs in when the first capture arrives, unless Reduce Motion is on.
private final class OnboardingCheckBadge: NSView {
    private var pops: Bool
    init(side: CGFloat, pops: Bool) {
        self.pops = pops && !Motion.isReduced
        super.init(frame: .zero)
        wantsLayer = true
        size(width: side, height: side)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) {
        Theme.surface.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        Theme.readyMark.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 2.5, dy: 2.5)).fill()
        guard let image = NSImage.symbol("checkmark", size: bounds.width * 0.4, weight: .bold)?.tinted(.white) else { return }
        image.draw(in: NSRect(x: bounds.midX - image.size.width / 2, y: bounds.midY - image.size.height / 2, width: image.size.width, height: image.size.height))
    }
    // Its size is known once layout gives it a frame.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard pops, newSize.width > 0, let layer else { return }
        pops = false
        // Scales about its center: the layer's own anchor is a corner.
        let center = CGPoint(x: newSize.width / 2, y: newSize.height / 2)
        var start = CATransform3DMakeTranslation(center.x, center.y, 0)
        start = CATransform3DScale(start, 0.3, 0.3, 1)
        start = CATransform3DTranslate(start, -center.x, -center.y, 0)
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: start)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.damping = 11
        spring.stiffness = 220
        spring.mass = 1
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "onboarding.pop")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.15
        layer.add(fade, forKey: "onboarding.popFade")
    }
}

/// The app's own icon, as the Dock and System Settings show it, clipped to a rounded square.
private final class OnboardingAppIcon: NSImageView {
    /// AppIcon.icns from the app bundle. The process's icon only when there is none (a test runner), since that one
    /// can be a generic icon.
    private static let bundled = Bundle.main.image(forResource: "AppIcon")
    init(side: CGFloat, radius: CGFloat) {
        super.init(frame: .zero)
        image = Self.bundled ?? NSApp.applicationIconImage
        imageScaling = .scaleProportionallyUpOrDown
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.masksToBounds = true
        size(width: side, height: side)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Picture of a System Settings switch (not interactive). While it is off a soft ring asks for it; `flipsOn` draws
/// it off first and slides the knob across, unless Reduce Motion is on.
private final class OnboardingSwitchPicture: NSView {
    private let track = CALayer(), knob = CALayer(), ring = CALayer()
    private var on: Bool
    private var flipsOn: Bool
    private static let trackRect = CGRect(x: 4, y: 4, width: 38, height: 22)

    init(on: Bool, flipsOn: Bool = false) {
        let animates = flipsOn && !Motion.isReduced
        self.on = animates ? false : on
        self.flipsOn = animates
        super.init(frame: .zero)
        size(width: 46, height: 30)
        wantsLayer = true
        for sublayer in [ring, track, knob] { layer?.addSublayer(sublayer) }
        ring.frame = Self.trackRect.insetBy(dx: -3.5, dy: -3.5)
        ring.cornerRadius = ring.frame.height / 2
        track.frame = Self.trackRect
        track.cornerRadius = Self.trackRect.height / 2
        knob.bounds = CGRect(x: 0, y: 0, width: 18, height: 18)
        knob.cornerRadius = 9
        knob.shadowOpacity = 0.25
        knob.shadowRadius = 1.5
        knob.shadowOffset = CGSize(width: 0, height: -0.5)
        setAccessibilityElement(false)
        apply()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }
    // The layers' colors follow light and dark mode.
    override func updateLayer() { apply() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard flipsOn, window != nil else { return }
        flipsOn = false
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.32)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1))
            self.on = true
            self.apply()
            CATransaction.commit()
        }
    }

    private func apply() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track.backgroundColor = (on ? Theme.brand : Theme.strongLine).cgColor
            ring.backgroundColor = Theme.brand.withAlphaComponent(0.3).cgColor
            knob.backgroundColor = NSColor.white.cgColor
            knob.shadowColor = NSColor.black.cgColor
        }
        ring.opacity = on ? 0 : 1
        let rect = Self.trackRect
        knob.position = CGPoint(x: on ? rect.maxX - 11 : rect.minX + 11, y: rect.midY)
    }
}
