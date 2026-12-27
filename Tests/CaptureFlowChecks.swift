import Carbon
import Cocoa
import Quartz

/// The capture flow around the overlay: capture on release, the previous area, window captures, instant text and sharing.
func runCaptureFlowChecks() throws {
    try runCaptureOnReleaseChecks()
    try runPreviousAreaChecks()
    try runWindowCaptureChecks()
    try runInstantTextChecks()
    try runCaptureShortcutChecks()
    try runShareChecks()
    try runCopySavingChecks()
    try runSelectionPresetChecks()
    try runHistoryKeyboardChecks()
    runOverlayMoveChecks()
    runPinVisibilityChecks()
    try runQuickOverlaySwipeChecks()
    runLiveOverlayChecks()
    try runQuickOverlayMoreKeysChecks()
    try runQuickOverlayRestingPointerChecks()
    runCrosshairChecks()
    runShiftDoneChecks()
    runShapeHookChecks()
    try runFileNameChecks()
    runWindowCaptureSpeedChecks()
    try runWindowShadowChecks()
    runOverlayStrengthChecks()
    runOverlayEditorKeysChecks()
}

private func flowSettings(_ name: String) -> AppSettings {
    AppSettings(defaults: UserDefaults(suiteName: "ENShotTests-flow-\(name)-" + UUID().uuidString)!)
}

/// A gray desktop at 2x with one lighter app window.
private func flowDesktop(_ size: NSSize, window: NSRect) -> CGImage {
    let context = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: 2, y: 2)
    context.setFillColor(gray: 0.3, alpha: 1)
    context.fill(CGRect(origin: .zero, size: size))
    context.setFillColor(gray: 0.9, alpha: 1)
    context.fill(window)
    return context.makeImage()!
}

/// A canvas over the fake desktop, in its own off-screen window, as the overlay checks make them.
private final class FlowCanvas {
    static let size = NSSize(width: 1280, height: 800)
    static let appWindow = NSRect(x: 220, y: 150, width: 840, height: 520)
    let canvas: ScreenshotCanvasView
    let window: NSWindow
    let delegate = CanvasDelegate()

    /// `origin`: where its display is; another origin stands for another display. `overlay`: in an overlay panel, for
    /// the coordinator to adopt.
    init(_ mode: CaptureMode = .area, settings: AppSettings, origin: NSPoint = NSPoint(x: -20_000, y: -20_000), overlay: Bool = false) {
        let desktop = flowDesktop(Self.size, window: Self.appWindow)
        if overlay {
            window = OverlayPanel(screen: NSScreen.screens.first!)
            window.setFrame(NSRect(origin: origin, size: Self.size), display: false)
        } else {
            window = NSWindow(contentRect: NSRect(origin: origin, size: Self.size), styleMask: [.borderless], backing: .buffered, defer: false)
        }
        window.isReleasedWhenClosed = false
        canvas = ScreenshotCanvasView(frame: NSRect(origin: .zero, size: Self.size), screenImage: NSImage(cgImage: desktop, size: Self.size),
                                      screenCGImage: desktop,
                                      detectedWindows: [DetectedWindow(windowID: 4242, ownerName: "Safari", title: "Release notes", frame: Self.appWindow)],
                                      mode: mode, settings: settings)
        canvas.delegate = delegate
        window.contentView = canvas
        window.makeFirstResponder(canvas)
    }

    func send(_ type: NSEvent.EventType, _ point: NSPoint, modifiers: NSEvent.ModifierFlags = []) {
        let event = mouseEvent(type, point.x, point.y, window: window, modifiers: modifiers)
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        case .leftMouseUp: canvas.mouseUp(with: event)
        default: canvas.mouseMoved(with: event)
        }
    }
    /// `release` is held only as the mouse goes up, as when the user presses ⌥ at the end of the drag.
    func drag(_ from: NSPoint, _ to: NSPoint, release: NSEvent.ModifierFlags = []) {
        send(.leftMouseDown, from)
        send(.leftMouseDragged, NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2))
        send(.leftMouseDragged, to)
        send(.leftMouseUp, to, modifiers: release)
    }
    func click(_ point: NSPoint) { send(.leftMouseDown, point); send(.leftMouseUp, point) }
    func shows(hint text: String) -> Bool {
        canvas.hintBar.items.contains { if case .text(let shown) = $0 { return shown == text }; return false }
    }
    func shows(key: String, _ text: String) -> Bool {
        canvas.hintBar.items.contains { if case .key(let shownKey, let shown) = $0 { return shownKey == key && shown == text }; return false }
    }
    func close() { window.contentView = nil; window.close() }
}

private func runCaptureOnReleaseChecks() throws {
    let settings = flowSettings("release")
    check(!settings.captureOnRelease, "capture on release is off by default")

    let waiting = FlowCanvas(settings: settings)
    check(waiting.shows(hint: L("Drag to select an area")) && !waiting.shows(key: "⌥", L("Hold to annotate first")),
          "the hints say a drawn area is selected, not captured")
    waiting.drag(NSPoint(x: 100, y: 100), NSPoint(x: 400, y: 300))
    check(waiting.canvas.isSelectionLocked && waiting.delegate.completedCount == 0, "without it, a drawn area waits to be annotated")
    waiting.close()

    settings.captureOnRelease = true
    let instant = FlowCanvas(settings: settings)
    check(instant.shows(hint: L("Drag to capture an area")) && instant.shows(hint: L("Click to capture a window"))
          && instant.shows(key: "⌥", L("Hold to annotate first")), "the hints say releasing captures, and that ⌥ keeps the selection")
    instant.drag(NSPoint(x: 100, y: 100), NSPoint(x: 400, y: 300))
    let area = instant.delegate.lastSelection
    check(instant.delegate.completedCount == 1 && area?.logicalSize == NSSize(width: 300, height: 200) && area?.image.width == 600
          && area?.annotations.isEmpty == true, "with it on, releasing the mouse captures the area at once")
    instant.close()

    let keeping = FlowCanvas(settings: settings)
    keeping.drag(NSPoint(x: 100, y: 100), NSPoint(x: 400, y: 300), release: [.option])
    check(keeping.canvas.isSelectionLocked && keeping.delegate.completedCount == 0 && !keeping.canvas.toolbar.isHidden,
          "⌥ held at release keeps the selection, with the toolbar to annotate it")
    keeping.close()

    let clicked = FlowCanvas(settings: settings)
    clicked.click(NSPoint(x: 600, y: 400))
    check(clicked.delegate.completedCount == 1 && clicked.delegate.lastSelection?.logicalSize == FlowCanvas.appWindow.size
          && clicked.delegate.lastSelection?.title.contains("Release notes") == true, "a click captures the window under it at once")
    clicked.close()

    let tiny = FlowCanvas(settings: settings)
    tiny.drag(NSPoint(x: 30, y: 30), NSPoint(x: 36, y: 36))
    check(tiny.delegate.completedCount == 0 && !tiny.canvas.isSelectionLocked, "a drag too small to be an area captures nothing")
    tiny.close()

    // Other modes keep their own finish: text recognizes, scrolling waits to start.
    let text = FlowCanvas(.text, settings: settings)
    text.drag(NSPoint(x: 100, y: 100), NSPoint(x: 400, y: 300))
    check(text.delegate.completedCount == 0 && text.delegate.ocrCount == 1, "text mode still recognizes the area instead")
    text.close()
    let scrolling = FlowCanvas(.scrolling, settings: settings)
    scrolling.drag(NSPoint(x: 100, y: 100), NSPoint(x: 400, y: 300))
    check(scrolling.delegate.completedCount == 0 && scrolling.delegate.scrolling == nil && scrolling.canvas.isSelectionLocked,
          "scrolling mode still waits for Start")
    scrolling.close()

    // Settings › Capture.
    let preferences = SettingsWindowController(settings: settings, hotKeys: HotKeyManager(settings: settings), store: TestEnv.store("flow-settings"))
    preferences.select(.capture)
    let toggle = preferences.window?.contentView?.descendant("settings.captureOnRelease", as: NSSwitch.self)
    check(toggle?.state == .on && toggle?.accessibilityLabel() == L("Capture when you release the mouse"), "Settings shows capture on release")
    toggle?.performClick(nil)
    check(!settings.captureOnRelease, "and turns it off")
    preferences.window?.close()
}

private func runPreviousAreaChecks() throws {
    let action = AppAction.capturePreviousArea
    check(AppAction.allCases.firstIndex(of: action) == 11 && action.defaultShortcut == nil && action.needsScreenRecording && !action.showsOnHome,
          "Capture Previous Area is a new action after the existing ones, unset by default and not on Home")
    let settings = flowSettings("previous")
    check(settings.lastCaptureArea == nil, "no previous area at first")
    settings.lastCaptureArea = NSRect(x: 10.5, y: -300, width: 640, height: 480)
    check(settings.lastCaptureArea == NSRect(x: 10.5, y: -300, width: 640, height: 480), "the previous area is kept in screen coordinates")
    for junk in ["{{0, 0}, {0, 0}}", "{{nan, 0}, {10, 10}}", "hello"] {
        settings.defaults.set(junk, forKey: "ENShot.LastCaptureArea")
        check(settings.lastCaptureArea == nil, "a stored area of \(junk) reads as none")
    }
    settings.lastCaptureArea = nil

    // The display showing most of it, and only the part on it.
    let main = NSRect(x: 0, y: 0, width: 1440, height: 900), side = NSRect(x: 1440, y: 0, width: 1920, height: 1080)
    check(PreviousArea.locate(NSRect(x: 1400, y: 100, width: 200, height: 100), on: [main, side]).map { $0.display == side && $0.area.minX == 1440 } == true,
          "the previous area is captured on the display showing most of it, clipped to it")
    check(PreviousArea.locate(NSRect(x: 5000, y: 100, width: 200, height: 100), on: [main, side]) == nil
          && PreviousArea.locate(NSRect(x: 1436, y: 100, width: 200, height: 100), on: [main]) == nil,
          "an area no display shows enough of isn't captured")
    let desktop = flowDesktop(FlowCanvas.size, window: FlowCanvas.appWindow)
    let display = NSRect(origin: NSPoint(x: 100, y: 50), size: FlowCanvas.size)
    let inWindow = NSRect(x: 100 + 300, y: 50 + 200, width: 120, height: 80), straddling = NSRect(x: 100 + 200, y: 50 + 140, width: 40, height: 20)
    let crop = PreviousArea.crop(desktop, display: display, area: inWindow)
    /// Brightness at (x, y), counted from the top left.
    func gray(_ image: CGImage, _ x: Int, _ y: Int) -> CGFloat { NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)?.redComponent ?? -1 }
    check(crop?.width == 240 && crop?.height == 160 && crop.map { gray($0, 120, 80) } ?? 0 > 0.8, "the previous area is cropped from the display at its pixel size")
    // Half on the window's bottom-left corner: the window is in the crop's top right.
    let edge = PreviousArea.crop(desktop, display: display, area: straddling)!
    check(gray(edge, edge.width - 4, 4) > 0.8 && gray(edge, 4, 4) < 0.5 && gray(edge, edge.width - 4, edge.height - 4) < 0.5,
          "and rows run top down, as in the display's capture")

    // The overlay remembers the area it finished, and offers it again as Last Area.
    let first = FlowCanvas(settings: settings)
    check(first.canvas.modeBar.lastAreaButton.isHidden, "no Last Area before anything was selected")
    first.drag(NSPoint(x: 100, y: 120), NSPoint(x: 500, y: 420))
    let selected = first.canvas.selectionRect
    first.canvas.toolbarDidClickDone()
    check(first.delegate.completedCount == 1 && settings.lastCaptureArea == first.window.convertToScreen(selected),
          "finishing an area remembers it, in screen coordinates")
    first.close()

    let again = FlowCanvas(settings: settings)
    let button = again.canvas.modeBar.descendant("overlay.lastArea", as: OverlayHUDButton.self)
    check(button?.isHidden == false && button?.accessibilityLabel() == L("Select the area you captured last") && button?.frame.maxX ?? 0 <= again.canvas.modeBar.bounds.maxX,
          "the next overlay offers Last Area in its mode bar")
    button?.performClick(nil)
    check(again.canvas.isSelectionLocked && again.canvas.selectionRect == selected && again.delegate.completedCount == 0 && !again.canvas.toolbar.isHidden,
          "Last Area selects the same area again, to adjust, annotate or finish")
    again.close()

    let windowMode = FlowCanvas(.window, settings: settings)
    check(windowMode.canvas.modeBar.lastAreaButton.isHidden, "window mode doesn't offer an area")
    windowMode.canvas.switchMode(.scrolling)
    check(!windowMode.canvas.modeBar.lastAreaButton.isHidden, "switching to a mode that selects an area offers it")
    windowMode.close()
    let elsewhere = FlowCanvas(settings: settings, origin: NSPoint(x: 20_000, y: 20_000))
    check(elsewhere.canvas.modeBar.lastAreaButton.isHidden, "another display's overlay doesn't offer it")
    elsewhere.close()

    // A clicked window in window mode is a window capture, not an area to repeat.
    let remembered = settings.lastCaptureArea
    let picker = FlowCanvas(.window, settings: settings)
    picker.click(NSPoint(x: 600, y: 400))
    check(picker.delegate.pickedWindow?.windowID == 4242 && settings.lastCaptureArea == remembered, "picking a window doesn't replace the previous area")
    picker.close()

    // Settings, the shortcut and URLs.
    let preferences = SettingsWindowController(settings: settings, hotKeys: HotKeyManager(settings: settings), store: TestEnv.store("flow-previous"))
    preferences.select(.shortcuts)
    check(preferences.window?.contentView?.descendant("settings.shortcutRow.capturePreviousArea") != nil, "Settings › Shortcuts lists Capture Previous Area")
    preferences.window?.close()
    func request(_ link: String) -> AppActions.AutomationRequest? { AppActions.AutomationRequest(URL(string: link)!) }
    let previous = request("neatshot://capture?mode=previous&then=save&delay=2")
    check(previous?.action == .capturePreviousArea && previous?.then == .save && previous?.delay == 2 && previous?.confirmation != nil,
          "neatshot://capture?mode=previous captures the previous area, after asking")
    check(request("neatshot://capture-previous-area?then=copy")?.action == .capturePreviousArea && request("neatshot://capture-previous-area?mode=area") == nil
          && request("enshot://capture?mode=Previous")?.action == .capturePreviousArea, "CleanShot's capture-previous-area link works too")
}

/// A live window capture as ScreenCaptureKit returns one: the window with rounded corners, at 2x, inside `margins`
/// of soft shadow (none: transparent corners only).
private func liveWindowImage(_ body: CGSize, margins: (left: Int, top: Int, right: Int, bottom: Int)) -> CGImage {
    let width = Int(body.width) + margins.left + margins.right, height = Int(body.height) + margins.top + margins.bottom
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    if margins.left + margins.top + margins.right + margins.bottom > 0 {
        context.setFillColor(gray: 0, alpha: 0.25)
        context.fill(CGRect(x: 4, y: 4, width: width - 8, height: height - 8))
    }
    context.setFillColor(gray: 0.9, alpha: 1)
    context.addPath(CGPath(roundedRect: CGRect(x: CGFloat(margins.left), y: CGFloat(margins.bottom), width: body.width, height: body.height),
                           cornerWidth: 20, cornerHeight: 20, transform: nil))
    context.fillPath()
    return context.makeImage()!
}

private func runWindowCaptureChecks() throws {
    let settings = flowSettings("window")
    check(settings.windowCaptureShadow, "window captures keep the shadow by default, as the website shows them")
    let bodyPixels = CGSize(width: FlowCanvas.appWindow.width * 2, height: FlowCanvas.appWindow.height * 2)
    let shadowed = liveWindowImage(bodyPixels, margins: (40, 32, 40, 60)), bare = liveWindowImage(bodyPixels, margins: (0, 0, 0, 0))
    check(WindowCapture.opaqueBody(of: shadowed) == CGRect(x: 40, y: 32, width: 1680, height: 1040) && WindowCapture.opaqueBody(of: bare)?.size == bodyPixels,
          "the window is found inside its shadow")
    // ScreenCaptureKit fits a window and its shadow into the size asked for. The mini's 740 × 752 fixture came back
    // squeezed, 642 × 654 inside 49/33/49/65 of shadow; the window's true size gives the size to capture again.
    let window = CGSize(width: 740, height: 752)
    let squeezed = liveWindowImage(CGSize(width: 642, height: 654), margins: (49, 33, 49, 65))
    check(WindowCapture.shadowPlan(for: squeezed, window: window) == .capture(CGSize(width: 853, height: 865)),
          "a squeezed shadow capture is made again at the size that keeps the window's own")
    check(WindowCapture.shadowPlan(for: bare, window: bodyPixels) == .whole && !WindowCapture.showsWindow(squeezed, at: window)
          && WindowCapture.showsWindow(liveWindowImage(window, margins: (56, 38, 56, 75)), at: window),
          "a capture without a shadow is kept, and only the window at its true size passes")
    let empty = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    check(WindowCapture.shadowPlan(for: empty, window: CGSize(width: 300, height: 200)) == .unknown,
          "with no window to measure, the capture is made without the shadow")

    // Only a whole window clicked in area mode is captured live.
    let clicked = FlowCanvas(settings: settings)
    clicked.click(NSPoint(x: 600, y: 400))
    let whole = try clicked.canvas.makeSelection()
    check(whole.windowID == 4242 && whole.kind == .window && whole.logicalSize == FlowCanvas.appWindow.size,
          "a window clicked in area mode is captured as that window")
    clicked.send(.leftMouseDown, NSPoint(x: 600, y: 400))
    clicked.send(.leftMouseDragged, NSPoint(x: 640, y: 380))
    clicked.send(.leftMouseUp, NSPoint(x: 640, y: 380))
    check((try clicked.canvas.makeSelection()).windowID == nil, "a clicked window moved since is an area again")
    clicked.close()
    let drawn = FlowCanvas(settings: settings)
    drawn.drag(NSPoint(x: 100, y: 100), NSPoint(x: 400, y: 300))
    check((try drawn.canvas.makeSelection()).windowID == nil, "a drawn area stays the frozen pixels")
    drawn.close()

    // The live window takes the frozen pixels' place; annotations and the pointer move with the window inside the shadow.
    settings.showCursor = true
    let annotated = FlowCanvas(settings: settings)
    annotated.canvas.cursorSnapshot = CursorSnapshot(image: NSCursor.arrow.image, frame: NSRect(x: 600, y: 400, width: 24, height: 24))
    annotated.click(NSPoint(x: 600, y: 400))
    annotated.canvas.toolbar.selectTool(.rectangle)
    annotated.drag(NSPoint(x: 300, y: 250), NSPoint(x: 500, y: 400))
    annotated.canvas.toolbar.selectTool(nil)
    let frozen = try annotated.canvas.makeSelection()
    annotated.close()
    settings.showCursor = false
    let json = JSONEncoder()
    json.outputFormatting = .sortedKeys
    func same(_ a: [AnnotationItem], _ b: [AnnotationItem]) -> Bool { (try? json.encode(a)) == (try? json.encode(b)) }
    let live = WindowCapture.selection(frozen, replacingWith: shadowed, scale: 2)
    check(frozen.windowID == 4242 && frozen.annotations.count == 1 && live?.logicalSize == NSSize(width: 880, height: 566) && live?.kind == .window
          && live?.title == "Release notes" && live?.sourceApp == "Safari", "the live window, shadow and all, replaces the frozen pixels")
    check(live.map { same($0.annotations, frozen.annotations.map { $0.translated(x: 20, y: 30) }) } == true
          && live?.cursor?.frame.origin == NSPoint(x: frozen.cursor!.frame.minX + 20, y: frozen.cursor!.frame.minY + 30),
          "annotations and the pointer move with the window inside its shadow")
    let unshadowed = WindowCapture.selection(frozen, replacingWith: bare, scale: 2)
    check(unshadowed?.logicalSize == FlowCanvas.appWindow.size && unshadowed.map { same($0.annotations, frozen.annotations) } == true,
          "without the shadow, nothing moves")
    let resized = liveWindowImage(CGSize(width: 1000, height: 600), margins: (40, 32, 40, 60))
    check(WindowCapture.selection(frozen, replacingWith: resized, scale: 2) == nil, "a window resized since can't carry the annotations: the frozen pixels are used")
    check(WindowCapture.selection(whole, replacingWith: resized, scale: 2)?.logicalSize == NSSize(width: 540, height: 346),
          "without annotations, the window is captured as it is now")

    // Through the coordinator, with ScreenCaptureKit stood in for.
    let coordinator = ScreenshotCoordinator.shared
    var outcomes: [ScreenshotCoordinator.Outcome] = []
    var asked: [(id: CGWindowID, shadow: Bool)] = []
    var liveImage: CGImage? = shadowed
    let shadowSetting = AppSettings.shared.defaults.object(forKey: "ENShot.WindowShadow")
    coordinator.outcomeForTesting = { outcomes.append($0) }
    coordinator.windowImageForTesting = { id, shadow in asked.append((id, shadow)); return (liveImage, 2) }
    defer {
        coordinator.outcomeForTesting = nil
        coordinator.windowImageForTesting = nil
        AppSettings.shared.defaults.set(shadowSetting, forKey: "ENShot.WindowShadow")
    }
    func delivered() -> CaptureDocument? {
        let deadline = Date(timeIntervalSinceNow: 10)
        while outcomes.isEmpty && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
        guard case .delivered(let document, _, _)? = outcomes.first else { return nil }
        return document
    }
    func alpha(_ document: CaptureDocument, _ x: Int, _ y: Int) -> CGFloat? { NSBitmapImageRep(data: document.basePNG)?.colorAt(x: x, y: y)?.alphaComponent }
    func capture(_ mode: CaptureMode, save: Bool = false, finish: (FlowCanvas) -> Void) -> CaptureDocument? {
        outcomes = []; asked = []
        let overlay = FlowCanvas(mode, settings: settings, overlay: true)
        overlay.window.orderFront(nil)
        coordinator.adoptForTesting(overlay.window as! OverlayPanel, then: nil)
        overlay.click(NSPoint(x: 600, y: 400))
        finish(overlay)
        let document = delivered()
        overlay.window.orderOut(nil)
        return document
    }

    AppSettings.shared.windowCaptureShadow = true
    let done = capture(.area) { $0.canvas.toolbarDidClickDone() }
    check(asked.map { $0.id } == [4242] && asked.first?.shadow == true && done?.kind == .window && done?.logicalSize == NSSize(width: 880, height: 566)
          && done?.title == "Release notes", "Done on a clicked window captures the live window, with the shadow")
    check(done.flatMap { alpha($0, 0, 0) } == 0 && done.flatMap { alpha($0, 41, 33) } ?? 1 < 1 && done.flatMap { alpha($0, 880, 566) } == 1,
          "its corners and shadow are transparent")
    let liveWindow = CGRect(x: 20, y: 30, width: 840, height: 520)
    check(done?.windowShadow?.window == liveWindow && done?.windowShadow?.shown == true && (10...12.5).contains(done?.windowShadow?.radius ?? 0),
          "it keeps where the window is in its shadow, to turn the shadow off later (\(String(describing: done?.windowShadow)))")
    let pickedShadowed = capture(.window) { _ in }
    check(pickedShadowed?.windowShadow?.window == liveWindow && pickedShadowed?.logicalSize == NSSize(width: 880, height: 566),
          "and so does a click in window mode")
    let saved = capture(.area) { $0.canvas.toolbarDidClickSave() }
    var savedThen: AfterCapture?
    if case .delivered(_, let then, _)? = outcomes.first { savedThen = then }
    check(saved?.logicalSize == NSSize(width: 880, height: 566) && savedThen == .save, "⌘S on a clicked window saves the live window too")

    AppSettings.shared.windowCaptureShadow = false
    liveImage = bare
    let picked = capture(.window) { _ in }
    check(asked.first?.id == 4242 && asked.first?.shadow == false && picked?.kind == .window && picked?.logicalSize == FlowCanvas.appWindow.size
          && picked.flatMap { alpha($0, 0, 0) } == 0, "window mode follows the shadow setting, keeping the transparent corners")
    check(picked != nil && picked?.windowShadow == nil, "a window captured without its shadow has none to turn off")

    liveImage = nil
    let fallback = capture(.area) { $0.canvas.toolbarDidClickDone() }
    check(fallback?.logicalSize == FlowCanvas.appWindow.size && fallback.flatMap { alpha($0, 0, 0) } == 1,
          "a window that can't be captured live falls back to the frozen pixels")

    // Settings.
    let preferences = SettingsWindowController(settings: settings, hotKeys: HotKeyManager(settings: settings), store: TestEnv.store("flow-window"))
    preferences.select(.capture)
    let toggle = preferences.window?.contentView?.descendant("settings.windowShadow", as: NSSwitch.self)
    check(toggle?.state == .on && toggle?.accessibilityLabel() == L("Include the window shadow"), "Settings shows the window shadow option")
    toggle?.performClick(nil)
    check(!settings.windowCaptureShadow, "and turns it off")
    preferences.window?.close()
}

