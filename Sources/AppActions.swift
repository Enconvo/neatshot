import Cocoa

/// Single entry point for shortcuts, menus, home page cards and URLs.
enum AppActions {
    static func perform(_ action: AppAction) {
        Observability.current.track(.featureInvoked, action: action)
        switch action {
        case .captureArea: capture(.area)
        case .captureWindow: capture(.window)
        case .captureFullscreen: capture(.fullscreen)
        case .captureScrolling: capture(.scrolling)
        case .captureText: capture(.text)
        case .pickColor: capture(.colorPicker)
        case .recordSteps: StepRecorder.shared.start()
        case .pinClipboard: PinManager.shared.pinClipboard()
        // The same shortcut stops a recording in progress.
        case .recordScreen: RecordingCoordinator.shared.toggle()
        case .phone: PhoneCaptureWindowController.show()
        case .restoreRecentlyClosed: restoreRecentlyClosed()
        case .capturePreviousArea: ScreenshotCoordinator.shared.startPreviousArea()
        case .captureWithTimer: capture(.area, delay: AppSettings.shared.selfTimerDelay)
        case .openHistory: MainWindowController.shared.show(.library)
        case .editLastCapture: editLastCapture()
        case .togglePins: PinManager.shared.toggleHidden()
        case .openImage: OpenImage.showPanel()
        case .addRecordingMarker: RecordingCoordinator.shared.addMarker()
        case .openClipboard: OpenImage.openClipboard()
        }
    }

    /// The newest capture in the editor (a recording in the video editor).
    static func editLastCapture(index: CaptureIndex = .shared) {
        index.load { result in
            guard let latest = (try? result.get())?.first else {
                Toast.show(L("No captures yet"), detail: L("Take a screenshot, and this opens it in the editor."), symbol: "pencil")
                return
            }
            CaptureActions.open(latest.id, store: index.store)
        }
    }

    /// Settings › Screenshots › Hide desktop icons in screenshots, set from a link (CleanShot's toggle-desktop-icons),
    /// with a notice saying which it is now. The desktop itself keeps its icons; recordings have a setting of their own.
    static func hideDesktopIcons(_ hidden: Bool, settings: AppSettings = .shared) {
        settings.hidesDesktopIconsInScreenshots = hidden
        if hidden {
            Toast.show(L("Desktop icons hidden in screenshots"), detail: L("Screenshots leave out the icons on your desktop."), symbol: "eye.slash")
        } else {
            Toast.show(L("Desktop icons shown in screenshots"), detail: L("Screenshots include the icons on your desktop again."), symbol: "eye")
        }
    }

    static func restoreRecentlyClosed() {
        guard !QuickCapturePanel.shared.restoreRecentlyClosed() else { return }
        Toast.show(L("Nothing to restore"), detail: L("Captures you close in the quick overlay can be brought back."), symbol: "arrow.uturn.backward")
    }

    static func capture(_ mode: CaptureMode, delay: TimeInterval = 0, then: AfterCapture? = nil) {
        ScreenshotCoordinator.shared.start(mode, delay: delay, then: then)
    }

    // MARK: URL automation

    /// neatshot://, and enshot:// from before the rename, which existing automations still use.
    static let automationSchemes: Set<String> = ["neatshot", "enshot"]
    static func isAutomationScheme(_ url: URL) -> Bool { url.scheme.map { automationSchemes.contains($0.lowercased()) } ?? false }

    /// neatshot://capture?mode=area|window|fullscreen|scrolling|text|colorPicker|previous&then=copy|save|pin|edit&delay=0…10
    /// neatshot://ocr?delay=0…10 · neatshot://record (steps) · neatshot://record-screen · neatshot://pick-color
    /// neatshot://pin-clipboard · neatshot://history · neatshot://restore · neatshot://capture-previous-area?then=…&delay=…
    /// neatshot://self-timer?then=… · neatshot://open?path=/absolute/path (no path: the Open panel)
    /// neatshot://edit-last-capture · neatshot://toggle-desktop-icons · neatshot://hide-desktop-icons · neatshot://show-desktop-icons
    /// neatshot://toggle-pins · neatshot://hide-pins · neatshot://show-pins
    /// CleanShot's names work too, so scripts and launcher commands carry over: capture-area, capture-window,
    /// capture-fullscreen, scrolling-capture, capture-text, open-history, restore-recently-closed, open-annotate?filepath=…,
    /// open-from-clipboard (the clipboard's picture in the editor), and action=copy|save|annotate|pin for then. enshot:// links from before the rename work the same.
    ///
    /// Any app, and a web page the user lets open the link, can send these. Captures where the user selects
    /// something on screen run at once (Esc cancels them). Requests that would capture, record or show
    /// something without that (full screen, recording, the clipboard pin, history, hidden pins) ask first, unless the
    /// user turned that off. Returns whether the link was understood.
    @discardableResult
    static func handle(_ url: URL, settings: AppSettings = .shared) -> Bool {
        guard isAutomationScheme(url) else { return false }
        guard settings.allowURLAutomation else {
            NoticeCenter.shared.show(Notice(style: .warning, title: L("URL automation is off"),
                message: L("Another app asked NeatShot to take a screenshot. Turn on URL automation in Settings to allow this."),
                actions: [NoticeAction(title: L("Not Now"), handler: {}),
                          NoticeAction(title: L("Open Settings"), isPrimary: true, handler: { SettingsWindowController.shared.show(.automation) })],
                key: "automation.off"))
            return false
        }
        guard let request = AutomationRequest(url) else { return false }
        guard let confirmation = request.confirmation, settings.confirmUnattendedURLActions else {
            request.run(settings: settings)
            return true
        }
        // Replaces an earlier request still waiting, so a page can't stack them; one left unanswered goes away.
        NoticeCenter.shared.show(Notice(style: .warning, title: confirmation.title, message: confirmation.message,
            actions: [NoticeAction(title: L("Cancel"), handler: {}), NoticeAction(title: L("Allow"), isPrimary: true, handler: { request.run(settings: settings) })],
            autoDismiss: 30, key: "automation.confirm"))
        return true
    }

