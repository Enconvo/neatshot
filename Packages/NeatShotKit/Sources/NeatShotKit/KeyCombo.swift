import Cocoa
import Carbon
import ServiceManagement

// MARK: - Key combinations

/// A global shortcut in Carbon terms (virtual key code + modifier mask).
struct KeyCombo: Codable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode; self.modifiers = modifiers
    }

    init(_ key: Int, _ flags: NSEvent.ModifierFlags) {
        self.init(keyCode: UInt32(key), modifiers: KeyCombo.carbon(flags))
    }

    /// Reads a shortcut being recorded. A plain letter is rejected because it
    /// would steal typing in every app; function keys may stand alone.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let code = Int(event.keyCode)
        let isFunctionKey = KeyCombo.functionKeys.keys.contains(code)
        guard isFunctionKey || !flags.intersection([.command, .option, .control]).isEmpty else { return nil }
        guard KeyCombo.label(for: code) != nil else { return nil }
        self.init(code, flags)
    }

    /// What the recorder accepts: a key it can name, only the four modifier keys, and a modifier other
    /// than Shift unless it is a function key. Shortcuts read from settings are checked against this.
    var isValid: Bool {
        let known = UInt32(cmdKey | optionKey | controlKey | shiftKey)
        guard keyCode <= UInt32(UInt16.max), modifiers & ~known == 0, KeyCombo.label(for: Int(keyCode)) != nil else { return false }
        return KeyCombo.functionKeys.keys.contains(Int(keyCode)) || modifiers & UInt32(cmdKey | optionKey | controlKey) != 0
    }

    static func carbon(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }

    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        return flags
    }

    /// "⌃⌥⇧⌘Z" in the standard macOS modifier order.
    var displayString: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + (KeyCombo.label(for: Int(keyCode)) ?? "?")
    }

    /// For NSMenuItem.keyEquivalent (display only; the shortcut itself is global).
    var menuKeyEquivalent: String {
        if let scalar = KeyCombo.menuCharacters[Int(keyCode)] { return String(scalar) }
        // Function and navigation keys use AppKit's private-use characters; "f5" or "←" would show the wrong key.
        if let key = KeyCombo.menuFunctionKeys[Int(keyCode)], let scalar = UnicodeScalar(key) { return String(Character(scalar)) }
        return (KeyCombo.label(for: Int(keyCode)) ?? "").lowercased()
    }

    private static let letters: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G",
        kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N",
        kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U",
        kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6",
        kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]", kVK_ANSI_Semicolon: ";",
        kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ANSI_Backslash: "\\", kVK_ANSI_Grave: "`",
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
        kVK_PageUp: "⇞", kVK_PageDown: "⇟"
    ]
    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19"
    ]
    private static let menuCharacters: [Int: Character] = [
        kVK_Space: " ", kVK_Return: "\r", kVK_Tab: "\t", kVK_Delete: "\u{8}", kVK_Escape: "\u{1b}"
    ]
    private static let menuFunctionKeys: [Int: Int] = [
        kVK_F1: NSF1FunctionKey, kVK_F2: NSF2FunctionKey, kVK_F3: NSF3FunctionKey, kVK_F4: NSF4FunctionKey, kVK_F5: NSF5FunctionKey,
        kVK_F6: NSF6FunctionKey, kVK_F7: NSF7FunctionKey, kVK_F8: NSF8FunctionKey, kVK_F9: NSF9FunctionKey, kVK_F10: NSF10FunctionKey,
        kVK_F11: NSF11FunctionKey, kVK_F12: NSF12FunctionKey, kVK_F13: NSF13FunctionKey, kVK_F14: NSF14FunctionKey, kVK_F15: NSF15FunctionKey,
        kVK_F16: NSF16FunctionKey, kVK_F17: NSF17FunctionKey, kVK_F18: NSF18FunctionKey, kVK_F19: NSF19FunctionKey,
        kVK_LeftArrow: NSLeftArrowFunctionKey, kVK_RightArrow: NSRightArrowFunctionKey, kVK_UpArrow: NSUpArrowFunctionKey,
        kVK_DownArrow: NSDownArrowFunctionKey, kVK_Home: NSHomeFunctionKey, kVK_End: NSEndFunctionKey,
        kVK_PageUp: NSPageUpFunctionKey, kVK_PageDown: NSPageDownFunctionKey, kVK_ForwardDelete: NSDeleteFunctionKey
    ]
    static func label(for keyCode: Int) -> String? { letters[keyCode] ?? functionKeys[keyCode] }
}

// MARK: - Global actions

/// Everything a global shortcut, the menu bar, the home page or a URL can start.
enum AppAction: String, CaseIterable, Codable {
    // New actions go at the end: the hot key IDs are the positions in `allCases`.
    case captureArea, captureWindow, captureFullscreen, captureScrolling, captureText, recordSteps, pickColor, pinClipboard, recordScreen, phone,
         restoreRecentlyClosed, capturePreviousArea, captureWithTimer, openHistory, editLastCapture, togglePins, openImage, addRecordingMarker,
         openClipboard