/// White, with `lines` of black text and an optional QR code, at 1x.
private func flowTextImage(_ lines: [String], qr: String? = nil) -> CGImage {
    let width = 900, height = 160 + (qr == nil ? 0 : 260)
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(NSColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 44, weight: .semibold), .foregroundColor: NSColor.black]
    for (index, line) in lines.enumerated() { (line as NSString).draw(at: NSPoint(x: 30, y: CGFloat(height) - 70 - CGFloat(index) * 64), withAttributes: attributes) }
    NSGraphicsContext.restoreGraphicsState()
    if let qr, let filter = CIFilter(name: "CIQRCodeGenerator") {
        filter.setValue(Data(qr.utf8), forKey: "inputMessage")
        let output = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        context.interpolationQuality = .none
        context.draw(CIContext().createCGImage(output, from: output.extent)!, in: CGRect(x: 30, y: 20, width: output.extent.width, height: output.extent.height))
    }
    return context.makeImage()!
}

private func runInstantTextChecks() throws {
    let settings = flowSettings("text")
    check(!settings.copiesTextAtOnce, "Capture Text opens the Recognized Text window by default")
    func wait(_ condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 20)
        while !condition() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return condition()
    }
    func copy(_ image: CGImage, clipboard: ClipboardRequest? = nil) -> String?? {
        var copied: String??
        InstantText.copy(image, settings: settings, clipboard: clipboard ?? ClipboardRequest()) { copied = .some($0) }
        _ = wait { copied != nil }
        return copied
    }
    let board = NSPasteboard.general
    board.clearContents()
    board.setString("before", forType: .string)
    let text = copy(flowTextImage(["Instant text capture", "second line here"])) ?? nil
    check(text?.contains("Instant text capture") == true && text?.contains("second line here") == true && board.string(forType: .string) == text,
          "the recognized text goes straight to the clipboard")
    check(text?.contains("\n") == true, "with its line breaks, as Copy All Text keeps them")
    // G5: the toast counts lines, and Show opens the window with the result.
    var shown: [NSImage] = [], opened: [URL] = []
    InstantText.showWindow = { shown.append($0) }
    InstantText.openLink = { opened.append($0) }
    defer {
        InstantText.showWindow = { OCRWindowController.shared.recognizeAndShow(image: $0) }
        InstantText.openLink = { NSWorkspace.shared.open($0) }
    }
    check(Toast.lastMessageForTesting == L("Text Copied") && Toast.detailForTesting == L("%d lines", 2) && Toast.actionTitlesForTesting == [L("Show")],
          "Text Copied says how many lines, and offers Show (\(Toast.actionTitlesForTesting))")
    Toast.pressActionForTesting(L("Show"))
    check(shown.count == 1 && shown.first?.size == NSSize(width: 900, height: 160) && Toast.actionTitlesForTesting.isEmpty,
          "Show opens the Recognized Text window with the selection, and the toast goes")
    check(InstantText.copiedDetail("one line") == L("%d characters", 8) && InstantText.copiedDetail("a\n\n  \nb") == L("%d lines", 2),
          "a single line counts characters; blank lines aren't counted")
    let code = copy(flowTextImage([], qr: "https://neatshot.app/instant")) ?? nil
    check(code == "https://neatshot.app/instant" && board.string(forType: .string) == code, "a QR code with no text around it copies its link")
    check(Toast.actionTitlesForTesting == [L("Show"), L("Open Link")], "a QR code's web link adds Open Link")
    Toast.pressActionForTesting(L("Open Link"))
    check(opened == [URL(string: "https://neatshot.app/instant")!] && shown.count == 1, "which opens it")
    var notLink = CaptureRecognitionResult()
    notLink.codes = ["WIFI:S:home;T:WPA;P:secret;;", "javascript:alert(1)", "https://bank.example@evil.example/"].map { RecognizedCode(payload: $0, box: .zero) }
    check(InstantText.link(in: notLink) == nil, "a QR code that isn't a plain web link has no Open Link")
    board.clearContents()
    board.setString("kept", forType: .string)
    let blank = copy(flowTextImage([]))
    check(blank == .some(nil) && board.string(forType: .string) == "kept", "an area without text leaves the clipboard alone")
    let request = ClipboardRequest()
    board.clearContents()
    board.setString("copied meanwhile", forType: .string)
    let stale = copy(flowTextImage(["Instant text capture"]), clipboard: request)
    check(stale == .some(nil) && board.string(forType: .string) == "copied meanwhile", "something copied while the text is read isn't replaced")

    // The overlay: only Capture Text copies at once, and only with the option on.
    let coordinator = ScreenshotCoordinator.shared
    var outcomes: [ScreenshotCoordinator.Outcome] = []
    let saved = AppSettings.shared.defaults.object(forKey: "ENShot.CopyTextAtOnce")
    coordinator.outcomeForTesting = { outcomes.append($0) }
    defer {
        coordinator.outcomeForTesting = nil
        AppSettings.shared.defaults.set(saved, forKey: "ENShot.CopyTextAtOnce")
    }
    func recognized(_ mode: CaptureMode, copiesAtOnce: Bool) -> Bool? {
        AppSettings.shared.copiesTextAtOnce = copiesAtOnce
        outcomes = []
        let overlay = FlowCanvas(mode, settings: .shared, overlay: true)
        overlay.window.orderFront(nil)
        coordinator.adoptForTesting(overlay.window as! OverlayPanel, then: nil)
        overlay.drag(NSPoint(x: 100, y: 100), NSPoint(x: 400, y: 300))
        if mode != .text { overlay.canvas.toolbarDidClickOCR() }
        _ = wait { outcomes.contains { if case .recognized = $0 { return true }; return false } }
        overlay.window.orderOut(nil)
        for outcome in outcomes { if case .recognized(_, let clipboard) = outcome { return clipboard != nil } }
        return nil
    }
    check(recognized(.text, copiesAtOnce: true) == true, "with the option on, Capture Text copies the text at once")
    check(recognized(.text, copiesAtOnce: false) == false, "with it off, Capture Text opens the window")
    check(recognized(.area, copiesAtOnce: true) == false, "the toolbar's Recognize Text still opens the window")

    let hinted = FlowCanvas(.text, settings: settings)
    check(hinted.shows(hint: L("Select the text to recognize")), "the hint says the text is recognized")
    hinted.close()
    settings.copiesTextAtOnce = true
    let copying = FlowCanvas(.text, settings: settings)
    check(copying.shows(hint: L("Select the text to copy")), "and that it's copied, with the option on")
    copying.close()

    let preferences = SettingsWindowController(settings: settings, hotKeys: HotKeyManager(settings: settings), store: TestEnv.store("flow-text"))
    preferences.select(.capture)
    let toggle = preferences.window?.contentView?.descendant("settings.copyTextAtOnce", as: NSSwitch.self)
    check(toggle?.state == .on && toggle?.accessibilityLabel() == L("Copy recognized text at once"), "Settings shows the instant text option")
    toggle?.performClick(nil)
    check(!settings.copiesTextAtOnce, "and turns it off")
    preferences.window?.close()
}

/// Desktop icons, and the shortcuts that are unset until the user gives them keys.
private func runCaptureShortcutChecks() throws {
    let settings = flowSettings("shortcuts")
    check(!settings.hidesDesktopIconsInScreenshots, "screenshots show the desktop icons by default")
    // NeatShot left out as an application: Finder is left out too, keeping all but its icons. Otherwise window by window.
    let app = CaptureExclusion.Plan(excludesApplication: true, windows: [7]), windows = CaptureExclusion.Plan(excludesApplication: false, windows: [2, 3])
    check(CaptureExclusion.hidingDesktopIcons(app, icons: [40, 41], ownerWindows: [40, 41, 42, 43])
          == CaptureExclusion.IconPlan(windows: [7], keptWindows: [42, 43]), "hidden icons leave Finder's other windows in screenshots")
    check(CaptureExclusion.hidingDesktopIcons(windows, icons: [40], ownerWindows: [40, 42])
          == CaptureExclusion.IconPlan(windows: [2, 3, 40], keptWindows: nil), "without NeatShot listed, the icons are left out window by window")
    check(CaptureExclusion.hidingDesktopIcons(app, icons: [], ownerWindows: [42]) == CaptureExclusion.IconPlan(windows: [7], keptWindows: nil),
          "with no icons on the desktop, the filter is as before")
    // G11: desktop widgets go with the icons. Notification Center draws them below the normal windows (the mini's three
    // are at -2147483601), and its notifications and panel above them (21), which stay.
    let iconLayer = Int(CGWindowLevelForKey(.desktopIconWindow))
    check(ScreenCaptureSource.isDesktopItem(bundleID: "com.apple.finder", layer: iconLayer, title: nil)
          && ScreenCaptureSource.isDesktopItem(bundleID: "com.apple.notificationcenterui", layer: -2147483601, title: nil)
          && ScreenCaptureSource.isDesktopItem(bundleID: "com.apple.notificationcenterui", layer: iconLayer - 2, title: "")
          && !ScreenCaptureSource.isDesktopItem(bundleID: "com.apple.notificationcenterui", layer: 21, title: nil)
          && !ScreenCaptureSource.isDesktopItem(bundleID: "com.apple.notificationcenterui", layer: 0, title: nil)
          && !ScreenCaptureSource.isDesktopItem(bundleID: "com.apple.finder", layer: 0, title: "Documents")
          && !ScreenCaptureSource.isDesktopItem(bundleID: "com.example.app", layer: -2147483601, title: nil)
          && !ScreenCaptureSource.isDesktopItem(bundleID: nil, layer: iconLayer, title: nil),
          "desktop widgets are left out with the icons, notifications and other apps' windows aren't")
    // Finder's icons (40, 41) and a widget (60) hidden: Finder's other window (42) and Notification Center's banners (61) stay.
    check(CaptureExclusion.hidingDesktopIcons(app, icons: [40, 41, 60], ownerWindows: [40, 41, 42, 60, 61])
          == CaptureExclusion.IconPlan(windows: [7], keptWindows: [42, 61]), "and both apps keep their other windows")

    // A06: when ScreenCaptureKit fails while "Hide desktop icons in screenshots" is on, never fall back to unfiltered `screencapture`.
    check(!ScreenCaptureManager.allowsUnfilteredFallback(requested: true, hidesDesktopIcons: true)
          && ScreenCaptureManager.allowsUnfilteredFallback(requested: true, hidesDesktopIcons: false)
          && !ScreenCaptureManager.allowsUnfilteredFallback(requested: false, hidesDesktopIcons: false),
          "unfiltered screencapture fallback is disallowed whenever desktop icons must stay hidden (A06)")
    if let screen = NSScreen.main ?? NSScreen.screens.first {
        let previousHide = AppSettings.shared.hidesDesktopIconsInScreenshots
        let previousForce = ScreenCaptureManager.forceScreenCaptureKitFailureForTesting
        let previousCLI = ScreenCaptureManager.cliFallbackForTesting
        defer {
            AppSettings.shared.hidesDesktopIconsInScreenshots = previousHide
            ScreenCaptureManager.forceScreenCaptureKitFailureForTesting = previousForce
            ScreenCaptureManager.cliFallbackForTesting = previousCLI
        }
        ScreenCaptureManager.forceScreenCaptureKitFailureForTesting = true
        var cliCalls = 0
        ScreenCaptureManager.cliFallbackForTesting = { _, _, done in
            cliCalls += 1
            done(testImage(width: 100, height: 100))
        }
        AppSettings.shared.hidesDesktopIconsInScreenshots = true
        var hiddenResult: Result<CGImage, ScreenCaptureFailure>?
        ScreenCaptureManager.shared.captureDisplay(screen, showsCursor: false) { hiddenResult = $0 }
        let deadline1 = Date(timeIntervalSinceNow: 3)
        while hiddenResult == nil && Date() < deadline1 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
        let blockedWhenHidden = {
            if case .failure(.unavailable)? = hiddenResult { return cliCalls == 0 }
            return false
        }()
        check(blockedWhenHidden, "forced ScreenCaptureKit failure with Hide Desktop Icons on fails closed without calling screencapture (A06)")

        AppSettings.shared.hidesDesktopIconsInScreenshots = false
        var shownResult: Result<CGImage, ScreenCaptureFailure>?
        ScreenCaptureManager.shared.captureDisplay(screen, showsCursor: false) { shownResult = $0 }
        let deadline2 = Date(timeIntervalSinceNow: 3)
        while shownResult == nil && Date() < deadline2 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
        let fallbackWhenOff = {
            if case .success? = shownResult { return cliCalls == 1 }
            // If an unrelated NeatShot test window happens to be on screen, unfilteredCaptureIsClean rejects it instead of calling CLI.
            if case .failure(.ownWindowsOnScreen)? = shownResult { return true }
            return false
        }()
        check(fallbackWhenOff, "with Hide Desktop Icons off, fallback path remains active when clean (A06)")
    }

    let added: [AppAction] = [.capturePreviousArea, .captureWithTimer, .openHistory, .editLastCapture]
    // Positions, not the last four: later actions are appended after them.
    check(Array(AppAction.allCases[11...14]) == added && AppAction.allCases.firstIndex(of: .restoreRecentlyClosed) == 10,
          "the new shortcuts come after the existing ones, so their hot key IDs keep their numbers")
    check(added.allSatisfy { $0.defaultShortcut == nil && !$0.showsOnHome && !$0.title.isEmpty && !$0.subtitle.isEmpty
                             && NSImage(systemSymbolName: $0.symbolName, accessibilityDescription: nil) != nil },
          "Previous Area, Self-Timer, History and Edit Last Capture are unset by default, with a name, line and symbol")
    check(AppAction.captureWithTimer.needsScreenRecording && !AppAction.openHistory.needsScreenRecording && !AppAction.editLastCapture.needsScreenRecording,
          "only the self-timer needs Screen Recording")
    check(settings.selfTimerDelay == 5, "the self-timer counts down 5 seconds by default")
    settings.defaults.set(7.0, forKey: "ENShot.SelfTimerDelay")
    check(settings.selfTimerDelay == 5, "a delay Settings doesn't offer reads as the default")

    let preferences = SettingsWindowController(settings: settings, hotKeys: HotKeyManager(settings: settings), store: TestEnv.store("flow-shortcuts"))
    preferences.select(.shortcuts)
    let content = preferences.window!.contentView!
    check(added.allSatisfy { content.descendant("settings.shortcutRow." + $0.rawValue) != nil }, "Settings › Shortcuts lists each new shortcut")
    preferences.select(.capture)
    let icons = content.descendant("settings.hideDesktopIcons", as: NSSwitch.self)
    icons?.performClick(nil)
    check(icons?.accessibilityLabel() == L("Hide desktop icons in screenshots") && settings.hidesDesktopIconsInScreenshots, "Settings hides desktop icons in screenshots")
    let timer = content.descendant("settings.selfTimerDelay", as: NSPopUpButton.self)
    check(timer?.itemTitles == [L("Delay %d s", 3), L("Delay %d s", 5), L("Delay %d s", 10)] && timer?.indexOfSelectedItem == 1, "Settings offers 3, 5 or 10 seconds")
    timer?.selectItem(at: 2)
    if let timer { _ = timer.target?.perform(timer.action, with: timer) }
    check(settings.selfTimerDelay == 10, "and keeps the choice")
    preferences.window?.close()

    // Edit Last Capture opens the newest capture; with none, it says so.
    func toast(_ message: String) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 5)
        func shown() -> Bool {
            NSApp.windows.contains { $0 is HUDPanel && $0.isVisible && $0.contentView?.allSubviews.contains { ($0 as? NSTextField)?.stringValue == message } == true }
        }
        while !shown() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return shown()
    }
    AppActions.editLastCapture(index: CaptureIndex.of(TestEnv.store("flow-empty")))
    check(toast(L("No captures yet")), "Edit Last Capture with no captures says so")
    Toast.hide()
    let store = TestEnv.store("flow-last")
    var older = try TestEnv.document(title: "Older capture")
    older.createdAt = Date(timeIntervalSinceNow: -600)
    let newest = try TestEnv.document(title: "Newest capture")
    try store.save(older)
    try store.save(newest)
    AppActions.editLastCapture(index: CaptureIndex.of(store))
    var editor: ProjectEditorController?
    let deadline = Date(timeIntervalSinceNow: 10)
    while editor == nil && Date() < deadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        editor = ProjectEditorController.showOpenEditor(newest.id)
    }
    check(editor != nil && ProjectEditorController.showOpenEditor(older.id) == nil, "Edit Last Capture opens the newest capture in the editor")
    editor?.window?.close()
}