    /// A link that was understood. A link with a parameter NeatShot doesn't understand does nothing, rather
    /// than guessing: an unknown mode or a misspelled name must not silently capture the area, a typo in
    /// `then` must not skip the user's settings.
    struct AutomationRequest {
        enum Action: Equatable { case capture(CaptureMode), capturePreviousArea, selfTimer, recordSteps, recordScreen, pinClipboard, history,
                                      restoreRecentlyClosed, togglePins, hidePins, showPins, editLastCapture,
                                      toggleDesktopIcons, hideDesktopIcons, showDesktopIcons, openClipboard
            /// A file to open in the editor; nil asks for one with the Open panel.
            case open(URL?) }
        let action: Action
        var delay: TimeInterval = 0
        var then: AfterCapture?

        init?(_ url: URL) {
            guard AppActions.isAutomationScheme(url),
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            let route = (url.host ?? url.path).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let allowed: Set<String>
            switch route {
            case "capture", "capture-previous-area": allowed = ["mode", "then", "action", "delay"]
            case "capture-area", "capture-window", "capture-fullscreen", "scrolling-capture": allowed = ["then", "action", "delay"]
            case "self-timer": allowed = ["then", "action"]
            case "ocr", "text", "capture-text": allowed = ["delay"]
            case "open", "open-annotate": allowed = ["path", "filepath"]
            default: allowed = []
            }
            var values: [String: String] = [:]
            for item in components.queryItems ?? [] {
                let name = item.name.lowercased()
                // Unknown and repeated parameters (which one would win?) aren't guessed at.
                guard allowed.contains(name), values[name] == nil else { return nil }
                // A path keeps its case; everything else is read in lowercase.
                values[name] = ["path", "filepath"].contains(name) ? item.value ?? "" : (item.value ?? "").lowercased()
            }
            // CleanShot's action=, with annotate for edit, is another name for then=; both at once aren't guessed at.
            guard values["then"] == nil || values["action"] == nil, values["path"] == nil || values["filepath"] == nil else { return nil }
            if let raw = values["then"] ?? values["action"].map({ $0 == "annotate" ? "edit" : $0 }) {
                guard let parsed = AfterCapture(rawValue: raw) else { return nil }
                then = parsed
            }
            var file: URL?
            if let raw = values["path"] ?? values["filepath"] {
                // A file by its absolute path, ~ for the home folder: not a web address, and not relative to anything.
                let path = (raw as NSString).expandingTildeInPath
                guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
                file = URL(fileURLWithPath: path).standardizedFileURL
            }
            if let raw = values["delay"] {
                guard let seconds = Double(raw), seconds.isFinite else { return nil }
                delay = min(10, max(0, seconds))
            }
            switch route {
            case "capture":
                let raw = values["mode"] ?? "area"
                if raw == "previous" { action = .capturePreviousArea; break }
                guard let mode = raw == "region" ? CaptureMode.area : CaptureMode.allCases.first(where: { $0.rawValue.lowercased() == raw }) else { return nil }
                action = .capture(mode)
            case "capture-area": action = .capture(.area)
            case "capture-window": action = .capture(.window)
            case "capture-fullscreen": action = .capture(.fullscreen)
            case "scrolling-capture": action = .capture(.scrolling)
            case "capture-previous-area":
                guard values["mode"] == nil else { return nil }
                action = .capturePreviousArea
            case "self-timer": action = .selfTimer
            case "ocr", "text", "capture-text": action = .capture(.text)
            case "record": action = .recordSteps
            case "record-screen": action = .recordScreen
            case "pick-color", "color": action = .capture(.colorPicker)
            case "pin-clipboard": action = .pinClipboard
            case "history", "open-history": action = .history
            case "restore", "restore-recently-closed": action = .restoreRecentlyClosed
            case "toggle-pins": action = .togglePins
            case "hide-pins": action = .hidePins
            case "show-pins": action = .showPins
            case "open", "open-annotate": action = .open(file)
            case "open-from-clipboard": action = .openClipboard
            case "edit-last-capture": action = .editLastCapture
            case "toggle-desktop-icons": action = .toggleDesktopIcons
            case "hide-desktop-icons": action = .hideDesktopIcons
            case "show-desktop-icons": action = .showDesktopIcons
            default: return nil
            }
        }