    var title: String {
        switch self {
        case .captureArea: return L("Capture Area")
        case .captureWindow: return L("Capture Window")
        case .captureFullscreen: return L("Capture Full Screen")
        case .captureScrolling: return L("Scrolling Capture")
        case .captureText: return L("Capture Text")
        case .recordSteps: return L("Record Steps")
        case .pickColor: return L("Pick Color")
        case .pinClipboard: return L("Pin Clipboard Image")
        case .recordScreen: return L("Record Screen")
        case .phone: return L("Phone Capture")
        case .restoreRecentlyClosed: return L("Restore Recently Closed")
        case .capturePreviousArea: return L("Capture Previous Area")
        case .captureWithTimer: return L("Self-Timer Capture")
        case .openHistory: return L("Open History")
        case .editLastCapture: return L("Edit Last Capture")
        case .togglePins: return L("Hide or Show All Pins")
        case .openImage: return L("Open Image…")
        case .addRecordingMarker: return L("Add Recording Marker")
        case .openClipboard: return L("Annotate Clipboard Image")
        }
    }

    /// One-line explanation used on the home page cards.
    var subtitle: String {
        switch self {
        case .captureArea: return L("Drag to select, or click to pick the window under the pointer")
        case .captureWindow: return L("Keeps rounded window corners, with an optional shadow")
        case .captureFullscreen: return L("The current screen, captured at once")
        case .captureScrolling: return L("Web pages, chats and long documents; automatic scrolling needs event control")
        case .captureText: return L("Select an area to copy its text and QR codes")
        case .recordSteps: return L("Each click is captured and numbered into a step-by-step guide")
        case .pickColor: return L("Pick a color anywhere and copy HEX or RGB")
        case .pinClipboard: return L("Float the copied image above other windows")
        case .recordScreen: return L("Record an area, a window or the whole screen, with sound, camera and keystrokes")
        case .phone: return L("Show a connected iPhone or iPad, then take screenshots or record it")
        case .restoreRecentlyClosed: return L("Brings back the captures you last closed in the quick overlay")
        case .capturePreviousArea: return L("Captures the area you selected last again, without selecting it")
        case .captureWithTimer: return L("Select an area after a countdown, for menus and hover states")
        case .openHistory: return L("Every capture you've taken, to find, edit or export")
        case .editLastCapture: return L("Opens your latest capture in the editor")
        case .togglePins: return L("Hides every pinned screenshot at once, and brings them back where they were")
        case .openImage: return L("Annotate any picture, or drop one on the menu bar icon")
        case .addRecordingMarker: return L("Flags a moment while you record the screen, to find it in the editor")
        case .openClipboard: return L("Opens the copied picture in the editor as a new capture")
        }
    }

    var symbolName: String {
        switch self {
        case .captureArea: return "rectangle.dashed"
        case .captureWindow: return "macwindow"
        case .captureFullscreen: return "display"
        case .captureScrolling: return "arrow.down.to.line.compact"
        case .captureText: return "text.viewfinder"
        case .recordSteps: return "record.circle"
        case .pickColor: return "eyedropper"
        case .pinClipboard: return "pin"
        case .recordScreen: return "video"
        case .phone: return "iphone"
        case .restoreRecentlyClosed: return "arrow.uturn.backward"
        case .capturePreviousArea: return "arrow.counterclockwise"
        case .captureWithTimer: return "timer"
        case .openHistory: return "clock.arrow.circlepath"
        case .editLastCapture: return "pencil"
        case .togglePins: return "eye.slash"
        case .openImage: return "photo"
        case .addRecordingMarker: return "flag"
        case .openClipboard: return "doc.on.clipboard"
        }
    }

    var defaultShortcut: KeyCombo? {
        switch self {
        case .captureArea: return KeyCombo(kVK_ANSI_Z, [.option])
        case .captureWindow: return KeyCombo(kVK_ANSI_Z, [.option, .shift])
        case .captureFullscreen: return KeyCombo(kVK_ANSI_Z, [.option, .command])
        case .captureScrolling: return KeyCombo(kVK_ANSI_S, [.control, .option])
        case .captureText: return KeyCombo(kVK_ANSI_T, [.control, .option])
        case .recordSteps: return KeyCombo(kVK_ANSI_R, [.control, .option])
        case .pickColor: return KeyCombo(kVK_ANSI_C, [.control, .option])
        case .pinClipboard: return KeyCombo(kVK_ANSI_V, [.control, .option])
        case .recordScreen: return KeyCombo(kVK_ANSI_M, [.control, .option])
        case .phone: return KeyCombo(kVK_ANSI_P, [.control, .option])
        // Set by the user, as in CleanShot.
        case .restoreRecentlyClosed, .capturePreviousArea, .captureWithTimer, .openHistory, .editLastCapture, .togglePins, .openImage,
             .addRecordingMarker, .openClipboard: return nil
        }
    }

    /// Permissions needed beyond Screen Recording.
    var needsEventControl: Bool { false }
    var needsScreenRecording: Bool {
        ![.pinClipboard, .phone, .restoreRecentlyClosed, .openHistory, .editLastCapture, .togglePins, .openImage, .addRecordingMarker,
          .openClipboard].contains(self)
    }
    /// A way to capture, listed on Home; the others are in Settings › Shortcuts and the menu bar.
    var showsOnHome: Bool {
        ![.restoreRecentlyClosed, .capturePreviousArea, .captureWithTimer, .openHistory, .editLastCapture, .togglePins, .openImage,
          .addRecordingMarker, .openClipboard].contains(self)
    }
}