private func runShareChecks() throws {
    let settings = flowSettings("share")
    settings.compressesImages = false
    settings.overlayAutoHide = 6
    let store = TestEnv.store("flow-share")
    let first = try TestEnv.document(title: "Shared first"), second = try TestEnv.document(title: "Shared second")
    let gone = try TestEnv.document(title: "Shared gone")
    for document in [first, second, gone] { try store.save(document) }
    try store.delete(gone.id)
    func pump(until condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !condition() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
        return condition()
    }

    // Named copies, as a drag delivers them: each in QuickDrag.folder/<capture>/<delivery>/.
    var shared: [URL]?
    Sharing.files(for: [second.id, gone.id, first.id], store: store, settings: settings) { shared = $0 }
    _ = pump { shared != nil }
    let owners = shared?.map { $0.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent }
    let source = store.fileURL(first.id)
    check(owners == [second.id.uuidString, first.id.uuidString] && shared?.allSatisfy { $0.path.hasPrefix(QuickDrag.folder.path) } == true
          && shared?.last?.lastPathComponent != source.lastPathComponent && shared?.last.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: source)),
          "sharing hands over named copies of the captures, in order, leaving out deleted ones")
    var empty: [URL]?
    Sharing.files(for: [gone.id], store: store, settings: settings) { empty = $0 }
    check(pump { empty != nil } && empty?.isEmpty == true, "a deleted capture has nothing to share")

    // The quick overlay: Copy Link and Share… in the More menu (with a configured share server). The popover holds the overlay and its keys until it closes.
    let previousShareClient = Sharing.client
    Sharing.client = ShareClient(server: URL(string: "https://share.neatshot.app")!, secrets: MemorySecrets())
    defer { Sharing.client = previousShareClient }
    let quickUI = QuickCapturePanel(store: store, settings: settings)
    quickUI.present(second, copied: false)
    quickUI.present(first, copied: false)
    quickUI.pointer = { NSPoint(x: -50_000, y: -50_000) }
    let menu = quickUI.menu(for: first.id)
    let finderIndex = menu.items.firstIndex { $0.title == L("Show in Finder") }
    let shareEntries = finderIndex.map { Array(menu.items.dropFirst($0 + 1).prefix(2)) } ?? []
    check(shareEntries.compactMap { $0.identifier?.rawValue } == ["share.link", "share.picker"] && shareEntries.map(\.title) == [L("Copy Link"), L("Share…")],
          "the overlay's More menu has Copy Link and Share… after Show in Finder (\(menu.items.map(\.title)))")
    check(!menu.items.contains { $0.identifier.map { ["share.menu", "share.icloud"].contains($0.rawValue) } == true } && menu.items.filter { $0.title == L("Share…") }.count == 1,
          "and no Share submenu or Save to iCloud Drive")
    var picked: (files: [URL], close: (NSSharingService?) -> Void)?
    var opened = 0
    Sharing.pickerForTesting = { files, close in opened += 1; picked = (files, close) }
    defer { Sharing.pickerForTesting = nil }
    if let more = shareEntries.last, let action = more.action { NSApp.sendAction(action, to: more.target, from: more) }
    check(pump { picked != nil } && picked?.files.count == 1 && picked?.files.first?.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == first.id.uuidString,
          "Share… opens the system popover with the capture's file")
    quickUI.setHoveredForTesting(true)
    check(quickUI.sharingIDForTesting == first.id && quickUI.takesKeyForTesting && quickUI.hoverKeysForTesting.isEmpty,
          "while the picker shows, the overlay takes clicks and keys and its hover keys are off")
    quickUI.setHoveredForTesting(false)
    check(!quickUI.countdownActiveForTesting && quickUI.itemIDsForTesting.count == 2, "and it doesn't hide meanwhile")
    quickUI.share(second.id)
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
    check(opened == 1, "a second Share… waits for the first picker to close")
    picked?.close(nil)
    check(quickUI.sharingIDForTesting == nil && !quickUI.takesKeyForTesting && quickUI.countdownActiveForTesting,
          "closing the picker gives the keys back and resumes the countdown")
    quickUI.share(second.id)
    check(pump { opened == 2 } && quickUI.sharingIDForTesting == second.id, "and the VoiceOver Share… opens it again")
    picked?.close(nil)
    check(quickUI.sharingIDForTesting == nil && !quickUI.takesKeyForTesting, "which closes the same way")
    quickUI.dismiss(first.id)
    quickUI.dismiss(second.id)

    // A pin's menu has the same Copy Link and Share…: the history capture it shows, or the pinned image.
    let pin = PinManager.shared.pin(image: NSImage(cgImage: first.baseCGImage!, size: first.logicalSize),
                                    screenRect: NSRect(x: -20_000, y: -20_000, width: 300, height: 200), documentID: first.id)
    let pinItems = pin.makeMenu().items
    let pinShare = pinItems.filter { $0.identifier?.rawValue.hasPrefix("share.") == true }
    check(pinShare.compactMap { $0.identifier?.rawValue } == ["share.link", "share.picker"]
            && pinItems.firstIndex { $0.identifier?.rawValue == "share.link" }.flatMap { pinItems.dropFirst($0 + 1).first } === pinShare.last,
          "a pin's menu offers Copy Link and Share…, side by side")
    picked = nil
    if let more = pinShare.last, let action = more.action { NSApp.sendAction(action, to: more.target, from: more) }
    check(pump { picked != nil } && picked?.files.first?.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == first.id.uuidString,
          "and shares the capture it shows")
    picked?.close(nil)
    pin.dismiss()
}

/// "Copied · 1200 × 750 · 78% smaller": what automatic compression saved joins the Copied notices in place.
private func runCopySavingChecks() throws {
    func pump(_ seconds: TimeInterval) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }
    func pump(until condition: () -> Bool, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !condition() && Date() < deadline { pump(0.01) }
        return condition()
    }
    let board = NSPasteboard.general
    func clipboardSize() -> Int { board.data(forType: .png)?.count ?? 0 }
    func smaller(_ before: Int, _ after: Int) -> String { L("%d%% smaller", Int(((1 - Double(after) / Double(before)) * 100).rounded())) }
    let document = try CaptureDocument(image: screenLikeImage(width: 1200, height: 750), logicalSize: NSSize(width: 600, height: 375), title: "Copy saving")
    let pixels = Format.pixels(document.exportPixelSize)
    let store = TestEnv.store("flow-copy-saving")
    let settings = flowSettings("copy-saving")
    settings.compressesImages = true
    func deliverCopy() -> (toast: Int, before: Int) {
        var delivered = false
        CaptureActions.deliver(document, store: store, settings: settings, then: .copy) { _ in delivered = true }
        _ = pump { delivered }
        return (Toast.generationForTesting, clipboardSize())
    }

    // Captures, copied as the overlay's Copy or After Capture does.
    let copy = deliverCopy()
    check(Toast.lastMessageForTesting == L("Copied") && Toast.detailForTesting == pixels, "the Copied toast shows at once with the size")
    check(pump { Toast.detailForTesting != pixels }, "and changes once the smaller PNG is on the clipboard")
    check(clipboardSize() < copy.before && Toast.detailForTesting == pixels + " · " + smaller(copy.before, clipboardSize()),
          "to say what it saved, as Copied · \(Toast.detailForTesting ?? "")")
    check(Toast.generationForTesting == copy.toast && Toast.isVisibleForTesting, "in place: the toast isn't shown a second time")
    Toast.hide()

    settings.compressesImages = false
    let plain = deliverCopy()
    pump(0.6)
    check(Toast.detailForTesting == pixels && clipboardSize() == plain.before, "with compression off, the toast only gives the size")
    Toast.hide()
    settings.compressesImages = true
    ImageCompressor.failsForTesting = true
    _ = deliverCopy()
    pump(0.6)
    ImageCompressor.failsForTesting = false
    check(Toast.detailForTesting == pixels, "a copy compression can't make smaller says nothing more")
    pump(1.9)
    check(!Toast.isVisibleForTesting, "and goes after the usual two seconds")
    Toast.hide()

    // A slow compression (lossless, a large capture): the toast waits for it instead of going first.
    ImageCompressor.onCompressForTesting = { _ in Thread.sleep(forTimeInterval: 2.6) }
    let slow = deliverCopy()
    pump(2.2)
    check(Toast.isVisibleForTesting && Toast.detailForTesting == pixels, "the Copied toast waits while the smaller PNG is made")
    check(pump { Toast.detailForTesting != pixels } && Toast.generationForTesting == slow.toast && Toast.isVisibleForTesting,
          "and shows the saving when it comes (\(Toast.detailForTesting ?? ""))")
    ImageCompressor.onCompressForTesting = nil
    pump(1.9)
    check(!Toast.isVisibleForTesting, "then goes")
    Toast.hide()

    // A newer toast, or something copied meanwhile, isn't changed.
    _ = deliverCopy()
    Toast.show(L("Saved"), detail: "Elsewhere.png", symbol: "square.and.arrow.down")
    pump(0.6)
    check(Toast.lastMessageForTesting == L("Saved") && Toast.detailForTesting == "Elsewhere.png", "a toast shown since keeps its own text")
    Toast.hide()
    _ = deliverCopy()
    board.clearContents()
    board.setString("newer", forType: .string)
    pump(0.6)
    check(Toast.detailForTesting == pixels && board.string(forType: .string) == "newer", "nor does a Copied toast once something else was copied")
    Toast.hide()

    // The quick overlay's card says it too, for a capture copied as it appears and for its Copy button.
    let shared = AppSettings.shared
    let wasOn = shared.compressesImages
    defer { shared.compressesImages = wasOn }
    shared.compressesImages = true
    try store.save(document)
    let quickUI = QuickCapturePanel(store: store, settings: settings)
    func meta() -> String? {
        quickUI.window?.contentView?.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue }.first { $0.hasPrefix(pixels) }
    }
    try CaptureActions.copy(document)
    let shown = clipboardSize()
    quickUI.present(document, copied: true)
    check(meta()?.contains("%") == false, "the card shows the size at first")
    check(pump { meta()?.contains(smaller(shown, clipboardSize())) == true && clipboardSize() < shown },
          "then what compression saved on the copy (\(meta() ?? "no meta"))")
    let menu = quickUI.menu(for: document.id)
    if let item = menu.items.first(where: { $0.title == L("Copy Image") }), let action = item.action {
        NSApp.sendAction(action, to: item.target, from: item)
    }
    check(pump { Toast.lastMessageForTesting == L("Copied") && Toast.detailForTesting?.hasPrefix(pixels + " · ") == true }
          && meta()?.contains(Toast.detailForTesting.map { String($0.dropFirst(pixels.count + 3)) } ?? "?") == true,
          "the card's Copy shows the saving in the toast and on the card")
    Toast.hide()
    quickUI.dismiss(document.id)
}