        /// What to ask before a request that captures, records or shows something without the user selecting it.
        var confirmation: (title: String, message: String)? {
            switch action {
            case .capture(.fullscreen):
                return (L("Capture the whole screen?"),
                        L("Another app or a web page asked NeatShot to capture everything on your screen. Allow it only if you started this."))
            // The user selects the area, or picks what to record and starts it, or chooses the file.
            case .capture, .selfTimer, .recordScreen, .open(nil): return nil
            case .capturePreviousArea:
                return (L("Capture the area you selected last?"),
                        L("Another app or a web page asked NeatShot to capture the area of your screen you selected last. Allow it only if you started this."))
            case .recordSteps:
                return (L("Start recording steps?"),
                        L("Another app or a web page asked NeatShot to take a screenshot at each of your clicks. Allow it only if you started this."))
            case .pinClipboard:
                return (L("Show the clipboard image?"),
                        L("Another app or a web page asked NeatShot to pin the image on your clipboard to the screen. Allow it only if you started this."))
            case .openClipboard:
                return (L("Open the clipboard image?"),
                        L("Another app or a web page asked NeatShot to open the image on your clipboard in the editor and keep it in History. Allow it only if you started this."))
            case .history:
                return (L("Open your capture history?"),
                        L("Another app or a web page asked NeatShot to show your past captures. Allow it only if you started this."))
            case .restoreRecentlyClosed:
                return (L("Show the captures you closed last?"),
                        L("Another app or a web page asked NeatShot to show the captures you last closed in the quick overlay. Allow it only if you started this."))
            case .open(let file?):
                // A link to anything the Open panel wouldn't take is explained instead, without asking first.
                guard OpenImage.opensLinkedFile(file) else { return nil }
                return (L("Open “%@” in NeatShot?", file.lastPathComponent),
                        L("Another app or a web page asked NeatShot to open this file from your Mac in the editor and keep it in History. Allow it only if you started this."))
            case .editLastCapture:
                return (L("Open your last capture?"),
                        L("Another app or a web page asked NeatShot to show the capture you took last in the editor. Allow it only if you started this."))
            // A setting for screenshots to come: nothing is shown.
            case .toggleDesktopIcons, .hideDesktopIcons, .showDesktopIcons: return nil
            // Hiding pins shows nothing; bringing hidden ones back puts them on screen.
            case .hidePins: return nil
            case .togglePins, .showPins:
                guard PinManager.shared.pinsHidden else { return nil }
                return (L("Show your hidden pins?"),
                        L("Another app or a web page asked NeatShot to show the screenshots you pinned and then hid. Allow it only if you started this."))
            }
        }

        func run(settings: AppSettings = .shared) {
            switch action {
            case .capture(let mode): AppActions.capture(mode, delay: delay, then: then)
            case .capturePreviousArea: ScreenshotCoordinator.shared.startPreviousArea(delay: delay, then: then)
            case .selfTimer: AppActions.capture(.area, delay: settings.selfTimerDelay, then: then)
            case .recordSteps: StepRecorder.shared.start()
            // As the Record Screen shortcut, without stopping a recording that's underway.
            case .recordScreen: if !RecordingCoordinator.shared.isActive { RecordingCoordinator.shared.toggle() }
            case .open(let file?): OpenImage.openLinkedFile(file)
            case .open(nil): OpenImage.showPanel()
            case .editLastCapture: AppActions.editLastCapture()
            case .toggleDesktopIcons: AppActions.hideDesktopIcons(!settings.hidesDesktopIconsInScreenshots, settings: settings)
            case .hideDesktopIcons: AppActions.hideDesktopIcons(true, settings: settings)
            case .showDesktopIcons: AppActions.hideDesktopIcons(false, settings: settings)
            case .pinClipboard: PinManager.shared.pinClipboard()
            case .openClipboard: OpenImage.openClipboard()
            case .history: MainWindowController.shared.show(.library)
            case .restoreRecentlyClosed: AppActions.restoreRecentlyClosed()
            case .togglePins: PinManager.shared.toggleHidden()
            case .hidePins: PinManager.shared.setHidden(true)
            case .showPins: PinManager.shared.setHidden(false)
            }
        }
    }

    /// Examples listed in Settings › Automation.
    static let urlExamples: [(url: String, title: String)] = [
        ("neatshot://capture?mode=area&then=copy", L("Capture an area, then copy")),
        ("neatshot://capture?mode=window&then=save", L("Capture a window, then save")),
        ("neatshot://ocr", L("Select an area and copy its text"))
    ]
}

