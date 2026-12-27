import Cocoa
import Carbon

/// The first-run guide with macOS replaced (switches, prompts, System Settings, the relaunch, the capture): saving and
/// resuming the step, the permission steps following the switches, shortcuts that clash with macOS, the first capture,
/// the tour, Return and Esc, Reduce Motion, VoiceOver and every step's look. No real permission is read or changed.
func runOnboardingChecks() throws {
    /// What the guide asks of macOS, recorded; the switches are whatever a check sets.
    final class FakeMac {
        var granted: Set<Permission> = []
        var requested: [Permission] = []
        var opened: [URL] = []
        /// Microphone and camera prompts that were answered; macOS shows them no more.
        var answered: Set<Permission> = []
        var relaunches = 0
        var captures = 0
        /// `AppleSymbolicHotKeys` as macOS would store it; nil is every screenshot shortcut as shipped.
        var symbolicHotKeys: [String: Any]?
        var isMacOS15OrLater = true
        /// Whether a prompt asked for takes focus, as the real one does when macOS shows it; nil can't be told.
        var promptShows: Bool? = true
        lazy var system = OnboardingSystem(
            isGranted: { [unowned self] in self.granted.contains($0) },
            refresh: {},
            canAsk: { [unowned self] in $0 == .microphone || $0 == .camera ? !self.answered.contains($0) : nil },
            request: { [unowned self] in self.requested.append($0) },
            open: { [unowned self] in self.opened.append($0) },
            relaunch: { [unowned self] in self.relaunches += 1 },
            captureArea: { [unowned self] in self.captures += 1 },
            screenshotShortcuts: { [unowned self] in SystemScreenshotShortcut.read(self.symbolicHotKeys) },
            isMacOS15OrLater: { [unowned self] in self.isMacOS15OrLater },
            promptShown: { [unowned self] done in done(self.promptShows) })
    }

    var suites: [String] = []
    var managers: [HotKeyManager] = []
    // The guides call back into their fake for as long as they live.
    var macs: [FakeMac] = []
    let previousMotion = Motion.reduceForTesting
    // The test runner has no icon of its own: give it the app's, as the app bundle has.
    let previousIcon = NSApp.applicationIconImage
    let appIcon = NSImage(contentsOf: TestEnv.projectDirectory.appendingPathComponent("Resources/AppIcon.png"))
    if let appIcon { NSApp.applicationIconImage = appIcon }
    defer {
        NSApp.applicationIconImage = previousIcon
        Motion.reduceForTesting = previousMotion
        managers.forEach { $0.unregisterAll() }
        suites.forEach(UserDefaults.standard.removePersistentDomain)
    }
    func makeSettings() -> AppSettings {
        let name = "ENShotTests-onboarding-" + UUID().uuidString
        suites.append(name)
        return AppSettings(defaults: UserDefaults(suiteName: name)!)
    }
    let store = TestEnv.store("onboarding")
    func guide(_ settings: AppSettings, _ mac: FakeMac) -> OnboardingWindowController {
        let hotKeys = HotKeyManager(settings: settings)
        managers.append(hotKeys)
        macs.append(mac)
        let controller = OnboardingWindowController(settings: settings, hotKeys: hotKeys, store: store, system: mac.system)
        controller.onFinish = {}
        controller.autoAdvanceDelay = 0
        return controller
    }
    /// On screen as far as the guide can tell, but far off any display.
    func present(_ controller: OnboardingWindowController) {
        controller.window!.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        controller.window!.orderFront(nil)
    }
    func spin(_ seconds: TimeInterval = 0.05) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }
    func view<T: NSView>(_ controller: OnboardingWindowController, _ identifier: String, as type: T.Type) -> T? {
        controller.window!.contentView!.descendant(identifier, as: type)
    }
    func find(_ controller: OnboardingWindowController, _ identifier: String) -> NSView? { view(controller, identifier, as: NSView.self) }
    func saved(_ settings: AppSettings) -> OnboardingProgress? { OnboardingProgress.load(from: settings.defaults) }
    func sidebarLabel(_ controller: OnboardingWindowController, _ step: OnboardingStep) -> String {
        find(controller, "onboarding.step.\(step.index + 1)")?.accessibilityLabel() ?? ""
    }
    Motion.reduceForTesting = true

    // Saving the step.
    let settings = makeSettings()
    let mac = FakeMac()
    weak var retired: OnboardingWindowController?
    try autoreleasepool {
        let first = guide(settings, mac)
        retired = first
        check(first.currentStep == .welcome && saved(settings) == nil, "a new guide starts at Welcome and saves nothing before it moves")
        let icons = first.window!.contentView!.allSubviews.compactMap { ($0 as? NSImageView)?.image }
        check(appIcon != nil && icons.contains { $0 === NSApp.applicationIconImage }, "the guide shows NeatShot's own icon")
        check(OnboardingWindowController.stepCount == 8 && OnboardingStep.allCases.firstIndex(of: .tour) == 6,
              "the guide has eight steps, the tour just before the last")
        first.next()
        check(first.currentStep == .screenRecording && saved(settings)?.step == .screenRecording, "each step is saved as soon as the guide reaches it")
        present(first)
        check(view(first, "onboarding.skip", as: NSButton.self) != nil && find(first, "onboarding.screenWarning") != nil,
              "while Screen Recording is off, the step offers Skip for Now and says what doesn't work without it")
        view(first, "onboarding.openSettings", as: NSButton.self)?.performClick(nil)
        check(mac.requested == [.screenRecording] && saved(settings)?.requested == ["screenRecording"],
              "Open System Settings asks for Screen Recording and remembers it was asked for")
        check(mac.opened.isEmpty && OnboardingPrompts.asked(in: settings.defaults) == ["screenRecording"],
              "the first time, Open System Settings brings up only the system prompt, which has its own Open System Settings")
        check(first.permissionAction(.screenRecording) == .openSettings, "once asked, the button is set to open System Settings")
        view(first, "onboarding.openSettings", as: NSButton.self)?.performClick(nil)
        check(mac.requested == [.screenRecording] && mac.opened == [Permissions.settingsURL(.screenRecording)!],
              "asked before and still off, Open System Settings opens the switch without asking again")
        check(find(first, "onboarding.restartCard") != nil, "the Screen Recording step explains Quit & Reopen beside Restart NeatShot")
        view(first, "onboarding.restart", as: NSButton.self)?.performClick(nil)
        check(mac.relaunches == 1 && saved(settings)?.step == .screenRecording && !settings.onboardingCompleted,
              "Restart NeatShot relaunches the app and keeps the step for the next launch")
        first.window!.orderOut(nil)
        try snapshot(window: first.window!, name: "onboarding-screen-recording-off")
    }
    check(retired == nil, "a guide that is gone no longer follows the switches")

    // Relaunched with Screen Recording still off: the same step, nothing asked by itself.
    autoreleasepool {
        let stillOff = guide(settings, mac)
        present(stillOff)
        stillOff.resume()
        check(stillOff.currentStep == .screenRecording && mac.requested == [.screenRecording],
              "relaunched with Screen Recording still off, the guide stays on its step and asks nothing by itself")
        check(stillOff.notice == nil && find(stillOff, "onboarding.skip") != nil, "a relaunch without the switch on doesn't welcome back, and Skip stays")
        stillOff.window!.orderOut(nil)
        retired = stillOff
    }
    check(retired == nil, "a second guide that is gone no longer follows the switches")

    // Quit & Reopen after turning it on.
    mac.granted = [.screenRecording]
    let relaunched = guide(settings, mac)
    present(relaunched)
    relaunched.resume()
    check(relaunched.currentStep == .permissions, "relaunched with Screen Recording on, the guide moves on to the step after it")
    check(relaunched.notice?.contains(Permissions.name(.screenRecording)) == true && find(relaunched, "onboarding.notice") != nil,
          "relaunched with Screen Recording on, the guide says it is on now")
    check(sidebarLabel(relaunched, .screenRecording).contains(L("On")), "the sidebar shows Screen Recording as on")
    relaunched.back()
    spin()
    check(relaunched.currentStep == .screenRecording && find(relaunched, "onboarding.skip") == nil && find(relaunched, "onboarding.next") != nil,
          "going back to Screen Recording once it is on stays there, with Continue instead of Skip")
    view(relaunched, "onboarding.openSettings", as: NSButton.self)?.performClick(nil)
    check(mac.requested == [.screenRecording] && mac.opened.last == Permissions.settingsURL(.screenRecording),
          "with the switch on, Open System Settings just opens it")
    relaunched.next()
    check(relaunched.currentStep == .permissions && saved(settings)?.skippedScreenRecording == false, "Continue with the switch on isn't a skip")

    // The optional permissions follow System Settings while the step shows.
    let microphoneText = find(relaunched, "onboarding.permission.microphone.row")?.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue } ?? []
    check(microphoneText.contains(L("Records your voice with a screen recording, and hears spoken labels for shapes.")),
          "the microphone says it's for spoken labels too, not only recordings")
    let openedBefore = mac.opened
    view(relaunched, "onboarding.permission.microphone", as: NSButton.self)?.performClick(nil)
    check(mac.requested.last == .microphone && saved(settings)?.requested.contains("microphone") == true, "Turn On… asks for that permission")
    check(mac.opened == openedBefore, "the microphone's own prompt comes up without System Settings beside it")
    check(find(relaunched, "onboarding.restartCard") != nil, "a permission asked for but still off offers Restart NeatShot")
    check(find(relaunched, "onboarding.permission.microphone.status")?.accessibilityLabel() == L("Off"), "VoiceOver reads a switch that is off as Off")
    mac.answered.insert(.microphone)
    view(relaunched, "onboarding.permission.microphone", as: NSButton.self)?.performClick(nil)
    check(mac.requested.filter { $0 == .microphone }.count == 1 && mac.opened.last == Permissions.settingsURL(.microphone),
          "once its prompt was answered, the microphone's Turn On… opens its switch in System Settings")
    view(relaunched, "onboarding.permission.eventControl", as: NSButton.self)?.performClick(nil)
    check(mac.requested.last == .eventControl && mac.opened.last == Permissions.settingsURL(.microphone),
          "the first Turn On… for scrolling capture brings up only the system prompt")
    view(relaunched, "onboarding.permission.eventControl", as: NSButton.self)?.performClick(nil)
    check(mac.requested.filter { $0 == .eventControl }.count == 1 && mac.opened.last == Permissions.settingsURL(.eventControl),
          "the next one opens its switch in System Settings")
    mac.granted.insert(.microphone)
    NotificationCenter.default.post(name: .permissionsChanged, object: nil)
    check(find(relaunched, "onboarding.permission.microphone") == nil && find(relaunched, "onboarding.permission.microphone.status")?.accessibilityLabel() == L("On"),
          "a switch turned on in System Settings shows as on without a click")
    check(relaunched.notice?.contains(Permissions.name(.microphone)) == true, "the step says which switch came on")
    spin()
    check(relaunched.currentStep == .permissions, "the step stays while other optional switches are off")
    try snapshot(window: relaunched.window!, name: "onboarding-permissions-some-on")
    present(relaunched)
    mac.granted.formUnion([.eventControl, .camera, .inputMonitoring])
    NotificationCenter.default.post(name: .permissionsChanged, object: nil)
    check(relaunched.currentStep == .permissions, "a step whose switches all came on shows that before it moves on")
    spin()
    check(relaunched.currentStep == .shortcuts, "once every optional switch is on, the guide moves on by itself")
    relaunched.window!.orderOut(nil)

    // Turned on while the step shows.
    let live = makeSettings()
    let liveMac = FakeMac()
    let liveGuide = guide(live, liveMac)
    liveGuide.goTo(.screenRecording)
    present(liveGuide)
    liveMac.granted = [.screenRecording]
    NotificationCenter.default.post(name: .permissionsChanged, object: nil)
    check(view(liveGuide, "onboarding.status", as: NSTextField.self)?.stringValue == L("On") && liveGuide.currentStep == .screenRecording,
          "Screen Recording turned on shows as on at once")
    spin()
    check(liveGuide.currentStep == .permissions && liveMac.requested.isEmpty, "then the guide moves on by itself, with nothing asked")

    // Skipped: said in the sidebar and on the later steps, never asked again.
    let skipping = makeSettings()
    let skipMac = FakeMac()
    let skipper = guide(skipping, skipMac)
    skipper.goTo(.screenRecording)
    skipper.next()
    check(skipper.currentStep == .permissions && saved(skipping)?.skippedScreenRecording == true && skipMac.requested.isEmpty,
          "Skip for Now goes on without asking")
    check(sidebarLabel(skipper, .screenRecording).contains(L("Off · skipped")), "the sidebar marks Screen Recording as skipped")
    skipper.goTo(.tryCapture)
    check(find(skipper, "onboarding.try.screenWarning") != nil, "Try It says a capture shows only the desktop while Screen Recording is off")
    skipper.goTo(.done)
    check(find(skipper, "onboarding.done.screen") != nil, "the last step offers to turn Screen Recording on")

    // The switch as each macOS names it.
    let sonomaMac = FakeMac()
    sonomaMac.isMacOS15OrLater = false
    let sonoma = guide(makeSettings(), sonomaMac)
    sonoma.goTo(.screenRecording)
    let newer = guide(makeSettings(), FakeMac())
    newer.goTo(.screenRecording)
    func shows(_ controller: OnboardingWindowController, _ text: String) -> Bool {
        controller.window!.contentView!.allSubviews.contains { ($0 as? NSTextField)?.stringValue == text }
    }
    let oldPath = L("System Settings › Privacy & Security › Screen Recording")
    let newPath = L("System Settings › Privacy & Security › Screen & System Audio Recording")
    check(sonoma.screenRecordingPath == oldPath && shows(sonoma, oldPath) && !shows(sonoma, newPath),
          "on macOS 14 the guide shows the switch under Screen Recording")
    check(newer.screenRecordingPath == newPath && shows(newer, newPath) && !shows(newer, oldPath),
          "from macOS 15 the guide shows the switch under Screen & System Audio Recording")
    let paneNames = ["en", "ja", "zh-Hans", "zh-Hant"].map { language -> (String?, String?) in
        let url = TestEnv.projectDirectory.appendingPathComponent("Resources/Localization/\(language).lproj/Localizable.strings")
        let table = NSDictionary(contentsOf: url) as? [String: String]
        return (table?["System Settings › Privacy & Security › Screen Recording"],
                table?["System Settings › Privacy & Security › Screen & System Audio Recording"])
    }
    check(paneNames.allSatisfy { old, new in old != nil && new != nil && old != new },
          "every language names the switch both ways, for macOS 14 and for macOS 15 and later")

    // macOS prompts once per app, so what the guide asked for stays asked for, also once it's finished.
    check(OnboardingPermissionAction.choose(granted: false, canAsk: nil, askedBefore: false) == .ask
          && OnboardingPermissionAction.choose(granted: false, canAsk: nil, askedBefore: true) == .openSettings
          && OnboardingPermissionAction.choose(granted: true, canAsk: nil, askedBefore: false) == .openSettings,
          "a switch whose prompt macOS doesn't report is asked for once, then opened in System Settings; one that is on is just opened")
    check(OnboardingPermissionAction.choose(granted: false, canAsk: true, askedBefore: true) == .ask
          && OnboardingPermissionAction.choose(granted: false, canAsk: false, askedBefore: false) == .openSettings,
          "the microphone and camera are asked for while macOS still would prompt, whatever the guide did before")
    let prompted = makeSettings()
    let promptMac = FakeMac()
    let firstRun = guide(prompted, promptMac)
    firstRun.goTo(.screenRecording)
    present(firstRun)
    view(firstRun, "onboarding.openSettings", as: NSButton.self)?.performClick(nil)
    firstRun.finish()
    let shownAgain = guide(prompted, promptMac)
    shownAgain.resume()
    shownAgain.goTo(.screenRecording)
    present(shownAgain)
    view(shownAgain, "onboarding.openSettings", as: NSButton.self)?.performClick(nil)
    check(promptMac.requested == [.screenRecording] && promptMac.opened == [Permissions.settingsURL(.screenRecording)!],
          "shown again from Settings, the guide opens the switch it asked for before instead of asking again")
    shownAgain.window!.orderOut(nil)

    // Shortcuts and the macOS screenshot shortcuts.
    let shipped = SystemScreenshotShortcut.read(nil)
    check(shipped.map(\.id) == [28, 29, 30, 31, 184] && shipped.allSatisfy(\.isEnabled)
          && shipped[2].combo == KeyCombo(kVK_ANSI_4, [.command, .shift]) && shipped[4].combo == KeyCombo(kVK_ANSI_5, [.command, .shift]),
          "macOS screenshot shortcuts never changed read as on, with the keys macOS ships")
    let changed = SystemScreenshotShortcut.read([
        "30": ["enabled": NSNumber(value: false), "value": ["parameters": [NSNumber(value: 51), NSNumber(value: kVK_ANSI_3), NSNumber(value: 0x120000)]]],
        "184": ["enabled": NSNumber(value: true), "value": ["parameters": [NSNumber(value: 65535), NSNumber(value: 65535), NSNumber(value: 0)]]],
        "28": "unexpected"
    ])
    check(changed[2].combo == KeyCombo(kVK_ANSI_3, [.command, .shift]) && !changed[2].isEnabled, "a macOS shortcut turned off or given other keys reads that way")
    check(changed[4].combo == shipped[4].combo && changed[4].isEnabled && changed[0] == shipped[0],
          "a macOS shortcut without keys or of an unexpected shape reads as shipped")

    let keys = makeSettings()
    let keysMac = FakeMac()
    keys.setShortcut(KeyCombo(kVK_ANSI_4, [.command, .shift]), for: .captureArea, notifies: false)
    let keysGuide = guide(keys, keysMac)
    keysGuide.goTo(.shortcuts)
    present(keysGuide)
    check(find(keysGuide, "onboarding.shortcut.warning.captureArea") != nil && sidebarLabel(keysGuide, .shortcuts).contains(L("Needs attention")),
          "a capture shortcut macOS keeps for its screenshots is flagged on the step and in the sidebar")
    view(keysGuide, "onboarding.keyboardSettings", as: NSButton.self)?.performClick(nil)
    check(keysMac.opened.last == SystemScreenshotShortcut.settingsURL, "Open Keyboard Settings opens the Keyboard pane of System Settings")
    try snapshot(window: keysGuide.window!, name: "onboarding-shortcuts-clash")
    present(keysGuide)
    keysMac.symbolicHotKeys = ["30": ["enabled": NSNumber(value: false)]]
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    check(find(keysGuide, "onboarding.shortcut.warning.captureArea") == nil && !sidebarLabel(keysGuide, .shortcuts).contains(L("Needs attention")),
          "back from System Settings with the macOS shortcut off, the warning goes")

    // Return and Esc, and a shortcut recorder listening first.
    let window = keysGuide.window!
    let recorder = view(keysGuide, "settings.shortcut.captureWindow", as: ShortcutRecorderButton.self)
    recorder?.startRecording()
    check(recorder?.isRecording == true, "a shortcut recorder on the step can listen")
    _ = window.performKeyEquivalent(with: keyEvent("\r", code: UInt16(kVK_Return), window: window))
    check(keysGuide.currentStep == .shortcuts && recorder?.isRecording == true, "Return reaches a listening shortcut recorder, not Continue")
    _ = window.performKeyEquivalent(with: keyEvent("\u{1b}", code: UInt16(kVK_Escape), window: window))
    check(keysGuide.currentStep == .shortcuts && recorder?.isRecording == false, "Esc stops a listening recorder rather than going back")
    // Stopping registered the shortcuts with macOS again; the mini is shared.
    keysGuide.hotKeys.unregisterAll()
    _ = window.performKeyEquivalent(with: keyEvent("\r", code: UInt16(kVK_Return), window: window))
    check(keysGuide.currentStep == .captureStyle, "Return continues")
    _ = window.performKeyEquivalent(with: keyEvent("\u{1b}", code: UInt16(kVK_Escape), window: window))
    check(keysGuide.currentStep == .shortcuts, "Esc goes back")
    keysGuide.window!.orderOut(nil)

    // Capture style: capture at once or adjust first, as CleanShot asks, offered before the first capture.
    let style = makeSettings()
    let styleGuide = guide(style, FakeMac())
    styleGuide.goTo(.captureStyle)
    present(styleGuide)
    styleGuide.window!.contentView!.layoutSubtreeIfNeeded()
    func chosen(_ identifier: String) -> Bool? { (find(styleGuide, identifier)?.accessibilityValue() as? NSNumber).map { $0 == 1 } }
    func press(_ identifier: String) { _ = find(styleGuide, identifier)?.accessibilityPerformPress() }
    check(!style.captureOnRelease && !style.copiesTextAtOnce && chosen("onboarding.style.area.0") == true && chosen("onboarding.style.area.1") == false
          && chosen("onboarding.style.text.0") == true && chosen("onboarding.style.text.1") == false,
          "the guide offers capture at once or adjust first, and copying recognized text at once, and leaves both as they are")
    let styleCards = ["area.0", "area.1", "text.0", "text.1"].map { find(styleGuide, "onboarding.style." + $0) }
    check(styleCards.allSatisfy { $0?.accessibilityRole() == .radioButton && $0?.accessibilityLabel()?.isEmpty == false }
          && find(styleGuide, "onboarding.style.area")?.accessibilityRole() == .radioGroup
          && find(styleGuide, "onboarding.style.area")?.accessibilityLabel() == L("After selecting an area"),
          "VoiceOver reads each pair as a choice under its heading, a radio button each")
    check(abs((styleCards[0]?.frame.height ?? 0) - (styleCards[1]?.frame.height ?? -1)) < 0.5 && (styleCards[0]?.frame.height ?? 0) > 60,
          "the two answers side by side are the same height")
    check(styleGuide.window!.contentView!.allSubviews.contains { ($0 as? KeyCapView)?.text == "⌃⌥T" }, "the Capture Text choice shows its shortcut")
    check(sidebarLabel(styleGuide, .captureStyle).contains(L("Adjust first")), "the sidebar shows what is chosen")
    press("onboarding.style.area.1")
    check(style.captureOnRelease && chosen("onboarding.style.area.1") == true && chosen("onboarding.style.area.0") == false,
          "Capture at once turns on capture on release, and only that card shows as chosen")
    check(sidebarLabel(styleGuide, .captureStyle).contains(L("Capture at once")), "the sidebar follows the choice")
    press("onboarding.style.text.1")
    check(style.copiesTextAtOnce && style.captureOnRelease, "Copy at once makes Capture Text copy at once and keeps the other choice")
    try snapshot(window: styleGuide.window!, name: "onboarding-capture-style-at-once")
    styleGuide.goTo(.tryCapture)
    let tryTexts = styleGuide.window!.contentView!.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue }
    check(tryTexts.contains(L("Press %@ anywhere and drag over what you need. It's captured when you let go.", "⌥Z")),
          "with capture at once, Try It says the capture is taken as you let go, without Enter")
    styleGuide.goTo(.captureStyle)
    press("onboarding.style.area.0")
    press("onboarding.style.text.0")
    check(!style.captureOnRelease && !style.copiesTextAtOnce, "Adjust first and Show the text first turn them off again")
    styleGuide.window!.orderOut(nil)

    // Try It.
    let trying = makeSettings()
    let tryMac = FakeMac()
    tryMac.granted = [.screenRecording]
    let tryGuide = guide(trying, tryMac)
    present(tryGuide)
    let early = try TestEnv.document(title: "Before Try It")
    try store.save(early)
    NotificationCenter.default.post(name: .captureCompleted, object: early.id)
    check(saved(trying) == nil && tryGuide.firstCapture == nil, "a capture taken before Try It leaves the guide alone")
    tryGuide.goTo(.tryCapture)
    check(find(tryGuide, "onboarding.try.waiting") != nil && find(tryGuide, "onboarding.try.keys")?.accessibilityLabel()?.contains("⌥Z") == true,
          "Try It waits for a capture, showing the Capture Area keys")
    view(tryGuide, "onboarding.captureNow", as: NSButton.self)?.performClick(nil)
    check(tryMac.captures == 1, "Capture Now starts a capture")
    try snapshot(window: tryGuide.window!, name: "onboarding-try-waiting")
    present(tryGuide)
    Motion.reduceForTesting = false
    let firstShot = try TestEnv.document(title: "First capture")
    try store.save(firstShot)
    NotificationCenter.default.post(name: .captureCompleted, object: firstShot.id)
    tryGuide.window!.contentView!.layoutSubtreeIfNeeded()
    check(find(tryGuide, "onboarding.try.success") != nil && tryGuide.firstCapture == firstShot.id && saved(trying)?.captured == true,
          "the capture shows on Try It as soon as it is taken")
    check(tryGuide.window!.contentView!.allSubviews.contains { ($0 as? ThumbnailView)?.image != nil }, "Try It shows the capture itself")
    check(tryGuide.pageAnimationKeys.contains("onboarding.pop") && tryGuide.pageAnimationKeys.contains(kCATransition),
          "the first capture's check springs in")
    check(sidebarLabel(tryGuide, .tryCapture).contains(L("Done")), "the sidebar shows the first capture as done")
    view(tryGuide, "onboarding.copy", as: NSSwitch.self)?.performClick(nil)
    tryGuide.window!.contentView!.layoutSubtreeIfNeeded()
    check(!trying.copyAfterCapture && !tryGuide.pageAnimationKeys.contains("onboarding.pop"),
          "changing a choice after the capture doesn't spring the check again")
    Motion.reduceForTesting = true
    try snapshot(window: tryGuide.window!, name: "onboarding-try-success")

    // Motion.
    present(tryGuide)
    tryGuide.goTo(.tour)
    check(tryGuide.pageAnimationKeys.isEmpty, "with Reduce Motion the next step simply appears")
    Motion.reduceForTesting = false
    tryGuide.back()
    check(tryGuide.pageAnimationKeys.contains("onboarding.slide") && tryGuide.pageAnimationKeys.contains(kCATransition),
          "otherwise the step slides in from the side it comes from")
    Motion.reduceForTesting = true

    // The tour.
    trying.setShortcut(KeyCombo(kVK_ANSI_O, [.control, .option, .command]), for: .captureText, notifies: false)
    tryGuide.goTo(.tour)
    tryGuide.window!.contentView!.layoutSubtreeIfNeeded()
    let cards = ["capture", "annotate", "text", "record", "pin", "history", "phone"].map { find(tryGuide, "onboarding.tour." + $0) }
    check(cards.allSatisfy { $0 != nil }, "the tour shows capture, markup, text, recording, pins, history and sharing, and phones")
    check(cards.compactMap { $0?.accessibilityLabel() }.count == 7, "VoiceOver names each card of the tour")
    let markup = cards[1]?.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue } ?? []
    check(markup.contains(L("Arrows, text, blur, and labels you speak.")), "the tour mentions spoken labels with markup")
    let sharing = cards[5]?.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue } ?? []
    check(cards[5]?.accessibilityLabel() == L("Search and share")
          && sharing.contains(L("Find captures by name, app or text. Share a link that lasts a day.")),
          "sharing is on the tour with History, where a capture is shared: a link for a day")
    let keyLabels = find(tryGuide, "onboarding.tour")?.allSubviews.compactMap { ($0 as? KeyCapView)?.text } ?? []
    check(keyLabels.contains("⌃⌥⌘O") && keyLabels.contains("⌥Z") && keyLabels.contains("⌃⌥M"), "the tour shows the shortcuts as they are set now")
    let pairs = [("annotate", "text"), ("record", "pin"), ("history", "phone")].map { pair in
        (find(tryGuide, "onboarding.tour." + pair.0)?.frame.height ?? 0, find(tryGuide, "onboarding.tour." + pair.1)?.frame.height ?? -1)
    }
    check(pairs.allSatisfy { abs($0.0 - $0.1) < 0.5 && $0.0 > 60 }, "cards side by side are the same height")
    let scroll = tryGuide.window!.contentView!.allSubviews.compactMap { $0 as? NSScrollView }.first
    check(scroll.map { ($0.documentView?.frame.height ?? .infinity) <= $0.contentView.bounds.height + 0.5 } == true,
          "the tour fits the window without scrolling")
    let tourNext = view(tryGuide, "onboarding.next", as: NSButton.self)
    check(tourNext?.title == L("Continue"), "Continue skips the tour")
    tryGuide.window!.orderOut(nil)

    // Finishing, closing, and a guide that was finished.
    let finishing = makeSettings()
    let finishGuide = guide(finishing, FakeMac())
    var finished = false
    finishGuide.onFinish = { finished = true }
    finishGuide.next()
    finishGuide.goTo(OnboardingWindowController.stepCount - 1)
    check(view(finishGuide, "onboarding.next", as: NSButton.self)?.title == L("Start Using NeatShot"), "the last step's button starts using NeatShot")
    finishGuide.next()
    check(finished && finishing.onboardingCompleted && saved(finishing) == nil, "finishing marks the guide done and forgets its step")
    let again = guide(finishing, FakeMac())
    again.resume()
    check(again.currentStep == .welcome, "a finished guide shown again from Settings starts at Welcome")
    again.next()
    check(saved(finishing) == nil, "a finished guide shown again saves no step")

    let closing = makeSettings()
    let closeGuide = guide(closing, FakeMac())
    closeGuide.next()
    check(closeGuide.windowShouldClose(closeGuide.window!) && closing.onboardingCompleted && saved(closing) == nil,
          "closing the guide counts as setting up later and doesn't bring it back")
    let garbage = makeSettings()
    garbage.defaults.set(Data(#"{"step":"teleport","requested":7,"captured":true}"#.utf8), forKey: OnboardingProgress.defaultsKey)
    var expected = OnboardingProgress()
    expected.captured = true
    check(OnboardingProgress.load(from: garbage.defaults) == expected, "a step this version doesn't have, or a field of another type, reads as its default")
    garbage.defaults.set(Data("not json".utf8), forKey: OnboardingProgress.defaultsKey)
    let unreadable = guide(garbage, FakeMac())
    unreadable.resume()
    check(OnboardingProgress.load(from: garbage.defaults)?.step == .welcome && unreadable.currentStep == .welcome,
          "progress that can't be read starts the guide at Welcome")

    // What's New on Home: for people who updated, never after a new install's guide.
    let previousOpen = HomeViewController.openWhatsNew
    var opened: [WhatsNew.Destination] = []
    HomeViewController.openWhatsNew = { destination, _ in opened.append(destination) }
    let fresh = makeSettings()
    let freshGuide = guide(fresh, FakeMac())
    freshGuide.next()
    freshGuide.goTo(OnboardingWindowController.stepCount - 1)
    freshGuide.next()
    check(fresh.onboardingCompleted && !WhatsNew.isDue(fresh), "a new install's guide covers What's New, so Home never shows it")
    let closedEarly = makeSettings()
    let earlyGuide = guide(closedEarly, FakeMac())
    _ = earlyGuide.windowShouldClose(earlyGuide.window!)
    check(!WhatsNew.isDue(closedEarly), "nor after the guide is closed early")
    let updated = makeSettings()
    updated.onboardingCompleted = true
    check(WhatsNew.isDue(updated), "someone who set NeatShot up with an earlier version gets What's New")
    let updatedKeys = HotKeyManager(settings: updated)
    managers.append(updatedKeys)
    let noGuides = TestEnv.temporary.appendingPathComponent("onboarding-whatsnew-guides", isDirectory: true)
    let previousShareClient = Sharing.client
    Sharing.client = ShareClient(server: URL(string: "https://share.neatshot.app")!, secrets: MemorySecrets())
    defer { Sharing.client = previousShareClient }
    try autoreleasepool {
        let home = MainWindowController(store: store, settings: updated, hotKeys: updatedKeys, tutorialsDirectory: noGuides)
        let content = home.window!.contentView!
        let names = ["copyLink", "spokenLabels", "captions", "videoEditor"]
        let rows = names.map { content.descendant("home.whatsNew." + $0, as: MainUI.ClickableCard.self) }
        check(content.descendant("home.whatsNew")?.isHidden == false && rows.allSatisfy { $0 != nil },
              "Home shows What's New with Copy Link, spoken labels, captions and the video editor")
        check(rows[0]?.accessibilityLabel() == L("Copy Link") + ", " + L("History") && rows[2]?.accessibilityLabel() == L("Captions") + ", " + L("Recordings"),
              "each item says where it opens: with no recording yet, captions open History's recordings")
        rows.forEach { $0?.press() }
        check(opened == [.history, .settings(.annotation), .latestRecording, .latestRecording],
              "each item opens its place: History, Settings › Annotation, the newest recording")
        home.window!.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        home.window!.orderFront(nil)
        try snapshot(window: home.window!, name: "onboarding-home-whatsnew")
        content.descendant("home.whatsNew.hide", as: NSButton.self)?.performClick(nil)
        check(content.descendant("home.whatsNew")?.isHidden == true && updated.whatsNewSeen == WhatsNew.edition && !WhatsNew.isDue(updated),
              "Hide puts What's New away for this version")
        home.window!.orderOut(nil)
    }
    autoreleasepool {
        let again = MainWindowController(store: store, settings: updated, hotKeys: updatedKeys, tutorialsDirectory: noGuides)
        check(again.window!.contentView!.descendant("home.whatsNew")?.isHidden == true, "once hidden, What's New stays hidden")
        again.window!.orderOut(nil)
    }
    updated.whatsNewSeen = "1.2"
    check(WhatsNew.isDue(updated), "a later edition shows it once more")
    let shownAgainGuide = guide(updated, FakeMac())
    shownAgainGuide.finish()
    check(WhatsNew.isDue(updated), "finishing the guide again from Settings leaves What's New for Home")
    HomeViewController.openWhatsNew = previousOpen

    // Asking anywhere else works as the guide does: why first, then the system prompt the first time and System
    // Settings after that, never both at once.
    let previousSystem = PermissionPrompt.system
    let elsewhere = FakeMac()
    macs.append(elsewhere)
    PermissionPrompt.system = elsewhere.system
    let asking = makeSettings()
    check(PermissionPrompt.buttonTitle(.screenRecording, settings: asking) == L("Turn On…")
          && PermissionPrompt.ask(.screenRecording, settings: asking) == .ask && elsewhere.requested == [.screenRecording] && elsewhere.opened.isEmpty,
          "the first ask brings up only the system prompt")
    check(PermissionPrompt.ask(.screenRecording, settings: asking) == .openSettings && elsewhere.requested == [.screenRecording]
          && elsewhere.opened == [Permissions.settingsURL(.screenRecording)!] && PermissionPrompt.buttonTitle(.screenRecording, settings: asking) == L("Open System Settings"),
          "after that, only System Settings, and the button says so")
    elsewhere.answered.insert(.microphone)
    check(PermissionPrompt.action(.microphone, settings: asking) == .openSettings, "a refused microphone goes to System Settings, since macOS won't ask again")
    PermissionPrompt.noteAsked(.eventControl, settings: asking)
    check(PermissionPrompt.action(.eventControl, settings: asking) == .openSettings, "a prompt something else brought up counts as asked")
    func reset() { elsewhere.requested = []; elsewhere.opened = [] }
    // A prompt macOS shown before NeatShot kept track (in 1.2) doesn't come again and never takes focus: System
    // Settings opens on that same click. One that takes focus, or whose showing can't be told, is left alone.
    reset()
    elsewhere.promptShows = false
    check(PermissionPrompt.ask(.inputMonitoring, settings: makeSettings()) == .ask && elsewhere.requested == [.inputMonitoring]
          && elsewhere.opened == [Permissions.settingsURL(.inputMonitoring)!],
          "a prompt that never takes focus opens System Settings once, on the same click")
    reset()
    _ = PermissionPrompt.ask(.camera, settings: makeSettings())
    check(elsewhere.requested == [.camera] && elsewhere.opened.isEmpty, "the camera, whose prompt macOS reports, needs no guess")
    reset()
    elsewhere.promptShows = true
    _ = PermissionPrompt.ask(.eventControl, settings: makeSettings())
    check(elsewhere.requested == [.eventControl] && elsewhere.opened.isEmpty, "a prompt that takes focus is left alone, without System Settings")
    reset()
    elsewhere.promptShows = nil
    _ = PermissionPrompt.ask(.screenRecording, settings: makeSettings())
    check(elsewhere.requested == [.screenRecording] && elsewhere.opened.isEmpty, "when it can't be told, nothing more opens")
    elsewhere.promptShows = true
    reset()

    // Each feature that asks on its own explains first: Continue brings up the macOS prompt, Not Now asks nothing
    // and leaves the feature off.
    let sharedDefaults = AppSettings.shared.defaults, savedSitePrompts = sharedDefaults.object(forKey: OnboardingPrompts.defaultsKey)
    sharedDefaults.removeObject(forKey: OnboardingPrompts.defaultsKey)
    func explainer(_ key: String) -> Notice? { NoticeCenter.shared.lastNoticeForTesting.flatMap { $0.key == key ? $0 : nil } }
    func press(_ notice: Notice?, primary: Bool) { notice?.actions.first { $0.isPrimary == primary }?.handler() }
    func site(_ name: String, key: String, asks permission: Permission, trigger: () -> Void, isOff: () -> Bool) {
        NoticeCenter.shared.dismissAll()
        reset()
        trigger()
        let first = explainer(key)
        check(first?.actions.first { $0.isPrimary }?.title == L("Continue") && elsewhere.requested.isEmpty && elsewhere.opened.isEmpty,
              "\(name): the explanation comes first, and nothing is asked yet")
        press(first, primary: false)
        check(elsewhere.requested.isEmpty && elsewhere.opened.isEmpty && isOff(), "\(name): Not Now asks nothing and leaves it off")
        NoticeCenter.shared.dismissAll()
        trigger()
        press(explainer(key), primary: true)
        check(elsewhere.requested == [permission] && elsewhere.opened.isEmpty && isOff(), "\(name): Continue brings up the macOS prompt alone")
        NoticeCenter.shared.dismissAll()
        sharedDefaults.removeObject(forKey: OnboardingPrompts.defaultsKey)
    }
    let previousCanPost = ScrollCaptureController.canPostEvents
    ScrollCaptureController.canPostEvents = { false }
    let scroller = ScrollCaptureController.shared
    let scrollScreen = NSScreen.main ?? NSScreen.screens[0]
    scroller.start(screen: scrollScreen, region: NSRect(x: 120, y: max(40, scrollScreen.frame.height - 640), width: 320, height: 500),
                   first: testImage(width: 320, height: 500))
    let autoScroll = scroller.window?.contentView?.descendant("scroll.auto", as: NSButton.self)
    site("Automatic scrolling", key: "permission.events", asks: .eventControl,
         trigger: { autoScroll?.performClick(nil) }, isOff: { autoScroll != nil && !scroller.stateForDiagnostics.automatic })
    scroller.cancelForDiagnostics()
    ScrollCaptureController.canPostEvents = previousCanPost
    let steps = StepRecorder()
    site("Step recording", key: "permission.screen", asks: .screenRecording, trigger: { steps.start() }, isOff: { !steps.isRecording })
    let recordingSettings = makeSettings()
    recordingSettings.recordingOptions.showsKeystrokes = true
    let coordinator = RecordingCoordinator(settings: recordingSettings)
    site("Keystrokes", key: "permission.keystrokes", asks: .inputMonitoring, trigger: { coordinator.allowKeystrokes() },
         isOff: { !coordinator.options.showsKeystrokes && !recordingSettings.recordingOptions.showsKeystrokes })
    let previousResize = RecordingWindowSize.resize
    var resizes = 0
    RecordingWindowSize.resize = { _, _, _ in resizes += 1; return .failure(.notAllowed) }
    site("Window size", key: "permission.resize", asks: .eventControl, trigger: { coordinator.allowResizing() }, isOff: { resizes == 0 })
    RecordingWindowSize.resize = previousResize
    sharedDefaults.set(savedSitePrompts, forKey: OnboardingPrompts.defaultsKey)
    if !Permissions.screenRecording {
        // Home's card (the test binary has no Screen Recording, so the card asks for it).
        autoreleasepool {
            let homeSettings = makeSettings()
            let homeKeys = HotKeyManager(settings: homeSettings)
            managers.append(homeKeys)
            let home = MainWindowController(store: store, settings: homeSettings, hotKeys: homeKeys, tutorialsDirectory: noGuides)
            let allow = { home.window!.contentView!.descendant("main.permissions.allow", as: ENButton.self) }
            reset()
            check(allow()?.title == L("Allow Access…"), "Home's card offers Allow Access… before anything was asked")
            allow()?.performClick(nil)
            check(elsewhere.requested == [.screenRecording] && elsewhere.opened.isEmpty && allow()?.title == L("Open System Settings"),
                  "Home's Allow Access… brings up the system prompt alone, then offers System Settings")
            allow()?.performClick(nil)
            check(elsewhere.requested == [.screenRecording] && elsewhere.opened == [Permissions.settingsURL(.screenRecording)!],
                  "and the next click opens System Settings alone")
            home.window!.orderOut(nil)

            // Settings › Permissions.
            let prefs = SettingsWindowController(settings: homeSettings, hotKeys: homeKeys, store: store)
            prefs.select(.permissions)
            let events = { prefs.window!.contentView!.descendant("settings.permission.events", as: NSButton.self) }
            if !Permissions.eventControl {
                reset()
                check(events()?.title == L("Turn On…"), "Settings offers Turn On… before anything was asked")
                events()?.performClick(nil)
                check(elsewhere.requested == [.eventControl] && elsewhere.opened.isEmpty && events()?.title == L("Open System Settings"),
                      "Settings' Turn On… brings up the system prompt alone, then offers System Settings")
                events()?.performClick(nil)
                check(elsewhere.requested == [.eventControl] && elsewhere.opened == [Permissions.settingsURL(.eventControl)!],
                      "and the next click opens System Settings alone")
            }
            prefs.window!.orderOut(nil)
        }
        // The menu bar's Grant Screen Recording…: the notice says why before anything is asked.
        let shared = AppSettings.shared.defaults, savedPrompts = shared.object(forKey: OnboardingPrompts.defaultsKey)
        shared.removeObject(forKey: OnboardingPrompts.defaultsKey)
        let menu = NSMenu()
        StatusBarController.shared.menuNeedsUpdate(menu)
        let grant = menu.items.first { $0.title == L("Grant Screen Recording…") }
        reset()
        NoticeCenter.shared.dismissAll()
        if let grant, let action = grant.action { NSApp.sendAction(action, to: grant.target, from: grant) }
        let notice = NoticeCenter.shared.lastNoticeForTesting
        let primary = notice?.actions.first { $0.isPrimary }
        check(grant != nil && notice?.title == L("Screen Recording permission needed") && primary?.title == L("Continue")
              && elsewhere.requested.isEmpty && elsewhere.opened.isEmpty,
              "the menu bar's Grant Screen Recording… explains first and asks nothing yet")
        primary?.handler()
        check(elsewhere.requested == [.screenRecording] && elsewhere.opened.isEmpty, "its Continue then brings up the system prompt alone")
        StatusBarController.shared.menuDidClose(menu)
        NoticeCenter.shared.dismissAll()
        // A capture that needed it has just brought up the prompt: the notice then offers System Settings.
        CaptureUI.showScreenRecordingNeeded()
        check(NoticeCenter.shared.lastNoticeForTesting?.actions.first { $0.isPrimary }?.title == L("Open System Settings"),
              "after a capture asked, the notice opens System Settings")
        NoticeCenter.shared.dismissAll()
        shared.set(savedPrompts, forKey: OnboardingPrompts.defaultsKey)
    }
    PermissionPrompt.system = previousSystem

    // Settings › Shortcuts warns as the guide does, and Capture keeps After Capture first, with the save folder.
    let previousScreenshotShortcuts = SettingsWindowController.screenshotShortcuts
    let previousKeyboardSettings = SettingsWindowController.openKeyboardSettings
    var symbolicHotKeys: [String: Any]?
    var keyboardOpened = 0
    SettingsWindowController.screenshotShortcuts = { SystemScreenshotShortcut.read(symbolicHotKeys) }
    SettingsWindowController.openKeyboardSettings = { keyboardOpened += 1 }
    let clashing = makeSettings()
    let macKeys = KeyCombo(kVK_ANSI_4, [.command, .shift])
    clashing.setShortcut(macKeys, for: .captureArea, notifies: false)
    clashing.saveFolder = TestEnv.temporary.appendingPathComponent("onboarding-save-folder", isDirectory: true)
    let clashingKeys = HotKeyManager(settings: clashing)
    managers.append(clashingKeys)
    let preferences = SettingsWindowController(settings: clashing, hotKeys: clashingKeys, store: store)
    let preferencesView = preferences.window!.contentView!
    func texts(_ identifier: String) -> [String] {
        preferencesView.descendant(identifier, as: NSView.self)?.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue } ?? []
    }
    let clash = SystemScreenshotShortcut.clash(macKeys, in: SystemScreenshotShortcut.read(nil))
    preferences.select(.shortcuts)
    check(clash != nil && texts("settings.shortcutRow.captureArea").contains(clash!) && !texts("settings.shortcutRow.captureWindow").contains(clash!)
          && preferencesView.descendant("settings.shortcut.captureArea", as: ShortcutRecorderButton.self) != nil,
          "Settings › Shortcuts warns that macOS keeps ⇧⌘4 for its own screenshots, on that shortcut only")
    let overview = preferencesView.descendant("settings.systemShortcuts.text", as: NSTextField.self)?.stringValue ?? ""
    preferencesView.descendant("settings.keyboardSettings", as: NSButton.self)?.performClick(nil)
    check(overview == L("macOS keeps these for its own screenshot tool. To use one for NeatShot, turn it off in Keyboard › Keyboard Shortcuts… › Screenshots, then choose it here.")
          && keyboardOpened == 1, "it shows whether the macOS screenshot shortcuts are on, and opens Keyboard Settings")
    try snapshot(window: preferences.window!, name: "settings-shortcuts-clash")
    symbolicHotKeys = ["30": ["enabled": NSNumber(value: false)]]
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    check(!texts("settings.shortcutRow.captureArea").contains(clash!), "back from System Settings with that macOS shortcut off, the warning goes")
    symbolicHotKeys = ["28": ["enabled": NSNumber(value: false)], "29": ["enabled": NSNumber(value: false)],
                       "30": ["enabled": NSNumber(value: false)], "31": ["enabled": NSNumber(value: false)], "184": ["enabled": NSNumber(value: false)]]
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    check(preferencesView.descendant("settings.systemShortcuts.text", as: NSTextField.self)?.stringValue == L("The macOS screenshot shortcuts are off, so NeatShot can use their keys."),
          "with every macOS screenshot shortcut off, Settings says NeatShot can use their keys")

    preferences.select(.capture)
    let captureGrid = preferencesView.allSubviews.first { $0 is SettingsGrid } as? SettingsGrid
    check(captureGrid?.groups.first?.descendant("settings.afterCapture.copy") != nil && preferencesView.descendant("settings.shortcutRow.captureArea") == nil,
          "Settings › Capture starts with After Capture; the shortcuts have a page of their own")
    let folderLine = L("Saves to %@", (clashing.saveFolder.path as NSString).abbreviatingWithTildeInPath)
    check(texts("settings.afterCapture.saveRow").contains(folderLine)
          && preferencesView.descendant("settings.afterCapture.saveRow", as: NSView.self)?.descendant("settings.afterCapture.folder", as: NSButton.self) != nil,
          "Save to folder automatically shows where it saves, with Change… beside it")
    let saving = clashing.saveAfterCapture
    preferencesView.descendant("settings.afterCapture.save", as: NSSwitch.self)?.performClick(nil)
    check(clashing.saveAfterCapture == !saving, "its switch still turns saving on and off")
    clashing.saveFolder = TestEnv.temporary.appendingPathComponent("onboarding-other-folder", isDirectory: true)
    preferences.select(.general)
    preferences.select(.capture)
    check(texts("settings.afterCapture.saveRow").contains(L("Saves to %@", (clashing.saveFolder.path as NSString).abbreviatingWithTildeInPath)),
          "a folder chosen elsewhere shows there too")
    preferences.window!.orderOut(nil)
    SettingsWindowController.screenshotShortcuts = previousScreenshotShortcuts
    SettingsWindowController.openKeyboardSettings = previousKeyboardSettings

    // VoiceOver.
    let reading = guide(makeSettings(), FakeMac())
    reading.goTo(.shortcuts)
    let currentRow = find(reading, "onboarding.step.4")
    check(currentRow?.accessibilityValue() as? String == L("Current step") && currentRow?.accessibilityLabel()?.hasPrefix(L("Step %d: %@", 4, L("Shortcuts"))) == true,
          "VoiceOver reads each sidebar step with its number, and which one is current")
    check(find(reading, "onboarding.header")?.accessibilityLabel() == L("Step %d of %d", 4, 8), "the header reads the step in words")

    // Every step, light and dark.
    let looks = makeSettings()
    let lookMac = FakeMac()
    lookMac.granted = [.screenRecording, .microphone]
    let lookGuide = guide(looks, lookMac)
    for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        lookGuide.window!.appearance = NSAppearance(named: appearance)
        for step in OnboardingStep.allCases {
            lookGuide.goTo(step)
            lookGuide.window!.contentView!.layoutSubtreeIfNeeded()
            let scroll = lookGuide.window!.contentView!.allSubviews.compactMap { $0 as? NSScrollView }.first
            check(scroll.map { ($0.documentView?.frame.height ?? .infinity) <= $0.contentView.bounds.height + 0.5 } == true,
                  "\(step.rawValue) (\(name)) fits the window without scrolling")
            try snapshot(window: lookGuide.window!, name: "onboarding-\(step.index + 1)-\(step.rawValue)-\(name)")
        }
    }
}