/// G15: the overlay's selection presets (free, ratios, exact sizes in points, custom sizes), as the drag, a click, Return
/// and the size list use them.
private func runSelectionPresetChecks() throws {
    // The presets and their keys.
    let all: [SelectionPreset] = [.free] + SelectionPreset.ratios.map { .ratio($0) } + SelectionPreset.sizes + [.size(width: 640, height: 360)]
    check(all.allSatisfy { SelectionPreset(key: $0.key) == $0 } && Set(all.map(\.key)).count == all.count, "every preset keeps its own key")
    check(["ratio.original", "ratio.free", "size.5x5", "size.1280", "size.axb", "fixed"].allSatisfy { SelectionPreset(key: $0) == nil },
          "keys for other ratios, tiny sizes or nothing at all are refused")
    check(SelectionPreset.ratios.map(\.title) == ["1:1", "4:3", "16:9", "9:16", "3:2"] && SelectionPreset.sizes.map(\.title)
          == ["1280 × 720", "1920 × 1080", "1200 × 630", "1080 × 1080"], "the ratios and sizes CleanShot offers, in that order")
    check(SelectionPreset.free.title == L("Freeform") && SelectionPreset.size(width: 1200, height: 630).purpose == L("Link preview"),
          "free is named as in the editor's crop, and 1200 × 630 says it's for link previews")
    check(abs(SelectionPreset.ratio(.wide).aspect! - 16.0 / 9) < 0.0001 && abs(SelectionPreset.ratio(.story).aspect! - 9.0 / 16) < 0.0001
          && SelectionPreset.free.aspect == nil, "a ratio is its width over its height")

    // Drags, clicks and reshaping, in a 1280 × 800 display.
    let bounds = NSRect(x: 0, y: 0, width: 1280, height: 800)
    func near(_ a: NSRect?, _ b: NSRect) -> Bool {
        a.map { [$0.minX - b.minX, $0.minY - b.minY, $0.width - b.width, $0.height - b.height].allSatisfy { abs($0) < 0.001 } } ?? false
    }
    check(SelectionPreset.free.dragRect(from: NSPoint(x: 100, y: 100), to: NSPoint(x: 400, y: 300), in: bounds) == NSRect(x: 100, y: 100, width: 300, height: 200),
          "a free drag selects the rectangle between its ends")
    let wide = SelectionPreset.ratio(.wide)
    check(near(wide.dragRect(from: NSPoint(x: 100, y: 100), to: NSPoint(x: 420, y: 140), in: bounds), NSRect(x: 100, y: 100, width: 320, height: 180)),
          "a 16:9 drag follows its longer side")
    let upLeft = wide.dragRect(from: NSPoint(x: 500, y: 500), to: NSPoint(x: 200, y: 480), in: bounds)
    check(near(upLeft, NSRect(x: 200, y: 331.25, width: 300, height: 168.75)), "and grows from its start in any direction")
    let story = SelectionPreset.ratio(.story).dragRect(from: NSPoint(x: 100, y: 700), to: NSPoint(x: 300, y: 790), in: bounds)
    check(near(story, NSRect(x: 100, y: 700, width: 56.25, height: 100)),
          "a ratio that would leave the display stops at its edge and keeps its shape")
    let exact = SelectionPreset.size(width: 400, height: 300)
    check(near(exact.dragRect(from: NSPoint(x: 100, y: 100), to: NSPoint(x: 495, y: 160), in: bounds), NSRect(x: 100, y: 100, width: 400, height: 300))
          && near(exact.dragRect(from: NSPoint(x: 100, y: 100), to: NSPoint(x: 440, y: 160), in: bounds), NSRect(x: 100, y: 100, width: 340, height: 255)),
          "an exact size snaps a drag that comes near it, and keeps its shape otherwise")
    check(exact.placedRect(at: NSPoint(x: 640, y: 400), in: bounds) == NSRect(x: 440, y: 250, width: 400, height: 300)
          && exact.placedRect(at: NSPoint(x: 10, y: 790), in: bounds) == NSRect(x: 0, y: 500, width: 400, height: 300)
          && wide.placedRect(at: .zero, in: bounds) == nil, "a click puts an exact size around itself, inside the display")
    check(SelectionPreset.size(width: 1920, height: 1080).placedRect(at: NSPoint(x: 640, y: 400), in: bounds) == NSRect(x: 0, y: 40, width: 1280, height: 720),
          "a size larger than the display shrinks to fit it with its shape")
    check(SelectionPreset.ratio(.square).applied(to: NSRect(x: 100, y: 250, width: 400, height: 100), in: bounds) == NSRect(x: 200, y: 200, width: 200, height: 200)
          && SelectionPreset.free.applied(to: NSRect(x: 1, y: 2, width: 3, height: 4), in: bounds) == NSRect(x: 1, y: 2, width: 3, height: 4),
          "a ratio reshapes a selection about its center with the same area; free leaves it")

    // Settings: remembered, with custom sizes most recent first.
    let settings = flowSettings("presets")
    check(settings.selectionPreset == .free && settings.customSelectionSizes.isEmpty, "selections are free by default")
    settings.defaults.set("ratio.nonsense", forKey: "ENShot.SelectionPreset")
    check(settings.selectionPreset == .free, "a stored preset that can't be read is free")
    settings.rememberSelectionSize(.size(width: 1280, height: 720))
    settings.rememberSelectionSize(.ratio(.wide))
    for width in [500, 600, 700, 800, 900, 1000, 1100] { settings.rememberSelectionSize(.size(width: width, height: 400)) }
    settings.rememberSelectionSize(.size(width: 800, height: 400))
    check(settings.customSelectionSizes.map(\.key) == ["size.800x400", "size.1100x400", "size.1000x400", "size.900x400", "size.700x400", "size.600x400"],
          "custom sizes: the last used first, six at most, never a built-in size or a ratio")
    settings.customSelectionSizes = []

    // The canvas: a ratio shapes the drag, and the choice is kept for the next overlay.
    settings.selectionPreset = wide
    let ratio = FlowCanvas(settings: settings)
    check(ratio.canvas.selectionPreset == wide && ratio.canvas.modeBar.sizeButton.isOn
          && ratio.canvas.modeBar.sizeButton.accessibilityLabel() == L("Selection Size: %@", "16:9"), "the overlay opens with the chosen shape")
    ratio.drag(NSPoint(x: 100, y: 100), NSPoint(x: 420, y: 140))
    check(ratio.canvas.selectionRect == NSRect(x: 100, y: 100, width: 320, height: 180), "a drag takes the chosen ratio")
    ratio.canvas.rightMouseDown(with: mouseEvent(.rightMouseDown, 10, 10, window: ratio.window))
    ratio.send(.leftMouseDown, NSPoint(x: 100, y: 100))
    ratio.send(.leftMouseDragged, NSPoint(x: 300, y: 160), modifiers: .shift)
    ratio.send(.leftMouseUp, NSPoint(x: 300, y: 160), modifiers: .shift)
    check(ratio.canvas.selectionRect.size == NSSize(width: 200, height: 200), "⇧ still squares the drag")
    ratio.close()
    let window = FlowCanvas(.window, settings: settings)
    check(window.canvas.modeBar.sizeButton.isHidden, "Size is only in area mode")
    window.close()
    let text = FlowCanvas(.text, settings: settings)
    text.drag(NSPoint(x: 100, y: 100), NSPoint(x: 400, y: 300))
    check(text.canvas.selectionRect.size == NSSize(width: 300, height: 200), "other modes' selections stay free")
    text.close()

    // An exact size follows the pointer; a click or Return puts it there.
    settings.selectionPreset = exact
    let placing = FlowCanvas(settings: settings)
    placing.send(.mouseMoved, NSPoint(x: 640, y: 400))
    check(!placing.canvas.sizeChipForTesting.isHidden && placing.canvas.sizeChipForTesting.content.detail == "800 × 600"
          && placing.canvas.windowChipForTesting.isHidden, "the exact size, in pixels, follows the pointer over a window instead of its highlight")
    placing.click(NSPoint(x: 640, y: 400))
    check(placing.canvas.isSelectionLocked && placing.canvas.selectionRect == NSRect(x: 440, y: 250, width: 400, height: 300),
          "a click puts the exact size there, instead of picking the window")
    check(placing.canvas.descendant("overlay.sizePreset", as: OverlayHUDButton.self)?.isHidden == false
          && placing.canvas.descendant("overlay.lockRatio", as: NSView.self)?.isHidden == false, "the size badge offers the size list beside the lock")
    try snapshotFlow(placing.canvas, rect: NSRect(x: 380, y: 520, width: 520, height: 120), name: "g15-size-badge")
    placing.canvas.rightMouseDown(with: mouseEvent(.rightMouseDown, 10, 10, window: placing.window))
    placing.drag(NSPoint(x: 100, y: 100), NSPoint(x: 495, y: 160))
    check(placing.canvas.selectionRect == NSRect(x: 100, y: 100, width: 400, height: 300), "a drag near the exact size snaps to it")
    placing.canvas.rightMouseDown(with: mouseEvent(.rightMouseDown, 10, 10, window: placing.window))
    placing.send(.mouseMoved, NSPoint(x: 300, y: 300))
    placing.canvas.keyDown(with: keyEvent("\r", code: 36, window: placing.window))
    check(placing.delegate.completedCount == 1 && placing.delegate.lastSelection?.logicalSize == NSSize(width: 400, height: 300)
          && placing.delegate.lastSelection?.image.width == 800, "Return captures the exact size under the pointer")
    placing.close()
    settings.captureOnRelease = true
    let instant = FlowCanvas(settings: settings)
    instant.click(NSPoint(x: 640, y: 400))
    check(instant.delegate.completedCount == 1 && instant.delegate.lastSelection?.logicalSize == NSSize(width: 400, height: 300),
          "with capture on release, a click captures the exact size at once")
    instant.close()
    settings.captureOnRelease = false

    // The size list, from the mode bar: ratios, sizes with their pixels on this 2x display, custom sizes and fields.
    settings.selectionPreset = .free
    let listing = FlowCanvas(settings: settings)
    check(!listing.canvas.modeBar.sizeButton.isOn && listing.canvas.modeBar.sizeButton.accessibilityLabel() == L("Selection Size"),
          "Size is off while selections are free")
    listing.canvas.modeBar.sizeButton.performClick(nil)
    guard let menu = listing.canvas.descendant("overlay.sizeMenu", as: OverlaySizeMenu.self) else { check(false, "Size opens the size list"); return }
    func row(_ key: String) -> OverlayMenuRow? { menu.descendant("overlay.size." + key, as: OverlayMenuRow.self) }
    check(row("free")?.isOn == true && SelectionPreset.ratios.allSatisfy { menu.descendant("overlay.size.ratio.\($0)", as: OverlayHUDButton.self) != nil }
          && SelectionPreset.sizes.allSatisfy { row($0.key) != nil }, "the list has Freeform, the five ratios and the four sizes")
    check(row("size.1280x720")?.note == "2560 × 1440 px" && row("size.1200x630")?.note == L("Link preview") + " · 2400 × 1260 px"
          && row("size.1280x720")?.accessibilityLabel() == "1280 × 720, 2560 × 1440 px", "on a Retina display each size also gives its pixels")
    check(menu.frame.maxY <= listing.canvas.modeBar.frame.minY && listing.canvas.bounds.contains(menu.frame), "the list opens under the mode bar")
    try snapshotFlow(listing.canvas, rect: menu.frame.insetBy(dx: -16, dy: -16).union(listing.canvas.modeBar.frame), name: "g15-size-menu")
    menu.descendant("overlay.size.ratio.square", as: OverlayHUDButton.self)?.performClick(nil)
    check(listing.canvas.descendant("overlay.sizeMenu") == nil && listing.canvas.selectionPreset == .ratio(.square) && settings.selectionPreset == .ratio(.square)
          && listing.canvas.modeBar.sizeButton.isOn, "choosing a ratio closes the list and keeps it for the next selections")

    // Typed sizes: applied, kept among the custom sizes, and removable.
    listing.canvas.modeBar.sizeButton.performClick(nil)
    var typing = listing.canvas.descendant("overlay.sizeMenu", as: OverlaySizeMenu.self)
    typing?.widthField.stringValue = "5"
    typing?.applyFields()
    check(listing.canvas.selectionPreset == .ratio(.square) && listing.canvas.descendant("overlay.sizeMenu") != nil, "a size too small is refused")
    typing?.widthField.stringValue = "640"
    typing?.heightField.stringValue = "360"
    typing?.descendant("overlay.size.apply", as: NSButton.self)?.performClick(nil)
    check(listing.canvas.selectionPreset == .size(width: 640, height: 360) && settings.customSelectionSizes == [.size(width: 640, height: 360)],
          "a typed size is applied and kept as a custom size")
    listing.canvas.modeBar.sizeButton.performClick(nil)
    typing = listing.canvas.descendant("overlay.sizeMenu", as: OverlaySizeMenu.self)
    check(typing?.descendant("overlay.size.size.640x360", as: OverlayMenuRow.self)?.isOn == true && typing?.widthField.stringValue == "640",
          "the list shows the custom size, chosen, and the fields start with it")
    typing?.descendant("overlay.size.remove.size.640x360", as: NSButton.self)?.performClick(nil)
    let reopened = listing.canvas.descendant("overlay.sizeMenu", as: OverlaySizeMenu.self)
    check(settings.customSelectionSizes.isEmpty && reopened != nil && reopened?.descendant("overlay.size.size.640x360") == nil,
          "removing a custom size takes it out of the list, which stays open")
    listing.canvas.keyDown(with: keyEvent("\u{1b}", code: 53, window: listing.window))
    check(listing.canvas.descendant("overlay.sizeMenu") == nil && listing.delegate.cancelCount == 0, "Esc closes the list, not the overlay")
    listing.close()

    // On a held selection, the badge's list reshapes it about its center.
    settings.selectionPreset = .free
    let reshaping = FlowCanvas(settings: settings)
    reshaping.drag(NSPoint(x: 100, y: 250), NSPoint(x: 500, y: 350))
    reshaping.canvas.descendant("overlay.sizePreset", as: NSButton.self)?.performClick(nil)
    let badgeMenu = reshaping.canvas.descendant("overlay.sizeMenu", as: OverlaySizeMenu.self)
    check(badgeMenu?.widthField.stringValue == "400" && badgeMenu?.heightField.stringValue == "100", "the badge's list starts with the selection's size")
    badgeMenu?.descendant("overlay.size.ratio.square", as: NSButton.self)?.performClick(nil)
    check(reshaping.canvas.selectionRect == NSRect(x: 200, y: 200, width: 200, height: 200), "a ratio reshapes the held selection about its center")
    // Resizing keeps the chosen shape.
    reshaping.send(.leftMouseDown, NSPoint(x: 400, y: 400))
    reshaping.send(.leftMouseDragged, NSPoint(x: 500, y: 420))
    reshaping.send(.leftMouseUp, NSPoint(x: 500, y: 420))
    check(reshaping.canvas.selectionRect.width == reshaping.canvas.selectionRect.height && reshaping.canvas.selectionRect.width == 300,
          "resizing a shaped selection keeps its shape")
    reshaping.canvas.chooseSelectionPreset(.size(width: 1920, height: 1080))
    check(reshaping.canvas.selectionRect == NSRect(x: 0, y: 0, width: 1280, height: 720), "an exact size too large for the display fits it")
    reshaping.close()

    // Every language's mode bar, with Last Area and Size, still fits a 1280-point display.
    settings.selectionPreset = .free
    for code in ["en", "ja", "zh-Hans", "zh-Hant"] {
        withLanguage(code) {
            settings.lastCaptureArea = NSRect(x: -20_000 + 100, y: -20_000 + 100, width: 300, height: 200)
            let wide = FlowCanvas(settings: settings)
            let bar = wide.canvas.modeBar
            let lastArea = bar.descendant("overlay.lastArea", as: OverlayHUDButton.self)
            check(!bar.sizeButton.isHidden && lastArea?.isHidden == false && bar.frame.width <= 1280 - 32 && bar.frame.minX >= 16,
                  "the \(code) mode bar with Last Area and Size fits a 1280-point display (\(bar.frame.width) pt)")
            let clipped = bar.subviews.compactMap { $0 as? OverlayHUDButton }.filter { !$0.isHidden && $0.frame.width + 0.5 < $0.intrinsicContentSize.width }
            check(clipped.isEmpty && lastArea?.accessibilityLabel() == L("Select the area you captured last"),
                  "a \(code) option short of room shows its icon, still named for VoiceOver")
            wide.canvas.setFrameSize(NSSize(width: 2000, height: 800))
            check(lastArea?.showsText == true && bar.descendant("overlay.cursor", as: OverlayHUDButton.self)?.showsText == true,
                  "on a wider \(code) display every option shows its text")
            wide.canvas.setFrameSize(FlowCanvas.size)
            settings.customSelectionSizes = [.size(width: 1440, height: 900)]
            bar.sizeButton.performClick(nil)
            let menu = wide.canvas.descendant("overlay.sizeMenu", as: OverlaySizeMenu.self)
            let rows = menu?.subviews.compactMap { $0 as? OverlayMenuRow } ?? []
            check(rows.count == 6 && rows.allSatisfy(\.noteFitsForTesting) && menu.map { wide.canvas.bounds.contains($0.frame) } == true,
                  "every \(code) size row keeps its title clear of its pixels (\(menu?.frame.width ?? 0) pt wide)")
            if code == "ja" { try? snapshotFlow(wide.canvas, rect: (menu?.frame ?? .zero).insetBy(dx: -12, dy: -12), name: "g15-size-menu-ja") }
            settings.customSelectionSizes = []
            wide.close()
        }
    }
}

/// Writes part of a capture canvas to build/tests for review.
private func snapshotFlow(_ view: NSView, rect: NSRect, name: String) throws {
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    guard let bitmap = renderedTestBitmap(of: view, rect: rect.integral.intersection(view.bounds)) else { check(false, "\(name) renders"); return }
    try bitmap.representation(using: .png, properties: [:])!.write(to: TestEnv.output.appendingPathComponent(name + ".png"))
}

/// G27: History from the keyboard. Arrows move the selection, Space shows it in Quick Look (which follows the selection),
/// Return opens it, ⌘C copies it and ⌘⌫ deletes it after asking.
private func runHistoryKeyboardChecks() throws {
    let settings = flowSettings("history-keys")
    let store = TestEnv.store("flow-history-keys")
    var documents: [CaptureDocument] = []
    for index in 0..<3 {
        var document = try TestEnv.document(title: "Keys \(index)", annotations: [])
        document.createdAt = Date(timeIntervalSinceNow: Double(-index * 60))
        try store.save(document)
        documents.append(document)
    }
    let main = MainWindowController(store: store, settings: settings, hotKeys: HotKeyManager(settings: settings),
                                    tutorialsDirectory: TestEnv.temporary.appendingPathComponent("flow-history-guides", isDirectory: true))
    defer { main.window?.close() }
    waitForHistory(main.index)
    main.select(.library)
    let library = main.library
    library.setViewMode(.grid)
    main.window?.contentView?.layoutSubtreeIfNeeded()
    library.collectionView.layoutSubtreeIfNeeded()
    guard let window = main.window, library.visibleEntries.count == 3 else { check(false, "History lists the three captures"); return }
    let order = library.visibleEntries.map(\.id)
    func key(_ code: UInt16, _ chars: String, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent { keyEvent(chars, code: code, window: window, modifiers: modifiers) }
    let right = key(124, String(Character(UnicodeScalar(NSRightArrowFunctionKey)!)), [.function, .numericPad])
    let left = key(123, String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)), [.function, .numericPad])

    // Arrows.
    library.setSelection([order[0]])
    window.makeFirstResponder(library.collectionView)
    library.collectionView.keyDown(with: right)
    check(library.selectedIDs == [order[1]], "→ in the grid selects the next capture")
    library.collectionView.keyDown(with: left)
    check(library.selectedIDs == [order[0]], "← selects the one before")

    // Space: Quick Look on the selection, following it.
    library.collectionView.keyDown(with: key(49, " "))
    pumpFlow(0.3)
    let panel = QLPreviewPanel.shared()!
    let item = library.previewPanel(panel, previewItemAt: 0)
    check(library.isShowingQuickLook && library.numberOfPreviewItems(in: panel) == 1 && item?.previewItemURL == store.fileURL(order[0])
          && item?.previewItemTitle == store.entry(order[0])?.title, "Space shows the selected capture in Quick Look, under its title")
    if (panel.currentController as AnyObject?) !== library {
        print("NOTE: Quick Look didn't take History as its controller in the test process; left to the runtime check")
    }
    check(library.previewPanel(panel, handle: right) && library.selectedIDs == [order[1]]
          && library.previewPanel(panel, previewItemAt: 0)?.previewItemURL == store.fileURL(order[1]),
          "while Quick Look shows, → moves History's selection and Quick Look shows the next capture")
    check(!library.previewPanel(panel, handle: key(0, "a")), "other keys stay Quick Look's")
    library.setSelection(Set(order))
    check(library.numberOfPreviewItems(in: panel) == 3, "several selected captures show together")
    // Quick Look fades out before it reports itself hidden.
    let closed = library.previewPanel(panel, handle: key(49, " "))
    check(closed && waitFlow(2) { !panel.isVisible }, "Space closes Quick Look again")
    if library.isShowingQuickLook {
        print("NOTE: Quick Look closed without handing control back in the test process (no key window here)")
        library.endPreviewPanelControl(panel)
    }
    check(!library.isShowingQuickLook && library.numberOfPreviewItems(in: panel) == 0, "once closed, Quick Look has nothing of History's")
    library.deselectAllCaptures()
    library.collectionView.keyDown(with: key(49, " "))
    check(!library.isShowingQuickLook, "with nothing selected, Space shows nothing")
    if let cell = library.collectionView.item(at: IndexPath(item: 1, section: 0)) as? LibraryItem, let id = cell.entryID,
       let action = cell.view.accessibilityCustomActions()?.first(where: { $0.name == L("Quick Look") }) {
        _ = action.handler?()
        check(library.isShowingQuickLook && library.selectedIDs == [id], "VoiceOver's Quick Look action selects the capture and shows it")
        panel.orderOut(nil)
        pumpFlow(0.2)
        if library.isShowingQuickLook { library.endPreviewPanelControl(panel) }
    } else {
        check(false, "VoiceOver offers Quick Look on a capture")
    }

    // Return opens the selection.
    library.setSelection([order[2]])
    let open = library.collectionView.onOpen
    var opened = 0
    library.collectionView.onOpen = { opened += 1 }
    library.collectionView.keyDown(with: key(36, "\r"))
    library.collectionView.onOpen = open
    check(opened == 1, "Return opens the selected capture in the editor")

    // ⌘C: Edit › Copy reaches History and copies the selected capture.
    var responder: NSResponder? = library.collectionView
    while let next = responder, !next.responds(to: #selector(NSText.copy(_:))) { responder = next.nextResponder }
    check(responder === library, "⌘C in the grid reaches History's Copy")
    let copyItem = NSMenuItem(title: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    check(library.validateMenuItem(copyItem), "Copy is on while a capture is selected")
    let board = NSPasteboard.general
    board.clearContents()
    board.setString("marker", forType: .string)
    NSApp.sendAction(#selector(NSText.copy(_:)), to: library, from: copyItem)
    // The copy may be recompressed: the same pixels' size is enough here.
    func pixels(_ data: Data?) -> NSSize? { data.flatMap(NSBitmapImageRep.init(data:)).map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) } }
    let expected = pixels(try Data(contentsOf: store.fileURL(order[2])))
    check(waitFlow { expected != nil && pixels(board.data(forType: .png)) == expected }, "⌘C copies the selected capture's image")
    library.deselectAllCaptures()
    check(!library.validateMenuItem(copyItem), "Copy is off with nothing selected")

    // ⌘⌫ asks first; only a yes deletes.
    library.setSelection([order[2]])
    var asked = 0, answer = false
    library.confirmDeletion = { _, _ in asked += 1; return answer }
    library.collectionView.keyDown(with: key(51, "\u{7f}", .command))
    check(asked == 1 && store.entry(order[2]) != nil, "⌘⌫ asks before deleting, and No keeps the capture")
    answer = true
    library.collectionView.keyDown(with: key(51, "\u{7f}", .command))
    check(asked == 2 && store.entry(order[2]) == nil, "and Delete removes it")

    // The list: Space and arrows as well.
    waitForHistory(main.index)
    library.reload()
    library.setViewMode(.list)
    main.window?.contentView?.layoutSubtreeIfNeeded()
    let remaining = library.visibleEntries.map(\.id)
    library.setSelection([remaining[0]])
    window.makeFirstResponder(library.tableView)
    library.tableView.keyDown(with: key(125, String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), [.function, .numericPad]))
    check(library.selectedIDs == [remaining[1]], "↓ in the list selects the next capture")
    library.tableView.keyDown(with: key(49, " "))
    check(library.isShowingQuickLook && library.numberOfPreviewItems(in: panel) == 1
          && library.previewPanel(panel, previewItemAt: 0)?.previewItemURL == store.fileURL(remaining[1]), "Space in the list shows Quick Look too")
    panel.orderOut(nil)
    pumpFlow(0.2)
    if library.isShowingQuickLook { library.endPreviewPanelControl(panel) }
    library.setViewMode(.grid)
}

/// G22 in the overlay: ⇧ keeps an annotation's move on one axis, and ⌥-drag moves a copy, which a click alone doesn't make.
private func runOverlayMoveChecks() {
    let settings = flowSettings("moves")
    let flow = FlowCanvas(settings: settings)
    defer { flow.close() }
    let canvas = flow.canvas
    flow.drag(NSPoint(x: 100, y: 100), NSPoint(x: 900, y: 700))
    canvas.toolbar.selectTool(.rectangle)
    flow.drag(NSPoint(x: 300, y: 300), NSPoint(x: 400, y: 380))
    canvas.toolbar.selectTool(nil)
    guard let drawn = canvas.annotations.first, canvas.annotations.count == 1 else { check(false, "a rectangle is drawn to move"); return }
    let edge = NSPoint(x: 300, y: 340)

    // ⇧: the larger part of the move only.
    flow.send(.leftMouseDown, edge)
    flow.send(.leftMouseDragged, NSPoint(x: 360, y: 355), modifiers: .shift)
    flow.send(.leftMouseUp, NSPoint(x: 360, y: 355), modifiers: .shift)
    let moved = canvas.annotations[0]
    check(moved.id == drawn.id && moved.startPoint == NSPoint(x: 360, y: 300) && moved.endPoint == NSPoint(x: 460, y: 380),
          "⇧ keeps an annotation's move on one axis")
    canvas.undo()
    check(canvas.annotations.first?.startPoint == drawn.startPoint, "and one undo puts it back")

    // ⌥-drag: a copy moves, the annotation stays.
    flow.send(.leftMouseDown, edge, modifiers: .option)
    flow.send(.leftMouseDragged, NSPoint(x: 340, y: 300), modifiers: .option)
    flow.send(.leftMouseUp, NSPoint(x: 340, y: 300), modifiers: .option)
    let copy = canvas.annotations.last
    check(canvas.annotations.count == 2 && canvas.annotations[0].id == drawn.id && canvas.annotations[0].startPoint == drawn.startPoint
          && copy?.id != drawn.id && copy?.tool == .rectangle && copy?.startPoint == NSPoint(x: 340, y: 260) && canvas.selectedAnnotationID == copy?.id,
          "⌥-drag moves a copy of the annotation, chosen, and leaves the annotation where it was")
    canvas.undo()
    check(canvas.annotations.count == 1 && canvas.annotations[0].id == drawn.id, "one undo takes the copy away")
    flow.send(.leftMouseDown, edge, modifiers: .option)
    flow.send(.leftMouseUp, edge, modifiers: .option)
    check(canvas.annotations.count == 1 && canvas.selectedAnnotationID == drawn.id, "⌥-click without a drag makes no copy")
}

/// Hide All Pins and back (the shortcut, the menu bar, a pin's menu and links), and a middle click closing a pin.
private func runPinVisibilityChecks() {
    let manager = PinManager.shared
    manager.closeAll()
    defer { manager.closeAll() }
    let action = AppAction.togglePins
    check(action.defaultShortcut == nil && !action.showsOnHome && !action.needsScreenRecording && !action.title.isEmpty && !action.subtitle.isEmpty
          && NSImage(systemSymbolName: action.symbolName, accessibilityDescription: nil) != nil
          && AppAction.allCases.firstIndex(of: action)! > AppAction.allCases.firstIndex(of: .editLastCapture)!,
          "Hide or Show All Pins comes after the other shortcuts, unset by default, with a name, line and symbol")
    let settings = flowSettings("pins")
    let preferences = SettingsWindowController(settings: settings, hotKeys: HotKeyManager(settings: settings), store: TestEnv.store("flow-pins"))
    preferences.select(.shortcuts)
    check(preferences.window?.contentView?.descendant("settings.shortcutRow.togglePins") != nil, "Settings › Shortcuts lists Hide or Show All Pins")
    preferences.window?.close()

    let toasts = Toast.generationForTesting
    manager.toggleHidden()
    check(!manager.pinsHidden && Toast.generationForTesting > toasts && Toast.lastMessageForTesting == L("Nothing is pinned"),
          "with nothing pinned, the shortcut says so")
    let image = NSImage(cgImage: testImage(width: 240, height: 160), size: NSSize(width: 120, height: 80))
    let first = manager.pin(image: image, screenRect: NSRect(x: -20_000, y: -20_000, width: 120, height: 80))
    let second = manager.pin(image: image, screenRect: NSRect(x: -19_800, y: -20_000, width: 120, height: 80))
    first.opacity = 0.6
    first.setZoom(1.5)
    second.isLocked = true
    let frame = first.window?.frame
    func visible() -> [Bool] { [first, second].map { $0.window?.isVisible == true } }
    func menuBarItem() -> NSMenuItem? {
        let menu = NSMenu()
        StatusBarController.shared.menuNeedsUpdate(menu)
        defer { StatusBarController.shared.menuDidClose(menu) }
        return menu.items.first { $0.accessibilityIdentifier() == "menu.togglePins" }
    }
    func choose(_ item: NSMenuItem?) { if let item, let selector = item.action { NSApp.sendAction(selector, to: item.target, from: item) } }
    check(manager.watchesLockedPinsForTesting && menuBarItem()?.title == L("Hide All Pins"), "the menu bar offers Hide All Pins while pins show")

    manager.toggleHidden()
    check(manager.pinsHidden && visible() == [false, false] && first.isHidden && second.isHidden && Toast.lastMessageForTesting == L("Pins hidden")
          && Toast.detailForTesting == L("Show All Pins in the menu bar brings them back."),
          "the shortcut hides every pin and says how to bring them back")
    check(!manager.watchesLockedPinsForTesting && !first.toolbarVisibleForTesting && !second.lockHintVisibleForTesting,
          "hidden pins show no toolbar or unlock chip, and nothing watches the pointer for them")
    let showItem = menuBarItem()
    check(showItem?.title == L("Show All Pins (%d)", 2), "the menu bar then offers Show All Pins with their count")
    choose(showItem)
    check(!manager.pinsHidden && visible() == [true, true] && first.window?.frame == frame && abs((first.window?.alphaValue ?? 0) - 0.6) < 0.01
          && first.zoomScale == 1.5 && second.isLocked && second.window?.ignoresMouseEvents == true && manager.watchesLockedPinsForTesting,
          "Show All Pins brings them back where they were, at their zoom and opacity, still locked")

    // A pin's own menu hides them all; pinning another or showing one from the Pins page brings them back.
    choose(first.makeMenu().items.first { $0.identifier?.rawValue == "pin.menu.hideAll" })
    check(manager.pinsHidden && visible() == [false, false], "a pin's menu hides all pins")
    let third = manager.pin(image: image, screenRect: NSRect(x: -19_600, y: -20_000, width: 120, height: 80))
    check(!manager.pinsHidden && visible() == [true, true] && third.window?.isVisible == true, "pinning another capture brings the hidden pins back")
    manager.setHidden(true)
    second.reveal()
    check(!manager.pinsHidden && visible() == [true, true] && third.window?.isVisible == true, "showing a pin from the Pins page brings them all back")
    manager.setHidden(true)
    manager.closeAll()
    check(manager.controllers.isEmpty && !manager.pinsHidden, "closing the hidden pins leaves nothing hidden")

    // Links: hiding runs at once; showing hidden pins asks first, as other links that put something on screen do.
    func request(_ link: String) -> AppActions.AutomationRequest? { AppActions.AutomationRequest(URL(string: link)!) }
    check(request("neatshot://toggle-pins")?.action == .togglePins && request("neatshot://hide-pins")?.action == .hidePins
          && request("enshot://show-pins")?.action == .showPins && request("neatshot://hide-pins?all=1") == nil,
          "neatshot://toggle-pins, hide-pins and show-pins are understood")
    let linked = manager.pin(image: image, screenRect: NSRect(x: -20_000, y: -20_000, width: 120, height: 80))
    check(request("neatshot://hide-pins")?.confirmation == nil && request("neatshot://toggle-pins")?.confirmation == nil
          && request("neatshot://show-pins")?.confirmation == nil, "hiding pins by link doesn't ask, nor does showing pins that aren't hidden")
    settings.allowURLAutomation = true
    check(AppActions.handle(URL(string: "neatshot://hide-pins")!, settings: settings) && manager.pinsHidden && linked.window?.isVisible == false,
          "neatshot://hide-pins hides them at once")
    check(request("neatshot://toggle-pins")?.confirmation != nil && request("neatshot://show-pins")?.confirmation?.title == L("Show your hidden pins?")
          && request("neatshot://hide-pins")?.confirmation == nil, "bringing hidden pins back by link asks first")
    NoticeCenter.shared.dismissAll()
    check(AppActions.handle(URL(string: "neatshot://show-pins")!, settings: settings) && manager.pinsHidden
          && NoticeCenter.shared.lastNoticeForTesting?.key == "automation.confirm", "and waits for the answer")
    NoticeCenter.shared.dismissAll()
    manager.showAll()

    // A middle click: pressed and released over the pin closes it; released elsewhere, it stays.
    RecordingMotion.reduceMotionForTesting = true
    defer { RecordingMotion.reduceMotionForTesting = nil }
    guard let window = linked.window, let view = window.contentView else { check(false, "a pin to middle-click"); return }
    func middle(_ type: NSEvent.EventType, _ point: NSPoint) {
        let made = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        guard let cg = made?.cgEvent else { return }
        cg.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        guard let event = NSEvent(cgEvent: cg) else { return }
        if type == .otherMouseDown { view.otherMouseDown(with: event) } else { view.otherMouseUp(with: event) }
    }
    middle(.otherMouseDown, NSPoint(x: 60, y: 40))
    middle(.otherMouseUp, NSPoint(x: 400, y: 40))
    check(manager.controllers.contains { $0 === linked }, "a middle click released off the pin leaves it")
    middle(.otherMouseDown, NSPoint(x: 60, y: 40))
    middle(.otherMouseUp, NSPoint(x: 62, y: 41))
    check(waitFlow { !manager.controllers.contains { $0 === linked } }, "a middle click closes a pin")
}

/// G19: a card swiped sideways closes (two fingers on a trackpad, with a flick's momentum), the top corners, and the
/// compact size.
private func runQuickOverlaySwipeChecks() throws {
    let store = TestEnv.store("flow-swipe")
    let settings = flowSettings("swipe")
    settings.overlayAutoHide = 0
    settings.compressesImages = false
    var documents: [CaptureDocument] = []
    for index in 1...3 {
        let document = try TestEnv.document(title: "Swipe \(index)")
        try store.save(document)
        documents.append(document)
    }
    let quickUI = QuickCapturePanel(store: store, settings: settings)
    var clock: TimeInterval = 1_000
    quickUI.now = { clock }
    RecordingMotion.reduceMotionForTesting = false
    defer { RecordingMotion.reduceMotionForTesting = nil; quickUI.hide() }
    for document in documents { quickUI.present(document, copied: false) }
    let ids = documents.map(\.id)
    check(quickUI.cardFrameForTesting.minY == 16 && quickUI.headerFrameForTesting.map { $0.maxY == (quickUI.window?.frame.height ?? 0) - 16 } == true,
          "at a bottom corner the card is at the bottom of the stack and the header on top")

    // A two-finger scroll as a trackpad sends it: phase 1 began, 2 changed, 4 ended; momentum 1, 2, 3. Without natural
    // scrolling a finger moving right scrolls left, so `fingers` is the delta reversed.
    func scroll(_ phase: Int64, fingers: CGFloat = 0, dy: CGFloat = 0, momentum: Int64 = 0, precise: Bool = true, at point: NSPoint) -> Bool {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(-fingers), wheel3: 0)!
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        return quickUI.scrollForTesting(NSEvent(cgEvent: event)!, at: point)
    }
    func swipe(_ moves: [CGFloat], every seconds: TimeInterval, at point: NSPoint) {
        _ = scroll(1, fingers: moves[0], at: point)
        for move in moves.dropFirst() { clock += seconds; _ = scroll(2, fingers: move, at: point) }
        clock += seconds
        _ = scroll(4, at: point)
    }
    func center(_ rect: NSRect) -> NSPoint { NSPoint(x: rect.midX, y: rect.midY) }
    var card = center(quickUI.cardFrameForTesting)

    check(scroll(1, fingers: 4, at: card) && quickUI.swipeOffsetForTesting == nil, "a few points don't yet make a swipe")
    clock += 0.2
    check(scroll(2, fingers: 20, at: card) && quickUI.swipeOffsetForTesting == 24 && quickUI.cardFrameForTesting.minX == 40
          && quickUI.previewFrameForTesting.minX == 40 && quickUI.swipedAlphaForTesting < 1,
          "a sideways swipe on the card moves it with the fingers toward the screen edge, fading")
    clock += 0.3
    _ = scroll(2, fingers: 16, at: card)
    clock += 0.3
    check(scroll(4, at: card) && quickUI.swipeOffsetForTesting == nil, "letting go ends the swipe")
    check(waitFlow { quickUI.cardFrameForTesting.minX == 16 && quickUI.swipedAlphaForTesting == 1 } && quickUI.itemIDsForTesting.count == 3,
          "a slow, short swipe springs the card back")
    _ = scroll(1, fingers: -20, at: card)
    _ = scroll(2, fingers: -20, at: card)
    check(quickUI.swipeOffsetForTesting == -10, "away from the edge the card moves a quarter as far")
    _ = scroll(4, at: card)
    check(waitFlow { quickUI.cardFrameForTesting.minX == 16 } && quickUI.itemIDsForTesting.count == 3, "and comes back")

    swipe([30, 50, 50], every: 0.3, at: card)
    check(waitFlow { quickUI.itemIDsForTesting == [ids[1], ids[0]] } && quickUI.canRestore,
          "a swipe past a third of the card closes it, and it can be restored")
    check(quickUI.cardFrameForTesting.minX == 16 && quickUI.swipedAlphaForTesting == 1, "the next card takes its place")

    // A flick: short but fast. Its momentum is spent on it, not on another swipe.
    guard let rowFrame = quickUI.rowFramesForTesting[ids[0]] else { check(false, "a row to flick"); return }
    swipe([4, 10, 30], every: 0.01, at: center(rowFrame))
    check(scroll(0, fingers: 40, momentum: 1, at: center(rowFrame)) && scroll(0, fingers: 30, momentum: 2, at: center(rowFrame))
          && scroll(0, momentum: 3, at: center(rowFrame)), "the momentum after a flick is the swipe's")
    check(!scroll(0, fingers: 30, momentum: 2, at: center(rowFrame)), "momentum after that is left alone")
    check(waitFlow { quickUI.itemIDsForTesting == [ids[1]] }, "a flick closes a row too")
    check(quickUI.restoreRecentlyClosed() && quickUI.itemIDsForTesting == [ids[0], ids[1]], "Restore Recently Closed brings the flicked capture back")

    // Up and down, a mouse wheel, and away from the cards: nothing moves.
    card = center(quickUI.cardFrameForTesting)
    _ = scroll(1, dy: 4, at: card)
    check(!scroll(2, dy: 10, at: card) && !scroll(2, fingers: 60, at: card) && quickUI.swipeOffsetForTesting == nil,
          "scrolling up or down over a card doesn't swipe it")
    _ = scroll(4, at: card)
    check(!scroll(1, fingers: 60, precise: false, at: card) && !scroll(0, fingers: 60, precise: false, at: card), "a mouse wheel doesn't swipe")
    _ = scroll(1, fingers: 4, at: NSPoint(x: 2, y: 2))
    check(!scroll(2, fingers: 60, at: NSPoint(x: 2, y: 2)) && quickUI.swipeOffsetForTesting == nil, "nor does a swipe beside the cards")
    _ = scroll(4, at: NSPoint(x: 2, y: 2))

    // Top corners: the card nearest the corner, the header at the bottom; at a left corner the swipe goes left.
    settings.overlayCorner = .topRight
    pumpFlow(0.05)
    let visible = quickUI.window?.screen?.visibleFrame ?? .zero
    let height = quickUI.window?.frame.height ?? 0
    check(abs((quickUI.window?.frame.maxY ?? 0) - (visible.maxY - 4)) < 0.5 && abs((quickUI.window?.frame.maxX ?? 0) - (visible.maxX - 4)) < 0.5
          && quickUI.cardFrameForTesting.maxY == height - 16 && quickUI.headerFrameForTesting?.minY == 16,
          "at the top right the stack hangs from the corner, card on top and header at the bottom")
    check(quickUI.rowFramesForTesting[ids[1]].map { $0.maxY <= quickUI.cardFrameForTesting.minY - 8 && $0.minY >= 16 + 30 + 8 } == true,
          "with the rows between them")
    settings.overlayCorner = .topLeft
    pumpFlow(0.05)
    check(abs((quickUI.window?.frame.minX ?? 0) - (visible.minX + 4)) < 0.5, "Top Left puts it in the other corner")
    swipe([-30, -50, -50], every: 0.3, at: center(quickUI.cardFrameForTesting))
    check(waitFlow { quickUI.itemIDsForTesting == [ids[1]] }, "at a left corner a swipe to the left closes the card")
    _ = quickUI.restoreRecentlyClosed()

    // Compact: a smaller card and rows, with the buttons on the preview still apart in every language.
    settings.overlaySize = .compact
    pumpFlow(0.05)
    check(quickUI.cardFrameForTesting.width == 256 && quickUI.previewFrameForTesting.height == 152
          && quickUI.rowFramesForTesting[ids[1]]?.height == 46 && quickUI.window?.frame.width == 256 + 32,
          "the compact overlay's cards are smaller")
    try snapshotFlow(quickUI.window!.contentView!, rect: quickUI.window!.contentView!.bounds, name: "g19-compact-top-left")
    settings.overlaySize = .standard
    pumpFlow(0.05)
    check(quickUI.cardFrameForTesting.width == 320 && quickUI.window?.frame.width == 320 + 32, "Standard puts them back")
    let previousCardShareClient = Sharing.client
    Sharing.client = ShareClient(server: URL(string: "https://share.neatshot.app")!, secrets: MemorySecrets())
    defer { Sharing.client = previousCardShareClient }
    for code in ["en", "ja", "zh-Hans", "zh-Hant"] {
        withLanguage(code) {
            let local = QuickCapturePanel(store: store, settings: settings)
            settings.overlaySize = .compact
            local.present(documents[0], copied: true)
            let content = local.window?.contentView
            let hint = content?.descendant("quick.dragHint"), icon = content?.descendant("quick.dragIcon")
            let last = content?.descendant("quick.link")
            let copy = content?.descendant("quick.copy"), save = content?.descendant("quick.save")
            let end = (last?.frame.maxX ?? .infinity) + 4
            check(icon.map { $0.frame.minX >= end } == true && hint.map { $0.isHidden || $0.frame.minX - 20 >= end } == true
                  && copy.map { $0.frame.minX >= 4 } == true && save.map { $0.frame.maxX <= 256 - 4 } == true,
                  "the compact \(code) card keeps its buttons apart")
            settings.overlaySize = .standard
            local.present(documents[0], copied: true)
            check(content?.descendant("quick.dragHint")?.isHidden == false
                  && content?.descendant("quick.dragHint").map { $0.frame.minX - 20 >= end } == true,
                  "the standard \(code) card says Drag to deliver beside its buttons")
            local.hide()
        }
    }
    settings.overlayCorner = .bottomRight
}

/// G26: with Freeze the screen while selecting off, the overlay is live over the screen, which is captured as the
/// selection finishes (the overlay steps aside first), or as soon as a tool needs its pixels.
private func runLiveOverlayChecks() {
    let settings = flowSettings("live")
    check(settings.freezesScreenWhileSelecting && !ScreenshotCoordinator.opensLive(.area, settings: settings), "the screen freezes while selecting by default")
    settings.freezesScreenWhileSelecting = false
    check(ScreenshotCoordinator.opensLive(.area, settings: settings) && ScreenshotCoordinator.opensLive(.scrolling, settings: settings)
          && ScreenshotCoordinator.opensLive(.text, settings: settings) && !ScreenshotCoordinator.opensLive(.colorPicker, settings: settings),
          "turned off, every mode but picking a color opens live")

    let coordinator = ScreenshotCoordinator.shared
    var outcomes: [ScreenshotCoordinator.Outcome] = []
    var captures = 0, liveImage: CGImage? = nil
    // The screen as it is when the capture finishes: red, at 2x.
    let context = CGContext(data: nil, width: 2560, height: 1600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 2560, height: 1600))
    let red = context.makeImage()!
    let settle = ScreenshotCoordinator.liveSettleDelay
    coordinator.outcomeForTesting = { outcomes.append($0) }
    coordinator.displayImageForTesting = { _ in captures += 1; return liveImage }
    ScreenshotCoordinator.liveSettleDelay = 0.05
    defer {
        coordinator.outcomeForTesting = nil
        coordinator.displayImageForTesting = nil
        ScreenshotCoordinator.liveSettleDelay = settle
        NoticeCenter.shared.dismissAll()
    }
    func liveOverlay() -> FlowCanvas {
        outcomes = []; captures = 0; liveImage = red
        let overlay = FlowCanvas(settings: settings, overlay: true)
        overlay.canvas.awaitScreenImage(pixelScale: 2)
        overlay.canvas.isLive = true
        overlay.window.orderFront(nil)
        coordinator.adoptForTesting(overlay.window as! OverlayPanel, then: nil)
        overlay.drag(NSPoint(x: 100, y: 100), NSPoint(x: 400, y: 300))
        return overlay
    }

    let overlay = liveOverlay()
    check(overlay.canvas.isAwaitingScreenImage && overlay.canvas.isSelectionLocked && captures == 0,
          "a live overlay takes a selection without capturing the screen")
    overlay.canvas.toolbarDidClickDone()
    check(!overlay.window.isVisible && captures == 0, "Done puts the overlay out of the way before capturing")
    check(waitFlow { !outcomes.isEmpty } && captures == 1, "then captures the display once")
    var document: CaptureDocument?
    if case .delivered(let delivered, _, _)? = outcomes.first { document = delivered }
    let pixel = document?.baseCGImage.flatMap { NSBitmapImageRep(cgImage: $0).colorAt(x: 300, y: 200) }
    check(document?.logicalSize == NSSize(width: 300, height: 200) && document?.baseCGImage?.width == 600
          && (pixel?.redComponent ?? 0) > 0.8 && (pixel?.greenComponent ?? 1) < 0.2 && !coordinator.isShowingOverlay,
          "the selection is cut from the screen as it was then, at its pixel scale")
    overlay.window.orderOut(nil)

    // Blur reads the pixels: the screen freezes under the overlay, which stays; Done then needs no capture.
    let blurring = liveOverlay()
    blurring.canvas.toolbar.selectTool(.blur)
    check(blurring.window.isVisible && waitFlow { !blurring.canvas.isAwaitingScreenImage } && captures == 1 && outcomes.isEmpty,
          "choosing Blur freezes a live overlay where it is")
    blurring.canvas.toolbarDidClickDone()
    check(waitFlow { !outcomes.isEmpty } && captures == 1, "and Done then uses that image")
    blurring.window.orderOut(nil)

    // A capture that fails closes the overlay and says so.
    let failing = liveOverlay()
    liveImage = nil
    NoticeCenter.shared.dismissAll()
    failing.canvas.toolbarDidClickDone()
    check(waitFlow { !coordinator.isShowingOverlay } && outcomes.isEmpty && NoticeCenter.shared.lastNoticeForTesting?.key == "capture.failed",
          "a live capture that fails closes the overlay and offers to try again")
    failing.window.orderOut(nil)

    let preferences = SettingsWindowController(settings: settings, hotKeys: HotKeyManager(settings: settings), store: TestEnv.store("flow-live"))
    preferences.select(.capture)
    let toggle = preferences.window?.contentView?.descendant("settings.freezeScreen", as: NSSwitch.self)
    check(toggle?.state == .off && toggle?.accessibilityLabel() == L("Freeze the screen while selecting"), "Settings shows Freeze the screen while selecting")
    toggle?.performClick(nil)
    check(settings.freezesScreenWhileSelecting, "and turns it back on")
    preferences.window?.close()
}

/// G2 extras: over the quick overlay ⌘T recognizes the text of the capture under the pointer, ⌘B opens it in Beautify
/// and ⌘⌫ deletes it after asking, with Restore Recently Closed still bringing back what was closed before. Captures
/// the full stack pushed off show as "+N more in History", which opens History.
private func runQuickOverlayMoreKeysChecks() throws {
    let store = TestEnv.store("quick-more-keys")
    let settings = flowSettings("quick-more-keys")
    settings.overlayAutoHide = 6
    let quickUI = QuickCapturePanel(store: store, settings: settings)
    var recognized: [String?] = [], edited: [(id: UUID, inspector: EditorInspectorTab?)] = []
    var histories = 0
    quickUI.showRecognizedText = { _, title in recognized.append(title) }
    quickUI.openEditor = { document, inspector in edited.append((document.id, inspector)) }
    quickUI.openHistory = { histories += 1 }
    defer { quickUI.hide() }
    var documents: [CaptureDocument] = []
    for index in 1...9 {
        let document = try TestEnv.document(title: "More \(index)")
        try store.save(document)
        documents.append(document)
        quickUI.present(document, copied: false)
    }
    let ids = documents.map(\.id)
    guard let window = quickUI.window else { check(false, "the quick overlay has a window"); return }

    // "+N more": the three the full stack pushed off, under the header at a bottom corner.
    var more = quickUI.moreRowForTesting, header = quickUI.headerFrameForTesting
    check(quickUI.itemIDsForTesting.count == 6 && more?.count == 3 && header.map { more?.frame.maxY == $0.minY - 8 } == true
          && quickUI.rowFramesForTesting.values.allSatisfy { $0.maxY <= (more?.frame.minY ?? 0) - 8 },
          "a full stack shows \"+3 more in History\" under its header, above the rows (\(String(describing: more)))")
    let moreView = window.contentView?.allSubviews.first { $0.identifier?.rawValue == "quick.overflow" }
    check(moreView?.accessibilityLabel() == L("+%d more in History", 3) && moreView?.isHidden == false, "VoiceOver reads it as it shows")
    try snapshotFlow(window.contentView!, rect: window.contentView!.bounds, name: "quick-more-row")
    quickUI.clickMoreRowForTesting()
    check(histories == 1 && quickUI.itemIDsForTesting.count == 6, "clicking it opens History and leaves the stack as it is")
    check(quickUI.restoreRecentlyClosed() && quickUI.itemIDsForTesting.first == ids[2] && quickUI.moreRowForTesting?.count == 3,
          "one brought back makes room by pushing another off: still +3")
    try store.delete(ids[0])
    pumpFlow(0.05)
    check(quickUI.moreRowForTesting?.count == 2, "one of them deleted in History: +2")
    settings.overlayCorner = .topRight
    pumpFlow(0.05)
    more = quickUI.moreRowForTesting; header = quickUI.headerFrameForTesting
    check(header.map { more?.frame.minY == $0.maxY + 8 } == true, "at a top corner it sits above the header, at the far end of the stack")
    settings.overlayCorner = .bottomRight
    pumpFlow(0.05)

    // The keys act on the capture under the pointer.
    for _ in 0..<10 { guard let key = NSApp.keyWindow, key !== window else { break }; key.orderOut(nil); pumpFlow(0.05) }
    var pointer = NSPoint(x: -50_000, y: -50_000)
    quickUI.pointer = { pointer }
    func point(at id: UUID) {
        guard let frame = quickUI.rowFramesForTesting[id] else { return }
        pointer = window.convertPoint(toScreen: NSPoint(x: frame.midX, y: frame.midY))
    }
    quickUI.setHoveredForTesting(true)
    let combos = quickUI.hoverKeysForTesting
    check([QuickHoverKey.recognize, .beautify, .delete].allSatisfy { combos.contains($0.combo) }
          && QuickHoverKey.recognize.combo.displayString == "⌘T" && QuickHoverKey.beautify.combo.displayString == "⌘B"
          && QuickHoverKey.delete.combo.displayString == "⌘⌫", "hovering takes ⌘T, ⌘B and ⌘⌫ too")
    let stack = quickUI.itemIDsForTesting
    let ocrTarget = stack[3], beautifyTarget = stack[4], deleteTarget = stack[2], closeTarget = stack[1]
    point(at: ocrTarget)
    quickUI.pressForTesting(.recognize)
    check(waitFlow { recognized.count == 1 } && recognized.first == store.entry(ocrTarget)?.title && quickUI.itemIDsForTesting.contains(ocrTarget),
          "⌘T recognizes the text of the capture under the pointer and keeps it in the stack")
    point(at: beautifyTarget)
    quickUI.pressForTesting(.beautify)
    check(edited.count == 1 && edited.first?.id == beautifyTarget && edited.first?.inspector == .beautify && !quickUI.itemIDsForTesting.contains(beautifyTarget),
          "⌘B opens the capture under the pointer in the editor's Beautify tab, and it leaves the stack")

    // ⌘⌫ asks on the card itself: nothing modal, nothing comes forward.
    let returnKey = KeyCombo(kVK_Return, [])
    point(at: deleteTarget)
    quickUI.pressForTesting(.delete)
    let question = quickUI.deleteQuestionForTesting
    check(question?.id == deleteTarget && question?.title == L("Delete this screenshot?") && question?.frame == quickUI.rowFramesForTesting[deleteTarget]
          && quickUI.hoverKeysForTesting.contains(returnKey) && quickUI.hoverKeysForTesting.contains(KeyCombo(kVK_ANSI_KeypadEnter, []))
          && !quickUI.countdownActiveForTesting && NSApp.modalWindow == nil,
          "⌘⌫ asks on the capture's row, without a window; Return and Enter answer, and the countdown waits")
    let questionView = window.contentView?.allSubviews.first { $0.identifier?.rawValue == "quick.deleteQuestion" }
    check(questionView?.accessibilityLabel() == L("Delete this screenshot?")
          && window.contentView?.allSubviews.contains { $0.identifier?.rawValue == "quick.deleteQuestion.delete" && ($0 as? NSButton)?.title == L("Delete") } == true,
          "VoiceOver reads the question, and reaches Delete and Cancel")
    try snapshotFlow(window.contentView!, rect: window.contentView!.bounds, name: "quick-delete-question")
    quickUI.pressForTesting(.escape)
    check(quickUI.deleteQuestionForTesting == nil && quickUI.itemIDsForTesting.contains(deleteTarget) && store.entry(deleteTarget) != nil
          && !quickUI.hoverKeysForTesting.contains(returnKey) && questionView?.superview == nil, "Esc keeps the capture and gives Return back")
    quickUI.pressForTesting(.delete)
    quickUI.setHoveredForTesting(false)
    check(quickUI.deleteQuestionForTesting == nil && store.entry(deleteTarget) != nil && quickUI.countdownActiveForTesting,
          "so does the pointer leaving, and the countdown starts again")
    quickUI.setHoveredForTesting(true)
    quickUI.deleteTimeout = 0.2
    quickUI.pressForTesting(.delete)
    check(waitFlow(2) { quickUI.deleteQuestionForTesting == nil } && store.entry(deleteTarget) != nil, "and so does a few seconds passing")
    quickUI.deleteTimeout = 5
    quickUI.pressForTesting(.delete)
    point(at: closeTarget)
    quickUI.pressForTesting(.close)
    check(quickUI.deleteQuestionForTesting == nil && !quickUI.itemIDsForTesting.contains(closeTarget) && store.entry(deleteTarget) != nil,
          "another key keeps it and does its own work: ⌘W closes another one")
    point(at: deleteTarget)
    quickUI.pressForTesting(.delete)
    quickUI.pressForTesting(returnKey)
    check(!quickUI.itemIDsForTesting.contains(deleteTarget) && store.entry(deleteTarget) == nil && quickUI.deleteQuestionForTesting == nil
          && !quickUI.hoverKeysForTesting.contains(returnKey), "Return deletes it from the stack and from history")
    check(quickUI.canRestore && quickUI.restoreRecentlyClosed() && quickUI.itemIDsForTesting.first == closeTarget
          && !quickUI.itemIDsForTesting.contains(deleteTarget), "Restore Recently Closed still brings back the one closed before")
    let again = quickUI.itemIDsForTesting[1]
    point(at: again)
    quickUI.pressForTesting(.delete)
    quickUI.pressForTesting(.delete)
    check(store.entry(again) == nil && !quickUI.itemIDsForTesting.contains(again), "⌘⌫ again deletes it too")
    let clicked = quickUI.itemIDsForTesting[1]
    point(at: clicked)
    quickUI.pressForTesting(.delete)
    quickUI.answerDeleteForTesting(false)
    check(store.entry(clicked) != nil && quickUI.deleteQuestionForTesting == nil, "Cancel keeps it")
    quickUI.pressForTesting(.delete)
    quickUI.answerDeleteForTesting(true)
    check(store.entry(clicked) == nil && !quickUI.itemIDsForTesting.contains(clicked), "and Delete deletes it")
    let card = quickUI.itemIDsForTesting[0]
    if let item = quickUI.menu(for: card).items.first(where: { $0.title == L("Delete Screenshot") }), let action = item.action {
        NSApp.sendAction(action, to: item.target, from: item)
    }
    check(quickUI.deleteQuestionForTesting?.id == card && quickUI.deleteQuestionForTesting?.frame.height == quickUI.metrics.cardHeight,
          "the More menu's Delete asks over the whole card")
    quickUI.answerDeleteForTesting(false)

    // The menu and the card's buttons name the same keys.
    let previousShortcutShareClient = Sharing.client
    Sharing.client = ShareClient(server: URL(string: "https://share.neatshot.app")!, secrets: MemorySecrets())
    defer { Sharing.client = previousShortcutShareClient }
    let newest = quickUI.itemIDsForTesting[0]
    let menu = quickUI.menu(for: newest)
    func item(_ title: String) -> NSMenuItem? { menu.items.first { $0.title == title } }
    check(item(L("Beautify…"))?.keyEquivalent == "b" && item(L("Recognize Text & QR Codes"))?.keyEquivalent == "t"
          && item(L("Delete Screenshot"))?.keyEquivalent == "\u{8}" && item(L("Delete Screenshot"))?.keyEquivalentModifierMask == [.command],
          "the More menu shows ⌘B, ⌘T and ⌘⌫")
    let buttons = window.contentView!.allSubviews
    func tip(_ identifier: String) -> String? { buttons.first { $0.identifier?.rawValue == identifier }?.toolTip }
    check(tip("quick.ocr")?.hasSuffix("⌘T") == true && tip("quick.beautify")?.hasSuffix("⌘B") == true
          && tip("quick.link")?.hasSuffix("⌘L") == true, "and the card's Recognize, Beautify and Copy Link buttons")
    quickUI.setHoveredForTesting(false)
}

/// G25: with Settings' crosshair lines on, two lines run across the display through the pointer while nothing is
/// selected: on the pixel grid, white between dark edges. A drag, a selection, the bars and other modes hide them.
private func runCrosshairChecks() {
    let settings = flowSettings("crosshair")
    check(!settings.showsCrosshair, "the crosshair lines are off by default")
    let off = FlowCanvas(settings: settings)
    off.send(.mouseMoved, NSPoint(x: 400, y: 300))
    check(off.canvas.crosshairForTesting.linesForTesting == nil, "and nothing shows then")
    off.close()

    settings.showsCrosshair = true
    let flow = FlowCanvas(settings: settings)
    flow.canvas.layoutSubtreeIfNeeded()
    flow.send(.mouseMoved, NSPoint(x: 400.3, y: 300.7))
    let lines = flow.canvas.crosshairForTesting.linesForTesting
    // The desktop is at 2x: each line is one pixel, half a point.
    check(lines?.vertical == CGRect(x: 400, y: 0, width: 0.5, height: 800) && lines?.horizontal == CGRect(x: 0, y: 300.5, width: 1280, height: 0.5),
          "the lines cross at the pointer, one pixel wide, across the whole display (\(String(describing: lines)))")
    let layers = flow.canvas.crosshairForTesting.layer?.sublayers ?? []
    let colors = layers.compactMap { layer in layer.backgroundColor.flatMap { NSColor(cgColor: $0) }?.usingColorSpace(.deviceGray) }
    check(layers.count == 4 && colors.prefix(2).allSatisfy { $0.whiteComponent < 0.1 && $0.alphaComponent > 0.3 }
          && colors.suffix(2).allSatisfy { $0.whiteComponent > 0.9 } && layers[0].frame.width == 1.5,
          "white lines on dark edges a pixel either side, the white on top where they cross")
    flow.send(.mouseMoved, NSPoint(x: 900, y: 200))
    check(flow.canvas.crosshairForTesting.linesForTesting?.vertical.minX == 900, "they follow the pointer")
    let modeBar = flow.canvas.modeBar.frame
    flow.send(.mouseMoved, NSPoint(x: modeBar.midX, y: modeBar.midY))
    check(modeBar.width > 0 && flow.canvas.crosshairForTesting.linesForTesting == nil, "they go while the pointer is over the mode bar")
    flow.send(.mouseMoved, NSPoint(x: 400, y: 300))
    flow.send(.leftMouseDown, NSPoint(x: 400, y: 300))
    flow.send(.leftMouseDragged, NSPoint(x: 600, y: 450))
    check(flow.canvas.crosshairForTesting.linesForTesting == nil, "a drag hides them")
    flow.send(.leftMouseUp, NSPoint(x: 600, y: 450))
    flow.send(.mouseMoved, NSPoint(x: 700, y: 500))
    flow.canvas.displayIfNeeded()
    check(flow.canvas.isSelectionLocked && flow.canvas.crosshairForTesting.linesForTesting == nil, "and they stay away once there's a selection")
    flow.close()
    let window = FlowCanvas(.window, settings: settings)
    window.send(.mouseMoved, NSPoint(x: 400, y: 300))
    check(window.canvas.crosshairForTesting.linesForTesting == nil, "window mode has none")
    window.close()
    let text = FlowCanvas(.text, settings: settings)
    text.send(.mouseMoved, NSPoint(x: 400, y: 300))
    check(text.canvas.crosshairForTesting.linesForTesting != nil, "Capture Text selects an area too, so it has them")
    text.close()
}

/// G9: ⇧ held at Done, or at the Return that finishes, delivers the capture without Settings' automatic Beautify; plain
/// Done and Return keep it. The hint bar says so while automatic Beautify is on.
private func runShiftDoneChecks() {
    let coordinator = ScreenshotCoordinator.shared
    var outcomes: [ScreenshotCoordinator.Outcome] = []
    coordinator.outcomeForTesting = { outcomes.append($0) }
    coordinator.windowImageForTesting = { _, _ in (nil, 0) }
    defer {
        coordinator.outcomeForTesting = nil
        coordinator.windowImageForTesting = nil
    }
    /// What the coordinator delivered and passed for `autoBeautify`, after `finish` ends a selection made by `select`.
    func delivered(_ select: (FlowCanvas) -> Void, _ finish: (FlowCanvas) -> Void) -> (selection: CaptureSelection?, autoBeautify: Bool)? {
        outcomes = []
        let overlay = FlowCanvas(settings: .shared, overlay: true)
        overlay.window.orderFront(nil)
        defer { overlay.window.orderOut(nil) }
        coordinator.adoptForTesting(overlay.window as! OverlayPanel, then: nil)
        select(overlay)
        // The test delegate keeps the selection the canvas finished with, and hands it to the coordinator to deliver.
        overlay.canvas.delegate = overlay.delegate
        finish(overlay)
        guard let selection = overlay.delegate.lastSelection else { return nil }
        coordinator.canvasDidFinish(selection, selectionRectInScreen: .zero)
        let deliveredAny = waitFlow { outcomes.contains { if case .delivered = $0 { return true }; return false } }
        guard deliveredAny else { return nil }
        return (selection, coordinator.autoBeautifyForTesting)
    }
    let area: (FlowCanvas) -> Void = { $0.drag(NSPoint(x: 100, y: 100), NSPoint(x: 400, y: 300)) }
    func press(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> (FlowCanvas) -> Void {
        { $0.canvas.keyDown(with: keyEvent(code == 36 ? "\r" : "\u{3}", code: code, window: $0.window, modifiers: modifiers)) }
    }
    let shifted = delivered(area, press(36, .shift))
    check(shifted?.selection?.skipsAutoBeautify == true && shifted?.autoBeautify == false, "⇧Return delivers the capture without the automatic Beautify")
    let entered = delivered(area, press(76, .shift))
    check(entered?.autoBeautify == false, "and so does ⇧Enter on the keypad")
    let plain = delivered(area, press(36, []))
    check(plain?.selection?.skipsAutoBeautify == false && plain?.autoBeautify == true, "plain Return keeps it")
    // A window clicked in area mode goes through the live window capture, and keeps the choice.
    let window = delivered({ $0.click(NSPoint(x: 600, y: 400)) }, press(36, .shift))
    check(window?.selection?.windowID == 4242 && window?.autoBeautify == false, "a clicked window finished with ⇧Return too")

    // A real ⇧-click on Done: the button tracks the press and sends its action with the mouse-up current.
    func clickDone(_ modifiers: NSEvent.ModifierFlags) -> (FlowCanvas) -> Void {
        { overlay in
            guard let done = overlay.canvas.toolbar.allSubviews.first(where: { $0.identifier?.rawValue == "overlay.done" }) else { return }
            let point = done.convert(NSPoint(x: done.bounds.midX, y: done.bounds.midY), to: nil)
            NSApp.postEvent(mouseEvent(.leftMouseUp, point.x, point.y, window: overlay.window, modifiers: modifiers), atStart: false)
            overlay.window.sendEvent(mouseEvent(.leftMouseDown, point.x, point.y, window: overlay.window, modifiers: modifiers))
        }
    }
    let shiftClick = delivered(area, clickDone(.shift))
    check(shiftClick?.selection?.skipsAutoBeautify == true && shiftClick?.autoBeautify == false, "⇧-clicking Done delivers it without the automatic Beautify")
    let click = delivered(area, clickDone([]))
    check(click?.autoBeautify == true, "a plain click on Done keeps it")

    let settings = flowSettings("shift-done")
    settings.autoApplyBeautify = true
    let hinted = FlowCanvas(settings: settings)
    hinted.drag(NSPoint(x: 100, y: 100), NSPoint(x: 400, y: 300))
    check(hinted.shows(key: "⇧Enter", L("Done without Beautify")), "with automatic Beautify on, the hints name ⇧Enter")
    hinted.close()
    settings.autoApplyBeautify = false
    let unhinted = FlowCanvas(settings: settings)
    unhinted.drag(NSPoint(x: 100, y: 100), NSPoint(x: 400, y: 300))
    check(!unhinted.shows(key: "⇧Enter", L("Done without Beautify")), "and not while it's off")
    unhinted.close()
    settings.autoApplyBeautify = true
    settings.autoBeautifiesWindowsOnly = true
    let windowsOnly = FlowCanvas(settings: settings)
    windowsOnly.drag(NSPoint(x: 100, y: 100), NSPoint(x: 400, y: 300))
    check(!windowsOnly.shows(key: "⇧Enter", L("Done without Beautify")), "with Beautify for window captures only, an area has no ⇧Enter hint")
    windowsOnly.close()
    let picked = FlowCanvas(settings: settings)
    picked.click(NSPoint(x: 600, y: 400))
    picked.canvas.layoutSubtreeIfNeeded()
    check(picked.shows(key: "⇧Enter", L("Done without Beautify")), "and a clicked window has it")
    picked.close()
}

/// The stack closed under the pointer (⌘B on its last card) and a capture shows it again there: it's hovered, keys and
/// all, without the pointer moving, since AppKit sends no mouse-entered for it. Anywhere else it isn't.
private func runQuickOverlayRestingPointerChecks() throws {
    let store = TestEnv.store("quick-resting-pointer")
    let settings = flowSettings("quick-resting-pointer")
    settings.overlayAutoHide = 6
    let quickUI = QuickCapturePanel(store: store, settings: settings)
    defer { quickUI.hide() }
    var pointer = NSPoint(x: -50_000, y: -50_000)
    quickUI.pointer = { pointer }
    let first = try TestEnv.document(title: "Resting 1"), second = try TestEnv.document(title: "Resting 2")
    try store.save(first); try store.save(second)
    quickUI.present(first, copied: false)
    guard let window = quickUI.window else { check(false, "the quick overlay has a window"); return }
    for _ in 0..<10 { guard let key = NSApp.keyWindow, key !== window else { break }; key.orderOut(nil); pumpFlow(0.05) }
    pointer = NSPoint(x: window.frame.midX, y: window.frame.midY)
    quickUI.setHoveredForTesting(true)
    quickUI.dismiss(first.id)
    check(!quickUI.isHoveredForTesting && quickUI.hoverKeysForTesting.isEmpty, "the stack closed under the pointer gives up the hover keys")
    pumpFlow(0.3)
    quickUI.present(second, copied: false)
    check(quickUI.isHoveredForTesting && quickUI.hoverKeysForTesting.contains(QuickHoverKey.delete.combo) && !quickUI.countdownActiveForTesting,
          "back under the resting pointer, it's hovered: the hover keys on and the countdown paused")

    // Closed under the pointer, which then moves away before the next capture.
    quickUI.dismiss(second.id)
    pointer = NSPoint(x: -50_000, y: -50_000)
    pumpFlow(0.3)
    quickUI.present(first, copied: false)
    check(!quickUI.isHoveredForTesting && quickUI.hoverKeysForTesting.isEmpty && quickUI.countdownActiveForTesting,
          "a stack that closed under the pointer and comes back elsewhere isn't hovered")
    // Closed without the pointer on it: a card appearing under it waits for the pointer to move.
    quickUI.hide()
    pointer = NSPoint(x: window.frame.midX, y: window.frame.midY)
    pumpFlow(0.3)
    quickUI.present(second, copied: false)
    check(!quickUI.isHoveredForTesting && quickUI.countdownActiveForTesting, "nor one that closed away from it")
}

/// G23: the file name template's {counter} numbers saved screenshots, kept across saves; Settings › Ask for a name asks
/// before Save and automatic saving, and Cancel keeps the capture in History without a file.
private func runFileNameChecks() throws {
    check(FileNaming.name(template: "Shot {counter}", counter: 7) == "Shot 7" && FileNaming.name(template: "Shot {counter} {app}", app: "Safari") == "Shot Safari",
          "{counter} is the number given, and left out without one (a dragged file's name)")
    check(FileNaming.tokens.last == "{counter}" && !FileNaming.recordingTokens.contains("{counter}"), "Settings lists it for screenshots, not recordings")
    check(FileNaming.contains(12, in: "Shot 12 login") && FileNaming.contains(3, in: "3") && !FileNaming.contains(12, in: "Shot 2012")
          && !FileNaming.contains(1, in: "Shot 10") && !FileNaming.contains(1, in: "Login"), "a name has the number only on its own")

    let store = TestEnv.store("flow-file-names")
    let settings = flowSettings("file-names")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ENShotTests-names-" + UUID().uuidString)
    let saved = CaptureActions.askForFileName
    defer {
        CaptureActions.askForFileName = saved
        try? FileManager.default.removeItem(at: folder)
    }
    settings.saveFolder = folder
    settings.filenameTemplate = "Shot {counter}"
    settings.showQuickOverlay = false
    check(settings.nextFileCounter == 1 && !settings.asksForFileName, "the numbers start at 1, and nothing asks by default")
    func files() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") })
    }
    func deliver(_ then: AfterCapture?, title: String = "Names") throws -> CaptureDocument {
        let document = try CaptureDocument(image: screenLikeImage(width: 400, height: 300), logicalSize: NSSize(width: 200, height: 150), title: title)
        var delivered = false
        CaptureActions.deliver(document, store: store, settings: settings, then: then) { _ in delivered = true }
        check(waitFlow(10) { delivered }, "the capture is delivered (\(title))")
        return document
    }
    _ = try deliver(.save)
    _ = try deliver(.save)
    check(files() == ["Shot 1.png", "Shot 2.png"] && settings.nextFileCounter == 3, "each save takes the next number (\(files()))")
    _ = try deliver(.copy)
    check(files().count == 2 && settings.nextFileCounter == 3, "a copy doesn't use one up")
    let reopened = AppSettings(defaults: settings.defaults)
    check(reopened.nextFileCounter == 3, "the next number is kept for the next launch")

    // Ask for a name: the capture is delivered at once, and its file written when the answer comes.
    settings.asksForFileName = true
    var asked: [(suggested: String, folder: URL, discardable: Bool)] = [], answer = FileNameAnswer.name("Login page.png")
    var replies: [(FileNameAnswer) -> Void] = []
    CaptureActions.askForFileName = { suggested, folder, discardable, reply in asked.append((suggested, folder, discardable)); replies.append(reply) }
    let named = try deliver(.save)
    check(asked.last?.suggested == "Shot 3" && asked.last?.folder.path == folder.path && store.entry(named.id) != nil && files().count == 2,
          "Save asks, suggesting the template's name, with the capture already in History and nothing waiting for the answer "
          + "(\(asked.last?.suggested ?? "nothing asked"), \(files().sorted()))")
    check(asked.last?.discardable == true, "a capture just taken can be discarded from the question")
    replies.removeFirst()(answer)
    check(waitFlow(10) { files().contains("Login page.png") } && settings.nextFileCounter == 3,
          "a name typed over it is the file's, without the extension twice, and the number stays for the next one")
    CaptureActions.askForFileName = { suggested, folder, discardable, reply in asked.append((suggested, folder, discardable)); reply(answer) }
    answer = .name("Shot 3 login")
    _ = try deliver(.save)
    check(waitFlow(10) { files().contains("Shot 3 login.png") } && settings.nextFileCounter == 4, "a name that keeps the number uses it up")
    answer = .name("Notes: a/b")
    _ = try deliver(.save)
    check(waitFlow(10) { files().contains("Notes- a-b.png") }, "a typed name is made a safe file name (\(files()))")
    answer = .keep
    let before = files()
    let cancelled = try deliver(.save, title: "Cancelled")
    pumpFlow(0.5)
    check(files() == before && store.entry(cancelled.id) != nil && settings.nextFileCounter == 4,
          "Cancel saves no file, keeps the capture in History and the number for the next one")
    // Answered at once, before the delivery has put it in History: it goes once it's there.
    answer = .discard
    let discarded = try deliver(.save, title: "Discarded")
    check(waitFlow(5) { store.entry(discarded.id) == nil } && files() == before && settings.nextFileCounter == 4 && store.entry(cancelled.id) != nil,
          "Discard saves no file, deletes the capture from History once it's there and keeps the number")
    // Answered later, with the capture on the quick overlay: its card goes too, and Restore Recently Closed has nothing.
    let quickUI = QuickCapturePanel(store: store, settings: settings)
    defer { quickUI.closeAll() }
    CaptureActions.askForFileName = { suggested, folder, discardable, reply in asked.append((suggested, folder, discardable)); replies.append(reply) }
    let onCard = try deliver(.save, title: "On the card")
    quickUI.present(onCard, copied: false)
    check(quickUI.itemIDsForTesting == [onCard.id] && replies.count == 1 && store.entry(onCard.id) != nil,
          "the capture is in History and on the quick overlay while it's asked about")
    replies.removeFirst()(.discard)
    check(waitFlow(5) { quickUI.itemIDsForTesting.isEmpty } && store.entry(onCard.id) == nil && files() == before,
          "Discard later deletes it, and its card leaves the quick overlay")
    check(!quickUI.canRestore, "and Restore Recently Closed doesn't bring it back")
    quickUI.closeAll()
    CaptureActions.askForFileName = { suggested, folder, discardable, reply in asked.append((suggested, folder, discardable)); reply(answer) }
    settings.saveAfterCapture = true
    settings.copyAfterCapture = false
    let asks = asked.count
    _ = try deliver(nil, title: "Automatic")
    pumpFlow(0.3)
    check(asked.count == asks + 1 && files() == before, "automatic saving asks too")
    settings.saveAfterCapture = false
    answer = .name("From the card")
    var cardSave: URL?
    CaptureActions.saveToFolder(cancelled, settings: settings) { cardSave = try? $0.get() }
    check(waitFlow(10) { cardSave != nil } && cardSave?.lastPathComponent == "From the card.png", "and so does the card's Save")
    check(asked.last?.discardable == false, "which doesn't offer Discard: that capture was kept already")
    settings.asksForFileName = false
    CaptureActions.askForFileName = saved

    // The question: a panel that takes the keyboard without NeatShot coming forward, one at a time.
    let prompt = FileNamePrompt.shared
    var answers: [FileNameAnswer] = []
    FileNamePrompt.ask(suggested: "Shot 4", folder: folder) { answers.append($0) }
    FileNamePrompt.ask(suggested: "Shot 5", folder: folder) { answers.append($0) }
    let panel = prompt.panelForTesting, field = prompt.fieldForTesting
    // It comes up on the next turn, once the overlay that had the keyboard is gone.
    _ = waitFlow(2) { panel?.isVisible == true }
    check(panel?.isVisible == true && panel?.styleMask.contains(.nonactivatingPanel) == true && panel?.level == .modalPanel && panel?.title == L("Name This Screenshot")
          && field?.stringValue == "Shot 4" && field?.accessibilityLabel() == L("File name") && panel?.firstResponder === field?.currentEditor(),
          "the question shows the suggested name to type over, in a panel that doesn't activate NeatShot "
          + "(visible \(panel?.isVisible == true), key \(panel?.isKeyWindow == true), field first \(panel?.firstResponder === field?.currentEditor()), "
          + "still asking \(prompt.panelForTesting != nil), answers \(answers))")
    check(field?.currentEditor()?.selectedRange == NSRange(location: 0, length: 6) && answers.isEmpty,
          "the whole name is selected, and showing it answers nothing")
    check(prompt.discardForTesting == nil && panel?.contentView?.descendant("capture.fileName.discard", as: NSButton.self) == nil,
          "a save of a kept capture has no Discard")
    panel?.makeFirstResponder(nil)
    check(answers.isEmpty && prompt.panelForTesting === panel, "the field losing the keyboard answers nothing either: only Return or Save does")
    panel?.makeFirstResponder(field)
    field?.stringValue = "Typed"
    field.map { _ = $0.sendAction($0.action, to: $0.target) }
    check(answers == [.name("Typed")] && panel?.isVisible == false && prompt.fieldForTesting?.stringValue == "Shot 5",
          "Return saves under the name typed, and the next question waits its turn")
    prompt.fieldForTesting?.stringValue = "  "
    prompt.panelForTesting?.contentView?.descendant("capture.fileName.save", as: NSButton.self)?.performClick(nil)
    check(answers.count == 2 && answers.last == .name("Shot 5") && prompt.panelForTesting == nil, "an emptied name saves under the suggestion")
    FileNamePrompt.ask(suggested: "Shot 6", folder: folder) { answers.append($0) }
    prompt.panelForTesting?.cancelOperation(nil)
    FileNamePrompt.ask(suggested: "Shot 7", folder: folder) { answers.append($0) }
    _ = waitFlow(2) { prompt.panelForTesting?.isVisible == true }
    prompt.panelForTesting?.performClose(nil)
    check(answers.count == 4 && answers[2] == .keep && answers[3] == .keep && prompt.panelForTesting == nil, "Esc and the close button cancel")
    // Discard, for a capture just taken: at the leading edge, apart from Cancel and Save, and ⌘D.
    FileNamePrompt.ask(suggested: "Shot 8", folder: folder, discardable: true) { answers.append($0) }
    _ = waitFlow(2) { prompt.panelForTesting?.isVisible == true }
    let asking = prompt.panelForTesting, promptView = asking?.contentView
    let discard = promptView?.descendant("capture.fileName.discard", as: NSButton.self)
    let cancel = promptView?.descendant("capture.fileName.cancel", as: NSButton.self)
    promptView?.layoutSubtreeIfNeeded()
    let discardFrame = discard.flatMap { $0.superview?.convert($0.frame, to: promptView) } ?? .zero
    let cancelFrame = cancel.flatMap { $0.superview?.convert($0.frame, to: promptView) } ?? .zero
    let fieldFrame = prompt.fieldForTesting.flatMap { $0.superview?.convert($0.frame, to: promptView) } ?? .zero
    check(discard === prompt.discardForTesting && discard?.title == L("Discard") && abs(discardFrame.minX - fieldFrame.minX) < 1
          && cancelFrame.minX - discardFrame.maxX > 40,
          "Discard is at the leading edge, apart from Cancel (\(discardFrame), \(cancelFrame), field \(fieldFrame))")
    let notes = promptView?.allSubviews.compactMap { ($0 as? NSTextField)?.stringValue } ?? []
    check(notes.contains(L("It's saved in “%@”. Cancel keeps it in History without saving a file, and Discard deletes it.",
                           FileManager.default.displayName(atPath: folder.path))),
          "the note says what Discard does, beside Cancel (\(notes))")
    let commandD = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: asking?.windowNumber ?? 0, context: nil, characters: "d", charactersIgnoringModifiers: "d",
                                    isARepeat: false, keyCode: 2)
    check(discard?.keyEquivalent == "d" && discard?.keyEquivalentModifierMask == .command, "⌘D is Discard's key")
    // The runtime check presses a real ⌘D; a panel that isn't key here may not take the key equivalent, so then it's a click.
    let handled = commandD.map { asking?.performKeyEquivalent(with: $0) ?? false } ?? false
    if !handled { discard?.performClick(nil) }
    check(answers.count == 5 && answers.last == .discard && prompt.panelForTesting == nil,
          "\(handled ? "⌘D" : "a click on Discard") answers Discard (\(answers.last.map { "\($0)" } ?? "none"))")

    // History's Export numbers the images it writes, in order.
    let exported = folder.appendingPathComponent("Exported")
    let jobs = try [deliver(.copy, title: "One"), deliver(.copy, title: "Two")].compactMap { document in
        store.entry(document.id).map { (url: store.fileURL(document.id), entry: $0) }
    }
    let urls = try LibraryViewController.exportImages(jobs, to: exported, format: .png, template: "Export {counter}", firstCounter: 8)
    check(urls.map(\.lastPathComponent) == ["Export 8.png", "Export 9.png"], "History's Export numbers each image (\(urls.map(\.lastPathComponent)))")

    // Settings › Saving.
    let preferences = SettingsWindowController(settings: settings, hotKeys: HotKeyManager(settings: settings), store: TestEnv.store("flow-names-settings"))
    defer { preferences.window?.close() }
    preferences.select(.history)
    guard let content = preferences.window?.contentView else { check(false, "Settings has a window"); return }
    let ask = content.descendant("settings.askFileName", as: NSSwitch.self)
    check(ask?.state == .off && ask?.accessibilityLabel() == L("Ask for a name when saving"), "Settings offers Ask for a name")
    ask?.performClick(nil)
    check(settings.asksForFileName, "and turns it on")
    let counter = content.descendant("settings.filename.counter", as: NSTextField.self)
    let example = content.descendant("settings.filename.example", as: NSTextField.self)
    check(counter?.superview?.isHidden == false && counter?.stringValue == L("Next number: %d", 4) && example?.stringValue.contains("Shot 4.png") == true,
          "with {counter} in the template, the example and the next number show")
    content.descendant("settings.filename.counterReset", as: NSButton.self)?.performClick(nil)
    check(settings.nextFileCounter == 1 && counter?.stringValue == L("Next number: %d", 1) && example?.stringValue.contains("Shot 1.png") == true,
          "Reset starts the numbers over")
    let template = content.descendant("settings.filename", as: NSTextField.self)
    template?.stringValue = "Shot {app}"
    preferences.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: template))
    check(counter?.superview?.isHidden == true, "without {counter} the number isn't shown")
}

/// The overlay's hooks for spoken labels: each finished shape is announced, and a label added later is one undo step.
private func runShapeHookChecks() {
    let flow = FlowCanvas(settings: flowSettings("shape-hooks"))
    defer { flow.close() }
    let canvas = flow.canvas
    var finished: [AnnotationItem] = []
    canvas.onShapeFinished = { finished.append($0) }
    flow.drag(NSPoint(x: 100, y: 100), NSPoint(x: 700, y: 600))
    check(finished.isEmpty, "drawing the selection isn't a finished shape")
    canvas.toolbar.selectTool(.rectangle)
    flow.drag(NSPoint(x: 200, y: 200), NSPoint(x: 360, y: 300))
    check(finished.count == 1 && finished.last?.tool == .rectangle && finished.last?.id == canvas.annotations.last?.id,
          "a rectangle is announced once it's in the annotations")
    flow.click(NSPoint(x: 400, y: 400))
    check(finished.count == 1, "a click too short for a rectangle isn't")
    canvas.toolbar.selectTool(.step)
    flow.click(NSPoint(x: 500, y: 500))
    check(finished.count == 2 && finished.last?.tool == .step && finished.last?.stepNumber == 1, "a step is announced as it's placed")

    let label = AnnotationItem(tool: .text, color: .red, size: .small, text: "Login button")
    canvas.addAnnotation(label)
    check(canvas.annotations.count == 3 && canvas.annotations.last?.id == label.id && canvas.toolbar.canUndo, "a label is added")
    canvas.undo()
    check(canvas.annotations.count == 2 && !canvas.annotations.contains { $0.id == label.id }, "and undone by itself")
    canvas.redo()
    check(canvas.annotations.last?.id == label.id, "and redone")

    // A label landing while text is typed: undoing the typing keeps the label, undoing again removes it.
    canvas.toolbar.selectTool(.text)
    flow.click(NSPoint(x: 600, y: 250))
    canvas.textEditor?.insertText("Typed", replacementRange: NSRange(location: NSNotFound, length: 0))
    let late = AnnotationItem(tool: .text, color: .red, size: .small, text: "Late label")
    canvas.addAnnotation(late)
    check(canvas.textEditor != nil, "a label doesn't end the typing")
    canvas.undo()
    check(canvas.textEditor == nil && canvas.annotations.contains { $0.id == late.id } && !canvas.annotations.contains { $0.text == "Typed" },
          "undoing the typing keeps a label that landed meanwhile")
    canvas.undo()
    check(!canvas.annotations.contains { $0.id == late.id } && canvas.annotations.count == 3, "and undoing again removes the label")
    canvas.toolbar.selectTool(nil)
}

/// A click on a window is one grab: the window comes from the list kept from the overlay's screen capture while it keeps
/// its size, and its shadow is tried at the size the last one took, per app and activeness. Each step is timed from
/// the input that asked for the capture.
/// G30: a window capture's shadow stays apart from the window. Turned off, or under Beautify, the window shows alone with
/// its corners clear; turned on again, the capture is as it was taken.
private func runWindowShadowChecks() throws {
    let shadowed = liveWindowImage(CGSize(width: 1680, height: 1040), margins: (40, 32, 40, 60))
    guard let shape = WindowCapture.shape(of: shadowed) else { check(false, "the window's shape is read from its capture"); return }
    check(shape.body == CGRect(x: 40, y: 32, width: 1680, height: 1040) && (20...25).contains(shape.radius),
          "the window and its corners' radius are read from the capture (\(shape.radius) px for 20)")
    check(WindowCapture.shape(of: shadowed, at: CGSize(width: 1680, height: 1040)) == shape
          && WindowCapture.shape(of: shadowed, at: CGSize(width: 1600, height: 1040)) == nil, "but only at the window's true size")

    var document = try CaptureDocument(image: shadowed, logicalSize: NSSize(width: 880, height: 566), title: "Window", kind: .window)
    document.windowShadow = shape.shadow(imageHeight: shadowed.height, scale: 2)
    let window = CGRect(x: 20, y: 30, width: 840, height: 520), whole = CGRect(x: 0, y: 0, width: 880, height: 566)
    check(document.windowShadow?.window == window && document.windowShadow?.shown == true && document.windowShadow?.radius == shape.radius / 2,
          "the document keeps the window's place in points, from the bottom left")
    check(!document.showsWindowAlone && document.windowClip == nil && document.contentRect == whole
          && document.exportPixelSize == NSSize(width: 1760, height: 1132), "with the shadow on, the capture is as it was taken")

    func alpha(_ image: CGImage, _ x: Int, _ y: Int) -> CGFloat { NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)?.alphaComponent ?? -1 }
    document.windowShadow?.shown = false
    let alone = try document.renderedCGImage()
    check(document.showsWindowAlone && document.contentRect == window && document.exportPixelSize == NSSize(width: 1680, height: 1040)
          && alone.width == 1680 && alone.height == 1040, "with it off, the window is exported alone, at its own size (\(alone.width) × \(alone.height))")
    check(alpha(shadowed, 42, 34) > 0 && alpha(alone, 2, 2) == 0 && alpha(alone, 1677, 1037) == 0 && alpha(alone, 1677, 2) == 0 && alpha(alone, 2, 1037) == 0,
          "no shadow is left in its corners (\(alpha(alone, 2, 2)), \(alpha(alone, 1677, 1037)))")
    check(alpha(alone, 840, 0) == 1 && alpha(alone, 0, 520) == 1 && alpha(alone, 1679, 520) == 1 && alpha(alone, 840, 1039) == 1 && alpha(alone, 9, 9) == 1,
          "and its edges and corners are kept")
    document.crop = CGRect(x: 0, y: 0, width: 400, height: 300)
    check(document.contentRect == CGRect(x: 20, y: 30, width: 380, height: 270), "a crop over the shadow keeps only the window's part")
    document.crop = nil
    document.windowShadow?.shown = true
    let restored = try document.renderedCGImage()
    check(restored.width == 1760 && restored.height == 1132 && document.contentRect == whole, "turned on again, the shadow is back")

    // Beautify frames the window, its corners at least as round as the window's.
    document.beautify = BeautifyStyle()
    check(document.showsWindowAlone && document.contentRect == window && document.exportLogicalSize == NSSize(width: 968, height: 648)
          && document.renderedBeautify?.cornerRadius == max(12, document.windowShadow?.radius ?? 0) && document.beautify?.cornerRadius == 12,
          "Beautify frames the window alone, not its shadow (\(document.exportLogicalSize))")
    let framed = try document.renderedCGImage()
    func color(_ image: CGImage, _ x: Int, _ y: Int) -> NSColor? { NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) }
    // The background is green-gray, the window and its shadow gray.
    let corner = color(framed, 129, 129), middle = color(framed, 128 + 840, 128 + 520)
    check(framed.width == 1936 && framed.height == 1296 && corner.map { $0.greenComponent - $0.redComponent > 0.03 } == true
          && middle.map { abs($0.greenComponent - $0.redComponent) < 0.01 } == true,
          "and draws it on the background, which shows in its corners instead of the shadow (\(String(describing: corner)))")
    document.beautify = nil

    // Kept in the project file; a window outside the image is refused; older projects read as before.
    document.windowShadow?.shown = false
    let decoded = try JSONDecoder().decode(CaptureDocument.self, from: JSONEncoder().encode(document))
    check((try? decoded.validate()) != nil && decoded.windowShadow == document.windowShadow, "it's kept in the project file")
    var tampered = document
    tampered.windowShadow?.window = CGRect(x: 600, y: 30, width: 840, height: 520)
    check((try? tampered.validate()) == nil, "a window outside the image is refused")
    tampered.windowShadow = WindowShadow(window: window, radius: .infinity)
    check((try? tampered.validate()) == nil, "and so is a radius that isn't one")
    var older = document
    older.windowShadow = nil
    let olderData = try JSONEncoder().encode(older)
    let olderDecoded = try JSONDecoder().decode(CaptureDocument.self, from: olderData)
    check(String(data: olderData, encoding: .utf8)?.contains("windowShadow") == false && olderDecoded.windowShadow == nil && olderDecoded.contentRect == whole,
          "a capture without it is written and read as before")

    // Turned, extended and resized, the window keeps its place.
    if let turned = CaptureDocument.turnedPixels(shadowed, .right) {
        var copy = document
        copy.apply(.right, pixels: turned.pixels, png: turned.png)
        let image = try copy.renderedCGImage()
        check(copy.contentRect.size == NSSize(width: 520, height: 840) && image.width == 1040 && image.height == 1680 && alpha(image, 2, 2) == 0,
              "turned, the window alone turns with it")
    } else { check(false, "the capture can be turned") }
    var grown = document
    grown.extend(to: CGRect(x: -10, y: -20, width: 900, height: 600), pixels: shadowed, png: grown.basePNG)
    check(grown.windowShadow?.window == window.offsetBy(dx: 10, dy: 20), "extended, the window keeps its place on the larger canvas")
    if let half = CaptureDocument.resizedPixels(shadowed, to: CGSize(width: 880, height: 566)) {
        var small = document
        small.resize(from: CGSize(width: shadowed.width, height: shadowed.height), to: half.pixels, png: half.png)
        check(small.windowShadow?.window == CGRect(x: 10, y: 15, width: 420, height: 260) && small.windowShadow?.radius == (document.windowShadow?.radius ?? 0) / 2,
              "resized, the window and its corners scale with the image")
    } else { check(false, "the capture can be resized") }

    // Delivered with the shadow off, History has the window alone.
    let store = TestEnv.store("flow-window-shadow"), settings = flowSettings("window-shadow")
    settings.showQuickOverlay = false; settings.copyAfterCapture = false; settings.saveAfterCapture = false; settings.openEditorAfterCapture = false
    var delivered = false
    CaptureActions.deliver(document, store: store, settings: settings) { _ in delivered = true }
    check(waitFlow(10) { delivered } && store.entry(document.id).map { $0.pixelWidth == 1680 && $0.pixelHeight == 1040 } == true,
          "delivered with the shadow off, History has the window alone")
}

private func runWindowCaptureSpeedChecks() {
    let listed = CGSize(width: 800, height: 600)
    check(ShareableContentCache.isCurrent(listed: listed, onScreen: CGSize(width: 800, height: 600))
          && !ShareableContentCache.isCurrent(listed: listed, onScreen: CGSize(width: 801, height: 600))
          && !ShareableContentCache.isCurrent(listed: listed, onScreen: nil),
          "a kept window serves while the window server has it on screen at the listed size, not once it's resized or gone")

    WindowShadowMemory.forget()
    defer { WindowShadowMemory.forget(); WindowShadowMemory.guesses = true }
    let safari = WindowShadowMemory.Key(processID: 101, isActive: false), notes = WindowShadowMemory.Key(processID: 202, isActive: false)
    let front = WindowShadowMemory.Key(processID: 101, isActive: true)
    let window = CGSize(width: 2000, height: 1280), shadowed = CGSize(width: 2152, height: 1432)
    check(WindowShadowMemory.pixels(for: window, scale: 2, safari) == nil, "no shadow is guessed before one was measured")
    WindowShadowMemory.remember(shadowed, window: window, scale: 2, safari)
    check(WindowShadowMemory.pixels(for: window, scale: 2, safari) == shadowed
          && WindowShadowMemory.pixels(for: CGSize(width: 800, height: 600), scale: 1, safari) == CGSize(width: 876, height: 676),
          "a measured shadow is tried again for that app's windows, at any size and scale")
    check(WindowShadowMemory.pixels(for: window, scale: 2, notes) == shadowed && WindowShadowMemory.pixels(for: window, scale: 2, front) == nil,
          "another app's window tries the last one measured; the active window, whose shadow is larger, waits for its own")
    WindowShadowMemory.remember(CGSize(width: 2100, height: 1380), window: window, scale: 2, notes)
    check(WindowShadowMemory.pixels(for: window, scale: 2, safari) == shadowed
          && WindowShadowMemory.pixels(for: window, scale: 2, WindowShadowMemory.Key(processID: 303, isActive: false)) == CGSize(width: 2100, height: 1380),
          "each app keeps its own shadow, and a new app tries the latest")
    WindowShadowMemory.guesses = false
    check(WindowShadowMemory.pixels(for: window, scale: 2, safari) == nil, "turned off, the shadow is measured each time")

    let timeline = StepTimeline(limit: 0.2)
    timeline.mark("outside")
    timeline.start(at: ProcessInfo.processInfo.systemUptime - 0.03, "done")
    timeline.mark("document")
    timeline.mark("document")
    check(timeline.lastRun.map(\.name) == ["done", "document"] && (timeline.lastRun.last?.ms ?? 0) >= 30,
          "a run times each step once, from the input's event")
    pumpFlow(0.25)
    check(!timeline.mark("late") && !timeline.isRunning, "a run still open past its limit is over")
    DeliveryLatency.start("window", at: ProcessInfo.processInfo.systemUptime - 5)
    DeliveryLatency.finish()
    DeliveryLatency.mark("after")
    check(DeliveryLatency.lastRun.map(\.name) == ["window", "quick"] && (DeliveryLatency.lastRun.last?.ms ?? .infinity) < 1000,
          "a delivery is timed from now when the event is stale, and ends in the quick overlay")
}

private func pumpFlow(_ seconds: TimeInterval) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }

/// The overlay's blur and mosaic strength, as the editor has it: Light, Medium and Strong on the style bar, [ and ], and
/// the strength each tool was last given (`AppSettings.annotationToolStyles`, which the editor reads too).
private func runOverlayStrengthChecks() {
    let settings = flowSettings("strength")
    let flow = FlowCanvas(settings: settings)
    let canvas = flow.canvas, toolbar = canvas.toolbar
    func key(_ chars: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        canvas.keyDown(with: keyEvent(chars, code: code, window: flow.window, modifiers: modifiers))
    }
    func button(_ strength: RedactionStrength) -> OverlayHUDButton? {
        canvas.descendant("overlay.style.strength.\(strength.rawValue)", as: OverlayHUDButton.self)
    }
    func shows(_ chosen: RedactionStrength) -> Bool {
        toolbar.strength == chosen && RedactionStrength.allCases.allSatisfy { button($0)?.isOn == ($0 == chosen) }
    }
    func paint() {
        if let bitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) { canvas.cacheDisplay(in: canvas.bounds, to: bitmap) }
    }
    flow.drag(NSPoint(x: 100, y: 100), NSPoint(x: 1000, y: 700))
    check(canvas.isSelectionLocked, "an area is selected to annotate")

    key("b", 11)
    check(toolbar.selectedTool == .blur && !toolbar.styleBar.isHidden && shows(.medium)
          && canvas.descendant("overlay.style.size.0") == nil && canvas.descendant("overlay.style.color.0") == nil,
          "the blur's style bar offers Light, Medium and Strong, with Medium chosen, and no sizes or colors")
    check(button(.strong)?.label == L("Strength: %@", RedactionStrength.strong.title), "each says which strength it is")
    button(.strong)?.performClick(nil)
    check(shows(.strong) && settings.annotationToolStyles[AnnotationTool.blur.rawValue]?.strength == .strong,
          "Strong is chosen, and remembered for the blur")
    flow.drag(NSPoint(x: 200, y: 200), NSPoint(x: 420, y: 330))
    let blur = canvas.annotations.last
    check(blur?.tool == .blur && blur?.strength == .strong, "a blur drawn then is Strong")
    paint()
    check(waitFlow { canvas.isRedactionPreviewReadyForDiagnostics }, "and the overlay makes the Strong blur to show it")

    // The selected blur: [ and ] step its strength, one undo step each, and stop at the ends.
    toolbar.selectTool(nil)
    flow.click(NSPoint(x: 310, y: 265))
    check(canvas.selectedAnnotationID == blur?.id && toolbar.styleTool == .blur && shows(.strong), "selecting the blur shows its strength")
    key("[", 33)
    check(canvas.annotations.last?.strength == .medium && shows(.medium), "[ makes the selected blur Medium")
    key("[", 33); key("[", 33)
    check(canvas.annotations.last?.strength == .light && shows(.light), "and Light, where another [ leaves it")
    key("]", 30)
    check(canvas.annotations.last?.strength == .medium, "] makes it stronger again")
    key("z", 6, .command)
    check(canvas.annotations.last?.strength == .light && canvas.annotations.count == 1, "⌘Z undoes one step")
    key("]", 30)
    check(canvas.annotations.last?.strength == .medium, "] steps from the strength the undo left, not the one the bar showed")
    button(.strong)?.performClick(nil)
    check(canvas.annotations.last?.strength == .strong, "the style bar restyles the selected blur")

    // The mosaic keeps its own strength. A box steps strength; the brush, which has sizes, steps its size.
    key("m", 46)
    check(toolbar.selectedTool == .mosaic && toolbar.mosaicShape == .rectangle && shows(.medium)
          && canvas.descendant("overlay.style.mosaic.0") != nil && canvas.descendant("overlay.style.size.0") == nil,
          "the mosaic starts at Medium, its own strength, beside its shapes")
    key("]", 30)
    check(shows(.strong) && settings.annotationToolStyles[AnnotationTool.mosaic.rawValue]?.strength == .strong
          && settings.annotationToolStyles[AnnotationTool.blur.rawValue]?.strength == .strong, "] makes the mosaic box Strong, and remembers it")
    flow.drag(NSPoint(x: 500, y: 200), NSPoint(x: 700, y: 330))
    check(canvas.annotations.last?.tool == .mosaic && canvas.annotations.last?.strength == .strong, "a mosaic box drawn then is Strong")
    (canvas.descendant("overlay.style.mosaic.0") as? NSButton)?.performClick(nil)
    let brushSize = toolbar.selectedSize
    key("[", 33)
    check(toolbar.offersSizes && toolbar.selectedSize.rawValue == max(brushSize.rawValue - 1, 0) && shows(.strong),
          "with the brush, [ steps the size and leaves the strength")
    (canvas.descendant("overlay.style.mosaic.1") as? NSButton)?.performClick(nil)

    // Tools with a size step it; the spotlight has neither.
    key("a", 0)
    let arrowSize = toolbar.selectedSize
    key("]", 30)
    check(toolbar.selectedSize.rawValue == min(arrowSize.rawValue + 1, StrokeSize.allCases.count - 1), "] steps the arrow's size")
    key("f", 3)
    let spotlight = (toolbar.selectedSize, toolbar.strength)
    key("]", 30)
    check(toolbar.selectedSize == spotlight.0 && toolbar.strength == spotlight.1, "the spotlight has no size or strength to step")

    canvas.toolbarDidClickDone()
    let delivered = flow.delegate.lastSelection?.annotations ?? []
    check(delivered.map(\.strength) == [.strong, .strong] && delivered.map(\.tool) == [.blur, .mosaic], "the capture keeps each one's strength")
    flow.close()

    // The next overlay starts each tool at the strength last chosen for it.
    let next = FlowCanvas(settings: settings)
    next.drag(NSPoint(x: 100, y: 100), NSPoint(x: 1000, y: 700))
    next.canvas.keyDown(with: keyEvent("b", code: 11, window: next.window))
    let nextBlur = next.canvas.toolbar.strength
    next.canvas.keyDown(with: keyEvent("m", code: 46, window: next.window))
    check(nextBlur == .strong && next.canvas.toolbar.strength == .strong, "the next overlay starts the blur and the mosaic at Strong")
    next.close()
}

/// The editor's keys in the capture overlay: 1 to 7 for the palette, ⌘D to duplicate, ⌘ at release to skip the
/// highlighter's snap. And the hint bar says ⇧ squares a selection being drawn.
private func runOverlayEditorKeysChecks() {
    let settings = flowSettings("editor-keys")
    let flow = FlowCanvas(settings: settings)
    let canvas = flow.canvas, toolbar = canvas.toolbar
    func key(_ chars: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        canvas.keyDown(with: keyEvent(chars, code: code, window: flow.window, modifiers: modifiers))
    }
    func same(_ a: NSColor?, _ b: NSColor) -> Bool { a.map { OverlayToolbarView.same($0, b) } ?? false }
    check(flow.shows(key: "⇧", L("Square")) && !flow.shows(key: "⇧", L("Lock ratio")), "the hints say ⇧ squares the selection being drawn")
    flow.drag(NSPoint(x: 100, y: 100), NSPoint(x: 1000, y: 700))
    check(canvas.isSelectionLocked, "an area is selected to annotate")

    // 1 to 7: the color of what's drawn next, or of the selection.
    key("a", 0)
    key("4", 21)
    check(same(toolbar.selectedColor, Theme.palette[3].color) && canvas.lastAnnouncementForTesting == Theme.palette[3].name,
          "4 chooses the palette's fourth color for the arrow, and tells VoiceOver its name")
    flow.drag(NSPoint(x: 300, y: 400), NSPoint(x: 500, y: 400))
    let arrow = canvas.annotations.last
    check(arrow?.tool == .arrow && same(arrow?.color, Theme.palette[3].color), "and the arrow drawn next has it")
    toolbar.selectTool(nil)
    flow.click(NSPoint(x: 400, y: 400))
    check(canvas.selectedAnnotationID == arrow?.id, "a click selects the arrow")
    key("2", 19)
    check(same(canvas.annotations.last?.color, Theme.palette[1].color) && canvas.annotations.count == 1, "2 recolors the selected arrow")
    key("z", 6, .command)
    check(same(canvas.annotations.last?.color, Theme.palette[3].color), "in one undo step")
    key("b", 11)
    let before = toolbar.selectedColor
    key("3", 20)
    check(toolbar.selectedColor == before, "a blur has no color to choose")
    toolbar.selectTool(nil)

    // ⌘D: a copy beside the selection, selected, in one undo step; at the edge it goes the other way.
    flow.click(NSPoint(x: 400, y: 400))
    key("d", 2, .command)
    let copy = canvas.annotations.last
    check(canvas.annotations.count == 2 && copy?.id != arrow?.id && canvas.selectedAnnotationID == copy?.id
          && copy.map { abs($0.startPoint.x - 316) < 0.01 && abs($0.startPoint.y - 384) < 0.01 } == true
          && canvas.lastAnnouncementForTesting == L("Duplicate"),
          "⌘D copies the selected arrow 16 pt below and to the right, selects the copy and tells VoiceOver")
    key("z", 6, .command)
    check(canvas.annotations.count == 1, "⌘Z takes the copy away")
    key("a", 0)
    flow.drag(NSPoint(x: 940, y: 115), NSPoint(x: 990, y: 115))
    toolbar.selectTool(nil)
    flow.click(NSPoint(x: 965, y: 115))
    key("d", 2, .command)
    let edge = canvas.annotations.last
    check(edge.map { abs($0.startPoint.x - 924) < 0.01 && abs($0.startPoint.y - 131) < 0.01 } == true,
          "at the selection's edge the copy goes above and to the left")

    // ] tells VoiceOver the size it chose.
    let size = canvas.annotations.last?.size ?? toolbar.selectedSize
    key("]", 30)
    if let next = StrokeSize(rawValue: size.rawValue + 1) {
        check(canvas.lastAnnouncementForTesting == next.title, "] tells VoiceOver the size it chose (\(canvas.lastAnnouncementForTesting ?? "nothing"))")
    }

    // While a text annotation is typed, digits are text: they choose no color.
    key("t", 17)
    flow.click(NSPoint(x: 600, y: 300))
    let typedColor = toolbar.selectedColor
    key("5", 23)
    check(canvas.textEditor != nil && toolbar.selectedColor == typedColor, "while text is typed, 5 chooses no color")
    key("\u{1b}", 53)

    // The highlighter: ⌘ held at release draws freely, and the hint says so.
    key("h", 4)
    check(flow.shows(hint: L("Drag along a line of text to mark it · Hold ⌘ to draw freely")), "the hints say ⌘ draws the highlighter freely")
    flow.drag(NSPoint(x: 200, y: 600), NSPoint(x: 420, y: 600), release: [.command])
    check(canvas.annotations.last?.tool == .highlighter && canvas.snappingCount == 0, "⌘ held at release reads no text")
    flow.drag(NSPoint(x: 200, y: 550), NSPoint(x: 420, y: 550))
    check(canvas.snappingCount == 1, "without ⌘ the stroke is read for text to snap to")
    _ = waitFlow { canvas.snappingCount == 0 }
    flow.close()
}

private func waitFlow(_ seconds: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: seconds)
    while !condition() && Date() < deadline { pumpFlow(0.02) }
    return condition()
}
